package dev.seanmusic.sound_engine

import android.content.Context
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import java.nio.ByteBuffer
import kotlin.math.roundToInt

/**
 * Builds ExoPlayer's renderers with the signal chain standing in front of the
 * `AudioTrack`.
 *
 * This class exists for one method. `DefaultRenderersFactory.buildAudioSink` is
 * protected, so the only way to hand the sink an [AudioProcessor] of our own is
 * to be the class that owns the sink; everything else here is inherited
 * untouched. It is also the reason the just_audio player next door had to be
 * vendored rather than depended on — see android/VENDORING.md.
 *
 * [ChainAudioProcessor] lives in this file rather than beside it because it has
 * exactly one caller and no independent life. The factory is how it reaches the
 * audio at all, and neither half means anything read on its own.
 */
class ChainRenderersFactory(
    context: Context,
    private val chain: DspChain,
) : DefaultRenderersFactory(context) {

    /**
     * The sink, with the chain in its processing pipeline and float output
     * deliberately refused.
     *
     * That refusal is the one judgement call in this file, and it is forced.
     * media3 builds the sink's pipeline one of two ways (`DefaultAudioSink.
     * configure`): on the integer branch the pipeline is the sink's own
     * conversion processors *followed by the processors it was built with*, and
     * on the float branch it is `ToFloatPcmAudioProcessor` and nothing else —
     * the processors the caller supplied are not appended at all. Float output
     * and audio processing are mutually exclusive in this library, which is why
     * `DefaultRenderersFactory` ships with float output off in the first place.
     *
     * So asking for float here would not give the chain better samples. It
     * would remove the chain from the path entirely, silently: every slider in
     * settings would still move and nothing would come out different. That is
     * the exact failure this whole revamp exists to make impossible, so the
     * parameter this method is handed is ignored rather than honoured.
     *
     * The price is real and worth stating plainly. With float output off the
     * sink reports only 16-bit PCM as directly supported, `MediaCodecAudio-
     * Renderer` therefore never asks the decoder for float, and a 24-bit source
     * is reduced to CD depth by the sink's own `ToInt16PcmAudioProcessor`
     * before the chain sees it. That is ExoPlayer's standing price for any
     * audio processing whatsoever, not something this plugin introduced. The
     * arithmetic in between is still 64-bit — `probe` claims nothing it cannot
     * show — and the way to get genuinely float samples through it would be to
     * wrap the whole `AudioSink` rather than add a processor to it, which is a
     * larger change than one method override and should be made deliberately
     * rather than as a side effect of this one.
     */
    override fun buildAudioSink(
        context: Context,
        enableFloatOutput: Boolean,
        enableAudioTrackPlaybackParams: Boolean,
    ): AudioSink =
        DefaultAudioSink.Builder(context)
            .setEnableFloatOutput(false)
            .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
            .setAudioProcessors(arrayOf(ChainAudioProcessor(chain)))
            .build()
}

/**
 * One stage in ExoPlayer's audio pipeline, and the whole sound engine.
 *
 * It decides nothing. It converts whatever the decoder produced into the
 * normalised floats [DspChain] expects, hands them to the runner Dart
 * programmed, and writes the answer back in the encoding it was given. Every
 * question about how the music should sound was settled in
 * lib/core/audio/dsp_chain.dart before the coefficients ever crossed the
 * channel.
 *
 * Supplied to the sink through `setAudioProcessors`, which places it ahead of
 * media3's silence-skipping and Sonic stages. That order is right rather than
 * incidental: Sonic is what changes playback speed, and the equaliser should
 * act on the record as it was made, not on a time-stretched copy of it.
 */
private class ChainAudioProcessor(private val chain: DspChain) : BaseAudioProcessor() {

    /**
     * One buffer's worth of samples, interleaved exactly as they arrive.
     *
     * Grown on demand and then kept. Growing allocates on the audio thread,
     * which is the same bargain `BaseAudioProcessor` already makes for its own
     * output buffer: it happens in the first few buffers after a format change
     * and never again, and the alternative is guessing a maximum.
     */
    private var samples = FloatArray(0)

    /**
     * Accepts the two linear encodings that can be carried without loss, and
     * stands aside for anything else.
     *
     * Standing aside means returning `NOT_SET`, which leaves [isActive] false
     * and takes this stage out of the pipeline; the alternative — throwing
     * `UnhandledAudioFormatException` — would stop the music rather than leave
     * it flat, and a listener would rather hear an unequalised record than a
     * silent one. In practice the sink's own conversion processors run first
     * and this always sees 16-bit; the float branch is here because the runner
     * works in floats natively and would be the only thing needing to change if
     * the sink were ever wrapped rather than fed.
     *
     * The sample rate is read here and never acted on. This side learns the
     * rate from the decoder while the *program* comes from Dart, designed for
     * whatever rate Dart last saw the output running at, so for a moment after
     * a route change the two can disagree and the corner frequencies sit
     * slightly off. Nothing is done about it on purpose: correcting the
     * coefficients here would be deciding something about the sound natively,
     * which is the one thing this architecture forbids, and refusing to run
     * would be silence. Dart redesigns as soon as it hears about the new rate,
     * and a few hundred milliseconds of filters a fraction of a semitone out is
     * not audible.
     */
    override fun onConfigure(
        inputAudioFormat: AudioProcessor.AudioFormat,
    ): AudioProcessor.AudioFormat =
        if (inputAudioFormat.encoding == C.ENCODING_PCM_16BIT ||
            inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT
        ) {
            inputAudioFormat
        } else {
            AudioProcessor.AudioFormat.NOT_SET
        }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val format = inputAudioFormat
        val frameSize = format.bytesPerFrame
        val frames = inputBuffer.remaining() / frameSize
        if (frames <= 0) return

        val channels = format.channelCount
        val sampleCount = frames * channels
        val isFloat = format.encoding == C.ENCODING_PCM_FLOAT

        if (samples.size < sampleCount) samples = FloatArray(sampleCount)
        val samples = this.samples

        // Read absolutely rather than relatively, so the input's position still
        // marks what has actually been consumed if the pass-through branch
        // below decides to copy the bytes itself.
        val start = inputBuffer.position()
        if (isFloat) {
            for (i in 0 until sampleCount) {
                samples[i] = inputBuffer.getFloat(start + i * 4)
            }
        } else {
            // 32768 in both directions, not 32767 one way and 32768 the other:
            // a sample that goes through untouched has to come out bit for bit
            // what it went in as, and a scale factor that disagrees with its
            // own inverse would quietly lose a fraction of a decibel to prove
            // a point about symmetry.
            for (i in 0 until sampleCount) {
                samples[i] = inputBuffer.getShort(start + i * 2) / 32768f
            }
        }

        val changed = chain.process(samples, frames, channels)
        val output = replaceOutputBuffer(frames * frameSize)

        if (!changed) {
            // Bypass, and it has to mean this. The runner said it did not touch
            // a sample, so the bytes are copied across rather than reassembled
            // from the floats they were unpacked into: identical arithmetic and
            // a stronger claim, because there is no arithmetic to be wrong.
            val limit = inputBuffer.limit()
            inputBuffer.limit(start + frames * frameSize)
            output.put(inputBuffer)
            inputBuffer.limit(limit)
        } else {
            if (isFloat) {
                for (i in 0 until sampleCount) output.putFloat(samples[i])
            } else {
                for (i in 0 until sampleCount) {
                    val scaled = (samples[i] * 32768f).roundToInt()
                    output.putShort(scaled.coerceIn(-32768, 32767).toShort())
                }
            }
            inputBuffer.position(start + frames * frameSize)
        }

        output.flip()
    }

    /**
     * A seek, a track change, or the pipeline being torn down. In all three the
     * filter memory describes audio that is no longer adjacent to what comes
     * next, and carrying it across the join is how a discontinuity turns into
     * an audible ring.
     */
    override fun onFlush() = chain.reset()

    override fun onReset() {
        chain.reset()
        samples = FloatArray(0)
    }
}
