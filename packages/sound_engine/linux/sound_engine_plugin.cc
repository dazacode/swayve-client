#include "include/sound_engine/sound_engine_plugin.h"

#include <gst/gst.h>

#include <algorithm>
#include <memory>
#include <string>
#include <vector>

#include "audio_output.h"
#include "dsp_chain.h"
#include "gst_player.h"

namespace sound_engine {

namespace {

constexpr char kSoundChannel[] = "dev.seanmusic.music_sync/sound";
constexpr char kRouteChannel[] = "dev.seanmusic.music_sync/sound_route";
constexpr char kPlayerChannel[] = "com.ryanheise.just_audio.methods";
constexpr guint kTickIntervalMs = 250;

int64_t AsInt64(FlValue* value, int64_t fallback) {
  if (value == nullptr) return fallback;
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_INT:
      return fl_value_get_int(value);
    case FL_VALUE_TYPE_FLOAT:
      return static_cast<int64_t>(fl_value_get_float(value));
    default:
      return fallback;
  }
}

double AsDouble(FlValue* value, double fallback) {
  if (value == nullptr) return fallback;
  switch (fl_value_get_type(value)) {
    case FL_VALUE_TYPE_FLOAT:
      return fl_value_get_float(value);
    case FL_VALUE_TYPE_INT:
      return static_cast<double>(fl_value_get_int(value));
    default:
      return fallback;
  }
}

// Reads one of the chain program's runs of doubles. Dart sends these as
// Float64List, which arrives as FL_VALUE_TYPE_FLOAT_LIST; the generic-list
// branch is not dead defensiveness — see the identical comment on Windows'
// own Doubles() helper in sound_engine_plugin.cpp.
std::vector<double> DoublesFromValue(FlValue* value) {
  std::vector<double> result;
  if (value == nullptr) return result;

  if (fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT_LIST) {
    const double* data = fl_value_get_float_list(value);
    const size_t length = fl_value_get_length(value);
    result.assign(data, data + length);
    return result;
  }

  if (fl_value_get_type(value) == FL_VALUE_TYPE_LIST) {
    const size_t length = fl_value_get_length(value);
    result.reserve(length);
    for (size_t index = 0; index < length; ++index) {
      FlValue* item = fl_value_get_list_value(value, index);
      if (item == nullptr) continue;
      if (fl_value_get_type(item) == FL_VALUE_TYPE_FLOAT) {
        result.push_back(fl_value_get_float(item));
      } else if (fl_value_get_type(item) == FL_VALUE_TYPE_INT) {
        result.push_back(static_cast<double>(fl_value_get_int(item)));
      }
    }
  }
  return result;
}

std::vector<double> Doubles(FlValue* map, const char* key) {
  if (map == nullptr) return {};
  return DoublesFromValue(fl_value_lookup_string(map, key));
}

FlValue* RouteToValue(const OutputDevice& device, double sample_rate) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "type", fl_value_new_string(device.type_hint.c_str()));
  fl_value_set_string_take(map, "name", fl_value_new_string(device.name.c_str()));
  const double rate = sample_rate > 0 ? sample_rate : device.sample_rate;
  fl_value_set_string_take(map, "sampleRate",
                           rate > 0 ? fl_value_new_float(rate) : fl_value_new_null());
  return map;
}

}  // namespace

// The whole plugin, in one object: the shared DspChain every player filters
// through (see gst_player.cc's GstPlayer::Create), the players themselves,
// the sound/route channels, and the 250ms tick shared by every player —
// structurally the same shape as Windows' SoundEnginePlugin, just dispatched
// entirely on GLib's default main loop rather than split across a platform
// thread, a background thread and an audio thread the way WinRT forced.
//
// Deliberately never destructed: it is allocated once, in
// sound_engine_plugin_register_with_registrar(), and lives for the process —
// there is no clean unregister hook in the Linux embedder any more than
// there is a point in the app's lifetime before process exit where "the
// plugin goes away" is a meaningful event. The same is effectively true on
// Windows: the registrar owns the plugin for exactly as long as the window
// does.
class SoundEnginePluginImpl {
 public:
  void Register(FlPluginRegistrar* registrar) {
    messenger_ = fl_plugin_registrar_get_messenger(registrar);

    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();

    sound_channel_ =
        fl_method_channel_new(messenger_, kSoundChannel, FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(sound_channel_, HandleSoundCall,
                                              this, nullptr);

    player_channel_ =
        fl_method_channel_new(messenger_, kPlayerChannel, FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(player_channel_, HandlePlayerCall,
                                              this, nullptr);

    route_channel_ =
        fl_event_channel_new(messenger_, kRouteChannel, FL_METHOD_CODEC(codec));
    fl_event_channel_set_stream_handlers(route_channel_, OnRouteListen,
                                         OnRouteCancel, this, nullptr);

    g_timeout_add(kTickIntervalMs, TickTimeout, this);
  }

 private:
  double EngineSampleRate() const {
    for (const auto& player : players_) {
      const double rate = player->SampleRate();
      if (rate > 0) return rate;
    }
    return 0;
  }

  void EmitCurrentRoute() {
    if (!route_listening_ || route_channel_ == nullptr) return;
    const OutputDevice device = CurrentOutputDevice();
    if (!device.valid) return;
    g_autoptr(FlValue) value = RouteToValue(device, EngineSampleRate());
    fl_event_channel_send(route_channel_, value, nullptr, nullptr);
  }

  void StartWatching() {
    watcher_.Start([this](const OutputDevice&) { EmitCurrentRoute(); });
  }

  void StopWatching() { watcher_.Stop(); }

  // ---------------------------------------------------------- sound channel

  static void HandleSoundCall(FlMethodChannel*, FlMethodCall* method_call,
                              gpointer user_data) {
    static_cast<SoundEnginePluginImpl*>(user_data)->HandleSoundCallImpl(
        method_call);
  }

  void HandleSoundCallImpl(FlMethodCall* method_call) {
    const std::string method = fl_method_call_get_name(method_call);
    FlValue* args = fl_method_call_get_args(method_call);
    const bool has_map =
        args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP;

    if (method == "probe") {
      const OutputDevice device = CurrentOutputDevice();
      const double engine_rate = EngineSampleRate();
      const double rate = engine_rate > 0 ? engine_rate : device.sample_rate;

      g_autoptr(FlValue) result = fl_value_new_map();
      fl_value_set_string_take(result, "available", fl_value_new_bool(true));
      fl_value_set_string_take(result, "engine",
                               fl_value_new_string("GStreamer playbin"));
      fl_value_set_string_take(result, "maxBands",
                               fl_value_new_int(DspChain::kMaxBands));
      // This platform decodes through a pipeline it owns outright — like
      // Windows and Android — so every stage of the chain runs here rather
      // than only the parts an operating system's own effect happens to
      // offer.
      fl_value_set_string_take(result, "runsChain", fl_value_new_bool(true));
      fl_value_set_string_take(result, "precisionBits", fl_value_new_int(64));
      fl_value_set_string_take(
          result, "sampleRate",
          rate > 0 ? fl_value_new_float(rate) : fl_value_new_null());
      // The level-meter tap is ported (see dsp_chain.h/.cc) and SetLevelProgram
      // below is real, but nothing here yet emits it over a `sound_levels`
      // event channel — this platform isn't exercised through the app's own
      // UI yet. Reported false rather than true-with-no-events, so the app
      // never shows a visualiser entry point that would sit there silent.
      fl_value_set_string_take(result, "supportsLevels", fl_value_new_bool(false));
      fl_value_set_string_take(result, "maxLevelBands", fl_value_new_int(0));
      fl_method_call_respond_success(method_call, result, nullptr);
      return;
    }

    if (method == "setEnabled") {
      bool enabled = false;
      if (has_map) {
        FlValue* value = fl_value_lookup_string(args, "enabled");
        if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL) {
          enabled = fl_value_get_bool(value);
        }
      }
      chain_.SetEnabled(enabled);
      fl_method_call_respond_success(method_call, nullptr, nullptr);
      return;
    }

    if (method == "setChain" && has_map) {
      const std::vector<double> coefficients = Doubles(args, "coefficients");
      if (coefficients.empty()) {
        fl_method_call_respond_error(method_call, "bad_arguments",
                                     "setChain needs coefficients", nullptr,
                                     nullptr);
        return;
      }

      int band_count = 0;
      FlValue* band_value = fl_value_lookup_string(args, "bandCount");
      if (band_value != nullptr) band_count = static_cast<int>(AsInt64(band_value, 0));

      double gain = 1;
      FlValue* gain_value = fl_value_lookup_string(args, "gain");
      if (gain_value != nullptr) gain = AsDouble(gain_value, 1.0);

      bool bypass = false;
      FlValue* bypass_value = fl_value_lookup_string(args, "bypass");
      if (bypass_value != nullptr &&
          fl_value_get_type(bypass_value) == FL_VALUE_TYPE_BOOL) {
        bypass = fl_value_get_bool(bypass_value);
      }

      chain_.SetProgram(coefficients, band_count, gain, Doubles(args, "crossfeed"),
                        Doubles(args, "limiter"), bypass);
      fl_method_call_respond_success(method_call, nullptr, nullptr);
      return;
    }

    if (method == "setLevelMeter" && has_map) {
      // Accepted and applied even though `probe` currently says
      // supportsLevels: false — see that branch's comment. Nothing calls
      // this yet, since the Dart side never sends it without the capability
      // flag, but the native half is ready for when a `sound_levels` event
      // channel is wired up here.
      const std::vector<double> coefficients = Doubles(args, "coefficients");
      int band_count = 0;
      FlValue* band_value = fl_value_lookup_string(args, "bandCount");
      if (band_value != nullptr) band_count = static_cast<int>(AsInt64(band_value, 0));
      chain_.SetLevelProgram(coefficients, band_count);
      fl_method_call_respond_success(method_call, nullptr, nullptr);
      return;
    }

    if (method == "matchSampleRate") {
      // Unlike Windows' shared mixer, GStreamer's autoaudiosink negotiates a
      // rate with the device directly, but this app has no exclusive-mode
      // equivalent to request one over the other users of the device with —
      // reporting the real rate beats pretending to have set it, same as
      // Windows.
      const double engine_rate = EngineSampleRate();
      const OutputDevice device = CurrentOutputDevice();
      const double rate = engine_rate > 0 ? engine_rate : device.sample_rate;
      if (rate > 0) {
        g_autoptr(FlValue) result = fl_value_new_float(rate);
        fl_method_call_respond_success(method_call, result, nullptr);
      } else {
        fl_method_call_respond_success(method_call, nullptr, nullptr);
      }
      return;
    }

    if (method == "currentRoute") {
      const OutputDevice device = CurrentOutputDevice();
      if (!device.valid) {
        fl_method_call_respond_success(method_call, nullptr, nullptr);
        return;
      }
      g_autoptr(FlValue) result = RouteToValue(device, EngineSampleRate());
      fl_method_call_respond_success(method_call, result, nullptr);
      return;
    }

    fl_method_call_respond_not_implemented(method_call, nullptr);
  }

  // --------------------------------------------------------- player channel

  static void HandlePlayerCall(FlMethodChannel*, FlMethodCall* method_call,
                               gpointer user_data) {
    static_cast<SoundEnginePluginImpl*>(user_data)->HandlePlayerCallImpl(
        method_call);
  }

  void HandlePlayerCallImpl(FlMethodCall* method_call) {
    const std::string method = fl_method_call_get_name(method_call);
    FlValue* args = fl_method_call_get_args(method_call);
    const bool has_map =
        args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP;

    if (method == "init" && has_map) {
      FlValue* id_value = fl_value_lookup_string(args, "id");
      if (id_value == nullptr || fl_value_get_type(id_value) != FL_VALUE_TYPE_STRING) {
        fl_method_call_respond_error(method_call, "init_error", "id missing",
                                     nullptr, nullptr);
        return;
      }
      const std::string id = fl_value_get_string(id_value);

      const auto existing =
          std::find_if(players_.begin(), players_.end(),
                      [&](const auto& player) { return player->id() == id; });
      if (existing != players_.end()) {
        fl_method_call_respond_error(method_call, "error",
                                     "Platform player already exists", nullptr,
                                     nullptr);
        return;
      }

      players_.push_back(GstPlayer::Create(id, messenger_, &chain_));
      fl_method_call_respond_success(method_call, nullptr, nullptr);
      return;
    }

    if (method == "disposePlayer" && has_map) {
      FlValue* id_value = fl_value_lookup_string(args, "id");
      if (id_value != nullptr && fl_value_get_type(id_value) == FL_VALUE_TYPE_STRING) {
        const std::string id = fl_value_get_string(id_value);
        const auto found =
            std::find_if(players_.begin(), players_.end(),
                        [&](const auto& player) { return player->id() == id; });
        if (found != players_.end()) {
          (*found)->Dispose();
          players_.erase(found);
        }
      }
      g_autoptr(FlValue) empty = fl_value_new_map();
      fl_method_call_respond_success(method_call, empty, nullptr);
      return;
    }

    if (method == "disposeAllPlayers") {
      for (auto& player : players_) player->Dispose();
      players_.clear();
      g_autoptr(FlValue) empty = fl_value_new_map();
      fl_method_call_respond_success(method_call, empty, nullptr);
      return;
    }

    fl_method_call_respond_not_implemented(method_call, nullptr);
  }

  // ---------------------------------------------------------- route stream

  static FlMethodErrorResponse* OnRouteListen(FlEventChannel*, FlValue*,
                                              gpointer user_data) {
    auto* plugin = static_cast<SoundEnginePluginImpl*>(user_data);
    plugin->route_listening_ = true;
    plugin->EmitCurrentRoute();
    plugin->StartWatching();
    return nullptr;
  }

  static FlMethodErrorResponse* OnRouteCancel(FlEventChannel*, FlValue*,
                                              gpointer user_data) {
    auto* plugin = static_cast<SoundEnginePluginImpl*>(user_data);
    plugin->StopWatching();
    plugin->route_listening_ = false;
    return nullptr;
  }

  // ------------------------------------------------------------------ tick

  static gboolean TickTimeout(gpointer user_data) {
    auto* plugin = static_cast<SoundEnginePluginImpl*>(user_data);
    for (auto& player : plugin->players_) player->Tick();
    return G_SOURCE_CONTINUE;
  }

  FlBinaryMessenger* messenger_ = nullptr;
  FlMethodChannel* sound_channel_ = nullptr;
  FlMethodChannel* player_channel_ = nullptr;
  FlEventChannel* route_channel_ = nullptr;
  bool route_listening_ = false;

  DspChain chain_;
  std::vector<std::shared_ptr<GstPlayer>> players_;
  OutputDeviceWatcher watcher_;
};

}  // namespace sound_engine

void sound_engine_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  static gsize gst_initialized = 0;
  if (g_once_init_enter(&gst_initialized)) {
    gst_init(nullptr, nullptr);
    g_once_init_leave(&gst_initialized, 1);
  }

  // See SoundEnginePluginImpl's class comment for why this is deliberately
  // never deleted.
  auto* plugin = new sound_engine::SoundEnginePluginImpl();
  plugin->Register(registrar);
}
