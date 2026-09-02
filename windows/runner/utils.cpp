#include "utils.h"

#include <flutter_windows.h>
#include <io.h>
#include <stdio.h>
#include <windows.h>

#include <iostream>

void CreateAndAttachConsole() {
  if (::AllocConsole()) {
    FILE *unused;
    if (_wfreopen_s(&unused, L"CONOUT$", L"w", stdout)) {
      _dup2(_fileno(stdout), 1);
    }
    if (_wfreopen_s(&unused, L"CONOUT$", L"w", stderr)) {
      _dup2(_fileno(stdout), 2);
    }
    std::ios::sync_with_stdio();
    FlutterDesktopResyncOutputStreams();
  }
}

std::vector<std::string> GetCommandLineArguments() {
  // Convert the UTF-16 command line arguments to UTF-8 for the Engine to use.
  int argc;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return std::vector<std::string>();
  }

  std::vector<std::string> command_line_arguments;

  // Skip the first argument as it's the binary name.
  for (int i = 1; i < argc; i++) {
    command_line_arguments.push_back(Utf8FromUtf16(argv[i]));
  }

  ::LocalFree(argv);

  return command_line_arguments;
}

namespace {

bool IsRemoteDesktopSession() {
  return ::GetSystemMetrics(SM_REMOTESESSION) != 0;
}

// Documented escape hatch for a bad or outdated GPU driver that isn't caught
// by the Remote Desktop check: `setx SWAYVE_FORCE_SOFTWARE_RENDERING 1` and
// relaunch. Any value other than "0" or unset counts as opted in.
bool HasForceSoftwareRenderingOverride() {
  wchar_t value[8];
  DWORD length = ::GetEnvironmentVariableW(
      L"SWAYVE_FORCE_SOFTWARE_RENDERING", value, ARRAYSIZE(value));
  return length > 0 && length < ARRAYSIZE(value) && value[0] != L'0';
}

}  // namespace

bool EnableSoftwareRenderingIfNeeded() {
  if (!IsRemoteDesktopSession() && !HasForceSoftwareRenderingOverride()) {
    return false;
  }

  // These two variables are read once, by the engine itself, when it builds
  // its own internal command line -- the same mechanism
  // `flutter run --enable-software-rendering` uses against an
  // already-built runner. Doing this proactively matters because a broken
  // hardware path does not always fail loudly: D3D11 device creation can
  // nominally succeed and still produce solid-colour fills with no text,
  // icons or images, rather than an error ANGLE's own hardware/WARP
  // fallback would catch.
  ::SetEnvironmentVariableW(L"FLUTTER_ENGINE_SWITCHES", L"1");
  ::SetEnvironmentVariableW(L"FLUTTER_ENGINE_SWITCH_1",
                             L"enable-software-rendering=true");
  ::OutputDebugStringW(
      L"Swayve: forcing software rendering (remote session or override)\n");
  return true;
}

std::string Utf8FromUtf16(const wchar_t* utf16_string) {
  if (utf16_string == nullptr) {
    return std::string();
  }
  // First, find the length of the string with a safe upper bound (CWE-126).
  // UNICODE_STRING_MAX_CHARS (32767) is the maximum length of a UNICODE_STRING.
  int input_length = static_cast<int>(wcsnlen(utf16_string, UNICODE_STRING_MAX_CHARS));
  // Now use that bounded length to determine the required buffer size.
  // When an explicit length is passed, WideCharToMultiByte does not include
  // the null terminator in its returned size.
  int target_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      input_length, nullptr, 0, nullptr, nullptr);
  std::string utf8_string;
  if (target_length == 0 || static_cast<size_t>(target_length) > utf8_string.max_size()) {
    return utf8_string;
  }
  utf8_string.resize(target_length);
  int converted_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      input_length, utf8_string.data(), target_length, nullptr, nullptr);
  if (converted_length == 0) {
    return std::string();
  }
  return utf8_string;
}
