package dev.seanmusic.sound_engine

import java.util.concurrent.locks.ReentrantLock

/**
 * Runs the signal chain that Dart designed.
 *
 * One of three identical runners — the others are `windows/dsp_chain.cpp` and
 * `ios/Classes/DspChain.swift` — and the reference all three are written against is
 * `_Reference` in `test/dsp_chain_test.dart`, which is executable and tested.
 * Nothing here designs anything, chooses anything or interprets anything: it
 * receives a program of numbers and performs the same arithmetic in the same
 * order as the other two, at 64-bit precision. That is the whole reason the PC
 * and the phone cannot sound different.
 *
 * Four stages: level, ten biquads per channel, crossfeed across the pair, and a
 * linked safety limiter. When the program says it is bypassed, the buffer is
 * returned untouched — not multiplied by one, untouched, which is the only
 * version of that claim worth making.
 *
 * [process] runs on ExoPlayer's audio thread. It never allocates, never blocks,
 * and never waits on the lock: if the platform thread happens to be writing a
 * new program at that exact moment the swap simply happens on the next buffer a
 * few milliseconds later, which nobody can hear. Waiting would risk a dropout,
 * which everybody can.
 *
 * One of these per app, held by `SoundEnginePlugin` and handed to every player
 * it brings up. That is safe only because there is exactly one player: the app
 * builds a single `AudioPlayer` in `PlayerController`, and `just_audio_background`
 * requires that anyway, since a lock screen has room for one thing playing.
 *
 * It would stop being safe the moment a second player sounded at the same time,
 * and it would fail as a data race — two audio threads walking one set of filter
 * state — rather than as a wrong answer, which is the kind of fault that hides
 * for months. If a second player is ever added, give each one its own [DspChain]
 * and share only the program between them. The state is what must not be shared;
 * the coefficients are identical by construction and can be.
 */
class DspChain {

    companion object {
        const val MAX_BANDS = 10
        const val MAX_CHANNELS = 8
        const val COEFFICIENTS_PER_BAND = 5
        const val MAX_LEVEL_BANDS = 8
    }

    /**
     * One designed program, exactly as it arrives over the channel.
     *
     * Mutable and pre-allocated rather than immutable and replaced, because the
     * handover happens field by field into an object the audio thread already
     * owns. An immutable program would be one allocation per settings change,
     * which is harmless, and one reference the audio thread reads without a
     * barrier, which is not.
     */
    class Program {
        var bypass = true
        var gain = 1.0
        var bandCount = 0
        val coefficients = DoubleArray(MAX_BANDS * COEFFICIENTS_PER_BAND)

        /**
         * `pole` and `cross`. The `direct` weight that Dart sends alongside them
         * is unused by the runtime — see the simplification in [process] — and
         * is dropped here rather than stored, so that nothing can read it and
         * quietly disagree with the arithmetic.
         */
        var crossfeedPole = 0.0
        var crossfeedCross = 0.0

        var limiterCeiling = 1.0
        var limiterRelease = 0.0

        fun copyFrom(other: Program) {
            bypass = other.bypass
            gain = other.gain
            bandCount = other.bandCount
            System.arraycopy(other.coefficients, 0, coefficients, 0, coefficients.size)
            crossfeedPole = other.crossfeedPole
            crossfeedCross = other.crossfeedCross
            limiterCeiling = other.limiterCeiling
            limiterRelease = other.limiterRelease
        }
    }

    @Volatile
    var isEnabled: Boolean = false

    /** Whether anything is actually listening on `sound_levels` right now —
     * set by the plugin from its event channel's own listen/cancel, so the
     * audio thread does zero metering work while the visualiser is closed. */
    @Volatile
    var isLevelMeteringEnabled: Boolean = false

    /** Live program, touched only by the audio thread. */
    private val active = Program()

    /** Waiting to be picked up. */
    private val pending = Program()
    private var hasPending = false

    /** Two samples of memory per band, per channel. */
    private val state = DoubleArray(MAX_CHANNELS * MAX_BANDS * 2)

    /** One lowpass per channel for the crossfeed, and one linked limiter gain. */
    private val crossfeedState = DoubleArray(MAX_CHANNELS)
    private var limiterGain = 1.0

    /** One frame, mid-chain. The C++ runner keeps the same on the stack. */
    private val values = DoubleArray(MAX_CHANNELS)

    private val lock = ReentrantLock()

    // --- Level meter: an independent listening tap. See [processLevels] for
    // why it is not folded into [Program]/[active] above.

    private class LevelProgram {
        var bandCount = 0
        val coefficients = DoubleArray(MAX_LEVEL_BANDS * COEFFICIENTS_PER_BAND)

        fun copyFrom(other: LevelProgram) {
            bandCount = other.bandCount
            System.arraycopy(other.coefficients, 0, coefficients, 0, coefficients.size)
        }
    }

    /** One reading, safe to read from any thread — see [latestLevels]. */
    class LevelReading(val overall: Double, val bands: DoubleArray)

    private val levelActive = LevelProgram()
    private val levelPending = LevelProgram()
    private var levelHasPending = false
    private val levelLock = ReentrantLock()

    /** Mono filter memory — the level meter watches a downmix, not the stereo image. */
    private val levelState = DoubleArray(MAX_LEVEL_BANDS * 2)

    private val levelReadingLock = ReentrantLock()
    private var latestOverall = 0.0
    private var latestBands = DoubleArray(0)

    /** Hands over a new program. Called from the platform thread. */
    fun setProgram(
        coefficients: DoubleArray,
        bandCount: Int,
        gain: Double,
        crossfeed: DoubleArray,
        limiter: DoubleArray,
        bypass: Boolean,
    ) {
        lock.lock()
        try {
            pending.bypass = bypass
            pending.gain = gain
            pending.bandCount = minOf(
                bandCount,
                coefficients.size / COEFFICIENTS_PER_BAND,
                MAX_BANDS,
            ).coerceAtLeast(0)

            val used = pending.bandCount * COEFFICIENTS_PER_BAND
            System.arraycopy(coefficients, 0, pending.coefficients, 0, used)
            java.util.Arrays.fill(pending.coefficients, used, pending.coefficients.size, 0.0)

            pending.crossfeedPole = crossfeed.getOrElse(0) { 0.0 }
            pending.crossfeedCross = crossfeed.getOrElse(2) { 0.0 }
            pending.limiterCeiling = limiter.getOrElse(0) { 1.0 }
            pending.limiterRelease = limiter.getOrElse(1) { 0.0 }

            hasPending = true
        } finally {
            lock.unlock()
        }
    }

    /**
     * Forgets the filter memory — on a seek or a track change, where carrying
     * state across a discontinuity would ring.
     *
     * Only the audio thread reads these, and a stale zero is harmless, so no
     * lock is taken: one is not worth the risk of holding it while audio runs.
     */
    fun reset() {
        java.util.Arrays.fill(state, 0.0)
        java.util.Arrays.fill(crossfeedState, 0.0)
        limiterGain = 1.0
    }

    private fun adoptPendingIfReady() {
        // tryLock, never lock: this runs on the audio thread.
        if (!lock.tryLock()) return
        try {
            if (!hasPending) return
            active.copyFrom(pending)
            hasPending = false
        } finally {
            lock.unlock()
        }
    }

    /** The biquad cascade for one sample of one channel. */
    private fun filter(channel: Int, input: Double): Double {
        val stateBase = channel * MAX_BANDS * 2
        var sample = input
        for (band in 0 until active.bandCount) {
            val c = band * COEFFICIENTS_PER_BAND

            val b0 = active.coefficients[c]
            val b1 = active.coefficients[c + 1]
            val b2 = active.coefficients[c + 2]
            val a1 = active.coefficients[c + 3]
            val a2 = active.coefficients[c + 4]

            // A band sitting at unity is the identity filter, and skipping it
            // also skips its state — which is correct, because it has none to
            // carry.
            if (b0 == 1.0 && b1 == 0.0 && b2 == 0.0 && a1 == 0.0 && a2 == 0.0) {
                continue
            }

            val s = stateBase + band * 2
            val output = b0 * sample + state[s]
            state[s] = b1 * sample - a1 * output + state[s + 1]
            state[s + 1] = b2 * sample - a2 * output
            sample = output
        }
        return sample
    }

    /**
     * Runs one buffer in place.
     *
     * [samples] is interleaved, so channels are strided rather than contiguous
     * and each one carries its own filter state. Returns true when it changed
     * anything, so a caller holding two buffers can hand the input straight on
     * when the answer is no.
     */
    fun process(samples: FloatArray, frameCount: Int, channelCount: Int): Boolean {
        adoptPendingIfReady()

        // Independent of isEnabled/bypass below — a listener with the
        // equaliser switched off has not asked to lose the visualiser too.
        // Taken before this chain's own gain, so the reading describes the
        // signal as it arrived rather than as this listener chose to shape
        // it. Gated on isLevelMeteringEnabled so this costs nothing while
        // nobody is watching.
        if (isLevelMeteringEnabled) processLevels(samples, frameCount, channelCount)

        if (!isEnabled || active.bypass) return false
        val channels = minOf(channelCount, MAX_CHANNELS)
        if (channels <= 0 || frameCount <= 0) return false

        // Crossfeed is a statement about two ears. On anything that is not a
        // stereo pair it is skipped rather than guessed at — a five-channel mix
        // has its own idea of where the listener is, and blending its front pair
        // would be an opinion nobody asked for.
        val crossfeed = channels == 2 && active.crossfeedCross != 0.0
        val limit = active.limiterCeiling < 1.0

        val gain = active.gain
        val keep = active.crossfeedPole
        val take = 1.0 - keep
        val blend = active.crossfeedCross

        for (frame in 0 until frameCount) {
            val base = frame * channelCount

            // Stage 1 and 2: level, then the bands, per channel.
            for (channel in 0 until channels) {
                values[channel] = filter(channel, samples[base + channel].toDouble() * gain)
            }

            // Stage 3: crossfeed. `out_L = L + b·(lp_R − lp_L)` — see the
            // derivation in lib/core/audio/dsp_chain.dart. When the channels
            // agree the correction is exactly zero, so a mono signal passes
            // through untouched.
            if (crossfeed) {
                crossfeedState[0] = take * values[0] + keep * crossfeedState[0]
                crossfeedState[1] = take * values[1] + keep * crossfeedState[1]
                val blended = blend * (crossfeedState[1] - crossfeedState[0])
                values[0] += blended
                values[1] -= blended
            }

            // Stage 4: the limiter, linked across the pair so the image cannot
            // wobble. Release first, then an instantaneous attack, in that order
            // — which is what lets a limiter with no lookahead guarantee
            // arithmetically that no peak escapes.
            if (limit) {
                limiterGain += (1.0 - limiterGain) * (1.0 - active.limiterRelease)
                var peak = 0.0
                for (channel in 0 until channels) {
                    val magnitude = kotlin.math.abs(values[channel])
                    if (magnitude > peak) peak = magnitude
                }
                if (peak * limiterGain > active.limiterCeiling) {
                    limiterGain = active.limiterCeiling / peak
                }
                for (channel in 0 until channels) {
                    values[channel] *= limiterGain
                }
            }

            for (channel in 0 until channels) {
                // The limiter is meant to make this impossible, and it is
                // switchable, so the clamp stays as the floor under both. A
                // clipped sample sounds far worse than a limited one.
                samples[base + channel] = values[channel].coerceIn(-1.0, 1.0).toFloat()
            }
        }

        return true
    }

    // ------------------------------------------------------------- level meter

    /** Hands over a new level-meter filter bank. Called from the platform thread. */
    fun setLevelProgram(coefficients: DoubleArray, bandCount: Int) {
        levelLock.lock()
        try {
            levelPending.bandCount = minOf(
                bandCount,
                coefficients.size / COEFFICIENTS_PER_BAND,
                MAX_LEVEL_BANDS,
            ).coerceAtLeast(0)

            val used = levelPending.bandCount * COEFFICIENTS_PER_BAND
            System.arraycopy(coefficients, 0, levelPending.coefficients, 0, used)
            java.util.Arrays.fill(levelPending.coefficients, used, levelPending.coefficients.size, 0.0)

            levelHasPending = true
        } finally {
            levelLock.unlock()
        }
    }

    private fun adoptLevelPendingIfReady() {
        if (!levelLock.tryLock()) return
        try {
            if (!levelHasPending) return
            levelActive.copyFrom(levelPending)
            levelHasPending = false
        } finally {
            levelLock.unlock()
        }
    }

    private fun filterLevelBand(band: Int, input: Double): Double {
        val c = band * COEFFICIENTS_PER_BAND
        val b0 = levelActive.coefficients[c]
        val b1 = levelActive.coefficients[c + 1]
        val b2 = levelActive.coefficients[c + 2]
        val a1 = levelActive.coefficients[c + 3]
        val a2 = levelActive.coefficients[c + 4]

        val s = band * 2
        val output = b0 * input + levelState[s]
        levelState[s] = b1 * input - a1 * output + levelState[s + 1]
        levelState[s + 1] = b2 * input - a2 * output
        return output
    }

    /**
     * A mono downmix, run through [levelActive]'s bank and reduced to one
     * overall peak plus a per-band RMS for the buffer. Published for
     * [latestLevels] to pick up — never blocks, same discipline as
     * [adoptPendingIfReady].
     */
    private fun processLevels(samples: FloatArray, frameCount: Int, channelCount: Int) {
        adoptLevelPendingIfReady()
        if (channelCount <= 0 || frameCount <= 0) return

        var peak = 0.0
        val sumSq = DoubleArray(levelActive.bandCount)

        for (frame in 0 until frameCount) {
            val base = frame * channelCount
            var mono = 0.0
            for (channel in 0 until channelCount) {
                mono += samples[base + channel]
            }
            mono /= channelCount
            val magnitude = kotlin.math.abs(mono)
            if (magnitude > peak) peak = magnitude

            for (band in 0 until levelActive.bandCount) {
                val filtered = filterLevelBand(band, mono)
                sumSq[band] += filtered * filtered
            }
        }

        val bands = DoubleArray(levelActive.bandCount) {
            kotlin.math.sqrt(sumSq[it] / frameCount)
        }

        // tryLock, never lock — a skipped publish is invisible; the polling
        // timer that reads [latestLevels] picks up the next buffer's reading
        // a few milliseconds later.
        if (!levelReadingLock.tryLock()) return
        try {
            latestOverall = peak
            latestBands = bands
        } finally {
            levelReadingLock.unlock()
        }
    }

    /** Off the audio thread — a timer firing a few dozen times a second can afford to wait. */
    fun latestLevels(): LevelReading {
        levelReadingLock.lock()
        try {
            return LevelReading(latestOverall, latestBands)
        } finally {
            levelReadingLock.unlock()
        }
    }
}
