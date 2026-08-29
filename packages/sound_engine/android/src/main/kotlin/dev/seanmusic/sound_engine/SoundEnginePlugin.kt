package dev.seanmusic.sound_engine

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import dev.seanmusic.sound_engine.player.PlayerPlugin
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The Android half of the sound engine.
 *
 * The design lives in Dart — `lib/core/audio/dsp_chain.dart` decides the level,
 * the ten bands, the crossfeed and the limiter — and every platform does the
 * same small dumb thing with the answer: runs it, in the same order, at the
 * same precision. This one runs it in an ExoPlayer audio processor, iOS in an
 * AVFoundation tap, Windows in an AudioGraph. Nothing here interprets the
 * program; it only decodes it out of the message and hands it to [DspChain].
 *
 * There used to be a `setCurve` here that fed the platform's own
 * `DynamicsProcessing` effect a list of frequencies and gains, because the
 * decoded audio belonged to another plugin's ExoPlayer and a session id was the
 * only handle on it. That arrangement had three faults and losing it fixed all
 * three: the filters were the manufacturer's rather than ours, so the phone and
 * the PC could not be shown to agree; the payload had to describe the same
 * curve twice, and two descriptions of one filter are two things that can
 * disagree; and it needed API 28. The player is this package's own now — see
 * android/VENDORING.md — so the floor is minSdk 24 and the arithmetic is the
 * same arithmetic Windows runs.
 *
 * This class also brings [PlayerPlugin] up, because the pubspec names exactly
 * one Android plugin class and this is it.
 */
class SoundEnginePlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private companion object {
        const val METHOD_CHANNEL = "dev.seanmusic.music_sync/sound"
        const val EVENT_CHANNEL = "dev.seanmusic.music_sync/sound_route"
        const val LEVELS_CHANNEL = "dev.seanmusic.music_sync/sound_levels"

        /** Roughly video-frame rate — fast enough that a visualiser reads as
         * live, not polled. Only running while something is listening. */
        const val LEVELS_INTERVAL_MS = 33L
    }

    /**
     * The runner every player's audio passes through, owned here because this
     * is the object the method channel talks to and the program has to land
     * somewhere that outlives any one player.
     */
    private val chain = DspChain()

    private val player = PlayerPlugin(chain)

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var levelsEventChannel: EventChannel
    private lateinit var audioManager: AudioManager
    private val main = Handler(Looper.getMainLooper())

    private var routeSink: EventChannel.EventSink? = null
    private var deviceCallback: AudioDeviceCallback? = null

    private var levelsSink: EventChannel.EventSink? = null
    private var levelsRunning = false
    private val levelsRunnable = object : Runnable {
        override fun run() {
            if (!levelsRunning) return
            emitLevels()
            main.postDelayed(this, LEVELS_INTERVAL_MS)
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        audioManager = binding.applicationContext
            .getSystemService(Context.AUDIO_SERVICE) as AudioManager

        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)

        levelsEventChannel = EventChannel(binding.binaryMessenger, LEVELS_CHANNEL)
        levelsEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                levelsSink = events
                levelsRunning = true
                chain.isLevelMeteringEnabled = true
                main.post(levelsRunnable)
            }

            override fun onCancel(arguments: Any?) {
                levelsRunning = false
                chain.isLevelMeteringEnabled = false
                levelsSink = null
            }
        })

        player.onAttachedToEngine(binding)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        player.onDetachedFromEngine(binding)

        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        levelsEventChannel.setStreamHandler(null)
        levelsRunning = false
        stopWatchingDevices()
    }

    private fun emitLevels() {
        val sink = levelsSink ?: return
        val reading = chain.latestLevels()
        sink.success(
            mapOf(
                "overall" to reading.overall,
                "bands" to reading.bands.toList(),
            )
        )
    }

    // ---------------------------------------------------------------- methods

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "probe" -> result.success(
                mapOf(
                    "available" to true,
                    "engine" to "ExoPlayer audio processor",
                    "maxBands" to DspChain.MAX_BANDS,
                    // The processor sits in the playback path with the samples
                    // in hand, so every stage of the chain runs here rather
                    // than only the ones an operating system's own effect
                    // happens to offer.
                    "runsChain" to true,
                    "precisionBits" to 64,
                    "sampleRate" to outputSampleRate(),
                    "supportsLevels" to true,
                    "maxLevelBands" to DspChain.MAX_LEVEL_BANDS,
                )
            )

            "setEnabled" -> {
                // Switches the chain out of circuit without discarding the
                // program, so turning it back on does not need a round trip to
                // Dart to remember what the listener had chosen.
                chain.isEnabled = call.argument<Boolean>("enabled") ?: false
                result.success(null)
            }

            "setChain" -> {
                val coefficients = doubles(call.argument<Any?>("coefficients"))
                if (coefficients.isEmpty()) {
                    result.error("bad_arguments", "setChain needs coefficients", null)
                    return
                }
                chain.setProgram(
                    coefficients = coefficients,
                    bandCount = call.argument<Number>("bandCount")?.toInt() ?: 0,
                    gain = call.argument<Number>("gain")?.toDouble() ?: 1.0,
                    crossfeed = doubles(call.argument<Any?>("crossfeed")),
                    limiter = doubles(call.argument<Any?>("limiter")),
                    bypass = call.argument<Boolean>("bypass") ?: false,
                )
                result.success(null)
            }

            "setLevelMeter" -> {
                chain.setLevelProgram(
                    coefficients = doubles(call.argument<Any?>("coefficients")),
                    bandCount = call.argument<Number>("bandCount")?.toInt() ?: 0,
                )
                result.success(null)
            }

            // No public API sets the output rate: AudioTrack negotiates it and
            // the mixer owns the result. So this reports rather than requests,
            // exactly as the Windows implementation does.
            "matchSampleRate" -> result.success(outputSampleRate())

            "currentRoute" -> result.success(describeRoute())

            else -> result.notImplemented()
        }
    }

    /**
     * Reads one of the chain program's runs of doubles.
     *
     * Dart sends these as `Float64List`, which the standard codec delivers here
     * as a `DoubleArray` — one block of bytes, not a list of boxed numbers. The
     * list branch is not dead defensiveness: a plain `List<double>` crosses as
     * an `ArrayList` of `Double`, and a program that arrived in that shape and
     * was silently dropped would leave the equaliser flat with no error
     * anywhere to explain why.
     */
    private fun doubles(value: Any?): DoubleArray = when (value) {
        is DoubleArray -> value
        is List<*> -> DoubleArray(value.size) { (value[it] as? Number)?.toDouble() ?: 0.0 }
        else -> DoubleArray(0)
    }

    // ------------------------------------------------------------------ route

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        routeSink = events
        startWatchingDevices()
        emitRoute()
    }

    override fun onCancel(arguments: Any?) {
        routeSink = null
        stopWatchingDevices()
    }

    private fun startWatchingDevices() {
        if (deviceCallback != null) return
        val callback = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) = emitRoute()
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) = emitRoute()
        }
        deviceCallback = callback
        audioManager.registerAudioDeviceCallback(callback, main)
    }

    private fun stopWatchingDevices() {
        deviceCallback?.let { audioManager.unregisterAudioDeviceCallback(it) }
        deviceCallback = null
    }

    private fun emitRoute() {
        val sink = routeSink ?: return
        val route = describeRoute() ?: return
        main.post { sink.success(route) }
    }

    /**
     * Which output the music is going to.
     *
     * Android will list every output that exists but will not say which one is
     * carrying media, so this ranks them the way the audio policy does: an
     * attached headset or dock wins over the speaker, and something wireless
     * wins over both. It is a heuristic, and it is the same one the platform's
     * own routing follows in every ordinary case.
     */
    private fun describeRoute(): Map<String, Any?>? {
        val devices = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        val chosen = devices.minByOrNull { priority(it.type) } ?: return null

        return mapOf(
            "type" to vocabulary(chosen.type),
            "name" to (chosen.productName?.toString().orEmpty().ifEmpty { fallbackName(chosen.type) }),
            "sampleRate" to outputSampleRate(),
        )
    }

    private fun priority(type: Int): Int = when (type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_BLE_SPEAKER,
        AudioDeviceInfo.TYPE_BLE_BROADCAST,
        -> 0

        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_USB_ACCESSORY,
        -> 1

        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        -> 2

        AudioDeviceInfo.TYPE_HDMI,
        AudioDeviceInfo.TYPE_HDMI_ARC,
        AudioDeviceInfo.TYPE_HDMI_EARC,
        AudioDeviceInfo.TYPE_DOCK,
        AudioDeviceInfo.TYPE_AUX_LINE,
        AudioDeviceInfo.TYPE_LINE_ANALOG,
        AudioDeviceInfo.TYPE_LINE_DIGITAL,
        -> 3

        AudioDeviceInfo.TYPE_BUS -> 4

        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE,
        -> 5

        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> 6

        // Telephony, remote submix and anything added in a later Android:
        // ranked last so it can never displace a real output.
        else -> 99
    }

    /**
     * The words `classifyOutput` in lib/core/audio/output_route.dart looks for.
     *
     * One Dart classifier serves all three platforms, so this reports in the
     * same vocabulary iOS's port types and Windows' endpoint hints already use
     * rather than inventing an Android spelling of the same idea.
     */
    private fun vocabulary(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_BLE_HEADSET,
        AudioDeviceInfo.TYPE_BLE_SPEAKER,
        AudioDeviceInfo.TYPE_BLE_BROADCAST,
        -> "bluetooth"

        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_USB_ACCESSORY,
        -> "usb"

        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        -> "headphone"

        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE,
        -> "speaker"

        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "earpiece"

        AudioDeviceInfo.TYPE_HDMI,
        AudioDeviceInfo.TYPE_HDMI_ARC,
        AudioDeviceInfo.TYPE_HDMI_EARC,
        -> "hdmi"

        AudioDeviceInfo.TYPE_DOCK -> "dock"

        AudioDeviceInfo.TYPE_AUX_LINE,
        AudioDeviceInfo.TYPE_LINE_ANALOG,
        AudioDeviceInfo.TYPE_LINE_DIGITAL,
        -> "line"

        AudioDeviceInfo.TYPE_BUS -> "car"

        else -> "speaker"
    }

    private fun fallbackName(type: Int): String = when (vocabulary(type)) {
        "bluetooth" -> "Bluetooth"
        "usb" -> "USB audio"
        "headphone" -> "Headphones"
        "earpiece" -> "Earpiece"
        "hdmi" -> "HDMI"
        "dock" -> "Dock"
        "line" -> "Line out"
        "car" -> "Car"
        else -> "Speaker"
    }

    private fun outputSampleRate(): Double {
        val reported = audioManager
            .getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)
            ?.toDoubleOrNull()
        return if (reported == null || reported <= 0) 48000.0 else reported
    }
}
