import Flutter
import Foundation
import Security

/// Where the phone keeps a plugin's own credentials.
///
/// Android has `SecretsBridge.kt` for this; Windows has `secrets_bridge.cpp`,
/// backed by DPAPI; Linux backs it with libsecret. This is the same channel
/// name and the same three methods (`read`/`write`/`delete`, arg
/// `key`/`value`), backed by the Keychain — `SecItemAdd`/`SecItemCopyMatching`/
/// `SecItemUpdate`/`SecItemDelete` against a single `kSecClassGenericPassword`
/// item per key, scoped to this app by `kSecAttrService`.
///
/// `lib/core/services/secret_store.dart` says plainly that this app carries
/// no entitlements at all, and that is what lets it sign with a free Apple
/// ID — adding one would be the first cost this feature imposes on every
/// other install, not just the people who use it. Nothing here asks for one.
/// A generic-password Keychain item scoped to the app's own
/// `kSecAttrService`/`kSecAttrAccount` needs no access group and no Keychain
/// Sharing capability; those, not basic per-app Keychain access, are what
/// actually requires an entitlement. If a real device build of this ever
/// turns out to disagree — `SecItemAdd` failing with `errSecMissingEntitlement`
/// or similar — that is a build-breaking finding to fix by falling back to
/// the plaintext store for this platform specifically, never by adding the
/// entitlements file to make the Keychain call succeed.
final class SecretsBridge: NSObject {
  static let channelName = "dev.seanmusic.music_sync/secrets"

  /// Held for the life of the process for the same reason
  /// `SyncActivityBridge.attached` is: the method channel keeps only a weak
  /// reference back, so without this the bridge is deallocated the moment
  /// `attach` returns and every call goes unanswered.
  private static var attached: SecretsBridge?

  /// The Keychain's own scoping attribute for every item this bridge
  /// creates. Not the bundle identifier directly — a sideloaded build's
  /// identifier can change between installs (see the extension-id comment
  /// in `SyncActivityBridge.support()`), and re-scoping would silently
  /// orphan every credential a previous install wrote. A fixed string scopes
  /// to "this app, as this bridge understands it" instead.
  private static let service = "dev.seanmusic.music_sync.secrets"

  static func attach(to registrar: FlutterPluginRegistrar?) {
    guard let registrar else { return }
    let bridge = SecretsBridge()
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak bridge] call, result in
      bridge?.handle(call, result: result)
    }
    attached = bridge
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    guard let key = arguments["key"] as? String, !key.isEmpty else {
      result(FlutterError(code: "bad_arguments", message: "every call needs a key", details: nil))
      return
    }

    switch call.method {
    case "read":
      result(read(key))
    case "write":
      let value = (arguments["value"] as? String) ?? ""
      if write(key, value: value) {
        result(nil)
      } else {
        result(FlutterError(code: "keychain_failed", message: "the Keychain refused the write", details: nil))
      }
    case "delete":
      // Deleting a key that was never written is not a failure -- the
      // Kotlin bridge's own delete is unconditional the same way, and
      // sign-out has to be able to call this without first checking whether
      // anything is actually there.
      _ = deleteItem(key)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Keychain

  private func query(for key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: key,
    ]
  }

  private func read(_ key: String) -> String? {
    var attributes = query(for: key)
    attributes[kSecReturnData as String] = true
    attributes[kSecMatchLimit as String] = kSecMatchLimitOne

    var item: CFTypeRef?
    let status = SecItemCopyMatching(attributes as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      // errSecItemNotFound reads as "nothing stored" -- the same "possibly
      // null" contract every other backend's read already carries. Any
      // other status is treated the same way rather than surfacing a
      // platform error code to a sign-in flow: the Dart-side fallback file
      // is what actually answers a genuinely broken Keychain.
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  private func write(_ key: String, value: String) -> Bool {
    guard let data = value.data(using: .utf8) else { return false }

    // SecItemUpdate first: SecItemAdd fails outright on a duplicate item,
    // and a re-authenticated session is exactly the case where a value
    // already exists for this key and simply needs replacing.
    let updateStatus = SecItemUpdate(
      query(for: key) as CFDictionary,
      [kSecValueData as String: data] as CFDictionary
    )
    if updateStatus == errSecSuccess {
      return true
    }
    guard updateStatus == errSecItemNotFound else {
      return false
    }

    var attributes = query(for: key)
    attributes[kSecValueData as String] = data
    // Matches this app's own threat model, not a stronger one: the value is
    // readable once the phone has been unlocked at least once since boot,
    // the same floor `SecretStore`'s doc comment already assumes for
    // "not a plain file", and it does not block a background sync from
    // reading it while the phone is locked in a pocket.
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    let addStatus = SecItemAdd(attributes as CFDictionary, nil)
    return addStatus == errSecSuccess
  }

  private func deleteItem(_ key: String) -> Bool {
    let status = SecItemDelete(query(for: key) as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}
