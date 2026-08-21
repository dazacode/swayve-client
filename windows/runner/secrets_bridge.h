#ifndef RUNNER_SECRETS_BRIDGE_H_
#define RUNNER_SECRETS_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

// Where the desktop keeps a plugin's own credentials.
//
// Android has SecretsBridge.kt for exactly this job, keyed generically by
// whatever string a caller passes rather than anything the Kotlin file knows
// about a "pairing token" specifically. This is the same channel name and
// the same three methods (read/write/delete, arg "key"/"value"), done with
// DPAPI instead of the Keystore, because DPAPI is this platform's
// equivalent: a key tied to the signed-in Windows user that this process
// never sees or manages, only asks the OS to use.
//
// The library that already does this job cross-platform, flutter_secure_
// storage, is deliberately not it — see the comment on
// lib/core/services/secret_store.dart for the full story. Its Windows
// implementation pulls in <atlstr.h>, and ATL is not part of the "Desktop
// development with C++" workload this project's build documentation asks
// for; depending on it broke the desktop build once already.
// CryptProtectData/CryptUnprotectData live in plain Win32 (wincrypt.h,
// Crypt32.lib) and need nothing beyond what a normal Win32 C++ target
// already links.
//
// DPAPI encrypts bytes; it has no notion of where those bytes should live
// afterwards. This keeps one file per key under
// %LOCALAPPDATA%\dev.seanmusic.music_sync\secrets, named by a percent-
// encoded form of the key — keys can contain ':' (e.g. "plugin:<id>:<key>"),
// which Windows reserves for drive letters and alternate data streams, so
// the raw key can't be a filename. CRYPTPROTECT_UI_FORBIDDEN is passed on
// every call so an unusual account configuration fails outright rather than
// ever popping a credential prompt nothing asked for — that failure is
// exactly what the Dart-side plaintext fallback exists to catch.
namespace secrets_bridge {

// Registers the "dev.seanmusic.music_sync/secrets" channel on |messenger|
// and returns it. The caller must keep the returned pointer alive for as
// long as the channel should keep answering — the same contract
// |window_channel_| already has in flutter_window.h, since a MethodChannel
// stops answering once it is dropped.
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> Attach(
    flutter::BinaryMessenger* messenger);

}  // namespace secrets_bridge

#endif  // RUNNER_SECRETS_BRIDGE_H_
