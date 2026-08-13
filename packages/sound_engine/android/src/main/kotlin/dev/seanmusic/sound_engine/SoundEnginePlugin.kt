package dev.seanmusic.sound_engine

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.audiofx.DynamicsProcessing
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The Android half of the sound engine.
 *
 * The design lives in Dart — `lib/core/audio/equalizer.dart` decides the ten
 * bands and their gains — and every platform here does the same small dumb
 * thing with the answer. iOS runs the biquad coefficients itself through an
 * audio tap because AVQueuePlayer offers no effect slot; Windows does the same
 * inside its own AudioGraph. Android has a real multiband equaliser in the
 * framework, so it takes the *parametric* half of the payload instead — the
 * frequencies and gains — and lets the platform build the filters.
 *
 * That is why `setCurve` sends both forms. Nothing here reads `coefficients`.
 */
class SoundEnginePlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private companion object {
        const val METHOD_CHANNEL = "dev.seanmusic.music_sync/sound"
        const val EVENT_CHANNEL = "dev.seanmusic.music_sync/sound_route"

        /** Matches kEqFrequencies in lib/core/audio/equalizer.dart. */
        const val MAX_BANDS = 10

        /** Stereo. DynamicsProcessing wants this up front. */
        const val CHANNELS = 2
    }

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var audioManager: AudioManager
    private val main = Handler(Looper.getMainLooper())

    private var routeSink: EventChannel.EventSink? = null
    private var deviceCallback: AudioDeviceCallback? = null

    /** The player's audio session, handed over from Dart. */
    private var sessionId: Int? = null
    private var effect: DynamicsProcessing? = null

    /** The curve, kept so it can be re-applied to a new session. */
    private var bands: List<Band> = emptyList()
    private var preampDb: Double = 0.0
    private var enabled: Boolean = false

    private val supported: Boolean
        get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        audioManager = binding.applicationContext
            .getSystemService(Context.AUDIO_SERVICE) as AudioManager

        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        stopWatchingDevices()
        releaseEffect()
    }

    // ---------------------------------------------------------------- methods

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "probe" -> result.success(
                mapOf(
                    "available" to supported,
                    "engine" to if (supported) "DynamicsProcessing" else "no equaliser below API 28",
                    "maxBands" to MAX_BANDS,
                    "sampleRate" to outputSampleRate(),
                )
            )

            "setEnabled" -> {
                enabled = call.argument<Boolean>("enabled") ?: false
                applyCurve()
                result.success(null)
            }

            "setCurve" -> {
                val raw = call.argument<List<Map<String, Any?>>>("bands")
                if (raw == null) {
                    result.error("bad_arguments", "setCurve needs bands", null)
                    return
                }
                bands = raw.map { Band.from(it) }
                preampDb = (call.argument<Number>("preampDb"))?.toDouble() ?: 0.0
                applyCurve()
                result.success(null)
            }

            // Android-only, and deliberately not one of the five the README
            // asks a new platform for. iOS finds the audio by watching for
            // AVPlayerItems and Windows owns the graph outright; here the
            // decoded audio belongs to just_audio's ExoPlayer, and the only
            // handle on it is the session id that player reports. Dart
            // forwards it, because Dart is what can see both plugins.
            "attachSession" -> {
                val id = call.argument<Number>("sessionId")?.toInt()
                attachSession(if (id == null || id == 0) null else id)
                result.success(effect != null)
            }

            // No public API sets the output rate: AudioTrack negotiates it and
            // the mixer owns the result. So this reports rather than requests,
            // exactly as the Windows implementation does.
            "matchSampleRate" -> result.success(outputSampleRate())

            "currentRoute" -> result.success(describeRoute())

            else -> result.notImplemented()
        }
    }

    // -------------------------------------------------------------- equaliser

    private fun attachSession(id: Int?) {
        if (id == sessionId && effect != null) return
        sessionId = id
        releaseEffect()
        if (id == null || !supported) return

        effect = try {
            val bandCount = bands.size.coerceIn(1, MAX_BANDS)
            val config = DynamicsProcessing.Config.Builder(
                DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                CHANNELS,
                /* preEqInUse = */ true,
                /* preEqBandCount = */ bandCount,
                /* mbcInUse = */ false,
                /* mbcBandCount = */ 0,
                /* postEqInUse = */ false,
                /* postEqBandCount = */ 0,
                /* limiterInUse = */ false,
            ).build()

            DynamicsProcessing(0, id, config)
        } catch (error: Exception) {
            // A session that has gone away, or a device whose effect framework
            // declines. Neither is worth reporting as a failure: the music
            // plays, it simply plays flat, and probe/`available` is what the
            // settings screen reads.
            null
        }

        applyCurve()
    }

    private fun applyCurve() {
        val processing = effect ?: return
        if (bands.isEmpty()) return

        try {
            processing.setInputGainAllChannelsTo(preampDb.toFloat())

            val eq = processing.getPreEqByChannelIndex(0)
            val count = minOf(eq.bandCount, bands.size)
            for (i in 0 until count) {
                val band = eq.getBand(i)
                band.cutoffFrequency = bands[i].frequency.toFloat()
                band.gain = bands[i].gainDb.toFloat()
                band.isEnabled = true
                eq.setBand(i, band)
            }
            processing.setPreEqAllChannelsTo(eq)

            processing.enabled = enabled
        } catch (error: Exception) {
            // Same reasoning as above: a curve that cannot be applied leaves
            // the audio alone rather than stopping it.
        }
    }

    private fun releaseEffect() {
        try {
            effect?.enabled = false
            effect?.release()
        } catch (error: Exception) {
            // Already gone.
        }
        effect = null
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

/** One band of the curve, as Dart describes it. */
private data class Band(
    val frequency: Double,
    val gainDb: Double,
) {
    companion object {
        fun from(map: Map<String, Any?>) = Band(
            frequency = (map["frequency"] as? Number)?.toDouble() ?: 0.0,
            gainDb = (map["gainDb"] as? Number)?.toDouble() ?: 0.0,
        )
    }
}
