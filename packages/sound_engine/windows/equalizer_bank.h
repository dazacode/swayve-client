#ifndef SOUND_ENGINE_EQUALIZER_BANK_H_
#define SOUND_ENGINE_EQUALIZER_BANK_H_

#include <array>
#include <atomic>
#include <mutex>
#include <vector>

namespace sound_engine {

// Runs the equaliser coefficients that Dart designed.
//
// The twin of FilterBank.swift, and deliberately so: both receive the same five
// numbers per band and run the same direct-form II transposed loop, so the PC
// and the iPhone cannot sound different. Neither of them designs anything.
//
// The process method runs on the audio thread. It never allocates, never
// blocks, and never waits on the lock — if the main thread happens to be
// writing new coefficients at that exact moment, the swap simply happens on the
// next quantum a few milliseconds later, which nobody can hear. Waiting would
// risk a dropout, which everybody can.
class EqualizerBank {
 public:
  static constexpr int kMaxBands = 10;
  static constexpr int kMaxChannels = 8;
  static constexpr int kCoefficientsPerBand = 5;

  // Hands over a new set of filters. Called from the platform thread.
  void SetCoefficients(const std::vector<double>& coefficients,
                       double preamp_db);

  void SetEnabled(bool enabled) { enabled_.store(enabled); }
  bool IsEnabled() const { return enabled_.load(); }

  // Resets filter memory — on a seek or a track change, where carrying state
  // across a discontinuity would ring.
  void Reset();

  // Filters one quantum in place.
  //
  // AudioGraph hands over interleaved float, so channels are strided rather
  // than contiguous and each one carries its own filter state.
  void Process(float* samples, int frame_count, int channel_count);

 private:
  std::atomic<bool> enabled_{false};

  // Live coefficients, touched only by the audio thread.
  std::array<double, kMaxBands * kCoefficientsPerBand> active_{};
  int active_bands_ = 0;
  double active_preamp_ = 1.0;

  // Waiting to be picked up.
  std::array<double, kMaxBands * kCoefficientsPerBand> pending_{};
  int pending_bands_ = 0;
  double pending_preamp_ = 1.0;
  bool has_pending_ = false;

  // Two samples of memory per band, per channel.
  std::array<double, kMaxChannels * kMaxBands * 2> state_{};

  std::mutex mutex_;

  void AdoptPendingIfReady();
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_EQUALIZER_BANK_H_
