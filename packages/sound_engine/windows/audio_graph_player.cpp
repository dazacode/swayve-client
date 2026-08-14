#include "audio_graph_player.h"

#include <flutter/event_stream_handler_functions.h>
#include <windows.h>

#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Media.MediaProperties.h>
#include <winrt/Windows.Media.Render.h>
#include <winrt/Windows.Media.h>

#include <algorithm>
#include <chrono>
#include <cstring>

// The interop interface that hands out the bytes behind an AudioFrame.
// Declared here rather than pulled from a header, which is what Microsoft's own
// AudioGraph samples do too.
struct __declspec(uuid("5b0d3235-4dba-4d44-865e-8f1d0e4fd04d")) __declspec(novtable)
    IMemoryBufferByteAccess : ::IUnknown {
  virtual HRESULT __stdcall GetBuffer(uint8_t** value, uint32_t* capacity) = 0;
};

namespace sound_engine {

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

using namespace winrt::Windows::Foundation;
using namespace winrt::Windows::Media::Audio;
using winrt::Windows::Media::AudioBuffer;
using winrt::Windows::Media::AudioBufferAccessMode;
using winrt::Windows::Media::AudioFrame;
using winrt::Windows::Media::Core::MediaSource;
using winrt::Windows::Media::AudioProcessing;
using winrt::Windows::Media::Render::AudioRenderCategory;

const EncodableValue* ValueOrNull(const EncodableMap& map, const char* key) {
  const auto it = map.find(EncodableValue(key));
  return it == map.end() ? nullptr : &(it->second);
}

std::wstring ToWide(const std::string& value) {
  if (value.empty()) return {};
  const int length = ::MultiByteToWideChar(
      CP_UTF8, 0, value.data(), static_cast<int>(value.length()), nullptr, 0);
  std::wstring result(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, value.data(),
                        static_cast<int>(value.length()), result.data(), length);
  return result;
}

// A path with a space in it arrives as a literal space and has to be escaped
// before WinRT will accept it as a URI. Music folders are full of them.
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

constexpr int64_t kTicksPerMicrosecond = 10;

int64_t ToMicroseconds(const TimeSpan& span) {
  return span.count() / kTicksPerMicrosecond;
}

TimeSpan FromMicroseconds(int64_t microseconds) {
  return TimeSpan(microseconds * kTicksPerMicrosecond);
}

// Collects the URIs out of a just_audio source description.
//
// Only what this app actually sends is understood: a progressive source, or a
// concatenation of them. Anything else is skipped rather than guessed at, so an
// unsupported source shows up as a missing track instead of silent nonsense.
void CollectUris(const EncodableMap& source, std::vector<std::string>* out) {
  const auto* type = std::get_if<std::string>(ValueOrNull(source, "type"));
  if (type == nullptr) return;

  if (*type == "concatenating") {
    if (const auto* children =
            std::get_if<EncodableList>(ValueOrNull(source, "children"))) {
      for (const auto& child : *children) {
        if (const auto* map = std::get_if<EncodableMap>(&child)) {
          CollectUris(*map, out);
        }
      }
    }
    return;
  }

  if (*type == "clipping") {
    if (const auto* child =
            std::get_if<EncodableMap>(ValueOrNull(source, "child"))) {
      CollectUris(*child, out);
    }
    return;
  }

  if (const auto* uri = std::get_if<std::string>(ValueOrNull(source, "uri"))) {
    out->push_back(*uri);
  }
}

}  // namespace

// ------------------------------------------------------------------ lifetime

std::shared_ptr<AudioGraphPlayer> AudioGraphPlayer::Create(
    std::string id, flutter::BinaryMessenger* messenger,
    DspChain* chain) {
  // Not make_shared: the constructor is private, and this class must be owned
  // by a shared_ptr so a background load can keep it alive to its end.
  auto player = std::shared_ptr<AudioGraphPlayer>(
      new AudioGraphPlayer(std::move(id), chain));
  player->Attach(messenger);
  return player;
}

AudioGraphPlayer::AudioGraphPlayer(std::string id, DspChain* chain)
    : id_(std::move(id)), chain_(chain) {}

void AudioGraphPlayer::Attach(flutter::BinaryMessenger* messenger) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "com.ryanheise.just_audio.methods." + id_,
      &flutter::StandardMethodCodec::GetInstance());

  std::weak_ptr<AudioGraphPlayer> weak = weak_from_this();
  channel_->SetMethodCallHandler([weak](const auto& call, auto result) {
    if (auto self = weak.lock()) {
      self->HandleMethodCall(call, std::move(result));
    } else {
      result->Success(EncodableValue(EncodableMap()));
    }
  });

  const auto make_sink_channel =
      [&](const std::string& name,
          std::shared_ptr<flutter::EventSink<EncodableValue>>* target) {
        auto channel = std::make_unique<flutter::EventChannel<EncodableValue>>(
            messenger, name, &flutter::StandardMethodCodec::GetInstance());
        channel->SetStreamHandler(
            std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
                [target](const EncodableValue*, auto&& events)
                    -> std::unique_ptr<
                        flutter::StreamHandlerError<EncodableValue>> {
                  *target = std::shared_ptr<flutter::EventSink<EncodableValue>>(
                      events.release());
                  return nullptr;
                },
                [target](const EncodableValue*)
                    -> std::unique_ptr<
                        flutter::StreamHandlerError<EncodableValue>> {
                  target->reset();
                  return nullptr;
                }));
        return channel;
      };

  event_channel_ = make_sink_channel(
      "com.ryanheise.just_audio.events." + id_, &event_sink_);
  data_channel_ =
      make_sink_channel("com.ryanheise.just_audio.data." + id_, &data_sink_);
}

AudioGraphPlayer::~AudioGraphPlayer() { Dispose(); }

void AudioGraphPlayer::Dispose() {
  if (disposed_.exchange(true)) return;

  std::lock_guard<std::mutex> guard(mutex_);
  if (graph_ != nullptr) {
    if (quantum_token_.value != 0) graph_.QuantumStarted(quantum_token_);
    graph_.Stop();
  }
  if (source_ != nullptr && completed_token_.value != 0) {
    source_.MediaSourceCompleted(completed_token_);
  }
  source_ = nullptr;
  frame_input_ = nullptr;
  frame_output_ = nullptr;
  device_output_ = nullptr;
  graph_ = nullptr;
  graph_ready_ = false;

  if (channel_) channel_->SetMethodCallHandler(nullptr);
  event_sink_.reset();
  data_sink_.reset();
}

double AudioGraphPlayer::SampleRate() const {
  std::lock_guard<std::mutex> guard(mutex_);
  if (!graph_ready_ || graph_ == nullptr) return 0;
  return static_cast<double>(graph_.EncodingProperties().SampleRate());
}

// ---------------------------------------------------------------- the graph

CreateAudioGraphResult AudioGraphPlayer::CreateGraph(bool raw) {
  AudioGraphSettings settings(AudioRenderCategory::Media);
  // A smaller quantum would cut latency, which no music player needs, at the
  // cost of waking the CPU more often — which a laptop on battery notices.
  settings.QuantumSizeSelectionMode(QuantumSizeSelectionMode::SystemDefault);
  settings.DesiredRenderDeviceAudioProcessing(
      raw ? AudioProcessing::Raw : AudioProcessing::Default);
  return AudioGraph::CreateAsync(settings).get();
}

bool AudioGraphPlayer::EnsureGraphLocked() {
  if (graph_ready_) return true;
  if (disposed_.load()) return false;

  // The raw signal path first, and the ordinary one only if Windows refuses.
  //
  // A default render path runs the endpoint's audio processing objects on the
  // way out: whatever "enhancements", loudness equalisation, virtual surround
  // and bass management the sound card's driver felt like installing. On a
  // laptop those are often on by default and are exactly the sort of thing this
  // app spends its effort not doing — there is little point designing filters
  // to a decibal and then handing the result to somebody else's smiley curve.
  //
  // Raw is a request, not a guarantee. Plenty of endpoints have no raw path and
  // will fail creation outright, which is why this falls back rather than
  // insisting, and why `IsRawSignalPath()` reports what actually happened so
  // the Sound screen can say which one is in use instead of claiming the good
  // one unconditionally.
  raw_signal_path_ = true;
  auto graph_result = CreateGraph(/*raw=*/true);
  if (graph_result.Status() != AudioGraphCreationStatus::Success) {
    raw_signal_path_ = false;
    graph_result = CreateGraph(/*raw=*/false);
  }
  if (graph_result.Status() != AudioGraphCreationStatus::Success) return false;
  graph_ = graph_result.Graph();

  const auto device_result = graph_.CreateDeviceOutputNodeAsync().get();
  if (device_result.Status() != AudioDeviceNodeCreationStatus::Success) {
    graph_ = nullptr;
    return false;
  }
  device_output_ = device_result.DeviceOutputNode();

  // The decoded audio arrives here...
  frame_output_ = graph_.CreateFrameOutputNode();
  // ...and the filtered audio goes back in here, on its way to the speakers.
  frame_input_ = graph_.CreateFrameInputNode(graph_.EncodingProperties());
  frame_input_.AddOutgoingConnection(device_output_);
  frame_input_.OutgoingGain(volume_);
  frame_input_.Start();

  channel_count_.store(
      static_cast<int>(graph_.EncodingProperties().ChannelCount()));

  std::weak_ptr<AudioGraphPlayer> weak = weak_from_this();
  quantum_token_ = graph_.QuantumStarted(
      [weak](const AudioGraph&, const IInspectable&) {
        if (auto self = weak.lock()) self->ProcessQuantum();
      });

  graph_ready_ = true;
  return true;
}

void AudioGraphPlayer::ProcessQuantum() {
  // Runs on the graph's audio thread. It may not touch a Flutter channel, and
  // it may not wait: a load in progress holds the lock while WinRT decodes, and
  // blocking here would turn that into a dropout. Missing one quantum while
  // something else is being set up is silence for ten milliseconds, which is
  // what a track change sounds like anyway.
  if (disposed_.load()) return;

  AudioFrameOutputNode output{nullptr};
  AudioFrameInputNode input{nullptr};
  {
    std::unique_lock<std::mutex> guard(mutex_, std::try_to_lock);
    if (!guard.owns_lock()) return;
    if (frame_output_ == nullptr || frame_input_ == nullptr) return;
    output = frame_output_;
    input = frame_input_;
  }

  const int channels = std::max(channel_count_.load(), 1);
  const AudioFrame source_frame = output.GetFrame();

  uint8_t* bytes = nullptr;
  uint32_t capacity = 0;
  const AudioBuffer buffer = source_frame.LockBuffer(AudioBufferAccessMode::Read);
  const auto reference = buffer.CreateReference();
  if (FAILED(reference.as<IMemoryBufferByteAccess>()->GetBuffer(&bytes,
                                                                &capacity)) ||
      capacity == 0) {
    return;
  }

  AudioFrame filtered(capacity);
  {
    const AudioBuffer out_buffer =
        filtered.LockBuffer(AudioBufferAccessMode::Write);
    const auto out_reference = out_buffer.CreateReference();
    uint8_t* out_bytes = nullptr;
    uint32_t out_capacity = 0;
    if (FAILED(out_reference.as<IMemoryBufferByteAccess>()->GetBuffer(
            &out_bytes, &out_capacity))) {
      return;
    }

    std::memcpy(out_bytes, bytes, capacity);
    const int frames = static_cast<int>(capacity / sizeof(float)) / channels;
    chain_->Process(reinterpret_cast<float*>(out_bytes), frames, channels);
  }
  input.AddFrame(filtered);
}

// ------------------------------------------------------------------ sources

winrt::fire_and_forget AudioGraphPlayer::OpenAsync(
    std::shared_ptr<AudioGraphPlayer> self, size_t index, int64_t position_us,
    uint64_t generation) {
  // The platform thread is an STA; everything WinRT wants awaited happens over
  // here instead, where blocking is allowed and nothing is waiting on us.
  co_await winrt::resume_background();

  std::string uri;
  {
    std::lock_guard<std::mutex> guard(self->mutex_);
    if (self->disposed_.load() || generation != self->generation_) co_return;
    if (index >= self->queue_.size()) co_return;
    if (!self->EnsureGraphLocked()) co_return;
    uri = EncodeSpaces(self->queue_[index]);
  }

  MediaSourceAudioInputNode node{nullptr};
  try {
    const auto media = MediaSource::CreateFromUri(Uri(ToWide(uri)));
    const auto result =
        co_await self->graph_.CreateMediaSourceAudioInputNodeAsync(media);
    if (result.Status() != MediaSourceAudioInputNodeCreationStatus::Success) {
      std::lock_guard<std::mutex> guard(self->mutex_);
      if (generation == self->generation_) self->loading_ = false;
      co_return;
    }
    node = result.Node();
  } catch (const winrt::hresult_error&) {
    std::lock_guard<std::mutex> guard(self->mutex_);
    if (generation == self->generation_) self->loading_ = false;
    co_return;
  }

  std::lock_guard<std::mutex> guard(self->mutex_);
  // Overtaken while decoding: someone asked for a different track, and this
  // one must not hijack it.
  if (self->disposed_.load() || generation != self->generation_) {
    node.Stop();
    co_return;
  }

  if (self->source_ != nullptr) {
    if (self->completed_token_.value != 0) {
      self->source_.MediaSourceCompleted(self->completed_token_);
      self->completed_token_ = {};
    }
    self->source_.Stop();
    self->source_ = nullptr;
  }

  self->source_ = node;
  node.AddOutgoingConnection(self->frame_output_);
  node.PlaybackSpeedFactor(self->speed_);

  std::weak_ptr<AudioGraphPlayer> weak = self->weak_from_this();
  self->completed_token_ = node.MediaSourceCompleted(
      [weak](const MediaSourceAudioInputNode&, const IInspectable&) {
        // Advancing the queue means touching channels, so it waits for the next
        // tick on the platform thread rather than happening here.
        if (auto locked = weak.lock()) {
          std::lock_guard<std::mutex> inner(locked->mutex_);
          locked->track_ended_ = true;
        }
      });

  self->current_index_ = index;
  self->loading_ = false;
  self->reached_end_ = false;

  // Filter memory belongs to the track that filled it; carrying it across a
  // discontinuity is how a click gets into the first buffer of a new song.
  self->chain_->Reset();

  if (position_us > 0) node.Seek(FromMicroseconds(position_us));
  if (self->playing_) {
    node.Start();
    self->graph_.Start();
  }
}

void AudioGraphPlayer::Play() {
  playing_ = true;
  if (!graph_ready_ || source_ == nullptr) return;
  source_.Start();
  graph_.Start();
}

void AudioGraphPlayer::Pause() {
  playing_ = false;
  if (!graph_ready_) return;
  // Stopping the graph rather than the source holds the position where it is,
  // and stops the CPU waking a hundred times a second to render silence.
  graph_.Stop();
}

void AudioGraphPlayer::SeekTo(int64_t position_us) {
  if (source_ == nullptr) return;
  source_.Seek(FromMicroseconds(position_us));
  reached_end_ = false;
  chain_->Reset();
}

// ------------------------------------------------------------------- events

int AudioGraphPlayer::ProcessingStateLocked() const {
  if (disposed_.load() || queue_.empty()) return 0;  // idle
  if (loading_ || source_ == nullptr) return 1;      // loading
  if (reached_end_) return 4;                        // completed
  return 3;                                          // ready
}

int64_t AudioGraphPlayer::PositionMicroseconds() const {
  if (source_ == nullptr) return 0;
  return ToMicroseconds(source_.Position());
}

int64_t AudioGraphPlayer::DurationMicroseconds() const {
  if (source_ == nullptr) return 0;
  return ToMicroseconds(source_.Duration());
}

void AudioGraphPlayer::BroadcastPlaybackEvent() {
  if (!event_sink_) return;

  const auto now = std::chrono::system_clock::now().time_since_epoch();
  const int64_t duration = DurationMicroseconds();

  event_sink_->Success(EncodableValue(EncodableMap{
      {EncodableValue("processingState"),
       EncodableValue(ProcessingStateLocked())},
      {EncodableValue("updatePosition"), EncodableValue(PositionMicroseconds())},
      {EncodableValue("updateTime"),
       EncodableValue(static_cast<int64_t>(
           std::chrono::duration_cast<std::chrono::milliseconds>(now).count()))},
      // A local file is never partly available: whatever exists is all there.
      {EncodableValue("bufferedPosition"), EncodableValue(duration)},
      {EncodableValue("duration"), EncodableValue(duration)},
      {EncodableValue("currentIndex"),
       EncodableValue(static_cast<int64_t>(current_index_))},
  }));
}

void AudioGraphPlayer::BroadcastDataEvent() {
  if (!data_sink_) return;
  data_sink_->Success(EncodableValue(EncodableMap{
      {EncodableValue("playing"), EncodableValue(playing_)},
      {EncodableValue("volume"), EncodableValue(volume_)},
      {EncodableValue("speed"), EncodableValue(speed_)},
      {EncodableValue("loopMode"), EncodableValue(loop_mode_)},
      {EncodableValue("shuffleMode"), EncodableValue(shuffle_mode_)},
  }));
}

void AudioGraphPlayer::Tick() {
  if (disposed_.load()) return;

  std::shared_ptr<AudioGraphPlayer> open_next;
  size_t next_index = 0;
  uint64_t generation = 0;

  {
    std::lock_guard<std::mutex> guard(mutex_);
    if (track_ended_) {
      track_ended_ = false;

      if (loop_mode_ == 1 && source_ != nullptr) {
        // Repeat one: the same track again, from the top.
        source_.Seek(TimeSpan(0));
        source_.Start();
        chain_->Reset();
      } else if (current_index_ + 1 < queue_.size()) {
        next_index = current_index_ + 1;
        generation = ++generation_;
        loading_ = true;
        open_next = shared_from_this();
      } else if (loop_mode_ == 2 && !queue_.empty()) {
        next_index = 0;
        generation = ++generation_;
        loading_ = true;
        open_next = shared_from_this();
      } else {
        // The end of the queue, with nowhere to go.
        playing_ = false;
        reached_end_ = true;
        if (graph_ != nullptr) graph_.Stop();
      }
    }

    BroadcastPlaybackEvent();
    BroadcastDataEvent();
  }

  if (open_next) OpenAsync(open_next, next_index, 0, generation);
}

// ------------------------------------------------------------------ methods

void AudioGraphPlayer::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  const std::string& method = call.method_name();

  if (disposed_.load()) {
    result->Success(EncodableValue(EncodableMap()));
    return;
  }

  if (method == "dispose") {
    Dispose();
    result->Success(EncodableValue(EncodableMap()));
    return;
  }

  std::shared_ptr<AudioGraphPlayer> open_request;
  size_t open_index = 0;
  int64_t open_position = 0;
  uint64_t open_generation = 0;

  {
    std::lock_guard<std::mutex> guard(mutex_);

    if (method == "load" && args != nullptr) {
      const auto* source =
          std::get_if<EncodableMap>(ValueOrNull(*args, "audioSource"));
      if (source == nullptr) {
        result->Error("load_error", "audioSource missing");
        return;
      }

      queue_.clear();
      CollectUris(*source, &queue_);
      track_ended_ = false;
      reached_end_ = false;

      if (const auto* value = ValueOrNull(*args, "initialPosition")) {
        if (!value->IsNull()) open_position = value->LongValue();
      }
      if (const auto* value = ValueOrNull(*args, "initialIndex")) {
        if (!value->IsNull() && value->LongValue() >= 0) {
          open_index = static_cast<size_t>(value->LongValue());
        }
      }

      current_index_ = open_index;
      loading_ = true;
      open_generation = ++generation_;
      open_request = shared_from_this();
    } else if (method == "play") {
      Play();
    } else if (method == "pause") {
      Pause();
    } else if (method == "setVolume" && args != nullptr) {
      if (const auto* value = std::get_if<double>(ValueOrNull(*args, "volume"))) {
        volume_ = *value;
        if (frame_input_ != nullptr) frame_input_.OutgoingGain(volume_);
      }
    } else if (method == "setSpeed" && args != nullptr) {
      if (const auto* value = std::get_if<double>(ValueOrNull(*args, "speed"))) {
        speed_ = *value;
        if (source_ != nullptr) source_.PlaybackSpeedFactor(speed_);
      }
    } else if (method == "setLoopMode" && args != nullptr) {
      if (const auto* value =
              std::get_if<int32_t>(ValueOrNull(*args, "loopMode"))) {
        loop_mode_ = *value;
      }
    } else if (method == "setShuffleMode" && args != nullptr) {
      if (const auto* value =
              std::get_if<int32_t>(ValueOrNull(*args, "shuffleMode"))) {
        // Recorded but not acted on: this app owns its running order in Dart,
        // which is what lets the queue be reordered while shuffled.
        shuffle_mode_ = *value;
      }
    } else if (method == "seek" && args != nullptr) {
      int64_t position = 0;
      if (const auto* at = ValueOrNull(*args, "position")) {
        if (!at->IsNull()) position = at->LongValue();
      }

      bool changed_track = false;
      if (const auto* value = ValueOrNull(*args, "index")) {
        if (!value->IsNull()) {
          const auto index = static_cast<size_t>(value->LongValue());
          if (index != current_index_ && index < queue_.size()) {
            current_index_ = index;
            loading_ = true;
            reached_end_ = false;
            open_index = index;
            open_position = position;
            open_generation = ++generation_;
            open_request = shared_from_this();
            changed_track = true;
          }
        }
      }
      if (!changed_track) SeekTo(position);
    } else if (method == "concatenatingInsertAll" && args != nullptr) {
      const auto* children =
          std::get_if<EncodableList>(ValueOrNull(*args, "children"));
      const auto* index = ValueOrNull(*args, "index");
      if (children != nullptr && index != nullptr) {
        std::vector<std::string> added;
        for (const auto& child : *children) {
          if (const auto* map = std::get_if<EncodableMap>(&child)) {
            CollectUris(*map, &added);
          }
        }
        const auto at =
            std::min(static_cast<size_t>(index->LongValue()), queue_.size());
        queue_.insert(queue_.begin() + at, added.begin(), added.end());
      }
    } else if (method == "concatenatingRemoveRange" && args != nullptr) {
      const auto* start = ValueOrNull(*args, "startIndex");
      const auto* end = ValueOrNull(*args, "endIndex");
      if (start != nullptr && end != nullptr) {
        const auto from =
            std::min(static_cast<size_t>(start->LongValue()), queue_.size());
        const auto to =
            std::min(static_cast<size_t>(end->LongValue()), queue_.size());
        if (to > from) queue_.erase(queue_.begin() + from, queue_.begin() + to);
      }
    } else if (method == "concatenatingMove" && args != nullptr) {
      const auto* from_value = ValueOrNull(*args, "currentIndex");
      const auto* to_value = ValueOrNull(*args, "newIndex");
      if (from_value != nullptr && to_value != nullptr) {
        const auto from = static_cast<size_t>(from_value->LongValue());
        const auto to = static_cast<size_t>(to_value->LongValue());
        if (from < queue_.size() && to < queue_.size()) {
          const auto moved = queue_[from];
          queue_.erase(queue_.begin() + from);
          queue_.insert(queue_.begin() + to, moved);
        }
      }
    }

    BroadcastPlaybackEvent();
    BroadcastDataEvent();
  }

  if (open_request) {
    OpenAsync(open_request, open_index, open_position, open_generation);
  }

  // Everything not handled above — pitch, skip-silence, the live-streaming
  // knobs, the Android effect calls — is accepted and ignored, exactly as the
  // WinRT implementation did. Returning an error instead would make just_audio
  // log failures for features this platform was never going to have.
  //
  // `load` answers with a null duration on purpose: the file is still being
  // opened on another thread, and just_audio takes the real duration from the
  // playback events that follow rather than from this reply.
  if (method == "load") {
    result->Success(EncodableValue(EncodableMap{
        {EncodableValue("duration"), EncodableValue()},
    }));
  } else {
    result->Success(EncodableValue(EncodableMap()));
  }
}

}  // namespace sound_engine
