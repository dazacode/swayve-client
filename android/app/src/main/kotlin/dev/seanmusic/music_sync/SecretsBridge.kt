package dev.seanmusic.music_sync

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The pairing token, kept where a file browser cannot read it.
 *
 * That token *is* the pairing: anything holding it can ask the computer for
 * the whole library. It used to sit in a column of the app's SQLite database,
 * which on a rooted phone or in a backup is a plain file.
 *
 * This is deliberately fifty lines of Kotlin rather than a dependency.
 * `flutter_secure_storage` does exactly this, but its Windows implementation
 * is a native target that includes `<atlstr.h>` — and ATL is an optional
 * Visual Studio component that this project's documented "Desktop development
 * with C++" workload does not install. Taking it on broke the desktop build,
 * which is the half that actually ships, in order to serve a platform that
 * never calls any of it.
 *
 * The key is generated inside the Android Keystore and never leaves it: only
 * the ciphertext is stored, in ordinary preferences, where it is meaningless
 * without hardware the app cannot export either.
 */
class SecretsBridge private constructor(private val appContext: Context) {

    companion object {
        private const val CHANNEL_NAME = "dev.seanmusic.music_sync/secrets"
        private const val KEY_ALIAS = "dev.seanmusic.music_sync.secrets"
        private const val PREFERENCES = "musicsync_secrets"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"

        /** 128 bits is the GCM tag length the platform expects. */
        private const val TAG_BITS = 128

        fun attach(context: Context, engine: FlutterEngine) {
            val bridge = SecretsBridge(context.applicationContext)
            MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
                .setMethodCallHandler { call, result -> bridge.handle(call, result) }
        }
    }

    private val preferences by lazy {
        appContext.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val key = call.argument<String>("key")
        if (key.isNullOrEmpty()) {
            result.error("bad_arguments", "every call needs a key", null)
            return
        }

        try {
            when (call.method) {
                "read" -> result.success(read(key))
                "write" -> {
                    write(key, call.argument<String>("value").orEmpty())
                    result.success(null)
                }
                "delete" -> {
                    preferences.edit().remove(key).apply()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            // Never fatal. The Dart side treats a failure here as "no secret
            // stored", which falls back to the database copy rather than
            // losing a pairing that still works.
            result.error("keystore_failed", error.message, null)
        }
    }

    // ------------------------------------------------------------------- key

    private fun secretKey(): SecretKey {
        val keystore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

        (keystore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)
            ?.let { return it.secretKey }

        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore",
        )
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                // Deliberately not requiring authentication. The sync has to be
                // able to run while the phone is in a pocket; a token that
                // needed a fingerprint would stop every background transfer.
                .setUserAuthenticationRequired(false)
                .build(),
        )
        return generator.generateKey()
    }

    // ---------------------------------------------------------------- values

    private fun write(key: String, value: String) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())

        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))

        // The IV is generated per write and is not secret, but it is required
        // to decrypt, so it travels with the ciphertext.
        val payload = "${base64(cipher.iv)}:${base64(encrypted)}"
        preferences.edit().putString(key, payload).apply()
    }

    private fun read(key: String): String? {
        val payload = preferences.getString(key, null) ?: return null
        val parts = payload.split(":")
        if (parts.size != 2) return null

        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(
            Cipher.DECRYPT_MODE,
            secretKey(),
            GCMParameterSpec(TAG_BITS, decode(parts[0])),
        )
        return String(cipher.doFinal(decode(parts[1])), Charsets.UTF_8)
    }

    private fun base64(bytes: ByteArray) = Base64.encodeToString(bytes, Base64.NO_WRAP)

    private fun decode(value: String): ByteArray = Base64.decode(value, Base64.NO_WRAP)
}
