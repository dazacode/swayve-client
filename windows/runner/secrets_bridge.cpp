#include "secrets_bridge.h"

#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <wincrypt.h>

#include <cctype>
#include <cstdlib>
#include <limits>
#include <string>
#include <vector>

namespace secrets_bridge {

namespace {

constexpr char kChannelName[] = "dev.seanmusic.music_sync/secrets";

// Every ciphertext file describes itself to CryptUnprotectData/
// CryptProtectData with this description string, which Windows stores
// alongside the ciphertext and can surface in its own credential UI. It is
// not secret and carries no per-key information.
constexpr wchar_t kProtectionDescription[] = L"Swayve plugin secret";

// Resolves (and creates) the directory this bridge keeps its ciphertext
// files in. %LOCALAPPDATA% rather than routing through the Flutter engine's
// own asset/app-support plumbing: DPAPI's own protection scope is already
// "this Windows user account", which is exactly the scope %LOCALAPPDATA%
// resolves to, so there is nothing to gain by asking Flutter for a path
// instead of the OS.
std::wstring SecretsDirectory() {
  wchar_t* local_app_data = nullptr;
  size_t length = 0;
  if (_wdupenv_s(&local_app_data, &length, L"LOCALAPPDATA") != 0 ||
      local_app_data == nullptr) {
    // No environment to ask. Falling back to the working directory keeps
    // read/write/delete internally consistent (a value written this run can
    // still be read back this run) even though it will not survive being
    // launched from elsewhere -- better than crashing a sign-in flow.
    return L".";
  }
  std::wstring app_dir(local_app_data);
  free(local_app_data);
  app_dir += L"\\dev.seanmusic.music_sync";
  ::CreateDirectoryW(app_dir.c_str(), nullptr);

  std::wstring secrets_dir = app_dir + L"\\secrets";
  ::CreateDirectoryW(secrets_dir.c_str(), nullptr);
  return secrets_dir;
}

// Turns an arbitrary key (e.g. "plugin:dev.example.foo:session_cookie")
// into a string safe to use as a Windows filename. Percent-encoding rather
// than, say, hashing: it stays human-inspectable on disk, which matters when
// someone is debugging why a plugin lost its session, and it is trivially
// collision-free since every reserved byte -- including '%' itself -- is
// escaped, never left ambiguous with an already-escaped one.
std::string SanitizeKeyForFilename(const std::string& key) {
  static const char kHex[] = "0123456789ABCDEF";
  std::string out;
  out.reserve(key.size());
  for (unsigned char c : key) {
    if (std::isalnum(c) || c == '_' || c == '-' || c == '.') {
      out.push_back(static_cast<char>(c));
    } else {
      out.push_back('%');
      out.push_back(kHex[(c >> 4) & 0xF]);
      out.push_back(kHex[c & 0xF]);
    }
  }
  return out;
}

// Safe only because SanitizeKeyForFilename's output is pure ASCII by
// construction -- every byte outside [A-Za-z0-9_.-] was already replaced
// with a %XX escape above.
std::wstring WidenAscii(const std::string& ascii) {
  return std::wstring(ascii.begin(), ascii.end());
}

std::wstring FilePathForKey(const std::string& key) {
  return SecretsDirectory() + L"\\" + WidenAscii(SanitizeKeyForFilename(key)) +
         L".bin";
}

bool ProtectBytes(const std::vector<BYTE>& plaintext,
                   std::vector<BYTE>* ciphertext) {
  if (plaintext.size() > (std::numeric_limits<DWORD>::max)()) {
    return false;
  }
  DATA_BLOB in{};
  in.pbData = const_cast<BYTE*>(plaintext.data());
  in.cbData = static_cast<DWORD>(plaintext.size());
  DATA_BLOB out{};

  // CRYPTPROTECT_UI_FORBIDDEN: this runs on a background method-channel
  // call with no window to anchor a prompt to. DPAPI must fail outright
  // rather than ever try to show one -- a failure here is exactly what the
  // Dart-side fallback exists to catch.
  const BOOL ok = ::CryptProtectData(
      &in, kProtectionDescription, nullptr, nullptr, nullptr,
      CRYPTPROTECT_UI_FORBIDDEN, &out);
  if (!ok) return false;

  ciphertext->assign(out.pbData, out.pbData + out.cbData);
  ::LocalFree(out.pbData);
  return true;
}

bool UnprotectBytes(const std::vector<BYTE>& ciphertext,
                     std::vector<BYTE>* plaintext) {
  if (ciphertext.size() > (std::numeric_limits<DWORD>::max)()) {
    return false;
  }
  DATA_BLOB in{};
  in.pbData = const_cast<BYTE*>(ciphertext.data());
  in.cbData = static_cast<DWORD>(ciphertext.size());
  DATA_BLOB out{};

  const BOOL ok = ::CryptUnprotectData(&in, nullptr, nullptr, nullptr,
                                        nullptr, CRYPTPROTECT_UI_FORBIDDEN,
                                        &out);
  if (!ok) return false;

  plaintext->assign(out.pbData, out.pbData + out.cbData);
  ::LocalFree(out.pbData);
  return true;
}

bool ReadFileBytes(const std::wstring& path, std::vector<BYTE>* data) {
  HANDLE handle =
      ::CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                    OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;

  LARGE_INTEGER size{};
  if (!::GetFileSizeEx(handle, &size)) {
    ::CloseHandle(handle);
    return false;
  }
  if (size.QuadPart < 0 ||
      static_cast<unsigned long long>(size.QuadPart) >
          (std::numeric_limits<DWORD>::max)()) {
    ::CloseHandle(handle);
    return false;
  }
  data->resize(static_cast<size_t>(size.QuadPart));

  size_t offset = 0;
  BOOL ok = TRUE;
  while (offset < data->size()) {
    DWORD transferred = 0;
    ok = ::ReadFile(handle, data->data() + offset,
                    static_cast<DWORD>(data->size() - offset), &transferred,
                    nullptr);
    if (!ok || transferred == 0) {
      break;
    }
    offset += transferred;
  }
  ::CloseHandle(handle);
  return ok && offset == data->size();
}

bool WriteFileBytes(const std::wstring& path, const std::vector<BYTE>& data) {
  if (data.size() > (std::numeric_limits<DWORD>::max)()) {
    return false;
  }
  HANDLE handle =
      ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                    FILE_ATTRIBUTE_NORMAL, nullptr);
  if (handle == INVALID_HANDLE_VALUE) return false;

  size_t offset = 0;
  BOOL ok = TRUE;
  while (offset < data.size()) {
    DWORD transferred = 0;
    ok = ::WriteFile(handle, data.data() + offset,
                     static_cast<DWORD>(data.size() - offset), &transferred,
                     nullptr);
    if (!ok || transferred == 0) {
      break;
    }
    offset += transferred;
  }
  ::CloseHandle(handle);
  return ok && offset == data.size();
}

// Deleting a key that was never written is not a failure -- SecretsBridge.kt
// treats the equivalent case (removing a preferences entry that isn't
// there) the same way, and sign-out has to be able to call this
// unconditionally.
bool DeleteFileIfExists(const std::wstring& path) {
  if (::DeleteFileW(path.c_str())) return true;
  return ::GetLastError() == ERROR_FILE_NOT_FOUND;
}

// Reads the "key" (and, for write, "value") string arguments a call was
// made with. Returns false, with |result| already answered, if "key" is
// missing or empty -- mirroring SecretsBridge.kt's own bad_arguments check.
bool RequireKey(const flutter::EncodableMap* args, std::string* key,
                 flutter::MethodResult<flutter::EncodableValue>* result) {
  if (args != nullptr) {
    const auto it = args->find(flutter::EncodableValue("key"));
    if (it != args->end()) {
      if (const auto* key_str = std::get_if<std::string>(&it->second)) {
        *key = *key_str;
      }
    }
  }
  if (key->empty()) {
    result->Error("bad_arguments", "every call needs a key");
    return false;
  }
  return true;
}

void HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());

  std::string key;
  if (!RequireKey(args, &key, result.get())) return;

  const std::wstring path = FilePathForKey(key);

  if (call.method_name() == "read") {
    std::vector<BYTE> ciphertext;
    if (!ReadFileBytes(path, &ciphertext)) {
      result->Success();  // Nothing stored -- "null" is the answer, not an
                           // error, same as SecretsBridge.kt's missing-key
                           // read.
      return;
    }
    std::vector<BYTE> plaintext;
    if (!UnprotectBytes(ciphertext, &plaintext)) {
      // A file DPAPI can no longer open -- a different Windows user, a
      // profile copied from another machine, a corrupted write -- is
      // treated the same as "nothing stored". The Dart side already falls
      // back to its own plaintext file in that case, which is strictly
      // better than surfacing a decrypt error to a sign-in flow.
      result->Success();
      return;
    }
    result->Success(flutter::EncodableValue(
        std::string(plaintext.begin(), plaintext.end())));
    return;
  }

  if (call.method_name() == "write") {
    std::string value;
    if (args == nullptr) {
      result->Error("bad_arguments", "write wants a map");
      return;
    }
    const auto it = args->find(flutter::EncodableValue("value"));
    if (it != args->end()) {
      if (const auto* value_str = std::get_if<std::string>(&it->second)) {
        value = *value_str;
      }
    }

    const std::vector<BYTE> plaintext(value.begin(), value.end());
    std::vector<BYTE> ciphertext;
    if (!ProtectBytes(plaintext, &ciphertext) ||
        !WriteFileBytes(path, ciphertext)) {
      result->Error("dpapi_failed", "could not protect or store the value");
      return;
    }
    result->Success();
    return;
  }

  if (call.method_name() == "delete") {
    if (!DeleteFileIfExists(path)) {
      result->Error("dpapi_failed", "could not delete the stored value");
      return;
    }
    result->Success();
    return;
  }

  result->NotImplemented();
}

}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> Attach(
    flutter::BinaryMessenger* messenger) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(HandleMethodCall);
  return channel;
}

}  // namespace secrets_bridge
