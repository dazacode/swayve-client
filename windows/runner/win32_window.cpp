#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include <optional>

#include "resource.h"

namespace {

// Which ground the app says is in force, once it has said. Empty until Dart
// starts, which is the only window in which the system preference is consulted.
// See Win32Window::UpdateTheme.
std::optional<bool> g_app_frame_dark;

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

/// Rounded window corners. Windows 11 only; ignored on Windows 10.
#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif

/// Mica and Acrylic system backdrops. Windows 11 22H2 (build 22621) and later.
#ifndef DWMWA_SYSTEMBACKDROP_TYPE
#define DWMWA_SYSTEMBACKDROP_TYPE 38
#endif

/// Windows 11 21H2 shipped Mica behind an undocumented attribute before the
/// supported one above existed. Kept so the first release of Windows 11 gets
/// the material it was designed around rather than nothing.
constexpr DWORD kDwmwaMicaEffectLegacy = 1029;

constexpr DWORD kDwmwcpRound = 2;
constexpr DWORD kDwmsbtMainWindow = 2;  // Mica.

constexpr DWORD kWindows11Build = 22000;
constexpr DWORD kWindows11_22H2Build = 22621;

/// The smallest window the desktop interface is designed to be drawn in, in
/// logical pixels.
///
/// Not a preference — a floor. The transport strip is three columns of fixed
/// controls sharing the window's width, and its middle column is the binding
/// one: shuffle, previous, play, next and repeat come to 216 logical pixels of
/// glyph and gap inside a column that gets five elevenths of the window, so it
/// runs out at about 507. Below that Flutter paints an overflow banner across
/// the one piece of chrome that is on screen in every state of the app.
///
/// The alternative was to let the strip shed transport buttons the way its
/// right-hand cluster already sheds the secondary ones. That is the wrong trade
/// for this column: those five *are* the player, and a music application that
/// answers being made narrow by taking away Play has stopped being one. A floor
/// says the same thing honestly and costs nothing above it — 640 is narrower
/// than any window somebody would keep this open in, and half the width the app
/// launches at.
///
/// The height covers the chrome that is always drawn — a 60pt top bar and a
/// 96pt transport strip — plus enough room left over for a page to be worth
/// looking at rather than a sliver between two bars.
constexpr int kMinimumWidth = 640;
constexpr int kMinimumHeight = 520;

/// The real build number.
///
/// `GetVersionEx` lies to applications that don't declare compatibility in
/// their manifest, reporting 6.2 forever. `RtlGetVersion` is the kernel's own
/// answer and is what version checks are supposed to use.
DWORD GetWindowsBuild() {
  using RtlGetVersionPtr = LONG(WINAPI*)(PRTL_OSVERSIONINFOW);
  HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
  if (!ntdll) {
    return 0;
  }
  auto rtl_get_version = reinterpret_cast<RtlGetVersionPtr>(
      GetProcAddress(ntdll, "RtlGetVersion"));
  if (!rtl_get_version) {
    return 0;
  }
  RTL_OSVERSIONINFOW info = {};
  info.dwOSVersionInfoSize = sizeof(info);
  if (rtl_get_version(&info) != 0) {
    return 0;
  }
  return info.dwBuildNumber;
}

/// Opts the window into whatever the running Windows actually supports.
///
/// Every call is allowed to fail: `DwmSetWindowAttribute` returns an error for
/// an attribute the OS doesn't know, so an older Windows simply keeps its own
/// square-cornered, backdrop-less window instead of the app refusing to start.
///
/// Two honest caveats about how much of this is visible:
///
/// * **Mica only shows where the app doesn't paint.** Flutter's Windows
///   surface is opaque, so the backdrop can only appear in the title bar
///   unless the client area is later made translucent. The attribute is set
///   anyway because it is correct and free, and it starts working the moment
///   that changes.
/// * **The accent colour beats Mica.** With "Show accent colour on title bars"
///   enabled (`HKCU\Software\Microsoft\Windows\DWM\ColorPrevalence`), Windows
///   paints the title bar with the accent instead, and none of this is
///   visible there either.
///
/// Rounded corners are already the default for a top-level window on Windows
/// 11; asking explicitly costs nothing and keeps the intent stated rather than
/// inherited.
void ApplySystemBackdrop(HWND window) {
  const DWORD build = GetWindowsBuild();
  if (build < kWindows11Build) {
    // Windows 10: no rounded corners, no Mica. Its own design language is a
    // square window, so there is nothing to ask for.
    return;
  }

  DWORD corner_preference = kDwmwcpRound;
  DwmSetWindowAttribute(window, DWMWA_WINDOW_CORNER_PREFERENCE,
                        &corner_preference, sizeof(corner_preference));

  if (build >= kWindows11_22H2Build) {
    DWORD backdrop = kDwmsbtMainWindow;
    DwmSetWindowAttribute(window, DWMWA_SYSTEMBACKDROP_TYPE, &backdrop,
                          sizeof(backdrop));
  } else {
    BOOL mica = TRUE;
    DwmSetWindowAttribute(window, kDwmwaMicaEffectLegacy, &mica, sizeof(mica));
  }
}

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryW(L"User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIconW(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    if (::RegisterClassW(&window_class) == 0) {
      return nullptr;
    }
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  ::UnregisterClassW(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();
  if (window_class == nullptr) {
    return false;
  }

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  HWND window = CreateWindowW(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      Scale(size.width, scale_factor), Scale(size.height, scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  if (window_handle_ == nullptr) {
    return false;
  }
  ::ShowWindow(window_handle_, SW_SHOWNORMAL);
  return ::IsWindowVisible(window_handle_) != FALSE;
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      window_handle_ = nullptr;
      OnDestroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    // Windows asks every window how small it may be dragged. Answering is the
    // only way to stop it: a Flutter runner that ignores this message can be
    // resized to nothing at all.
    //
    // Scaled per monitor rather than fixed, because the limit is a number of
    // *logical* pixels — the units the interface is laid out in — and a fixed
    // physical floor would be twice as strict on a 200% display as on a 100%
    // one. `GetDpiForWindow` needs Windows 10 1607; on anything older it
    // answers 0 and the fallback below is the standard 96.
    case WM_GETMINMAXINFO: {
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      UINT dpi = GetDpiForWindow(hwnd);
      double scale_factor = (dpi == 0 ? 96 : dpi) / 96.0;
      info->ptMinTrackSize.x = Scale(kMinimumWidth, scale_factor);
      info->ptMinTrackSize.y = Scale(kMinimumHeight, scale_factor);
      return 0;
    }

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  // Windows decides a title bar's brightness from `AppsUseLightTheme` — the
  // *system's* preference for applications — and gives an application no way to
  // say it has chosen otherwise. That was fine while this product was dark
  // only: the runner asked for the dark frame unconditionally and was right
  // every time. With two grounds it is wrong in both directions, and the frame
  // ends up welded to a page it disagrees with.
  //
  // So the ground in force wins, and Dart is the only thing that knows it —
  // `ThemeMode.system` resolves inside `MaterialApp`, not here. `WindowFrame`
  // in lib/core/services/window_frame.dart sends it down.
  if (g_app_frame_dark.has_value()) {
    BOOL enable_dark_mode = *g_app_frame_dark ? TRUE : FALSE;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
    ApplySystemBackdrop(window);
    return;
  }

  // Nothing has answered yet, which is the handful of frames between the window
  // existing and the engine running. The system preference is the right guess
  // for that gap: the setting ships as `ThemeMode.system`, so for the default
  // it is also the answer that is about to arrive, and the frame does not have
  // to change once it does.
  //
  // The registry read is still what decides whether to call at all, because it
  // is the documented way to know the setting exists; a Windows build too old
  // to have it is left with the default frame rather than a failed call.
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0 ? TRUE : FALSE;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }

  ApplySystemBackdrop(window);
}

void Win32Window::SetAppFrameBrightness(HWND window, bool dark) {
  g_app_frame_dark = dark;
  if (window != nullptr) {
    UpdateTheme(window);
  }
}
