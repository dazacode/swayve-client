package dev.seanmusic.music_sync

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Extends [AudioServiceActivity] rather than FlutterActivity because
 * just_audio_background needs the activity to be the one audio_service knows
 * how to talk to; a plain FlutterActivity loses the lock-screen controls.
 */
class MainActivity : AudioServiceActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // The sync's notification and its foreground service. Registered here
        // beside the plugins rather than being one, because nothing outside
        // this app has any use for it — the same reasoning as the iOS runner's
        // SyncActivityBridge, which answers the very same channel.
        SyncActivityBridge.attach(this, flutterEngine)

        // The pairing token's Keystore. Also this app's own rather than a
        // plugin's — see the note in pubspec.yaml about what taking the
        // obvious dependency did to the Windows build.
        SecretsBridge.attach(this, flutterEngine)
    }
}
