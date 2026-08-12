import Foundation
import os

/// The filters, and the state they carry between buffers.
///
/// This class runs on the audio thread, which has one rule above all others:
/// never block it. No allocation, no locks that can wait, no Swift runtime
/// calls that might take one. Everything it needs is sized once, up front.
///
/// It designs nothing. The coefficients arrive fully formed from Dart, which is
/// what makes the iPhone and the PC filter identically — there is no second
/// implementation of the maths here to drift from the first.
final class FilterBank {
  static let maxBands = 10
  static let maxChannels = 8
  private static let coefficientsPerBand = 5

  /// Live coefficients. Touched only by the audio thread.
  private var active = [Double](repeating: 0,
                                count: maxBands * coefficientsPerBand)
  private var activeBandCount = 0
  private var activePreamp = 1.0

  /// The next set, written by the main thread and picked up by the audio
  /// thread when it can take the lock without waiting.
  private var pending = [Double](repeating: 0,
                                 count: maxBands * coefficientsPerBand)
  private var pendingBandCount = 0
  private var pendingPreamp = 1.0
  private var hasPending = false

  /// Filter memory: two samples per band, per channel.
  private var state = [Double](repeating: 0,
                               count: maxChannels * maxBands * 2)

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

  /// Whether the filters are in circuit. Read on the audio thread; a plain
  /// Bool is fine because a torn read of a Bool is not a thing that happens,
  /// and being one buffer late to a bypass is inaudible.
  var isEnabled = false

  // MARK: - Main thread

  /// Hands over a new set of filters.
  ///
  /// `coefficients` is a flat run of `[b0, b1, b2, a1, a2]` per band, already
  /// normalised by a0 — exactly what `Biquad.toList()` produces in Dart.
  func setCoefficients(_ coefficients: [Double], preampDb: Double) {
    let bands = min(coefficients.count / Self.coefficientsPerBand, Self.maxBands)

    os_unfair_lock_lock(lock)
    for index in 0..<(bands * Self.coefficientsPerBand) {
      pending[index] = coefficients[index]
    }
    pendingBandCount = bands
    pendingPreamp = pow(10.0, preampDb / 20.0)
    hasPending = true
    os_unfair_lock_unlock(lock)
  }

  /// Called when the tap is (re)prepared with a given format.
  func prepare(channels: Int) {
    channelCount = max(1, min(channels, Self.maxChannels))
    for index in 0..<state.count { state[index] = 0 }
  }

  // MARK: - Audio thread

  /// Picks up any waiting coefficients without ever blocking.
  ///
  /// If the main thread happens to hold the lock at this instant, the swap
  /// simply waits for the next buffer — a few milliseconds later, and
  /// inaudible. Waiting for it instead would risk a dropout, which is not.
  private func adoptPendingIfReady() {
    guard os_unfair_lock_trylock(lock) else { return }
    if hasPending {
      for index in 0..<(pendingBandCount * Self.coefficientsPerBand) {
        active[index] = pending[index]
      }
      activeBandCount = pendingBandCount
      activePreamp = pendingPreamp
      hasPending = false
    }
    os_unfair_lock_unlock(lock)
  }

  /// Filters one channel in place.
  ///
  /// Direct form II transposed: two state variables per section, one multiply
  /// each, and numerically better behaved at low frequencies than the direct
  /// form — which matters for a 32 Hz shelf running at 48 kHz, where the
  /// coefficients sit very close to one another.
  func process(channel: Int,
               samples: UnsafeMutablePointer<Float>,
               frameCount: Int) {
    if channel == 0 { adoptPendingIfReady() }
    guard isEnabled, activeBandCount > 0, channel < channelCount else { return }

    let preamp = activePreamp
    let bands = activeBandCount

    active.withUnsafeBufferPointer { coefficients in
      state.withUnsafeMutableBufferPointer { memory in
        let stateBase = channel * Self.maxBands * 2

        for frame in 0..<frameCount {
          var sample = Double(samples[frame]) * preamp

          for band in 0..<bands {
            let c = band * Self.coefficientsPerBand
            let s = stateBase + band * 2

            let b0 = coefficients[c]
            let b1 = coefficients[c + 1]
            let b2 = coefficients[c + 2]
            let a1 = coefficients[c + 3]
            let a2 = coefficients[c + 4]

            let output = b0 * sample + memory[s]
            memory[s] = b1 * sample - a1 * output + memory[s + 1]
            memory[s + 1] = b2 * sample - a2 * output
            sample = output
          }

          // The headroom in front of the filters is meant to make this
          // impossible, but a clipped sample is far worse than a limited one,
          // so the last line of defence is cheap and stays in.
          samples[frame] = Float(min(max(sample, -1.0), 1.0))
        }
      }
    }
  }
}
