#include "gst_player.h"

#include <algorithm>
#include <cstring>

namespace sound_engine {

namespace {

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

bool IsNullOrMissing(FlValue* value) {
  return value == nullptr || fl_value_get_type(value) == FL_VALUE_TYPE_NULL;
}

// A path with a space in it can arrive with the space literal rather than
// percent-encoded, depending on how far upstream the URI was built — see the
// identical helper and comment in
// packages/sound_engine/windows/audio_graph_player.cpp. Music folders are
// full of them either way.
std::string EncodeSpaces(const std::string& uri) {
  std::string result;
  result.reserve(uri.size());
  for (const char character : uri) {
    if (character == ' ') {
      result += "%20";
    } else {
      result += character;
    }
  }
  return result;
}

}  // namespace

// ------------------------------------------------------------------ lifetime

std::shared_ptr<GstPlayer> GstPlayer::Create(std::string id,
                                             FlBinaryMessenger* messenger,
                                             DspChain* chain) {
  auto player = std::shared_ptr<GstPlayer>(new GstPlayer(std::move(id), chain));
  player->Attach(messenger);

  player->playbin_ = gst_element_factory_make("playbin", nullptr);
  player->BuildFilterBin();
  gst_object_ref_sink(player->dsp_bin_);
  g_object_set(player->playbin_, "audio-filter", player->dsp_bin_, "volume",
              player->volume_, nullptr);

  GstBus* bus = gst_element_get_bus(player->playbin_);
  player->bus_watch_id_ = gst_bus_add_watch(bus, OnBusMessage, player.get());
  gst_object_unref(bus);

  return player;
}

GstPlayer::GstPlayer(std::string id, DspChain* chain)
    : id_(std::move(id)), chain_(chain) {}

GstPlayer::~GstPlayer() { Dispose(); }

void GstPlayer::Attach(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();

  const std::string method_name = "com.ryanheise.just_audio.methods." + id_;
  channel_ = fl_method_channel_new(messenger, method_name.c_str(),
                                   FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel_, HandleMethodCall, this,
                                            nullptr);

  const std::string events_name = "com.ryanheise.just_audio.events." + id_;
  event_channel_ = fl_event_channel_new(messenger, events_name.c_str(),
                                        FL_METHOD_CODEC(codec));
  fl_event_channel_set_stream_handlers(event_channel_, OnEventsListen,
                                       OnEventsCancel, this, nullptr);

  const std::string data_name = "com.ryanheise.just_audio.data." + id_;
  data_channel_ = fl_event_channel_new(messenger, data_name.c_str(),
                                       FL_METHOD_CODEC(codec));
  fl_event_channel_set_stream_handlers(data_channel_, OnDataListen,
                                       OnDataCancel, this, nullptr);
}

void GstPlayer::BuildFilterBin() {
  dsp_bin_ = gst_bin_new("swayve_dsp_bin");
  GstElement* convert_in = gst_element_factory_make("audioconvert", nullptr);
  GstElement* caps_filter = gst_element_factory_make("capsfilter", nullptr);
  GstElement* convert_out = gst_element_factory_make("audioconvert", nullptr);

  // Forcing interleaved F32LE gives DspChain::Process exactly the layout
  // AudioGraphPlayer::ProcessQuantum already assumes on Windows — see
  // dsp_chain.cc, which is otherwise a line-for-line port.
  GstCaps* caps = gst_caps_new_simple("audio/x-raw", "format", G_TYPE_STRING,
                                      "F32LE", "layout", G_TYPE_STRING,
                                      "interleaved", nullptr);
  g_object_set(caps_filter, "caps", caps, nullptr);
  gst_caps_unref(caps);

  gst_bin_add_many(GST_BIN(dsp_bin_), convert_in, caps_filter, convert_out,
                   nullptr);
  gst_element_link_many(convert_in, caps_filter, convert_out, nullptr);

  GstPad* sink_pad = gst_element_get_static_pad(convert_in, "sink");
  GstPad* src_pad = gst_element_get_static_pad(convert_out, "src");
  gst_element_add_pad(dsp_bin_, gst_ghost_pad_new("sink", sink_pad));
  gst_element_add_pad(dsp_bin_, gst_ghost_pad_new("src", src_pad));
  gst_object_unref(sink_pad);
  gst_object_unref(src_pad);

  // This is the whole seam: one pad, downstream of the format-forcing
  // capsfilter, probed for both the negotiated format (OnFilterEvent) and
  // every buffer that crosses it (OnFilterBuffer) — the GStreamer analogue of
  // ProcessQuantum's AudioFrameOutputNode callback on Windows.
  GstPad* probe_pad = gst_element_get_static_pad(caps_filter, "src");
  gst_pad_add_probe(probe_pad, GST_PAD_PROBE_TYPE_BUFFER, OnFilterBuffer, this,
                    nullptr);
  gst_pad_add_probe(probe_pad,
                    static_cast<GstPadProbeType>(GST_PAD_PROBE_TYPE_EVENT_DOWNSTREAM),
                    OnFilterEvent, this, nullptr);
  gst_object_unref(probe_pad);
}

void GstPlayer::Dispose() {
  if (disposed_) return;
  disposed_ = true;

  std::lock_guard<std::mutex> guard(mutex_);
  if (bus_watch_id_ != 0) {
    g_source_remove(bus_watch_id_);
    bus_watch_id_ = 0;
  }
  if (playbin_ != nullptr) {
    gst_element_set_state(playbin_, GST_STATE_NULL);
    gst_object_unref(playbin_);
    playbin_ = nullptr;
  }
  if (dsp_bin_ != nullptr) {
    // playbin owns a ref of its own on "audio-filter"; this drops the one
    // Create() sank onto the floating reference gst_bin_new() returned.
    gst_object_unref(dsp_bin_);
    dsp_bin_ = nullptr;
  }
  if (channel_ != nullptr) {
    fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr,
                                              nullptr);
    g_object_unref(channel_);
    channel_ = nullptr;
  }
  if (event_channel_ != nullptr) {
    g_object_unref(event_channel_);
    event_channel_ = nullptr;
  }
  if (data_channel_ != nullptr) {
    g_object_unref(data_channel_);
    data_channel_ = nullptr;
  }
  events_listening_ = false;
  data_listening_ = false;
}

// ---------------------------------------------------------------- playback

void GstPlayer::Load(size_t index, int64_t position_us) {
  if (index >= queue_.size() || playbin_ == nullptr) return;

  gst_element_set_state(playbin_, GST_STATE_READY);

  current_index_ = index;
  loading_ = true;
  reached_end_ = false;
  track_ended_ = false;
  track_failed_ = false;
  awaiting_preroll_ = true;
  pending_seek_us_ = position_us > 0 ? position_us : -1;

  // Filter memory belongs to the track that filled it; carrying it across a
  // discontinuity is how a click gets into the first buffer of a new song —
  // matches OpenAsync's chain_->Reset() on Windows exactly.
  chain_->Reset();

  const std::string uri = EncodeSpaces(queue_[index]);
  g_object_set(playbin_, "uri", uri.c_str(), nullptr);
  gst_element_set_state(playbin_, GST_STATE_PAUSED);
}

void GstPlayer::Play() {
  playing_ = true;
  if (playbin_ == nullptr) return;
  gst_element_set_state(playbin_, GST_STATE_PLAYING);
}

void GstPlayer::Pause() {
  playing_ = false;
  if (playbin_ == nullptr) return;
  gst_element_set_state(playbin_, GST_STATE_PAUSED);
}

void GstPlayer::SeekToPosition(int64_t position_us) {
  if (playbin_ == nullptr) return;
  gst_element_seek(
      playbin_, speed_, GST_FORMAT_TIME,
      static_cast<GstSeekFlags>(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
      GST_SEEK_TYPE_SET, position_us * 1000, GST_SEEK_TYPE_NONE, -1);
}

void GstPlayer::ApplySpeedLocked() {
  if (playbin_ == nullptr) return;
  gint64 position_ns = 0;
  if (!gst_element_query_position(playbin_, GST_FORMAT_TIME, &position_ns)) {
    return;
  }
  gst_element_seek(
      playbin_, speed_, GST_FORMAT_TIME,
      static_cast<GstSeekFlags>(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
      GST_SEEK_TYPE_SET, position_ns, GST_SEEK_TYPE_NONE, -1);
}

void GstPlayer::Tick() {
  if (disposed_) return;

  std::lock_guard<std::mutex> guard(mutex_);

  if (track_ended_ || track_failed_) {
    const bool failed = track_failed_;
    track_ended_ = false;
    track_failed_ = false;

    if (loop_mode_ == 1 && !failed) {
      // Repeat one: the same track again, from the top.
      SeekToPosition(0);
      chain_->Reset();
    } else if (current_index_ + 1 < queue_.size()) {
      Load(current_index_ + 1, 0);
      if (playing_) gst_element_set_state(playbin_, GST_STATE_PLAYING);
    } else if (loop_mode_ == 2 && !queue_.empty()) {
      Load(0, 0);
      if (playing_) gst_element_set_state(playbin_, GST_STATE_PLAYING);
    } else {
      // The end of the queue, with nowhere to go — or a track that failed to
      // load with nothing queued after it.
      playing_ = false;
      reached_end_ = true;
      if (playbin_ != nullptr) gst_element_set_state(playbin_, GST_STATE_PAUSED);
    }
  }

  BroadcastPlaybackEvent();
  BroadcastDataEvent();
}

// ------------------------------------------------------------------ events

int GstPlayer::ProcessingStateLocked() const {
  if (disposed_ || queue_.empty()) return 0;  // idle
  if (loading_) return 1;                     // loading
  if (reached_end_) return 4;                 // completed
  return 3;                                   // ready
}

int64_t GstPlayer::PositionMicroseconds() const {
  if (playbin_ == nullptr) return 0;
  gint64 position_ns = 0;
  if (!gst_element_query_position(playbin_, GST_FORMAT_TIME, &position_ns)) {
    return 0;
  }
  return position_ns / 1000;
}

int64_t GstPlayer::DurationMicroseconds() const {
  if (playbin_ == nullptr) return 0;
  gint64 duration_ns = 0;
  if (!gst_element_query_duration(playbin_, GST_FORMAT_TIME, &duration_ns) ||
      duration_ns < 0) {
    return 0;
  }
  return duration_ns / 1000;
}

void GstPlayer::BroadcastPlaybackEvent() {
  if (!events_listening_ || event_channel_ == nullptr) return;

  const int64_t now_ms = g_get_real_time() / 1000;
  const int64_t duration = DurationMicroseconds();

  g_autoptr(FlValue) map = fl_value_new_map();
  fl_value_set_string_take(map, "processingState",
                           fl_value_new_int(ProcessingStateLocked()));
  fl_value_set_string_take(map, "updatePosition",
                           fl_value_new_int(PositionMicroseconds()));
  fl_value_set_string_take(map, "updateTime", fl_value_new_int(now_ms));
  fl_value_set_string_take(map, "bufferedPosition", fl_value_new_int(duration));
  fl_value_set_string_take(map, "duration", fl_value_new_int(duration));
  fl_value_set_string_take(
      map, "currentIndex", fl_value_new_int(static_cast<int64_t>(current_index_)));
  fl_event_channel_send(event_channel_, map, nullptr, nullptr);
}

void GstPlayer::BroadcastDataEvent() {
  if (!data_listening_ || data_channel_ == nullptr) return;

  g_autoptr(FlValue) map = fl_value_new_map();
  fl_value_set_string_take(map, "playing", fl_value_new_bool(playing_));
  fl_value_set_string_take(map, "volume", fl_value_new_float(volume_));
  fl_value_set_string_take(map, "speed", fl_value_new_float(speed_));
  fl_value_set_string_take(map, "loopMode", fl_value_new_int(loop_mode_));
  fl_value_set_string_take(map, "shuffleMode", fl_value_new_int(shuffle_mode_));
  fl_event_channel_send(data_channel_, map, nullptr, nullptr);
}

// ------------------------------------------------------------------ sources

void GstPlayer::CollectUris(FlValue* source, std::vector<std::string>* out) {
  if (source == nullptr || fl_value_get_type(source) != FL_VALUE_TYPE_MAP) {
    return;
  }

  FlValue* type_value = fl_value_lookup_string(source, "type");
  if (type_value == nullptr ||
      fl_value_get_type(type_value) != FL_VALUE_TYPE_STRING) {
    return;
  }
  const std::string type = fl_value_get_string(type_value);

  if (type == "concatenating") {
    FlValue* children = fl_value_lookup_string(source, "children");
    if (children != nullptr && fl_value_get_type(children) == FL_VALUE_TYPE_LIST) {
      const size_t length = fl_value_get_length(children);
      for (size_t index = 0; index < length; ++index) {
        CollectUris(fl_value_get_list_value(children, index), out);
      }
    }
    return;
  }

  if (type == "clipping") {
    FlValue* child = fl_value_lookup_string(source, "child");
    if (child != nullptr) CollectUris(child, out);
    return;
  }

  FlValue* uri_value = fl_value_lookup_string(source, "uri");
  if (uri_value != nullptr && fl_value_get_type(uri_value) == FL_VALUE_TYPE_STRING) {
    out->push_back(fl_value_get_string(uri_value));
  }
}

// ------------------------------------------------------------------ methods

void GstPlayer::HandleMethodCall(FlMethodChannel*, FlMethodCall* method_call,
                                 gpointer user_data) {
  static_cast<GstPlayer*>(user_data)->HandleMethodCallImpl(method_call);
}

void GstPlayer::HandleMethodCallImpl(FlMethodCall* method_call) {
  const std::string method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);
  const bool has_map = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP;

  if (disposed_) {
    g_autoptr(FlValue) empty = fl_value_new_map();
    fl_method_call_respond_success(method_call, empty, nullptr);
    return;
  }

  if (method == "dispose") {
    Dispose();
    g_autoptr(FlValue) empty = fl_value_new_map();
    fl_method_call_respond_success(method_call, empty, nullptr);
    return;
  }

  bool is_load = false;

  {
    std::lock_guard<std::mutex> guard(mutex_);

    if (method == "load" && has_map) {
      FlValue* source = fl_value_lookup_string(args, "audioSource");
      if (source == nullptr) {
        fl_method_call_respond_error(method_call, "load_error",
                                     "audioSource missing", nullptr, nullptr);
        return;
      }

      queue_.clear();
      CollectUris(source, &queue_);

      int64_t initial_position = 0;
      FlValue* pos_value = fl_value_lookup_string(args, "initialPosition");
      if (!IsNullOrMissing(pos_value)) initial_position = AsInt64(pos_value, 0);

      size_t initial_index = 0;
      FlValue* idx_value = fl_value_lookup_string(args, "initialIndex");
      if (!IsNullOrMissing(idx_value)) {
        const int64_t idx = AsInt64(idx_value, 0);
        if (idx >= 0) initial_index = static_cast<size_t>(idx);
      }

      is_load = true;
      Load(initial_index, initial_position);
    } else if (method == "play") {
      Play();
    } else if (method == "pause") {
      Pause();
    } else if (method == "setVolume" && has_map) {
      FlValue* value = fl_value_lookup_string(args, "volume");
      if (value != nullptr) {
        volume_ = AsDouble(value, volume_);
        if (playbin_ != nullptr) g_object_set(playbin_, "volume", volume_, nullptr);
      }
    } else if (method == "setSpeed" && has_map) {
      FlValue* value = fl_value_lookup_string(args, "speed");
      if (value != nullptr) {
        speed_ = AsDouble(value, speed_);
        ApplySpeedLocked();
      }
    } else if (method == "crossfadeTo" && has_map) {
      // Not part of just_audio's own protocol, same as Windows/Android — see
      // the class comment for why this is a plain track change rather than a
      // real overlap for now.
      FlValue* idx_value = fl_value_lookup_string(args, "index");
      if (!IsNullOrMissing(idx_value)) {
        const int64_t target = AsInt64(idx_value, -1);
        if (target >= 0 && static_cast<size_t>(target) < queue_.size()) {
          FlValue* pos_value = fl_value_lookup_string(args, "position");
          const int64_t position =
              IsNullOrMissing(pos_value) ? 0 : AsInt64(pos_value, 0);
          Load(static_cast<size_t>(target), position);
          if (playing_) gst_element_set_state(playbin_, GST_STATE_PLAYING);
        }
      }
    } else if (method == "setLoopMode" && has_map) {
      FlValue* value = fl_value_lookup_string(args, "loopMode");
      if (value != nullptr) loop_mode_ = static_cast<int>(AsInt64(value, loop_mode_));
    } else if (method == "setShuffleMode" && has_map) {
      FlValue* value = fl_value_lookup_string(args, "shuffleMode");
      if (value != nullptr) {
        // Recorded but not acted on: this app owns its running order in
        // Dart, matching Windows/Android exactly.
        shuffle_mode_ = static_cast<int>(AsInt64(value, shuffle_mode_));
      }
    } else if (method == "seek" && has_map) {
      int64_t position = 0;
      FlValue* pos_value = fl_value_lookup_string(args, "position");
      if (!IsNullOrMissing(pos_value)) position = AsInt64(pos_value, 0);

      bool changed_track = false;
      FlValue* idx_value = fl_value_lookup_string(args, "index");
      if (!IsNullOrMissing(idx_value)) {
        const int64_t idx = AsInt64(idx_value, static_cast<int64_t>(current_index_));
        if (idx >= 0 && static_cast<size_t>(idx) != current_index_ &&
            static_cast<size_t>(idx) < queue_.size()) {
          Load(static_cast<size_t>(idx), position);
          if (playing_) gst_element_set_state(playbin_, GST_STATE_PLAYING);
          changed_track = true;
        }
      }
      if (!changed_track) SeekToPosition(position);
    } else if (method == "concatenatingInsertAll" && has_map) {
      FlValue* children = fl_value_lookup_string(args, "children");
      FlValue* index_value = fl_value_lookup_string(args, "index");
      if (children != nullptr && fl_value_get_type(children) == FL_VALUE_TYPE_LIST &&
          index_value != nullptr) {
        std::vector<std::string> added;
        const size_t length = fl_value_get_length(children);
        for (size_t i = 0; i < length; ++i) {
          CollectUris(fl_value_get_list_value(children, i), &added);
        }
        const size_t at = std::min(
            static_cast<size_t>(std::max<int64_t>(0, AsInt64(index_value, 0))),
            queue_.size());
        queue_.insert(queue_.begin() + at, added.begin(), added.end());
      }
    } else if (method == "concatenatingRemoveRange" && has_map) {
      FlValue* start_value = fl_value_lookup_string(args, "startIndex");
      FlValue* end_value = fl_value_lookup_string(args, "endIndex");
      if (start_value != nullptr && end_value != nullptr) {
        const size_t from = std::min(
            static_cast<size_t>(std::max<int64_t>(0, AsInt64(start_value, 0))),
            queue_.size());
        const size_t to = std::min(
            static_cast<size_t>(std::max<int64_t>(0, AsInt64(end_value, 0))),
            queue_.size());
        if (to > from) queue_.erase(queue_.begin() + from, queue_.begin() + to);
      }
    } else if (method == "concatenatingMove" && has_map) {
      FlValue* from_value = fl_value_lookup_string(args, "currentIndex");
      FlValue* to_value = fl_value_lookup_string(args, "newIndex");
      if (from_value != nullptr && to_value != nullptr) {
        const int64_t from = AsInt64(from_value, -1);
        const int64_t to = AsInt64(to_value, -1);
        if (from >= 0 && to >= 0 && static_cast<size_t>(from) < queue_.size() &&
            static_cast<size_t>(to) < queue_.size()) {
          const std::string moved = queue_[static_cast<size_t>(from)];
          queue_.erase(queue_.begin() + from);
          queue_.insert(queue_.begin() + to, moved);
        }
      }
    }

    // Everything not handled above — pitch, skip-silence, the live-streaming
    // knobs, the Android effect calls — is accepted and ignored, exactly as
    // Windows/Android do: returning an error would make just_audio log
    // failures for features this platform was never going to have.
    BroadcastPlaybackEvent();
    BroadcastDataEvent();
  }

  if (is_load) {
    // load answers with a null duration on purpose: the file is still
    // prerolling, and just_audio takes the real duration from the playback
    // events that follow rather than from this reply — same as Windows.
    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "duration", fl_value_new_null());
    fl_method_call_respond_success(method_call, result, nullptr);
  } else {
    g_autoptr(FlValue) empty = fl_value_new_map();
    fl_method_call_respond_success(method_call, empty, nullptr);
  }
}

FlMethodErrorResponse* GstPlayer::OnEventsListen(FlEventChannel*, FlValue*,
                                                 gpointer user_data) {
  static_cast<GstPlayer*>(user_data)->events_listening_ = true;
  return nullptr;
}

FlMethodErrorResponse* GstPlayer::OnEventsCancel(FlEventChannel*, FlValue*,
                                                 gpointer user_data) {
  static_cast<GstPlayer*>(user_data)->events_listening_ = false;
  return nullptr;
}

FlMethodErrorResponse* GstPlayer::OnDataListen(FlEventChannel*, FlValue*,
                                               gpointer user_data) {
  static_cast<GstPlayer*>(user_data)->data_listening_ = true;
  return nullptr;
}

FlMethodErrorResponse* GstPlayer::OnDataCancel(FlEventChannel*, FlValue*,
                                               gpointer user_data) {
  static_cast<GstPlayer*>(user_data)->data_listening_ = false;
  return nullptr;
}

// --------------------------------------------------------------------- bus

gboolean GstPlayer::OnBusMessage(GstBus*, GstMessage* message,
                                 gpointer user_data) {
  auto* player = static_cast<GstPlayer*>(user_data);
  std::lock_guard<std::mutex> guard(player->mutex_);
  if (player->disposed_) return G_SOURCE_CONTINUE;

  switch (GST_MESSAGE_TYPE(message)) {
    case GST_MESSAGE_EOS:
      player->track_ended_ = true;
      break;

    case GST_MESSAGE_ERROR: {
      GError* error = nullptr;
      gchar* debug = nullptr;
      gst_message_parse_error(message, &error, &debug);
      g_warning("sound_engine: playback error for player %s: %s",
               player->id_.c_str(), error != nullptr ? error->message : "?");
      if (error != nullptr) g_error_free(error);
      g_free(debug);
      player->loading_ = false;
      player->track_failed_ = true;
      break;
    }

    case GST_MESSAGE_ASYNC_DONE:
      // playbin's own state changes are async, so there is no single call
      // that both loads a URI and lands on a position the way WinRT's
      // awaited OpenAsync could — this is the seam that plays the same role.
      if (player->awaiting_preroll_) {
        player->awaiting_preroll_ = false;
        player->loading_ = false;
        if (player->pending_seek_us_ >= 0) {
          const int64_t seek_us = player->pending_seek_us_;
          player->pending_seek_us_ = -1;
          player->SeekToPosition(seek_us);
        }
        if (player->playing_ && player->playbin_ != nullptr) {
          gst_element_set_state(player->playbin_, GST_STATE_PLAYING);
        }
      }
      break;

    default:
      break;
  }
  return G_SOURCE_CONTINUE;
}

// ----------------------------------------------------------------- filters

GstPadProbeReturn GstPlayer::OnFilterBuffer(GstPad*, GstPadProbeInfo* info,
                                            gpointer user_data) {
  auto* player = static_cast<GstPlayer*>(user_data);
  GstBuffer* buffer = GST_PAD_PROBE_INFO_BUFFER(info);
  if (buffer == nullptr) return GST_PAD_PROBE_OK;

  buffer = gst_buffer_make_writable(buffer);
  GST_PAD_PROBE_INFO_DATA(info) = buffer;

  GstMapInfo map;
  if (!gst_buffer_map(buffer, &map, GST_MAP_READWRITE)) return GST_PAD_PROBE_OK;

  const int channels = std::max(player->channel_count_.load(), 1);
  const int frame_count = static_cast<int>(map.size / sizeof(float)) / channels;
  player->chain_->Process(reinterpret_cast<float*>(map.data), frame_count,
                          channels);

  gst_buffer_unmap(buffer, &map);
  return GST_PAD_PROBE_OK;
}

GstPadProbeReturn GstPlayer::OnFilterEvent(GstPad*, GstPadProbeInfo* info,
                                           gpointer user_data) {
  auto* player = static_cast<GstPlayer*>(user_data);
  GstEvent* event = GST_PAD_PROBE_INFO_EVENT(info);
  if (event == nullptr || GST_EVENT_TYPE(event) != GST_EVENT_CAPS) {
    return GST_PAD_PROBE_OK;
  }

  GstCaps* caps = nullptr;
  gst_event_parse_caps(event, &caps);
  if (caps != nullptr && gst_caps_get_size(caps) > 0) {
    const GstStructure* structure = gst_caps_get_structure(caps, 0);
    gint rate = 0;
    gint channels = 0;
    if (gst_structure_get_int(structure, "rate", &rate)) {
      player->sample_rate_.store(static_cast<double>(rate));
    }
    if (gst_structure_get_int(structure, "channels", &channels) && channels > 0) {
      player->channel_count_.store(channels);
    }
  }
  return GST_PAD_PROBE_OK;
}

}  // namespace sound_engine
