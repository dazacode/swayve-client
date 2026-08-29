#ifndef SOUND_ENGINE_LINUX_DSP_CHAIN_H_
#define SOUND_ENGINE_LINUX_DSP_CHAIN_H_

#include <array>
#include <atomic>
#include <mutex>
#include <vector>

namespace sound_engine {

// Runs the signal chain that Dart designed.
//
// Ported line-for-line from packages/sound_engine/windows/dsp_chain.h/.cpp,
// which is itself one of three identical runners — the others are
// `DspChain.swift` and `DspChain.kt` — all written against the reference in
// `test/dsp_chain_test.dart`. Nothing here designs anything, chooses anything
// or interprets anything: it receives a program of numbers and performs the
// same arithmetic in the same order as the others, at 64-bit precision. This
// file has no GStreamer or GLib dependency at all — see gst_dsp_probe.cc for
// where it meets the pipeline.
class DspChain {
 public:
  static constexpr int kMaxBands = 10;
  static constexpr int kMaxChannels = 8;
  static constexpr int kCoefficientsPerBand = 5;
  static constexpr int kMaxLevelBands = 8;

  struct Program {
    bool bypass = true;
    double gain = 1.0;
    int band_count = 0;
    std::array<double, kMaxBands * kCoefficientsPerBand> coefficients{};

    double crossfeed_pole = 0;
    double crossfeed_cross = 0;

    double limiter_ceiling = 1.0;
    double limiter_release = 0;
  };

  void SetProgram(const std::vector<double>& coefficients, int band_count,
                  double gain, const std::vector<double>& crossfeed,
                  const std::vector<double>& limiter, bool bypass);

  void SetEnabled(bool enabled) { enabled_.store(enabled); }
  bool IsEnabled() const { return enabled_.load(); }

  // Resets filter memory — on a seek or a track change, where carrying state
  // across a discontinuity would ring.
  void Reset();

  // Runs one buffer in place. Called from a GStreamer pad probe on the
  // streaming thread — see gst_dsp_probe.cc.
  void Process(float* samples, int frame_count, int channel_count);

  // Independent listening tap for the visualiser — see dsp_chain.cc. Ported
  // from windows/dsp_chain.h/.cpp along with everything above; ready for use,
  // but the plugin currently reports `supportsLevels: false` in `probe` until
  // this backend gets exercised through the app's own UI. Flipping that on
  // later needs no change here.
  void SetLevelProgram(const std::vector<double>& coefficients, int band_count);
  void SetLevelMeteringEnabled(bool enabled) { level_metering_enabled_.store(enabled); }

  struct LevelReading {
    double overall = 0;
    int band_count = 0;
    std::array<double, kMaxLevelBands> bands{};
  };
  LevelReading LatestLevels();

 private:
  std::atomic<bool> enabled_{false};
  std::atomic<bool> level_metering_enabled_{false};

  Program active_;
  Program pending_;
  bool has_pending_ = false;

  std::array<double, kMaxChannels * kMaxBands * 2> state_{};

  std::array<double, kMaxChannels> crossfeed_state_{};
  double limiter_gain_ = 1.0;

  std::mutex mutex_;

  void AdoptPendingIfReady();
  double Filter(int channel, double sample);

  struct LevelProgram {
    int band_count = 0;
    std::array<double, kMaxLevelBands * kCoefficientsPerBand> coefficients{};
  };
  LevelProgram level_active_;
  LevelProgram level_pending_;
  bool level_has_pending_ = false;
  std::mutex level_program_mutex_;

  std::array<double, kMaxLevelBands * 2> level_state_{};

  std::mutex level_reading_mutex_;
  LevelReading level_reading_;

  void AdoptLevelPendingIfReady();
  double FilterLevelBand(int band, double sample);
  void ProcessLevels(const float* samples, int frame_count, int channel_count);
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_LINUX_DSP_CHAIN_H_
