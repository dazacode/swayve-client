// Renders assets/sound/launch.wav, the sting the splash plays.
//
//     dart run tool/make_launch_sound.dart
//
// ## Why the sound is generated rather than recorded
//
// Because it has to hit specific frames. The four notes land at the exact
// milliseconds the four bars of the mark arrive, and those milliseconds are
// derived below from the same constants `lib/app/splash.dart` animates with —
// so retiming the animation and re-running this keeps the two in step, where a
// bought or recorded file would quietly drift out of it and be a nuisance to
// re-cut. It also means the app ships a sound nobody has to hold a licence for.
//
// The output is committed. This script is not run at build time and is not on
// anybody's critical path; it exists so the wav is reproducible and so the next
// person to touch the timings has something to re-run rather than an opaque
// binary to work around.
//
// ## The sound
//
// A rising A-major arpeggio — E4, A4, C#5, E5 — one note per bar, panned left
// to right so the notes fan out across the stereo field exactly as the bars fan
// out across the screen. Underneath it a low sine swell rises with the S, and
// over the top the four notes resolve into a wide A chord at the moment the
// mark completes. Light plate reverb, and a tail that is still ringing as the
// splash dissolves, so the sound hands over to the app rather than stopping at
// it.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Everything below is in seconds, and every one of these numbers is a
/// restatement of a constant in `lib/app/splash.dart`. They are duplicated
/// rather than imported because this is a standalone script — importing the app
/// would drag Flutter into a program whose entire job is to write a file — and
/// the coupling is spelled out here so the restatement cannot rot silently.
const double _intro = 1.250; // SplashGate._intro
const double _barsFrom = 0.34; // _barsFrom
const double _barStagger = 0.044; // _barStagger
const double _barTravel = 0.44; // _barTravel

/// Where the spring first crosses its resting place — solved from
/// `_Overshoot(1.05)`: `f(t) = 1` at `t = 0.4878`. Not the end of the travel
/// and not the peak of the overshoot: the ear wants the note where the eye
/// reads the bar as *having arrived*, which is the first crossing. The bar is
/// still moving after it, which is the point — a note that landed on the far
/// side of the overshoot would sound late even though it was, arithmetically,
/// on time.
const double _springCrossing = 0.4878;

const int _rate = 44100;
const double _length = 2.2;

/// A major, rising. One note per bar, low to high, left to right.
const List<double> _arpeggio = [329.63, 440.00, 554.37, 659.25];

/// How far each note sits off centre. Mirrors the bars' own spread — the
/// leftmost bar is the leftmost note — which is the sort of thing nobody
/// notices and everybody hears.
const List<double> _pan = [-0.35, -0.12, 0.14, 0.42];

void main() {
  final samples = (_length * _rate).round();
  final left = Float64List(samples);
  final right = Float64List(samples);

  // The swell under the S. It starts at nothing, arrives with the letterform
  // and is gone before the arpeggio needs the room.
  for (var i = 0; i < samples; i++) {
    final t = i / _rate;
    if (t > 1.35) break;
    // A slow sweep up an octave, 110Hz to 220Hz over the first 0.9s. What is
    // integrated is the *frequency*: feeding a changing `f` straight into
    // `sin(2*pi*f*t)` sweeps the phase along with it and warbles.
    const ramp = 0.9;
    final phase = 2 *
        math.pi *
        (t < ramp
            ? 110 * t + 55 * t * t / ramp
            : 110 * ramp + 55 * ramp + 220 * (t - ramp));
    final env = _bell(t, rise: 0.34, fall: 0.55) * 0.30;
    final value = (math.sin(phase) + 0.22 * math.sin(2 * phase)) * env;
    left[i] += value;
    right[i] += value;
  }

  // One note per bar, at the frame the bar arrives.
  for (var bar = 0; bar < _arpeggio.length; bar++) {
    final at =
        (_barsFrom + bar * _barStagger + _barTravel * _springCrossing) * _intro;
    _pluck(left, right, at: at, freq: _arpeggio[bar], pan: _pan[bar], gain: 0.5);
  }

  // The chord, at the moment the mark is whole: the arpeggio's own notes
  // sounded together with an octave on top, so the ending is the beginning
  // arriving all at once rather than a new idea.
  const complete =
      (_barsFrom + 3 * _barStagger + _barTravel) * _intro; // last bar settles
  for (final (index, freq) in [440.0, 554.37, 659.25, 880.0].indexed) {
    _pluck(
      left,
      right,
      at: complete,
      freq: freq,
      pan: -0.3 + index * 0.2,
      gain: 0.26,
      attack: 0.018,
      decay: 0.62,
    );
  }

  _reverb(left, right);
  _finish(left, right);

  final file = File('assets/sound/launch.wav');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(_wav(left, right));
  stdout.writeln(
    'Wrote ${file.path} — ${(_length * 1000).round()}ms, '
    '${(file.lengthSync() / 1024).round()} KB',
  );
}

/// One struck note: a soft saw-ish tone with a bright transient on the front,
/// a slightly detuned twin for width, and an exponential tail.
void _pluck(
  Float64List left,
  Float64List right, {
  required double at,
  required double freq,
  required double pan,
  required double gain,
  double attack = 0.005,
  double decay = 0.30,
}) {
  final start = (at * _rate).round();
  // Equal-power panning, so a note moving across the field keeps its weight
  // instead of dipping through the middle.
  final angle = (pan.clamp(-1.0, 1.0) + 1) * math.pi / 4;
  final gainL = math.cos(angle) * gain;
  final gainR = math.sin(angle) * gain;

  for (var i = start; i < left.length; i++) {
    final t = (i - start) / _rate;
    final env = math.exp(-t / decay) * (1 - math.exp(-t / attack));
    if (env < 1e-4 && t > attack) break;
    // The harmonics above the second decay far faster than the fundamental,
    // which is what makes a note sound struck rather than switched on.
    final bright = math.exp(-t / 0.055);
    final w = 2 * math.pi * freq * t;
    final value = (math.sin(w) +
            0.50 * math.sin(2 * math.pi * freq * 1.003 * t) +
            0.40 * math.sin(2 * w) +
            0.17 * math.sin(3 * w) * bright +
            0.08 * math.sin(4 * w) * bright) *
        env;
    left[i] += value * gainL;
    right[i] += value * gainR;
  }
}

/// A small Schroeder plate: four parallel combs into two allpasses, with the
/// right channel's delays offset so the tail is not the same tail twice.
///
/// Not a good reverb. A *cheap* one, mixed low, and the only job it has is to
/// stop four synthesised notes sounding like they were played inside a box —
/// which four synthesised notes with no early reflections at all reliably do.
void _reverb(Float64List left, Float64List right) {
  const combs = [1116, 1188, 1277, 1356];
  const allpass = [556, 441];
  const feedback = 0.68;
  const damping = 0.35;
  const wet = 0.18;

  void run(Float64List channel, int spread) {
    final dry = Float64List.fromList(channel);
    final tail = Float64List(channel.length);

    for (final delay in combs) {
      final size = delay + spread;
      final buffer = Float64List(size);
      var index = 0;
      var store = 0.0;
      for (var i = 0; i < channel.length; i++) {
        final out = buffer[index];
        tail[i] += out / combs.length;
        // One-pole lowpass inside the feedback loop. Without it a comb this
        // short rings metallically on the way out, which four pure synthesised
        // tones will find and sit on top of.
        store = out * (1 - damping) + store * damping;
        buffer[index] = dry[i] + store * feedback;
        index = (index + 1) % size;
      }
    }

    for (final delay in allpass) {
      final size = delay + spread;
      final buffer = Float64List(size);
      var index = 0;
      for (var i = 0; i < tail.length; i++) {
        final stored = buffer[index];
        final out = -tail[i] + stored;
        buffer[index] = tail[i] + stored * 0.5;
        tail[i] = out;
        index = (index + 1) % size;
      }
    }

    for (var i = 0; i < channel.length; i++) {
      channel[i] = dry[i] + tail[i] * wet;
    }
  }

  run(left, 0);
  run(right, 23);
}

/// Normalises, and takes the edges off both ends.
///
/// The fade at the tail is not decoration: the arpeggio's decay is still
/// audible at two seconds, and a wav that simply stops mid-tail is a click on
/// every device that plays it.
void _finish(Float64List left, Float64List right) {
  var peak = 0.0;
  for (var i = 0; i < left.length; i++) {
    peak = math.max(peak, math.max(left[i].abs(), right[i].abs()));
  }
  final scale = peak == 0 ? 1.0 : 0.89 / peak;

  const fadeIn = 0.006;
  const fadeOut = 0.12;
  for (var i = 0; i < left.length; i++) {
    final t = i / _rate;
    final remaining = _length - t;
    var envelope = scale;
    if (t < fadeIn) envelope *= t / fadeIn;
    if (remaining < fadeOut) envelope *= (remaining / fadeOut).clamp(0.0, 1.0);
    left[i] *= envelope;
    right[i] *= envelope;
  }
}

/// Rise, hold, fall — as one continuous curve rather than three segments, so
/// the swell has no corner in it anywhere.
double _bell(double t, {required double rise, required double fall}) {
  if (t <= 0) return 0;
  final up = _smooth((t / rise).clamp(0.0, 1.0));
  final down = math.exp(-math.max(0, t - rise) / fall);
  return up * down;
}

double _smooth(double t) => t * t * (3 - 2 * t);

/// 16-bit stereo PCM, the format every platform can decode without thinking
/// about it.
Uint8List _wav(Float64List left, Float64List right) {
  const bits = 16;
  const channels = 2;
  final frames = left.length;
  final dataBytes = frames * channels * bits ~/ 8;
  final bytes = BytesBuilder();

  void ascii(String text) => bytes.add(text.codeUnits);
  void u32(int value) =>
      bytes.add(Uint8List(4)..buffer.asByteData().setUint32(0, value, Endian.little));
  void u16(int value) =>
      bytes.add(Uint8List(2)..buffer.asByteData().setUint16(0, value, Endian.little));

  ascii('RIFF');
  u32(36 + dataBytes);
  ascii('WAVE');
  ascii('fmt ');
  u32(16);
  u16(1); // PCM
  u16(channels);
  u32(_rate);
  u32(_rate * channels * bits ~/ 8);
  u16(channels * bits ~/ 8);
  u16(bits);
  ascii('data');
  u32(dataBytes);

  final pcm = Uint8List(dataBytes);
  final view = pcm.buffer.asByteData();
  for (var i = 0; i < frames; i++) {
    view.setInt16(i * 4, _clip(left[i]), Endian.little);
    view.setInt16(i * 4 + 2, _clip(right[i]), Endian.little);
  }
  bytes.add(pcm);

  return bytes.toBytes();
}

int _clip(double value) => (value.clamp(-1.0, 1.0) * 32767).round();
