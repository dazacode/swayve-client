/// What you're listening through, and what that connection can actually carry.
///
/// This is the part the marketing of streaming services quietly skips. A
/// Bluetooth link re-encodes everything sent over it — AAC on Apple hardware,
/// SBC elsewhere — no matter what the source was. So "lossless to AirPods" is
/// not a thing anyone can deliver, us included.
///
/// What *is* deliverable is fewer lossy stages. A streaming app sends you a
/// compressed file, decodes it, and re-encodes it for the earbuds: two
/// generations of loss stacked on top of each other. Playing a local FLAC
/// costs exactly one, because the first stage never happens. On a wire it
/// costs none. That difference is real, it survives scrutiny, and it is what
/// this app is built to exploit.
library;

import 'dsp_chain.dart';
import 'equalizer.dart';

/// The kinds of output worth telling apart.
///
/// Grouped by what changes the sound, not by connector: two wired headphones
/// behave alike no matter which socket they use, while AirPods deserve their
/// own entry because Apple has already voiced them and a second opinion on top
/// mostly makes a mess.
enum OutputKind {
  /// Nothing plugged in — the phone's or laptop's own drivers.
  speaker,

  /// Wired headphones or IEMs. The only path with no re-encoding at all.
  wired,

  /// Apple's own earbuds and headphones, detected by name.
  airPods,

  /// Any other Bluetooth headphone or speaker.
  bluetooth,

  /// A USB DAC or interface. Wired, and usually the best output available.
  usbDac,

  /// AirPlay, Chromecast and friends.
  wireless,

  /// A car stereo, over Bluetooth or a cable.
  car,

  /// Not yet known, or a platform that can't tell us.
  unknown;

  /// True when the link itself re-encodes the audio, whatever we send it.
  bool get isLossyLink => switch (this) {
    OutputKind.airPods ||
    OutputKind.bluetooth ||
    OutputKind.wireless ||
    OutputKind.car => true,
    OutputKind.speaker ||
    OutputKind.wired ||
    OutputKind.usbDac ||
    OutputKind.unknown => false,
  };

  /// True when audio reaches the drivers exactly as it left the decoder.
  bool get canBeBitPerfect =>
      this == OutputKind.wired || this == OutputKind.usbDac;

  String get label => switch (this) {
    OutputKind.speaker => 'Speaker',
    OutputKind.wired => 'Wired',
    OutputKind.airPods => 'AirPods',
    OutputKind.bluetooth => 'Bluetooth',
    OutputKind.usbDac => 'USB DAC',
    OutputKind.wireless => 'AirPlay',
    OutputKind.car => 'Car',
    OutputKind.unknown => 'Output',
  };

  /// One line on what this connection does to the music, in plain words.
  String get linkDescription => switch (this) {
    OutputKind.wired =>
      'A wire carries the decoded file untouched. Nothing is re-encoded.',
    OutputKind.usbDac =>
      'A USB DAC takes the decoded file untouched and converts it itself.',
    OutputKind.airPods =>
      'Bluetooth re-encodes to AAC. Unavoidable — but it happens once here, '
          'not twice like a streaming app.',
    OutputKind.bluetooth =>
      'Bluetooth re-encodes everything it carries. That happens once here, '
          'not twice like a streaming app.',
    OutputKind.car =>
      'Car systems re-encode over Bluetooth and often add their own tone '
          'controls on top.',
    OutputKind.wireless =>
      'AirPlay compresses the stream to survive the network.',
    OutputKind.speaker =>
      'Small built-in drivers. Physics sets the limit here, not the file.',
    OutputKind.unknown => 'Output not identified yet.',
  };
}

/// The output currently in use.
class OutputRoute {
  const OutputRoute({required this.kind, required this.name, this.sampleRate});

  /// Before anything has reported in.
  static const OutputRoute unknown = OutputRoute(
    kind: OutputKind.unknown,
    name: 'Default output',
  );

  final OutputKind kind;

  /// What the device calls itself — "AirPods Pro", "WH-1000XM5", "Speakers
  /// (Realtek)". Shown as-is, because it's how the listener thinks of it.
  final String name;

  /// The rate the hardware is actually running at, when the platform tells us.
  /// Null on platforms that don't report it.
  final int? sampleRate;

  bool get isLossyLink => kind.isLossyLink;

  OutputRoute copyWith({OutputKind? kind, String? name, int? sampleRate}) =>
      OutputRoute(
        kind: kind ?? this.kind,
        name: name ?? this.name,
        sampleRate: sampleRate ?? this.sampleRate,
      );

  @override
  bool operator ==(Object other) =>
      other is OutputRoute &&
      other.kind == kind &&
      other.name == name &&
      other.sampleRate == sampleRate;

  @override
  int get hashCode => Object.hash(kind, name, sampleRate);

  @override
  String toString() => 'OutputRoute(${kind.name}, $name, $sampleRate)';
}

/// Names Apple gives its own headphones. Matched case-insensitively against
/// the port name, which is the only way iOS will tell us what's connected.
const List<String> _applePatterns = ['airpod', 'beats', 'powerbeats', 'solo'];

/// Words car systems put in their Bluetooth names.
///
/// Matched on whole words only. Substring matching looks fine until a PC
/// reports "High Definition Audio Device" and "audi" quietly turns the living
/// room into a car — which is exactly what happened the first time this ran.
const List<String> _carPatterns = [
  'car',
  'carplay',
  'sync',
  'uconnect',
  'mylink',
  'audi',
  'bmw',
  'vw',
  'toyota',
  'honda',
];

/// True when any of [patterns] appears in [haystack] as a whole word.
bool _matchesWord(String haystack, List<String> patterns) {
  for (final pattern in patterns) {
    if (RegExp('\\b${RegExp.escape(pattern)}\\b').hasMatch(haystack)) {
      return true;
    }
  }
  return false;
}

/// Classifies a route from what the platform reported.
///
/// [typeHint] is the platform's own idea of the port — `bluetoothA2dp`,
/// `wiredHeadphones` and so on — and the name refines it, because a port type
/// alone can't tell AirPods from any other Bluetooth headphone.
/// The port type decides wherever it can, and the name only refines what the
/// port type has already established. Letting a name override a conclusive
/// port type is how a pair of desk speakers ends up being treated as a car
/// stereo because of a word buried in the driver's product name.
OutputKind classifyOutput({required String typeHint, required String name}) {
  final lowerName = name.toLowerCase();
  final lowerType = typeHint.toLowerCase();

  // Bluetooth is the one case where the name genuinely carries information the
  // port type cannot: a car, a pair of AirPods and a speaker all connect
  // identically.
  if (lowerType.contains('bluetooth')) {
    if (_matchesWord(lowerName, _carPatterns)) return OutputKind.car;
    if (_applePatterns.any(lowerName.contains)) return OutputKind.airPods;
    return OutputKind.bluetooth;
  }

  if (lowerType.contains('car')) return OutputKind.car;
  if (lowerType.contains('airplay') || lowerType.contains('cast')) {
    return OutputKind.wireless;
  }
  if (lowerType.contains('usb')) return OutputKind.usbDac;
  if (lowerType.contains('wired') ||
      lowerType.contains('headphone') ||
      lowerType.contains('headset')) {
    return OutputKind.wired;
  }
  if (lowerType.contains('speaker') || lowerType.contains('earpiece')) {
    return OutputKind.speaker;
  }
  // Local buses that carry the audio as a wire does. `thunderbolt` and
  // `firewire` are here for macOS: CoreAudio reports an interface's transport
  // type rather than a port name, and a Thunderbolt DAC is as clean a path as
  // a USB one — classifying it `unknown` would have hidden that and offered
  // the listener no crossfeed.
  if (lowerType.contains('hdmi') ||
      lowerType.contains('displayport') ||
      lowerType.contains('thunderbolt') ||
      lowerType.contains('firewire') ||
      lowerType.contains('dock') ||
      lowerType.contains('line')) {
    return OutputKind.wired;
  }

  // Nothing in the port type helped; the name is the last resort.
  if (_applePatterns.any(lowerName.contains)) return OutputKind.airPods;
  if (_matchesWord(lowerName, _carPatterns)) return OutputKind.car;
  return OutputKind.unknown;
}

/// The curve each kind of output starts on.
///
/// These are corrective, not decorative. Each one addresses something the
/// hardware actually does wrong, and every one of them is small — a driver's
/// real problems live in a couple of narrow places, and a big smiley curve
/// just moves the whole thing further from what was recorded.
EqCurve defaultCurveFor(OutputKind kind) {
  switch (kind) {
    case OutputKind.wired:
    case OutputKind.usbDac:
      // A decent wired headphone on a clean path needs nothing from us.
      return EqCurve.flat;

    case OutputKind.airPods:
      // Apple already voices these and applies its own correction. All that's
      // left worth doing is a little sub-bass they roll off in hardware.
      return const EqCurve(
        gainsDb: [2, 1, 0, 0, 0, 0, 0, 0, 0, 0.5],
      ).withAutoPreamp();

    case OutputKind.bluetooth:
      // Generic earbuds usually arrive with a mid-bass hump and a dip where
      // vocals live: pull the hump down rather than boosting everything else.
      return const EqCurve(
        gainsDb: [1, 0, -1.5, -1, 0.5, 1.5, 1, 0.5, 1, 1],
      ).withAutoPreamp();

    case OutputKind.car:
      // Road noise buries the extremes, and cabins boom around 100–200 Hz.
      return const EqCurve(
        gainsDb: [3, 1, -2, -1, 0, 1, 1, 1.5, 2, 2],
      ).withAutoPreamp();

    case OutputKind.speaker:
      // A phone or laptop speaker has no bass to give. Asking for some only
      // makes the driver distort, so clear the mud and lift presence instead.
      return const EqCurve(
        gainsDb: [-6, -4, -1, 0, 1.5, 2, 2, 1.5, 0.5, 0],
      ).withAutoPreamp();

    case OutputKind.wireless:
    case OutputKind.unknown:
      return EqCurve.flat;
  }
}

/// The whole chain each kind of output starts on, before anybody has listened.
///
/// The curve comes from [defaultCurveFor]. What this adds is the crossfeed, and
/// it is off everywhere — deliberately, even on the outputs where it helps
/// most. Crossfeed is the one stage in the chain that changes the *shape* of a
/// record rather than its tone, and turning it on for somebody who has not
/// asked for it would be this app deciding how their albums are staged. The
/// listening test asks; until then, nothing.
SoundChain defaultChainFor(OutputKind kind) =>
    SoundChain(curve: defaultCurveFor(kind));

/// True when crossfeed is worth offering at all for this output.
///
/// It is a correction for the hard wall headphones put between the ears, so it
/// only means anything on something worn on the head. Offering it for a car
/// stereo or a laptop speaker — where the room already does the blending, far
/// more convincingly than a filter can — would be an option that can only make
/// things worse.
bool crossfeedApplies(OutputKind kind) => switch (kind) {
  OutputKind.wired ||
  OutputKind.airPods ||
  OutputKind.bluetooth ||
  OutputKind.usbDac => true,
  OutputKind.speaker ||
  OutputKind.car ||
  OutputKind.wireless ||
  OutputKind.unknown => false,
};
