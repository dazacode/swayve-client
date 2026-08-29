#include "dsp_chain.h"

#include <algorithm>
#include <cmath>

namespace sound_engine {

namespace {

double At(const std::vector<double>& values, size_t index, double fallback) {
  return index < values.size() ? values[index] : fallback;
}

}  // namespace

void DspChain::SetProgram(const std::vector<double>& coefficients,
                          int band_count, double gain,
                          const std::vector<double>& crossfeed,
                          const std::vector<double>& limiter, bool bypass) {
  Program next;
  next.bypass = bypass;
  next.gain = gain;
  next.band_count = std::clamp(
      std::min(band_count,
               static_cast<int>(coefficients.size() / kCoefficientsPerBand)),
      0, kMaxBands);

  for (int index = 0; index < next.band_count * kCoefficientsPerBand; ++index) {
    next.coefficients[index] = coefficients[index];
  }

  next.crossfeed_pole = At(crossfeed, 0, 0);
  next.crossfeed_cross = At(crossfeed, 2, 0);
  next.limiter_ceiling = At(limiter, 0, 1);
  next.limiter_release = At(limiter, 1, 0);

  std::lock_guard<std::mutex> guard(mutex_);
  pending_ = next;
  has_pending_ = true;
}

void DspChain::Reset() {
  state_.fill(0.0);
  crossfeed_state_.fill(0.0);
  limiter_gain_ = 1.0;
}

void DspChain::AdoptPendingIfReady() {
  std::unique_lock<std::mutex> guard(mutex_, std::try_to_lock);
  if (!guard.owns_lock() || !has_pending_) return;
  active_ = pending_;
  has_pending_ = false;
}

double DspChain::Filter(int channel, double sample) {
  const int state_base = channel * kMaxBands * 2;
  for (int band = 0; band < active_.band_count; ++band) {
    const int c = band * kCoefficientsPerBand;

    const double b0 = active_.coefficients[c];
    const double b1 = active_.coefficients[c + 1];
    const double b2 = active_.coefficients[c + 2];
    const double a1 = active_.coefficients[c + 3];
    const double a2 = active_.coefficients[c + 4];

    if (b0 == 1.0 && b1 == 0.0 && b2 == 0.0 && a1 == 0.0 && a2 == 0.0) {
      continue;
    }

    const int s = state_base + band * 2;
    const double output = b0 * sample + state_[s];
    state_[s] = b1 * sample - a1 * output + state_[s + 1];
    state_[s + 1] = b2 * sample - a2 * output;
    sample = output;
  }
  return sample;
}

void DspChain::Process(float* samples, int frame_count, int channel_count) {
  AdoptPendingIfReady();

  if (samples != nullptr && level_metering_enabled_.load()) {
    ProcessLevels(samples, frame_count, channel_count);
  }

  if (!enabled_.load() || active_.bypass || samples == nullptr) return;
  const int channels = std::min(channel_count, kMaxChannels);
  if (channels <= 0 || frame_count <= 0) return;

  const bool crossfeed = channels == 2 && active_.crossfeed_cross != 0.0;
  const bool limit = active_.limiter_ceiling < 1.0;

  const double gain = active_.gain;
  const double keep = active_.crossfeed_pole;
  const double take = 1.0 - keep;
  const double blend = active_.crossfeed_cross;

  for (int frame = 0; frame < frame_count; ++frame) {
    const int base = frame * channel_count;

    double values[kMaxChannels];
    for (int channel = 0; channel < channels; ++channel) {
      values[channel] =
          Filter(channel, static_cast<double>(samples[base + channel]) * gain);
    }

    if (crossfeed) {
      crossfeed_state_[0] = take * values[0] + keep * crossfeed_state_[0];
      crossfeed_state_[1] = take * values[1] + keep * crossfeed_state_[1];
      const double blended =
          blend * (crossfeed_state_[1] - crossfeed_state_[0]);
      values[0] += blended;
      values[1] -= blended;
    }

    if (limit) {
      limiter_gain_ += (1.0 - limiter_gain_) * (1.0 - active_.limiter_release);
      double peak = 0;
      for (int channel = 0; channel < channels; ++channel) {
        peak = std::max(peak, std::abs(values[channel]));
      }
      if (peak * limiter_gain_ > active_.limiter_ceiling) {
        limiter_gain_ = active_.limiter_ceiling / peak;
      }
      for (int channel = 0; channel < channels; ++channel) {
        values[channel] *= limiter_gain_;
      }
    }

    for (int channel = 0; channel < channels; ++channel) {
      samples[base + channel] =
          static_cast<float>(std::clamp(values[channel], -1.0, 1.0));
    }
  }
}

// ------------------------------------------------------------- level meter
//
// Ported from windows/dsp_chain.cpp — see that file's own comments for the
// reasoning; nothing here differs.

void DspChain::SetLevelProgram(const std::vector<double>& coefficients,
                                int band_count) {
  LevelProgram next;
  next.band_count = std::clamp(
      std::min(band_count,
               static_cast<int>(coefficients.size() / kCoefficientsPerBand)),
      0, kMaxLevelBands);

  for (int index = 0; index < next.band_count * kCoefficientsPerBand; ++index) {
    next.coefficients[index] = coefficients[index];
  }

  std::lock_guard<std::mutex> guard(level_program_mutex_);
  level_pending_ = next;
  level_has_pending_ = true;
}

void DspChain::AdoptLevelPendingIfReady() {
  std::unique_lock<std::mutex> guard(level_program_mutex_, std::try_to_lock);
  if (!guard.owns_lock() || !level_has_pending_) return;
  level_active_ = level_pending_;
  level_has_pending_ = false;
}

double DspChain::FilterLevelBand(int band, double sample) {
  const int c = band * kCoefficientsPerBand;
  const double b0 = level_active_.coefficients[c];
  const double b1 = level_active_.coefficients[c + 1];
  const double b2 = level_active_.coefficients[c + 2];
  const double a1 = level_active_.coefficients[c + 3];
  const double a2 = level_active_.coefficients[c + 4];

  const int s = band * 2;
  const double output = b0 * sample + level_state_[s];
  level_state_[s] = b1 * sample - a1 * output + level_state_[s + 1];
  level_state_[s + 1] = b2 * sample - a2 * output;
  return output;
}

void DspChain::ProcessLevels(const float* samples, int frame_count,
                              int channel_count) {
  AdoptLevelPendingIfReady();
  if (channel_count <= 0 || frame_count <= 0) return;

  double peak = 0;
  std::array<double, kMaxLevelBands> sum_sq{};

  for (int frame = 0; frame < frame_count; ++frame) {
    const int base = frame * channel_count;
    double mono = 0;
    for (int channel = 0; channel < channel_count; ++channel) {
      mono += samples[base + channel];
    }
    mono /= channel_count;
    peak = std::max(peak, std::abs(mono));

    for (int band = 0; band < level_active_.band_count; ++band) {
      const double filtered = FilterLevelBand(band, mono);
      sum_sq[band] += filtered * filtered;
    }
  }

  LevelReading reading;
  reading.overall = peak;
  reading.band_count = level_active_.band_count;
  for (int band = 0; band < level_active_.band_count; ++band) {
    reading.bands[band] = std::sqrt(sum_sq[band] / frame_count);
  }

  std::unique_lock<std::mutex> guard(level_reading_mutex_, std::try_to_lock);
  if (!guard.owns_lock()) return;
  level_reading_ = reading;
}

DspChain::LevelReading DspChain::LatestLevels() {
  std::lock_guard<std::mutex> guard(level_reading_mutex_);
  return level_reading_;
}

}  // namespace sound_engine
