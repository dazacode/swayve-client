#include "equalizer_bank.h"

#include <algorithm>
#include <cmath>

namespace sound_engine {

void EqualizerBank::SetCoefficients(const std::vector<double>& coefficients,
                                    double preamp_db) {
  const int bands = std::min(
      static_cast<int>(coefficients.size() / kCoefficientsPerBand), kMaxBands);

  std::lock_guard<std::mutex> guard(mutex_);
  for (int index = 0; index < bands * kCoefficientsPerBand; ++index) {
    pending_[index] = coefficients[index];
  }
  pending_bands_ = bands;
  pending_preamp_ = std::pow(10.0, preamp_db / 20.0);
  has_pending_ = true;
}

void EqualizerBank::Reset() {
  // Only the audio thread reads this, and a stale zero is harmless, so no lock
  // is taken: one is not worth the risk of holding it while audio is running.
  state_.fill(0.0);
}

void EqualizerBank::AdoptPendingIfReady() {
  // try_lock, never lock: this runs on the audio thread.
  std::unique_lock<std::mutex> guard(mutex_, std::try_to_lock);
  if (!guard.owns_lock() || !has_pending_) return;

  for (int index = 0; index < pending_bands_ * kCoefficientsPerBand; ++index) {
    active_[index] = pending_[index];
  }
  active_bands_ = pending_bands_;
  active_preamp_ = pending_preamp_;
  has_pending_ = false;
}

void EqualizerBank::Process(float* samples, int frame_count,
                            int channel_count) {
  AdoptPendingIfReady();

  if (!enabled_.load() || active_bands_ == 0 || samples == nullptr) return;
  const int channels = std::min(channel_count, kMaxChannels);
  if (channels <= 0) return;

  const double preamp = active_preamp_;
  const int bands = active_bands_;

  for (int frame = 0; frame < frame_count; ++frame) {
    for (int channel = 0; channel < channels; ++channel) {
      const int index = frame * channel_count + channel;
      double sample = static_cast<double>(samples[index]) * preamp;

      const int state_base = channel * kMaxBands * 2;
      for (int band = 0; band < bands; ++band) {
        const int c = band * kCoefficientsPerBand;
        const int s = state_base + band * 2;

        const double b0 = active_[c];
        const double b1 = active_[c + 1];
        const double b2 = active_[c + 2];
        const double a1 = active_[c + 3];
        const double a2 = active_[c + 4];

        const double output = b0 * sample + state_[s];
        state_[s] = b1 * sample - a1 * output + state_[s + 1];
        state_[s + 1] = b2 * sample - a2 * output;
        sample = output;
      }

      // The headroom in front of the filters is meant to make this
      // unnecessary, but a clipped sample sounds far worse than a limited one,
      // so the last line of defence is cheap and stays in.
      samples[index] = static_cast<float>(std::clamp(sample, -1.0, 1.0));
    }
  }
}

}  // namespace sound_engine
