// Vendored from just_audio 0.10.6, MIT licensed:
// android/src/main/java/com/ryanheise/just_audio/JustAudioPlugin.java
// Copyright (c) 2019-2020 Ryan Heise and the project contributors.
// The licence is reproduced verbatim in android/LICENSE.just_audio, and
// android/VENDORING.md explains why a copy exists at all.
//
// Changed from upstream:
//   * package and class renamed — a class called JustAudioPlugin inside
//     sound_engine would be a lie whichever way you read it;
//   * a DspChain arrives in the constructor and is passed on;
//   * the main channel name moved into this plugin's namespace, because the
//     real just_audio plugin is still registered and still owns upstream's.
// Every other line is upstream's.
package dev.seanmusic.sound_engine.player;

import android.content.Context;
import androidx.annotation.NonNull;
import dev.seanmusic.sound_engine.DspChain;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngine.EngineLifecycleListener;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * PlayerPlugin
 *
 * Not registered by Flutter: the pubspec names one plugin class for Android and
 * SoundEnginePlugin is it, so that class brings this one up by hand and hands
 * it the chain on the way. Registering both independently would leave the order
 * they attach in load-bearing, and the player would have to go looking for the
 * chain rather than being given it.
 */
public class PlayerPlugin implements FlutterPlugin {
    private final DspChain chain;

    private MethodChannel channel;
    private MainMethodCallHandler methodCallHandler;

    public PlayerPlugin(DspChain chain) {
        this.chain = chain;
    }

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        Context applicationContext = binding.getApplicationContext();
        BinaryMessenger messenger = binding.getBinaryMessenger();
        methodCallHandler = new MainMethodCallHandler(applicationContext, messenger, chain);

        channel = new MethodChannel(messenger, "dev.seanmusic.sound_engine/player.methods");
        channel.setMethodCallHandler(methodCallHandler);
        @SuppressWarnings("deprecation")
        FlutterEngine engine = binding.getFlutterEngine();
        engine.addEngineLifecycleListener(new EngineLifecycleListener() {
            @Override
            public void onPreEngineRestart() {
                methodCallHandler.dispose();
            }

            @Override
            public void onEngineWillDestroy() {
            }
        });
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        methodCallHandler.dispose();
        methodCallHandler = null;

        channel.setMethodCallHandler(null);
    }
}
