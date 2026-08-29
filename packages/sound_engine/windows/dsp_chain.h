#ifndef SOUND_ENGINE_DSP_CHAIN_H_
#define SOUND_ENGINE_DSP_CHAIN_H_

#include <array>
#include <atomic>
#include <mutex>
#include <vector>

namespace sound_engine {

// Runs the signal chain that Dart designed.
//
// One of three identical runners — the others are `DspChain.swift` and
// `DspChain.kt` — and the reference all three are written against is
// `_Reference` in `test/dsp_chain_test.dart`, which is executable and tested.
// Nothing here designs anything, chooses anything or interprets anything: it
// receives a program of numbers and performs the same arithmetic in the same
// order as the other two, at 64-bit precision. That is the whole reason the PC
// and the phone cannot sound different.
//
// Four stages: level, ten biquads per channel, crossfeed across the pair, and a
// linked safety limiter. When the program says it is bypassed, the buffer is
// returned untouched — not multiplied by one, untouched, which is the only
// version of that claim worth making.
//
// Process() runs on the audio thread. It never allocates, never blocks, and
// never waits on the lock: if the platform thread happens to be writing a new
// program at that exact moment the swap simply happens on the next quantum a
// few milliseconds later, which nobody can hear. Waiting would risk a dropout,
// which everybody can.
//
// A second, independent tap lives here too: the level meter. It is a small
// bank of band-pass biquads, designed in Dart exactly like the equaliser's own
// bands (see `lib/core/audio/level_meter.dart`), run over the signal as it
// arrives — before this chain's own gain, EQ, crossfeed or limiter touch it —
// so a listener with the equaliser switched off keeps the visualiser. It is
// deliberately not folded into `Program`/`active_`: that struct is gated on
// `enabled_`/`bypass`, and the level meter must not be.
class DspChain {
 public:
  static constexpr int kMaxBands = 10;
  static constexpr int kMaxChannels = 8;
  static constexpr int kCoefficientsPerBand = 5;
  static constexpr int kMaxLevelBands = 8;

  // One designed program, exactly as it arrives over the channel.
  struct Program {
    bool bypass = true;
    double gain = 1.0;
    int band_count = 0;
    std::array<double, kMaxBands * kCoefficientsPerBand> coefficients{};

    // pole, direct, cross. `direct` is unused by the runtime — see the
    // simplification in Process() — and kept because it is what makes the
    // arithmetic legible next to the Dart it came from.
    double crossfeed_pole = 0;
    double crossfeed_cross = 0;

    double limiter_ceiling = 1.0;
    double limiter_release = 0;
  };

  // Hands over a new program. Called from the platform thread.
  void SetProgram(const std::vector<double>& coefficients, int band_count,
                  double gain, const std::vector<double>& crossfeed,
                  const std::vector<double>& limiter, bool bypass);

  void SetEnabled(bool enabled) { enabled_.store(enabled); }
  bool IsEnabled() const { return enabled_.load(); }

  // Whether anything is actually listening on `sound_levels` right now — set
  // by the plugin from its event channel's own listen/cancel, so the audio
  // thread does zero metering work while the visualiser is closed rather than
  // running continuously for the life of playback.
  void SetLevelMeteringEnabled(bool enabled) { level_metering_enabled_.store(enabled); }

  // Resets filter memory — on a seek or a track change, where carrying state
  // across a discontinuity would ring.
  void Reset();

  // Runs one quantum in place.
  //
  // AudioGraph hands over interleaved float, so channels are strided rather
  // than contiguous and each one carries its own filter state.
  void Process(float* samples, int frame_count, int channel_count);

  // Hands over a new level-meter filter bank. Called from the platform
  // thread, same shape as SetProgram.
  void SetLevelProgram(const std::vector<double>& coefficients, int band_count);

  // One reading. Safe to call from any thread — see the definition for why
  // this one small struct is locked rather than built from atomics.
  struct LevelReading {
    double overall = 0;
    int band_count = 0;
    std::array<double, kMaxLevelBands> bands{};
  };
  LevelReading LatestLevels();

 private:
  std::atomic<bool> enabled_{false};
  std::atomic<bool> level_metering_enabled_{false};

  // Live program, touched only by the audio thread.
  Program active_;

  // Waiting to be picked up.
  Program pending_;
  bool has_pending_ = false;

  // Two samples of memory per band, per channel.
  std::array<double, kMaxChannels * kMaxBands * 2> state_{};

  // One lowpass per channel for the crossfeed, and one linked limiter gain.
  std::array<double, kMaxChannels> crossfeed_state_{};
  double limiter_gain_ = 1.0;

  std::mutex mutex_;

  void AdoptPendingIfReady();

  // The biquad cascade for one sample of one channel.
  double Filter(int channel, double sample);

  // --- Level meter. See the class doc comment for why this is separate from
  // everything above.
  struct LevelProgram {
    int band_count = 0;
    std::array<double, kMaxLevelBands * kCoefficientsPerBand> coefficients{};
  };
  LevelProgram level_active_;
  LevelProgram level_pending_;
  bool level_has_pending_ = false;
  std::mutex level_program_mutex_;

  // One sample of memory per band — mono, unlike the equaliser's per-channel
  // state, because the level meter watches a downmix rather than shaping the
  // stereo image.
  std::array<double, kMaxLevelBands * 2> level_state_{};

  std::mutex level_reading_mutex_;
  LevelReading level_reading_;

  void AdoptLevelPendingIfReady();
  double FilterLevelBand(int band, double sample);
  void ProcessLevels(const float* samples, int frame_count, int channel_count);
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_DSP_CHAIN_H_
