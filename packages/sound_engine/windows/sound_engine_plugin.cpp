#include "sound_engine_plugin.h"

#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace sound_engine {

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr char kSoundChannel[] = "dev.seanmusic.music_sync/sound";
constexpr char kRouteChannel[] = "dev.seanmusic.music_sync/sound_route";
constexpr char kLevelsChannel[] = "dev.seanmusic.music_sync/sound_levels";
constexpr char kPlayerChannel[] = "com.ryanheise.just_audio.methods";

// Posted when Core Audio reports a change, purely to get from its thread onto
// the platform thread.
constexpr UINT kRouteChangedMessage = WM_APP + 0x51;

// Drives queue advancement and position reporting. just_audio interpolates
// position between events from `updateTime`, so this only has to be often
// enough to notice a track ending, not often enough to animate a seek bar.
constexpr UINT_PTR kTickTimerId = 0x51;
constexpr UINT kTickIntervalMs = 250;

// Drives level-meter events, at roughly video-frame rate — fast enough that a
// visualiser reads as reacting live, not polling. Only running while
// `sound_levels` is actually listened to, unlike the tick timer above, which
// is why this is a second timer rather than folded into that one.
constexpr UINT_PTR kLevelsTimerId = 0x52;
constexpr UINT kLevelsIntervalMs = 33;

const EncodableValue* ValueOrNull(const EncodableMap& map, const char* key) {
  const auto it = map.find(EncodableValue(key));
  return it == map.end() ? nullptr : &(it->second);
}

// Reads one of the chain program's runs of doubles.
//
// Dart sends these as `Float64List`, which the standard codec delivers as a
// `std::vector<double>` in one block. The generic-list branch is not dead
// defensiveness: a list literal of doubles crosses as a boxed list, and a
// program that arrived that way and was silently dropped would leave the
// equaliser sitting flat with no error anywhere to explain it.
std::vector<double> Doubles(const EncodableMap& map, const char* key) {
  const EncodableValue* value = ValueOrNull(map, key);
  if (value == nullptr) return {};

  if (const auto* doubles = std::get_if<std::vector<double>>(value)) {
    return *doubles;
  }

  std::vector<double> result;
  if (const auto* list = std::get_if<EncodableList>(value)) {
    result.reserve(list->size());
    for (const auto& entry : *list) {
      if (const auto* number = std::get_if<double>(&entry)) {
        result.push_back(*number);
      }
    }
  }
  return result;
}

EncodableValue RouteToValue(const OutputDevice& device, double sample_rate) {
  return EncodableValue(EncodableMap{
      {EncodableValue("type"), EncodableValue(device.type_hint)},
      {EncodableValue("name"), EncodableValue(device.name)},
      {EncodableValue("sampleRate"),
       EncodableValue(sample_rate > 0 ? sample_rate : device.sample_rate)},
  });
}

}  // namespace

void SoundEnginePlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto plugin = std::make_unique<SoundEnginePlugin>();
  SoundEnginePlugin* raw = plugin.get();
  raw->registrar_ = registrar;

  // Anything arriving here has already crossed onto the platform thread, which
  // is the only place a Flutter channel may be touched.
  raw->window_proc_id_ = registrar->RegisterTopLevelWindowProcDelegate(
      [raw](HWND hwnd, UINT message, WPARAM wparam,
            LPARAM) -> std::optional<LRESULT> {
        // Every message carries the window this delegate is attached to, which
        // is the only reliable way to learn it: the view's own HWND belongs to
        // a different top-level window, and a timer set on that one is
        // delivered to a window proc nobody is watching.
        if (raw->window_.load() != hwnd) raw->AdoptWindow(hwnd);

        if (message == kRouteChangedMessage) {
          raw->EmitCurrentRoute();
          return 0;
        }
        if (message == WM_TIMER && wparam == kTickTimerId) {
          raw->TickPlayers();
          return 0;
        }
        if (message == WM_TIMER && wparam == kLevelsTimerId) {
          raw->EmitLevels();
          return 0;
        }
        return std::nullopt;
      });

  auto sound_channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      registrar->messenger(), kSoundChannel,
      &flutter::StandardMethodCodec::GetInstance());
  sound_channel->SetMethodCallHandler([raw](const auto& call, auto result) {
    raw->HandleSoundCall(call, std::move(result));
  });

  auto player_channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      registrar->messenger(), kPlayerChannel,
      &flutter::StandardMethodCodec::GetInstance());
  player_channel->SetMethodCallHandler([raw](const auto& call, auto result) {
    raw->HandlePlayerCall(call, std::move(result));
  });

  auto route_channel = std::make_unique<flutter::EventChannel<EncodableValue>>(
      registrar->messenger(), kRouteChannel,
      &flutter::StandardMethodCodec::GetInstance());
  route_channel->SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
          [raw](const EncodableValue*,
                std::unique_ptr<flutter::EventSink<EncodableValue>>&& events)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            raw->route_sink_ = std::move(events);
            raw->EmitCurrentRoute();
            raw->StartWatching();
            return nullptr;
          },
          [raw](const EncodableValue*)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            raw->StopWatching();
            raw->route_sink_.reset();
            return nullptr;
          }));

  auto levels_channel = std::make_unique<flutter::EventChannel<EncodableValue>>(
      registrar->messenger(), kLevelsChannel,
      &flutter::StandardMethodCodec::GetInstance());
  levels_channel->SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
          [raw](const EncodableValue*,
                std::unique_ptr<flutter::EventSink<EncodableValue>>&& events)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            raw->levels_sink_ = std::move(events);
            raw->chain_.SetLevelMeteringEnabled(true);
            raw->StartLevelsTimer();
            return nullptr;
          },
          [raw](const EncodableValue*)
              -> std::unique_ptr<flutter::StreamHandlerError<EncodableValue>> {
            raw->StopLevelsTimer();
            raw->chain_.SetLevelMeteringEnabled(false);
            raw->levels_sink_.reset();
            return nullptr;
          }));

  registrar->AddPlugin(std::move(plugin));
}

SoundEnginePlugin::SoundEnginePlugin() = default;

SoundEnginePlugin::~SoundEnginePlugin() {
  StopWatching();
  for (auto& player : players_) player->Dispose();
  players_.clear();
  const HWND window = window_.load();
  if (timer_running_ && window != nullptr) {
    ::KillTimer(window, kTickTimerId);
  }
  if (levels_timer_running_ && window != nullptr) {
    ::KillTimer(window, kLevelsTimerId);
  }
  if (registrar_ != nullptr && window_proc_id_ != -1) {
    registrar_->UnregisterTopLevelWindowProcDelegate(window_proc_id_);
  }
}

void SoundEnginePlugin::AdoptWindow(HWND window) {
  const HWND previous = window_.exchange(window);
  if (previous != nullptr && timer_running_) {
    ::KillTimer(previous, kTickTimerId);
    timer_running_ = false;
  }
  if (previous != nullptr && levels_timer_running_) {
    ::KillTimer(previous, kLevelsTimerId);
    levels_timer_running_ = false;
  }
  if (!players_.empty()) StartTimer();
  if (levels_sink_) StartLevelsTimer();
}

void SoundEnginePlugin::StartTimer() {
  const HWND window = window_.load();
  if (timer_running_ || window == nullptr) return;
  ::SetTimer(window, kTickTimerId, kTickIntervalMs, nullptr);
  timer_running_ = true;
}

void SoundEnginePlugin::StartLevelsTimer() {
  const HWND window = window_.load();
  if (levels_timer_running_ || window == nullptr) return;
  ::SetTimer(window, kLevelsTimerId, kLevelsIntervalMs, nullptr);
  levels_timer_running_ = true;
}

void SoundEnginePlugin::StopLevelsTimer() {
  const HWND window = window_.load();
  if (!levels_timer_running_) return;
  if (window != nullptr) ::KillTimer(window, kLevelsTimerId);
  levels_timer_running_ = false;
}

void SoundEnginePlugin::EmitLevels() {
  if (!levels_sink_) return;
  const DspChain::LevelReading reading = chain_.LatestLevels();

  EncodableList bands;
  bands.reserve(reading.band_count);
  for (int band = 0; band < reading.band_count; ++band) {
    bands.push_back(EncodableValue(reading.bands[band]));
  }

  levels_sink_->Success(EncodableValue(EncodableMap{
      {EncodableValue("overall"), EncodableValue(reading.overall)},
      {EncodableValue("bands"), EncodableValue(bands)},
  }));
}

void SoundEnginePlugin::StartWatching() {
  StopWatching();
  watcher_ = std::make_unique<OutputDeviceWatcher>();

  watcher_->Start([this](const OutputDevice&) {
    // Deliberately drops the device and only rings the bell: by the time the
    // platform thread picks the message up, the current device is what matters,
    // so it re-reads it there and nothing crosses threads.
    const HWND window = window_.load();
    if (window != nullptr) ::PostMessage(window, kRouteChangedMessage, 0, 0);
  });
}

void SoundEnginePlugin::StopWatching() { watcher_.reset(); }

void SoundEnginePlugin::EmitCurrentRoute() {
  if (!route_sink_) return;
  const OutputDevice device = CurrentOutputDevice();
  if (!device.valid) return;
  route_sink_->Success(RouteToValue(device, EngineSampleRate()));
}

void SoundEnginePlugin::TickPlayers() {
  for (auto& player : players_) player->Tick();
}

bool SoundEnginePlugin::RawSignalPath() const {
  // Any player that has actually built a graph answers for all of them: they
  // all ask the same endpoint for the same thing. Before the first one exists
  // there is no graph and therefore no honest answer, so this says no.
  for (const auto& player : players_) {
    if (player->SampleRate() > 0) return player->IsRawSignalPath();
  }
  return false;
}

double SoundEnginePlugin::EngineSampleRate() const {
  for (const auto& player : players_) {
    const double rate = player->SampleRate();
    if (rate > 0) return rate;
  }
  return 0;
}

// ------------------------------------------------------------ sound channel

void SoundEnginePlugin::HandleSoundCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();
  const auto* args = std::get_if<EncodableMap>(call.arguments());

  if (method == "probe") {
    const OutputDevice device = CurrentOutputDevice();
    const double engine_rate = EngineSampleRate();
    result->Success(EncodableValue(EncodableMap{
        {EncodableValue("available"), EncodableValue(true)},
        // The name carries whether Windows granted the raw render path, because
        // that is the difference between the filters designed here being the
        // last thing to touch the audio and the sound card's own enhancements
        // getting a turn afterwards. Reported rather than assumed: plenty of
        // endpoints have no raw path, and the graph falls back to the ordinary
        // one rather than refusing to play.
        {EncodableValue("engine"),
         EncodableValue(RawSignalPath() ? "Windows AudioGraph, raw signal path"
                                        : "Windows AudioGraph")},
        {EncodableValue("maxBands"), EncodableValue(DspChain::kMaxBands)},
        // This platform decodes into a graph it owns outright, so every stage
        // of the chain runs here rather than only the ones an operating
        // system's own effect happens to offer.
        {EncodableValue("runsChain"), EncodableValue(true)},
        {EncodableValue("precisionBits"), EncodableValue(64)},
        {EncodableValue("sampleRate"),
         EncodableValue(engine_rate > 0 ? engine_rate : device.sample_rate)},
        {EncodableValue("supportsLevels"), EncodableValue(true)},
        {EncodableValue("maxLevelBands"),
         EncodableValue(DspChain::kMaxLevelBands)},
    }));
    return;
  }

  if (method == "setEnabled") {
    bool enabled = false;
    if (args != nullptr) {
      if (const auto* value = std::get_if<bool>(ValueOrNull(*args, "enabled"))) {
        enabled = *value;
      }
    }
    chain_.SetEnabled(enabled);
    result->Success();
    return;
  }

  if (method == "setChain" && args != nullptr) {
    const std::vector<double> coefficients = Doubles(*args, "coefficients");
    if (coefficients.empty()) {
      result->Error("bad_arguments", "setChain needs coefficients");
      return;
    }

    int band_count = 0;
    if (const auto* value = std::get_if<int32_t>(ValueOrNull(*args, "bandCount"))) {
      band_count = *value;
    }

    double gain = 1;
    if (const auto* value = std::get_if<double>(ValueOrNull(*args, "gain"))) {
      gain = *value;
    }

    bool bypass = false;
    if (const auto* value = std::get_if<bool>(ValueOrNull(*args, "bypass"))) {
      bypass = *value;
    }

    chain_.SetProgram(coefficients, band_count, gain, Doubles(*args, "crossfeed"),
                      Doubles(*args, "limiter"), bypass);
    result->Success();
    return;
  }

  if (method == "setLevelMeter" && args != nullptr) {
    const std::vector<double> coefficients = Doubles(*args, "coefficients");
    int band_count = 0;
    if (const auto* value = std::get_if<int32_t>(ValueOrNull(*args, "bandCount"))) {
      band_count = *value;
    }
    chain_.SetLevelProgram(coefficients, band_count);
    result->Success();
    return;
  }

  if (method == "matchSampleRate") {
    // The shared mixer owns the rate on Windows; an application can only take
    // it over with exclusive mode, which silences everything else on the
    // machine. Reporting the real rate beats pretending to have set it.
    const double engine_rate = EngineSampleRate();
    const OutputDevice device = CurrentOutputDevice();
    const double rate = engine_rate > 0 ? engine_rate : device.sample_rate;
    result->Success(rate > 0 ? EncodableValue(rate) : EncodableValue());
    return;
  }

  if (method == "currentRoute") {
    const OutputDevice device = CurrentOutputDevice();
    result->Success(device.valid ? RouteToValue(device, EngineSampleRate())
                                 : EncodableValue());
    return;
  }

  result->NotImplemented();
}

// ----------------------------------------------------------- player channel

void SoundEnginePlugin::HandlePlayerCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();
  const auto* args = std::get_if<EncodableMap>(call.arguments());

  if (method == "init" && args != nullptr) {
    const auto* id = std::get_if<std::string>(ValueOrNull(*args, "id"));
    if (id == nullptr) {
      result->Error("init_error", "id missing");
      return;
    }

    const auto existing = std::find_if(
        players_.begin(), players_.end(),
        [&](const auto& player) { return player->id() == *id; });
    if (existing != players_.end()) {
      result->Error("error", "Platform player already exists");
      return;
    }

    players_.push_back(AudioGraphPlayer::Create(
        *id, registrar_->messenger(), &chain_));

    StartTimer();

    result->Success();
    return;
  }

  if (method == "disposePlayer" && args != nullptr) {
    const auto* id = std::get_if<std::string>(ValueOrNull(*args, "id"));
    if (id != nullptr) {
      const auto found = std::find_if(
          players_.begin(), players_.end(),
          [&](const auto& player) { return player->id() == *id; });
      if (found != players_.end()) {
        (*found)->Dispose();
        players_.erase(found);
      }
    }
    result->Success(EncodableValue(EncodableMap()));
    return;
  }

  if (method == "disposeAllPlayers") {
    for (auto& player : players_) player->Dispose();
    players_.clear();
    result->Success(EncodableValue(EncodableMap()));
    return;
  }

  result->NotImplemented();
}

}  // namespace sound_engine
