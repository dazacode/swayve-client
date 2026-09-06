#if os(macOS)

import CoreAudio
import Foundation

/// The macOS answers, which come from CoreAudio's hardware object rather than
/// from a session.
///
/// There is no `AVAudioSession` on the Mac and nothing that stands in for it:
/// an app does not get handed a session with a route and a rate, it asks the
/// HAL about the default output device directly. That turns out to be *more*
/// than iOS offers rather than less — `kAudioDevicePropertyNominalSampleRate`
/// is writable, so `matchSampleRate` here is genuine output-hardware rate
/// switching and a 44.1 kHz rip really can reach a DAC without being resampled
/// to 48. iOS can only express a preference.
///
/// Everything below is the same three-step shape, which is what CoreAudio's C
/// API costs in Swift: describe the property, ask for its size, read it into a
/// value of the right type.
final class CoreAudioSystem: AudioSystem {
  /// `kAudioObjectPropertyElementMain` is macOS 12; the name it replaced,
  /// `kAudioObjectPropertyElementMaster`, is deprecated from macOS 12. Both
  /// have always been zero, so spelling it out avoids having to choose
  /// between a deprecation warning and an availability check for a constant.
  private static let mainElement = AudioObjectPropertyElement(0)

  /// Four-character data-source codes for the built-in device. CoreAudio
  /// publishes no Swift constants for these, but they are stable and
  /// long-standing: a Mac's own device reports `ispk` when it is driving the
  /// speakers and `hdpn` when something is in the headphone jack.
  private static let internalSpeakerSource: UInt32 = 0x6973_706B  // 'ispk'
  private static let headphoneSource: UInt32 = 0x6864_706E  // 'hdpn'

  /// Property listeners run here rather than on the main queue, so that the
  /// bounded wait in `applyPreferredSampleRate` can never deadlock against a
  /// callback it is itself waiting for.
  private let listenerQueue = DispatchQueue(label: "dev.seanmusic.sound_engine.coreaudio")

  private var onRouteChange: (() -> Void)?
  private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
  private var deviceListener: AudioObjectPropertyListenerBlock?

  /// The device the per-device listeners are currently attached to. Plugging
  /// headphones in does not always change the *default device* — sometimes it
  /// only changes that device's data source or rate — so the listeners have to
  /// follow whichever device is current.
  private var observedDevice: AudioDeviceID?

  deinit {
    removeDeviceListener()
    if let block = defaultDeviceListener {
      var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
      AudioObjectRemovePropertyListenerBlock(
        AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)
    }
  }

  // MARK: - AudioSystem

  var hardwareSampleRate: Double {
    guard let device = Self.defaultOutputDevice() else { return 0 }
    return Self.nominalSampleRate(of: device) ?? 0
  }

  /// Switches the output device's own clock, when it has that rate to give.
  ///
  /// The available rates are checked first because asking for one the device
  /// cannot produce is an error rather than a no-op, and then the value is
  /// read back — a device changes rate asynchronously, so the answer is not
  /// true the instant the write returns. The wait is bounded and only happens
  /// when a change was actually asked for: a request that already matches
  /// returns without touching the hardware at all.
  func applyPreferredSampleRate(_ rate: Double) -> Double {
    guard let device = Self.defaultOutputDevice() else { return 0 }
    let current = Self.nominalSampleRate(of: device) ?? 0
    guard rate > 0, abs(current - rate) > 0.5 else { return current }
    guard Self.supportsRate(rate, on: device) else { return current }

    var address = Self.address(kAudioDevicePropertyNominalSampleRate)
    var settable = DarwinBoolean(false)
    guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr,
          settable.boolValue else {
      return current
    }

    var requested = Float64(rate)
    let status = AudioObjectSetPropertyData(
      device, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &requested)
    guard status == noErr else { return current }

    // Up to ~300 ms, in 10 ms steps, and it leaves the moment the device
    // agrees — built-in hardware settles in well under half of that. Dart
    // designs its filter coefficients from whatever comes back, so returning
    // the stale rate here would leave the equaliser filtering at the wrong
    // corner frequencies until the next route event corrected it.
    for _ in 0..<30 {
      let now = Self.nominalSampleRate(of: device) ?? 0
      if abs(now - rate) <= 0.5 { return now }
      usleep(10_000)
    }
    return Self.nominalSampleRate(of: device) ?? current
  }

  func describeRoute() -> (type: String, name: String)? {
    guard let device = Self.defaultOutputDevice() else { return nil }
    let name = Self.name(of: device) ?? "Output"
    return (type: Self.portType(of: device), name: name)
  }

  func observeRouteChanges(_ onChange: @escaping () -> Void) {
    onRouteChange = onChange

    var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      guard let self else { return }
      self.followDefaultDevice()
      self.onRouteChange?()
    }
    defaultDeviceListener = block
    AudioObjectAddPropertyListenerBlock(
      AudioObjectID(kAudioObjectSystemObject), &address, listenerQueue, block)

    followDefaultDevice()
  }

  // MARK: - Per-device listeners

  /// Moves the data-source and sample-rate listeners onto whichever device is
  /// now the default output.
  private func followDefaultDevice() {
    let device = Self.defaultOutputDevice()
    guard device != observedDevice else { return }
    removeDeviceListener()
    guard let device else { return }

    let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.onRouteChange?()
    }
    deviceListener = block
    observedDevice = device
    for selector in [kAudioDevicePropertyDataSource,
                     kAudioDevicePropertyNominalSampleRate] {
      var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
      AudioObjectAddPropertyListenerBlock(device, &address, listenerQueue, block)
    }
  }

  private func removeDeviceListener() {
    guard let device = observedDevice, let block = deviceListener else { return }
    for selector in [kAudioDevicePropertyDataSource,
                     kAudioDevicePropertyNominalSampleRate] {
      var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
      AudioObjectRemovePropertyListenerBlock(device, &address, listenerQueue, block)
    }
    deviceListener = nil
    observedDevice = nil
  }

  // MARK: - CoreAudio reads

  private static func address(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: scope, mElement: mainElement)
  }

  private static func defaultOutputDevice() -> AudioDeviceID? {
    var address = self.address(kAudioHardwarePropertyDefaultOutputDevice)
    var device = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    guard status == noErr, device != AudioDeviceID(kAudioObjectUnknown) else {
      return nil
    }
    return device
  }

  private static func name(of device: AudioDeviceID) -> String? {
    var address = self.address(kAudioObjectPropertyName)
    // A `CFStringRef` comes back retained, which is what `Unmanaged` is for:
    // taking it as a retained value is what balances CoreAudio's +1.
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
    guard status == noErr, let value else { return nil }
    let name = value.takeRetainedValue() as String
    return name.isEmpty ? nil : name
  }

  private static func nominalSampleRate(of device: AudioDeviceID) -> Double? {
    var address = self.address(kAudioDevicePropertyNominalSampleRate)
    var rate = Float64(0)
    var size = UInt32(MemoryLayout<Float64>.size)
    let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
    guard status == noErr, rate > 0 else { return nil }
    return Double(rate)
  }

  /// True when `rate` falls inside one of the device's advertised ranges.
  ///
  /// Most devices advertise discrete rates as zero-width ranges — 44100 to
  /// 44100 — but a few genuinely support a continuous span, so this tests
  /// containment rather than equality.
  private static func supportsRate(_ rate: Double, on device: AudioDeviceID) -> Bool {
    var address = self.address(kAudioDevicePropertyAvailableNominalSampleRates)
    var size = UInt32(0)
    guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
          size > 0 else {
      // The device will not say. Let the write decide, and the read-back
      // report whatever actually happened.
      return true
    }
    let count = Int(size) / MemoryLayout<AudioValueRange>.size
    var ranges = [AudioValueRange](
      repeating: AudioValueRange(mMinimum: 0, mMaximum: 0), count: count)
    guard AudioObjectGetPropertyData(
      device, &address, 0, nil, &size, &ranges) == noErr else { return true }
    return ranges.contains { rate >= $0.mMinimum - 0.5 && rate <= $0.mMaximum + 0.5 }
  }

  private static func transportType(of device: AudioDeviceID) -> UInt32? {
    var address = self.address(kAudioDevicePropertyTransportType)
    var transport = UInt32(0)
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(
      device, &address, 0, nil, &size, &transport)
    return status == noErr ? transport : nil
  }

  private static func dataSource(of device: AudioDeviceID) -> UInt32? {
    var address = self.address(
      kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
    var source = UInt32(0)
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &source)
    return status == noErr ? source : nil
  }

  /// The port token handed to Dart's `classifyOutput`.
  ///
  /// Deliberately spelled in the vocabulary that already exists there —
  /// `builtInSpeaker`, `wiredHeadphones`, `bluetooth`, `usbAudio` — rather
  /// than in raw four-character CoreAudio codes, so that the Mac lands in the
  /// same classification rules as iOS and Windows instead of needing a third
  /// set. The transport type decides, except on the built-in device, where it
  /// says only "built in" and the data source is what separates the speakers
  /// from something plugged into the headphone jack.
  private static func portType(of device: AudioDeviceID) -> String {
    guard let transport = transportType(of: device) else { return "unknown" }
    switch transport {
    case kAudioDeviceTransportTypeBuiltIn:
      return dataSource(of: device) == headphoneSource
        ? "wiredHeadphones"
        : "builtInSpeaker"
    case kAudioDeviceTransportTypeBluetooth,
         kAudioDeviceTransportTypeBluetoothLE:
      return "bluetooth"
    case kAudioDeviceTransportTypeUSB:
      return "usbAudio"
    case kAudioDeviceTransportTypeHDMI:
      return "hdmi"
    case kAudioDeviceTransportTypeDisplayPort:
      return "displayPort"
    case kAudioDeviceTransportTypeAirPlay:
      return "airPlay"
    case kAudioDeviceTransportTypeThunderbolt:
      return "thunderbolt"
    case kAudioDeviceTransportTypeFireWire:
      return "fireWire"
    case kAudioDeviceTransportTypeVirtual,
         kAudioDeviceTransportTypeAggregate,
         kAudioDeviceTransportTypeAutoAggregate:
      // Loopback, BlackHole, a multi-output device: something is between us
      // and the hardware and there is no honest claim to make about the
      // link. Dart's `unknown` is the right answer, not a guess.
      return "virtual"
    default:
      return "unknown"
    }
  }
}

#endif
