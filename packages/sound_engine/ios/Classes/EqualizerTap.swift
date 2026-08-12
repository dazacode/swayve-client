import AVFoundation
import Foundation
import MediaToolbox

/// Puts the filters into AVFoundation's playback path.
///
/// The player doing the playing belongs to `just_audio`, and its plugin keeps
/// it private — so there is no object to ask for an effect slot. What is public
/// is the item being played: AVFoundation posts it on a notification, and an
/// `AVAudioMix` carrying an `MTAudioProcessingTap` can be attached to it.
///
/// That is the whole trick, and it is all public API. The cost is that
/// discovery is opportunistic rather than guaranteed, so `attachToKnownItems()`
/// is called again whenever Dart touches the engine — on a track change, a
/// route change or a curve edit — and re-attaching an item that already has the
/// tap is free.
final class EqualizerTap {
  let bank = FilterBank()

  /// Items seen so far, held weakly: an item that has finished playing should
  /// be free to go, and holding one alive would keep its whole asset in memory.
  private let seenItems = NSHashTable<AVPlayerItem>.weakObjects()

  /// Reported back to Dart so it can redesign at the rate actually in use.
  private(set) var processingSampleRate: Double = 0

  /// Called when the tap's format changes, so the curve can be redesigned for
  /// the new rate rather than filtering at the wrong corner frequencies.
  var onFormatChanged: ((Double) -> Void)?

  private var observer: NSObjectProtocol?

  init() {
    // `timeJumped` fires when an item's playback time moves discontinuously,
    // which includes the moment a newly loaded item starts — the point at
    // which the item exists and is reachable.
    observer = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.timeJumpedNotification,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      guard let item = notification.object as? AVPlayerItem else { return }
      self?.attach(to: item)
    }
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  /// Re-runs attachment over every item seen so far.
  func attachToKnownItems() {
    for item in seenItems.allObjects { attach(to: item) }
  }

  private func attach(to item: AVPlayerItem) {
    seenItems.add(item)

    // Already carrying a mix — ours, since nothing else in this app makes one.
    guard item.audioMix == nil else { return }

    let audioTracks = item.asset.tracks(withMediaType: .audio)
    guard let track = audioTracks.first else { return }

    guard let tap = makeTap() else { return }

    let parameters = AVMutableAudioMixInputParameters(track: track)
    parameters.audioTapProcessor = tap.takeUnretainedValue()

    let mix = AVMutableAudioMix()
    mix.inputParameters = [parameters]
    item.audioMix = mix

    // The mix holds the tap now.
    tap.release()
  }

  private func makeTap() -> Unmanaged<MTAudioProcessingTap>? {
    var callbacks = MTAudioProcessingTapCallbacks(
      version: kMTAudioProcessingTapCallbacksVersion_0,
      // The tap outlives this call, so the context is retained here and
      // released in the finalize callback.
      clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(self).toOpaque()),
      init: tapInit,
      finalize: tapFinalize,
      prepare: tapPrepare,
      unprepare: tapUnprepare,
      process: tapProcess
    )

    var tap: Unmanaged<MTAudioProcessingTap>?
    let status = MTAudioProcessingTapCreate(
      kCFAllocatorDefault,
      &callbacks,
      // Post-effects, so the tap sits after AVFoundation's own volume ramps
      // and what it receives is what is about to be heard.
      kMTAudioProcessingTapCreationFlag_PostEffects,
      &tap
    )
    guard status == noErr else { return nil }
    return tap
  }

  fileprivate func formatChanged(sampleRate: Double, channels: Int) {
    bank.prepare(channels: channels)
    guard sampleRate != processingSampleRate else { return }
    processingSampleRate = sampleRate
    // Hop to the main thread: this arrives on AVFoundation's own, and the
    // handler ends up talking to Flutter, which must not be touched from here.
    DispatchQueue.main.async { [weak self] in
      self?.onFormatChanged?(sampleRate)
    }
  }
}

// MARK: - C callbacks
//
// These have to be free functions: MTAudioProcessingTap takes plain C function
// pointers, which cannot capture context. The tap's storage carries the
// EqualizerTap instance across instead.

private func tapInit(tap: MTAudioProcessingTap,
                     clientInfo: UnsafeMutableRawPointer?,
                     tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>) {
  tapStorageOut.pointee = clientInfo
}

private func tapFinalize(tap: MTAudioProcessingTap) {
  // Balances the passRetained when the callbacks were built.
  Unmanaged<EqualizerTap>
    .fromOpaque(MTAudioProcessingTapGetStorage(tap))
    .release()
}

private func tapPrepare(tap: MTAudioProcessingTap,
                        maxFrames: CMItemCount,
                        processingFormat: UnsafePointer<AudioStreamBasicDescription>) {
  let owner = Unmanaged<EqualizerTap>
    .fromOpaque(MTAudioProcessingTapGetStorage(tap))
    .takeUnretainedValue()
  owner.formatChanged(
    sampleRate: processingFormat.pointee.mSampleRate,
    channels: Int(processingFormat.pointee.mChannelsPerFrame)
  )
}

private func tapUnprepare(tap: MTAudioProcessingTap) {}

private func tapProcess(tap: MTAudioProcessingTap,
                        numberFrames: CMItemCount,
                        flags: MTAudioProcessingTapFlags,
                        bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
                        numberFramesOut: UnsafeMutablePointer<CMItemCount>,
                        flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>) {
  let status = MTAudioProcessingTapGetSourceAudio(
    tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
  guard status == noErr else { return }

  let owner = Unmanaged<EqualizerTap>
    .fromOpaque(MTAudioProcessingTapGetStorage(tap))
    .takeUnretainedValue()
  let bank = owner.bank
  guard bank.isEnabled else { return }

  let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)

  // AVFoundation hands taps non-interleaved float, one buffer per channel,
  // which is the easy case: each buffer is a channel and can be filtered on
  // its own. Interleaved audio would need a stride, and is handled by simply
  // leaving it alone rather than corrupting it.
  for (index, buffer) in buffers.enumerated() {
    guard buffer.mNumberChannels == 1,
          let data = buffer.mData else { continue }
    let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
    bank.process(
      channel: index,
      samples: data.assumingMemoryBound(to: Float.self),
      frameCount: min(frames, Int(numberFramesOut.pointee))
    )
  }
}
