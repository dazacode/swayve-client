// Proves the Windows runner executes the chain Dart designed, and executes it
// right.
//
// None of the numbers below are hand-derived. They are the exact values that
//
//   SoundChain(
//     curve: EqCurve(gainsDb: [0,0,0,0,0,6,0,0,0,0]),
//     crossfeed: Crossfeed.natural,
//   ).design(48000)
//
// produces in Dart, printed and pasted in. So this measures the thing that
// actually matters: that a chain tuned on the phone and the same chain running
// on the PC are the same chain. The properties checked here are the same ones
// `test/dsp_chain_test.dart` checks against its reference implementation.
//
// Build and run (from a Visual Studio developer prompt):
//   cl /std:c++17 /EHsc /I.. dsp_chain_test.cpp ..\dsp_chain.cpp
//   dsp_chain_test.exe

#include "dsp_chain.h"

#include <algorithm>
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

// Ten bands at unity: a chain that is nothing but its other stages. Unity is
// {1,0,0,0,0} per band and not five zeros — zeros are a filter that outputs
// silence, which is the sort of mistake that only shows up as "why is it mute".
const std::vector<double> kFlatBands = {
    1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0,
    1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0,
};

// `Crossfeed.natural` at 48 kHz: pole, direct, cross.
const std::vector<double> kNaturalCrossfeed = {
    0.91244288640110838, 0.62669908166673194, 0.37330091833326801};

const std::vector<double> kNoCrossfeed = {0.0, 1.0, 0.0};

// −0.3 dBFS with a 120 ms release, at 48 kHz.
const std::vector<double> kLimiter = {0.96605087898981334,
                                      0.99982640395842570};

const std::vector<double> kNoLimiter = {1.0, 0.0};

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

// The same tone in both channels.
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

// A tone in the left channel and silence in the right, which is what crossfeed
// exists to do something about.
std::vector<float> PannedSine(double frequency, int frames,
                              double amplitude = 0.25) {
  std::vector<float> samples(static_cast<size_t>(frames) * kChannels, 0.0f);
  for (int frame = 0; frame < frames; ++frame) {
    samples[static_cast<size_t>(frame) * kChannels] = static_cast<float>(
        amplitude * std::sin(2 * kPi * frequency * frame / kSampleRate));
  }
  return samples;
}

// Deterministic noise, hard against full scale — the material a limiter is for.
std::vector<float> LoudNoise(int frames) {
  std::vector<float> samples(static_cast<size_t>(frames) * kChannels);
  unsigned int seed = 0x5eed;
  for (auto& sample : samples) {
    seed = seed * 1103515245u + 12345u;
    sample = static_cast<float>(
        (static_cast<double>((seed >> 16) & 0x7fff) / 16383.5) - 1.0);
  }
  return samples;
}

// Loads a program and switches the chain on.
//
// Takes the chain by reference rather than returning one: DspChain owns a
// mutex, so it is neither copyable nor movable, and a factory that returned one
// by value would not compile.
void Load(sound_engine::DspChain& chain, const std::vector<double>& bands,
          double gain, const std::vector<double>& crossfeed,
          const std::vector<double>& limiter) {
  chain.SetProgram(bands, 10, gain, crossfeed, limiter, /*bypass=*/false);
  chain.SetEnabled(true);
}

double GainDbAt(double frequency, const std::vector<double>& coefficients,
                double gain) {
  constexpr int kFrames = 48000;
  sound_engine::DspChain chain;
  Load(chain, coefficients, gain, kNoCrossfeed, kNoLimiter);

  const std::vector<float> input = Sine(frequency, kFrames);
  std::vector<float> output = input;
  chain.Process(output.data(), kFrames, kChannels);

  const double before = Rms(input, 0, 4800);
  const double after = Rms(output, 0, 4800);
  if (before <= 0) return 0;
  return 20 * std::log10(after / before);
}

}  // namespace

int main() {
  std::printf("DspChain\n");

  // ----------------------------------------------------------------- bands

  {
    const double gain = GainDbAt(1000, kBoostAt1k, 1.0);
    std::printf("  1 kHz through a +6 dB band: %+.3f dB\n", gain);
    Check(std::fabs(gain - 6.0) < 0.05,
          "a +6 dB band lifts its own centre frequency by 6 dB");
  }

  {
    const double gain = GainDbAt(100, kBoostAt1k, 1.0);
    std::printf("  100 Hz through the same band: %+.3f dB\n", gain);
    Check(std::fabs(gain) < 0.2, "a bell at 1 kHz leaves 100 Hz alone");
  }

  {
    // The level stage is what stops a boost from clipping, so it has to be
    // exact. 10^(-6/20) against a +6 dB band should land on nothing at all.
    const double gain = GainDbAt(1000, kBoostAt1k, 0.5011872336272722);
    std::printf("  with a -6 dB level: %+.3f dB\n", gain);
    Check(std::fabs(gain) < 0.05, "a -6 dB level cancels a +6 dB boost exactly");
  }

  {
    sound_engine::DspChain chain;
    Load(chain, kBoostAt1k, 1.0, kNoCrossfeed, kNoLimiter);
    chain.SetEnabled(false);

    const std::vector<float> input = Sine(1000, 4800);
    std::vector<float> output = input;
    chain.Process(output.data(), 4800, kChannels);

    bool identical = true;
    for (size_t i = 0; i < input.size(); ++i) {
      if (input[i] != output[i]) { identical = false; break; }
    }
    Check(identical, "a disabled chain passes the audio through untouched");
  }

  {
    sound_engine::DspChain chain;
    chain.SetProgram(kFlatBands, 10, 1.0, kNoCrossfeed, kNoLimiter,
                     /*bypass=*/true);
    chain.SetEnabled(true);

    const std::vector<float> input = Sine(1000, 4800);
    std::vector<float> output = input;
    chain.Process(output.data(), 4800, kChannels);

    bool identical = true;
    for (size_t i = 0; i < input.size(); ++i) {
      if (input[i] != output[i]) { identical = false; break; }
    }
    Check(identical, "a bypassed chain returns the samples bit for bit");
  }

  {
    // Both channels must come out the same: separate filter state per channel,
    // not one set of memory shared and smeared across them.
    sound_engine::DspChain chain;
    Load(chain, kBoostAt1k, 1.0, kNoCrossfeed, kNoLimiter);

    std::vector<float> output = Sine(1000, 24000);
    chain.Process(output.data(), 24000, kChannels);

    bool matched = true;
    for (size_t frame = 4800; frame < 24000; ++frame) {
      const float left = output[frame * kChannels];
      const float right = output[frame * kChannels + 1];
      if (std::fabs(left - right) > 1e-6f) { matched = false; break; }
    }
    Check(matched, "each channel is filtered with its own state");
  }

  // ------------------------------------------------------------- crossfeed

  {
    // The claim the whole crossfeed design rests on, and the one that would
    // quietly stop being true if this runner drifted from the Dart it mirrors.
    sound_engine::DspChain chain;
    Load(chain, kFlatBands, 1.0, kNaturalCrossfeed, kNoLimiter);

    const std::vector<float> input = Sine(200, 4800);
    std::vector<float> output = input;
    chain.Process(output.data(), 4800, kChannels);

    bool untouched = true;
    for (size_t i = 0; i < input.size(); ++i) {
      if (std::fabs(input[i] - output[i]) > 1e-6f) { untouched = false; break; }
    }
    Check(untouched, "a mono signal passes crossfeed unchanged");
  }

  {
    sound_engine::DspChain chain;
    Load(chain, kFlatBands, 1.0, kNaturalCrossfeed, kNoLimiter);

    std::vector<float> output = PannedSine(60, 24000);
    chain.Process(output.data(), 24000, kChannels);

    const double near_ear = Rms(output, 0, 4800);
    const double far_ear = Rms(output, 1, 4800);
    const double separation = 20 * std::log10(far_ear / near_ear);
    std::printf("  60 Hz panned hard left, far ear: %+.2f dB\n", separation);
    Check(std::fabs(separation + 4.5) < 0.5,
          "a hard-panned bass note reaches the other ear 4.5 dB down");
  }

  {
    sound_engine::DspChain chain;
    Load(chain, kFlatBands, 1.0, kNaturalCrossfeed, kNoLimiter);

    std::vector<float> output = PannedSine(10000, 24000);
    chain.Process(output.data(), 24000, kChannels);

    const double near_ear = Rms(output, 0, 4800);
    const double far_ear = Rms(output, 1, 4800);
    const double separation = 20 * std::log10(far_ear / near_ear);
    std::printf("  10 kHz panned hard left, far ear: %+.2f dB\n", separation);
    Check(separation < -30, "a head still shadows the top end");
  }

  {
    // Crossfeed is a statement about two ears, and five channels are not two.
    sound_engine::DspChain chain;
    Load(chain, kFlatBands, 1.0, kNaturalCrossfeed, kNoLimiter);

    std::vector<float> output(3000, 0.25f);
    const std::vector<float> input = output;
    chain.Process(output.data(), 1000, 3);

    bool untouched = true;
    for (size_t i = 0; i < input.size(); ++i) {
      if (std::fabs(input[i] - output[i]) > 1e-6f) { untouched = false; break; }
    }
    Check(untouched, "crossfeed leaves anything that isn't a stereo pair alone");
  }

  // --------------------------------------------------------------- limiter

  {
    sound_engine::DspChain chain;
    Load(chain, kBoostAt1k, 1.0, kNoCrossfeed, kLimiter);

    std::vector<float> output = LoudNoise(48000);
    chain.Process(output.data(), 48000, kChannels);

    float peak = 0;
    for (const float sample : output) peak = std::max(peak, std::fabs(sample));
    std::printf("  peak out of a deliberately overdriven chain: %.5f\n", peak);
    Check(peak <= 0.96605087898981334f + 1e-5f,
          "nothing gets past the ceiling, however hard it is pushed");
  }

  {
    sound_engine::DspChain chain;
    Load(chain, kFlatBands, 1.0, kNoCrossfeed, kLimiter);

    const std::vector<float> input = Sine(1000, 24000, 0.2);
    std::vector<float> output = input;
    chain.Process(output.data(), 24000, kChannels);

    bool untouched = true;
    for (size_t i = 0; i < input.size(); ++i) {
      if (std::fabs(input[i] - output[i]) > 1e-6f) { untouched = false; break; }
    }
    Check(untouched, "quiet material never meets the limiter at all");
  }

  std::printf(failures == 0 ? "All checks passed.\n" : "%d FAILED\n", failures);
  return failures == 0 ? 0 : 1;
}
