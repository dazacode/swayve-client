import AVFoundation
import Foundation
import os

/// Runs the signal chain that Dart designed.
///
/// One of three identical runners — the others are `dsp_chain.cpp` and
/// `DspChain.kt` — and the reference all three are written against is
/// `_Reference` in `test/dsp_chain_test.dart`, which is executable and tested.
/// It designs nothing and decides nothing: the coefficients arrive fully formed
/// from Dart, which is what makes the iPhone and the PC filter identically.
/// There is no second implementation of the maths here to drift from the first.
///
/// Four stages, in this order: level, ten biquads per channel, crossfeed across
/// the pair, and a linked safety limiter. When the program says it is bypassed
/// the buffers are left exactly as they arrived.
///
/// This class runs on the audio thread, which has one rule above all others:
/// never block it. No allocation, no locks that can wait, no Swift runtime
/// calls that might take one. Everything it needs is sized once, up front —
/// which is why the buffer list is passed straight through rather than being
/// unpacked into an array of channel pointers on the way in, and why the
/// program is held as loose numbers rather than a struct. A struct with an
/// array in it cannot be assigned without ARC touching its buffer, and a
/// retain on this thread is exactly the kind of call that can end up waiting.
final class DspChain {
  static let maxBands = 10
  static let maxChannels = 8
  private static let coefficientsPerBand = 5

  /// Live program. Touched only by the audio thread.
  private var activeBypass = true
  private var activeGain = 1.0
  private var activeBandCount = 0
  private var activeCoefficients = [Double](repeating: 0,
                                            count: maxBands * coefficientsPerBand)

  /// The lowpass recursion coefficient of the crossfeed, and the weight of the
  /// crossed path. The direct weight is not carried: with `direct + cross = 1`
  /// the whole stage collapses to `out_L = L + cross·(lp_R − lp_L)`, which is
  /// what this actually runs.
  private var activeCrossfeedPole = 0.0
  private var activeCrossfeedCross = 0.0

  private var activeLimiterCeiling = 1.0
  private var activeLimiterRelease = 0.0

  /// The next program, written by the main thread and picked up by the audio
  /// thread when it can take the lock without waiting.
  private var pendingBypass = true
  private var pendingGain = 1.0
  private var pendingBandCount = 0
  private var pendingCoefficients = [Double](repeating: 0,
                                             count: maxBands * coefficientsPerBand)
  private var pendingCrossfeedPole = 0.0
  private var pendingCrossfeedCross = 0.0
  private var pendingLimiterCeiling = 1.0
  private var pendingLimiterRelease = 0.0
  private var hasPending = false

  /// Filter memory: two samples per band, per channel.
  private var state = [Double](repeating: 0,
                               count: maxChannels * maxBands * 2)

  /// One crossfeed lowpass per channel, and one limiter gain for the pair.
  private var crossfeedLeft = 0.0
  private var crossfeedRight = 0.0
  private var limiterGain = 1.0

  private var channelCount = 2

  /// Allocated rather than held inline: taking `&someProperty` to get a lock
  /// pointer is the classic way to end up locking a temporary copy, and the
  /// resulting race only shows up as the occasional wrong-sounding buffer.
  private let lock: UnsafeMutablePointer<os_unfair_lock> = {
    let pointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    pointer.initialize(to: os_unfair_lock())
    return pointer
  }()

  deinit {
    lock.deinitialize(count: 1)
    lock.deallocate()
  }

  /// Whether the chain is in circuit. Read on the audio thread; a plain Bool is
  /// fine because a torn read of a Bool is not a thing that happens, and being
  /// one buffer late to a bypass is inaudible.
  var isEnabled = false

  // MARK: - Main thread

  /// Hands over a new program.
  ///
  /// `coefficients` is a flat run of `[b0, b1, b2, a1, a2]` per band, already
  /// normalised — exactly what `Biquad.toList()` produces in Dart. `crossfeed`
  /// is `[pole, direct, cross]` and `limiter` is `[ceiling, release]`. None of
  /// the lengths are trusted: a short array is read as far as it goes and the
  /// rest falls back to the value that does nothing.
  func setProgram(coefficients: [Double],
                  bandCount: Int,
                  gain: Double,
                  crossfeed: [Double],
                  limiter: [Double],
                  bypass: Bool) {
    let bands = max(0, min(min(bandCount,
                               coefficients.count / Self.coefficientsPerBand),
                           Self.maxBands))

    os_unfair_lock_lock(lock)
    for index in 0..<(bands * Self.coefficientsPerBand) {
      pendingCoefficients[index] = coefficients[index]
    }
    pendingBandCount = bands
    pendingGain = gain
    pendingBypass = bypass
    pendingCrossfeedPole = crossfeed.count > 0 ? crossfeed[0] : 0
    pendingCrossfeedCross = crossfeed.count > 2 ? crossfeed[2] : 0
    pendingLimiterCeiling = limiter.count > 0 ? limiter[0] : 1
    pendingLimiterRelease = limiter.count > 1 ? limiter[1] : 0
    hasPending = true
    os_unfair_lock_unlock(lock)
  }

  /// Called when the tap is (re)prepared with a given format.
  func prepare(channels: Int) {
    channelCount = max(1, min(channels, Self.maxChannels))
    for index in 0..<state.count { state[index] = 0 }
    crossfeedLeft = 0
    crossfeedRight = 0
    limiterGain = 1
  }

  // MARK: - Audio thread

  /// Picks up any waiting program without ever blocking.
  ///
  /// If the main thread happens to hold the lock at this instant, the swap
  /// simply waits for the next buffer — a few milliseconds later, and
  /// inaudible. Waiting for it instead would risk a dropout, which is not.
  ///
  /// Copied number by number rather than array by array. Assigning one array to
  /// another here would be a retain and a release on the audio thread, which is
  /// the one thing this whole class is arranged to avoid.
  private func adoptPendingIfReady() {
    guard os_unfair_lock_trylock(lock) else { return }
    if hasPending {
      for index in 0..<(pendingBandCount * Self.coefficientsPerBand) {
        activeCoefficients[index] = pendingCoefficients[index]
      }
      activeBandCount = pendingBandCount
      activeGain = pendingGain
      activeBypass = pendingBypass
      activeCrossfeedPole = pendingCrossfeedPole
      activeCrossfeedCross = pendingCrossfeedCross
      activeLimiterCeiling = pendingLimiterCeiling
      activeLimiterRelease = pendingLimiterRelease
      hasPending = false
    }
    os_unfair_lock_unlock(lock)
  }

  /// One channel's samples, or nil for anything this runner won't touch.
  ///
  /// AVFoundation hands taps non-interleaved float, one buffer per channel,
  /// which is the easy case. Interleaved audio would need a stride, and is
  /// handled by leaving it alone rather than corrupting it.
  private func samples(_ buffers: UnsafeMutableAudioBufferListPointer,
                       _ index: Int) -> UnsafeMutablePointer<Float>? {
    guard index < buffers.count,
          buffers[index].mNumberChannels == 1,
          let data = buffers[index].mData else { return nil }
    return data.assumingMemoryBound(to: Float.self)
  }

  /// Runs the whole chain over one buffer list, in place.
  func process(buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int) {
    adoptPendingIfReady()

    guard isEnabled, !activeBypass, frameCount > 0 else { return }
    let count = min(min(buffers.count, channelCount), Self.maxChannels)
    guard count > 0 else { return }

    let gain = activeGain
    let bands = activeBandCount

    // Stages 1 and 2: level, then the bands, one channel at a time. The unsafe
    // pointers are taken once around the whole pass rather than per sample —
    // `withUnsafeBufferPointer` is cheap, but not cheap enough to run it forty
    // thousand times a second on a thread that must not stall.
    activeCoefficients.withUnsafeBufferPointer { coefficients in
      state.withUnsafeMutableBufferPointer { memory in
        for channel in 0..<count {
          guard let channelSamples = samples(buffers, channel) else { continue }
          let stateBase = channel * Self.maxBands * 2

          for frame in 0..<frameCount {
            var value = Double(channelSamples[frame]) * gain

            for band in 0..<bands {
              let c = band * Self.coefficientsPerBand

              let b0 = coefficients[c]
              let b1 = coefficients[c + 1]
              let b2 = coefficients[c + 2]
              let a1 = coefficients[c + 3]
              let a2 = coefficients[c + 4]

              // A band sitting at unity is the identity filter, and skipping it
              // also skips its state — which is correct, because it has none to
              // carry.
              if b0 == 1, b1 == 0, b2 == 0, a1 == 0, a2 == 0 { continue }

              let s = stateBase + band * 2
              let output = b0 * value + memory[s]
              memory[s] = b1 * value - a1 * output + memory[s + 1]
              memory[s + 1] = b2 * value - a2 * output
              value = output
            }

            channelSamples[frame] = Float(value)
          }
        }
      }
    }

    // Stage 3: crossfeed. `out_L = L + b·(lp_R − lp_L)` — the derivation is in
    // lib/core/audio/dsp_chain.dart. Skipped on anything that is not a stereo
    // pair: a surround mix has its own idea of where the listener is, and
    // blending its front pair would be an opinion nobody asked for.
    if count == 2, activeCrossfeedCross != 0,
       let left = samples(buffers, 0), let right = samples(buffers, 1) {
      let keep = activeCrossfeedPole
      let take = 1 - keep
      let blend = activeCrossfeedCross
      var lowLeft = crossfeedLeft
      var lowRight = crossfeedRight

      for frame in 0..<frameCount {
        let l = Double(left[frame])
        let r = Double(right[frame])
        lowLeft = take * l + keep * lowLeft
        lowRight = take * r + keep * lowRight
        let blended = blend * (lowRight - lowLeft)
        left[frame] = Float(l + blended)
        right[frame] = Float(r - blended)
      }

      crossfeedLeft = lowLeft
      crossfeedRight = lowRight
    }

    // Stage 4: the limiter, linked across the channels so the image cannot
    // wobble as it works. Release first, then an instantaneous attack, in that
    // order — which is what lets a limiter with no lookahead guarantee
    // arithmetically that no peak escapes.
    let ceiling = activeLimiterCeiling
    if ceiling < 1 {
      let release = activeLimiterRelease
      var gainNow = limiterGain

      for frame in 0..<frameCount {
        gainNow += (1 - gainNow) * (1 - release)

        var peak = 0.0
        for channel in 0..<count {
          guard let channelSamples = samples(buffers, channel) else { continue }
          peak = max(peak, abs(Double(channelSamples[frame])))
        }
        if peak * gainNow > ceiling { gainNow = ceiling / peak }

        for channel in 0..<count {
          guard let channelSamples = samples(buffers, channel) else { continue }
          channelSamples[frame] = Float(Double(channelSamples[frame]) * gainNow)
        }
      }

      limiterGain = gainNow
    }

    // The limiter is meant to make this impossible, and it can be switched off,
    // so the clamp stays as the floor under both. A clipped sample sounds far
    // worse than a limited one.
    for channel in 0..<count {
      guard let channelSamples = samples(buffers, channel) else { continue }
      for frame in 0..<frameCount {
        channelSamples[frame] = min(max(channelSamples[frame], -1), 1)
      }
    }
  }
}
