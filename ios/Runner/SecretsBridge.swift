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
      switch read(key) {
      case .found(let value):
        result(value)
      case .absent:
        result(nil)
      case .failed(let status):
        // Reported rather than answered as nil, which is what this used to
        // do. The Dart side treats a thrown read as "the key store is not
        // answering" and falls back to the plaintext file either way, so
        // nothing about the outcome changes -- but a swallowed OSStatus
        // made a Keychain that took a write and would not give it back
        // indistinguishable from a credential nobody had ever entered, and
        // those need different fixes. `errSecItemNotFound` stays `.absent`
        // above, because that one really does mean nothing is stored.
        result(
          FlutterError(
            code: "keychain_failed",
            message: "the Keychain refused the read (OSStatus \(status))",
            details: nil
          )
        )
      }
    case "write":
      let value = (arguments["value"] as? String) ?? ""
      if let status = write(key, value: value) {
        // The OSStatus is carried into the message for the same reason the
        // read's is: `errSecMissingEntitlement` on a sideloaded build is the
        // one failure this file's own header warns about, and it is not
        // worth guessing at from a symptom when the number is right here.
        result(
          FlutterError(
            code: "keychain_failed",
            message: "the Keychain refused the write (OSStatus \(status))",
            details: nil
          )
        )
      } else {
        result(nil)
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

  /// What a read actually found, kept as three cases rather than an
  /// optional so that "nothing is stored here" and "this Keychain will not
  /// answer" stay different answers all the way up to the Dart side.
  private enum ReadOutcome {
    case found(String)
    case absent
    case failed(OSStatus)
  }

  private func read(_ key: String) -> ReadOutcome {
    var attributes = query(for: key)
    attributes[kSecReturnData as String] = true
    attributes[kSecMatchLimit as String] = kSecMatchLimitOne

    var item: CFTypeRef?
    let status = SecItemCopyMatching(attributes as CFDictionary, &item)
    if status == errSecItemNotFound {
      return .absent
    }
    guard status == errSecSuccess else {
      return .failed(status)
    }
    guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
      // A successful read of something this bridge did not write, or wrote
      // in another encoding. Nothing usable is here, and no key store fault
      // explains it, so it reads as absent.
      return .absent
    }
    return .found(value)
  }

  /// The `OSStatus` that stopped the write, or `nil` when it succeeded.
  private func write(_ key: String, value: String) -> OSStatus? {
    guard let data = value.data(using: .utf8) else { return errSecParam }

    // SecItemUpdate first: SecItemAdd fails outright on a duplicate item,
    // and a re-authenticated session is exactly the case where a value
    // already exists for this key and simply needs replacing.
    let updateStatus = SecItemUpdate(
      query(for: key) as CFDictionary,
      [kSecValueData as String: data] as CFDictionary
    )
    if updateStatus == errSecSuccess {
      return nil
    }
    guard updateStatus == errSecItemNotFound else {
      return updateStatus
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
    return addStatus == errSecSuccess ? nil : addStatus
  }

  private func deleteItem(_ key: String) -> Bool {
    let status = SecItemDelete(query(for: key) as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}
