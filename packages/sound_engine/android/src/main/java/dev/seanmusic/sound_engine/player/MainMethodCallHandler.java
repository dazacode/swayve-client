// Vendored from just_audio 0.10.6, MIT licensed:
// android/src/main/java/com/ryanheise/just_audio/MainMethodCallHandler.java
// Copyright (c) 2019-2020 Ryan Heise and the project contributors.
// The licence is reproduced verbatim in android/LICENSE.just_audio, and
// android/VENDORING.md explains why a copy exists at all.
//
// Changed from upstream:
//   * package renamed to dev.seanmusic.sound_engine.player;
//   * a DspChain arrives in the constructor and is handed to every AudioPlayer
//     this handler creates — see the field below for why there is only one.
// Every other line is upstream's.
package dev.seanmusic.sound_engine.player;

import android.content.Context;
import androidx.annotation.NonNull;
import dev.seanmusic.sound_engine.DspChain;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import java.util.HashMap;
import java.util.List;
import java.util.ArrayList;
import java.util.Map;

public class MainMethodCallHandler implements MethodCallHandler {

    private final Context applicationContext;
    private final BinaryMessenger messenger;

    // One chain, handed to every player this handler creates, because there is
    // one output at the end of all of them and one set of settings describing
    // it. Giving each player its own would mean `setChain` had to find them
    // all, and a player created after the message arrived would start flat.
    //
    // The cost is that two players sounding at once would be two audio threads
    // walking one lot of filter state, which is a race rather than merely a
    // wrong answer. This app plays one thing at a time — the queue is a queue,
    // not a mixer — so the case does not arise; it is written down here because
    // the day it does arise, this is the line that has to change.
    private final DspChain chain;

    private final Map<String, AudioPlayer> players = new HashMap<>();

    public MainMethodCallHandler(Context applicationContext,
            BinaryMessenger messenger,
            DspChain chain) {
        this.applicationContext = applicationContext;
        this.messenger = messenger;
        this.chain = chain;
    }

    @Override
    public void onMethodCall(MethodCall call, @NonNull Result result) {
        switch (call.method) {
        case "init": {
            String id = call.argument("id");
            if (players.containsKey(id)) {
                result.error("Platform player " + id + " already exists", null, null);
                break;
            }
            List<Object> rawAudioEffects = call.argument("androidAudioEffects");
            players.put(
                id,
                new AudioPlayer(
                    applicationContext,
                    messenger,
                    id,
                    call.argument("audioLoadConfiguration"),
                    rawAudioEffects,
                    call.argument("androidAudioOffloadPreferences"),
                    call.argument("androidOffloadSchedulingEnabled"),
                    call.argument("useLazyPreparation"),
                    chain
                )
            );
            result.success(null);
            break;
        }
        case "disposePlayer": {
            String id = call.argument("id");
            AudioPlayer player = players.get(id);
            if (player != null) {
                player.dispose();
                players.remove(id);
            }
            result.success(new HashMap<String, Object>());
            break;
        }
        case "disposeAllPlayers": {
            dispose();
            result.success(new HashMap<String, Object>());
            break;
        }
        default:
            result.notImplemented();
            break;
        }
    }

    void dispose() {
        for (AudioPlayer player : new ArrayList<AudioPlayer>(players.values())) {
            player.dispose();
        }
        players.clear();
    }
}
