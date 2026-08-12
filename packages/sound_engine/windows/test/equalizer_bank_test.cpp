// Proves the Windows DSP runs the filters Dart designed, and runs them right.
//
// The coefficients below are not hand-derived: they are the exact values
// `EqCurve(gainsDb: [0,0,0,0,0,6,0,0,0,0]).design(48000)` produces in Dart,
// pasted in. So this measures the thing that actually matters — that a curve
// drawn on the phone and a curve applied on the PC are the same curve.
//
// Build and run (from a Visual Studio developer prompt):
//   cl /std:c++17 /EHsc /I.. equalizer_bank_test.cpp ..\equalizer_bank.cpp
//   equalizer_bank_test.exe

#include "equalizer_bank.h"

#include <cmath>
#include <cstdio>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kSampleRate = 48000;
constexpr int kChannels = 2;

// A +6 dB bell at 1 kHz, straight out of the Dart designer.
const std::vector<double> kBoostAt1k = {
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.03157791061676729, -1.91997614359759661, 0.90496563143876640,
    -1.91997614359759661, 0.93654354205553381,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
    1.00000000000000000, 0.00000000000000000, 0.00000000000000000,
    0.00000000000000000, 0.00000000000000000,
};

int failures = 0;

void Check(bool condition, const char* what) {
  std::printf("%s %s\n", condition ? "  ok  " : "FAILED", what);
  if (!condition) ++failures;
}

// Root-mean-square of one channel, ignoring the start so the filter's own
// settling time isn't measured as if it were gain.
double Rms(const std::vector<float>& samples, int channel, int skip_frames) {
  double total = 0;
  int counted = 0;
  for (size_t frame = skip_frames; frame * kChannels < samples.size(); ++frame) {
    const double value = samples[frame * kChannels + channel];
    total += value * value;
    ++counted;
  }
  return counted == 0 ? 0 : std::sqrt(total / counted);
}

std::vector<float> Sine(double frequency, int frames, double amplitude = 0.25) {
  std::vector<float> samples(static_cast<size_t>(frames) * kChannels);
  for (int frame = 0; frame < frames; ++frame) {
    const double value =
        amplitude * std::sin(2 * kPi * frequency * frame / kSampleRate);
    for (int channel = 0; channel < kChannels; ++channel) {
      samples[static_cast<size_t>(frame) * kChannels + channel] =
          static_cast<float>(value);
    }
  }
  return samples;
}

double GainDbAt(double frequency, const std::vector<double>& coefficients,
                double preamp_db) {
  constexpr int kFrames = 48000;
  sound_engine::EqualizerBank bank;
  bank.SetCoefficients(coefficients, preamp_db);
  bank.SetEnabled(true);

  const std::vector<float> input = Sine(frequency, kFrames);
  std::vector<float> output = input;
  bank.Process(output.data(), kFrames, kChannels);

  const double before = Rms(input, 0, 4800);
  const double after = Rms(output, 0, 4800);
  if (before <= 0) return 0;
  return 20 * std::log10(after / before);
}

}  // namespace

int main() {
  std::printf("EqualizerBank\n");

  {
    const double gain = GainDbAt(1000, kBoostAt1k, 0);
    std::printf("  1 kHz through a +6 dB band: %+.3f dB\n", gain);
    Check(std::fabs(gain - 6.0) < 0.05,
          "a +6 dB band lifts its own centre frequency by 6 dB");
  }

  {
    const double gain = GainDbAt(100, kBoostAt1k, 0);
    std::printf("  100 Hz through the same band: %+.3f dB\n", gain);
    Check(std::fabs(gain) < 0.2,
          "a bell at 1 kHz leaves 100 Hz alone");
  }

  {
    // The preamp is what stops a boost from clipping, so it has to be exact.
    const double gain = GainDbAt(1000, kBoostAt1k, -6);
    std::printf("  with a -6 dB preamp: %+.3f dB\n", gain);
    Check(std::fabs(gain) < 0.05,
          "a -6 dB preamp cancels a +6 dB boost exactly");
  }

  {
    sound_engine::EqualizerBank bank;
    bank.SetCoefficients(kBoostAt1k, 0);
    bank.SetEnabled(false);

    const std::vector<float> input = Sine(1000, 4800);
    std::vector<float> output = input;
    bank.Process(output.data(), 4800, kChannels);

    bool identical = true;
    for (size_t i = 0; i < input.size(); ++i) {
      if (input[i] != output[i]) { identical = false; break; }
    }
    Check(identical, "a disabled bank passes the audio through untouched");
  }

  {
    // Both channels must come out the same: separate filter state per channel,
    // not one set of memory shared and smeared across them.
    sound_engine::EqualizerBank bank;
    bank.SetCoefficients(kBoostAt1k, 0);
    bank.SetEnabled(true);

    std::vector<float> output = Sine(1000, 24000);
    bank.Process(output.data(), 24000, kChannels);

    bool matched = true;
    for (size_t frame = 4800; frame < 24000; ++frame) {
      const float left = output[frame * kChannels];
      const float right = output[frame * kChannels + 1];
      if (std::fabs(left - right) > 1e-6f) { matched = false; break; }
    }
    Check(matched, "each channel is filtered with its own state");
  }

  std::printf(failures == 0 ? "All checks passed.\n" : "%d FAILED\n", failures);
  return failures == 0 ? 0 : 1;
}
