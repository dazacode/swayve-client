#ifndef SOUND_ENGINE_AUDIO_GRAPH_PLAYER_H_
#define SOUND_ENGINE_AUDIO_GRAPH_PLAYER_H_

#include <flutter/binary_messenger.h>
#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.Audio.h>
#include <winrt/Windows.Media.Core.h>

#include <atomic>
#include <chrono>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "dsp_chain.h"

namespace sound_engine {

// A just_audio player backed by an AudioGraph.
//
// Why not the WinRT MediaPlayer that just_audio_windows uses? Because it has
// nowhere to put an equaliser. Microsoft's answer is to write and register a
// WinRT effect component; AudioGraph's answer suits an unpackaged desktop app
// far better — a frame output node hands us the decoded audio, we filter it,
// and a frame input node hands it back. No component, no registration, no
// manifest surgery.
//
// It speaks exactly the protocol just_audio's Dart side already expects, on the
// same channel names, so nothing above this file knows the engine changed.
//
// Three threads meet here, and keeping them apart is most of the design:
//
//  * the platform thread handles method calls and is the only one allowed to
//    touch a Flutter channel;
//  * a background thread does everything WinRT wants awaited, because the
//    platform thread is an STA and blocking it on an async operation would
//    deadlock;
//  * the graph's audio thread runs the filters, and must never wait for either
//    of the others.
class AudioGraphPlayer : public std::enable_shared_from_this<AudioGraphPlayer> {
 public:
  static std::shared_ptr<AudioGraphPlayer> Create(
      std::string id, flutter::BinaryMessenger* messenger,
      DspChain* chain);

  ~AudioGraphPlayer();

  AudioGraphPlayer(const AudioGraphPlayer&) = delete;
  AudioGraphPlayer& operator=(const AudioGraphPlayer&) = delete;

  const std::string& id() const { return id_; }

  // Advances the queue when a track has ended, and publishes state. Called
  // from a timer on the platform thread.
  void Tick();

  void Dispose();

  // The rate the graph is running at, so Dart can design filters to match.
  double SampleRate() const;

  // True when Windows granted the raw render path, so the endpoint's own
  // processing is out of the way. False when it refused and the graph fell back
  // to the ordinary one — a difference the Sound screen reports rather than
  // glosses over.
  bool IsRawSignalPath() const { return raw_signal_path_; }

 private:
  AudioGraphPlayer(std::string id, DspChain* chain);
  void Attach(flutter::BinaryMessenger* messenger);

  // Builds a graph on the raw render path or the ordinary one.
  static winrt::Windows::Media::Audio::CreateAudioGraphResult CreateGraph(
      bool raw);

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Builds the graph, then opens queue position [index]. Runs on a background
  // thread; [generation] lets a superseded load discard its own result.
  static winrt::fire_and_forget OpenAsync(
      std::shared_ptr<AudioGraphPlayer> self, size_t index,
      int64_t position_us, uint64_t generation);

  // Connects queue position [index] alongside whatever is already playing and
  // begins ramping one out and the other in over [duration_ms]. Runs on a
  // background thread like OpenAsync, for the same reason: creating the node
  // is awaited WinRT work. [generation] lets a superseded request — a load, a
  // seek, or a newer crossfade — discard its own result.
  static winrt::fire_and_forget CrossfadeAsync(
      std::shared_ptr<AudioGraphPlayer> self, size_t index,
      int64_t position_us, int duration_ms, int64_t fade_elapsed_ms,
      uint64_t generation);

  // Drops an in-flight or connected crossfade without promoting it. There is
  // no clean meaning for "resume the fade" after a seek or a fresh load, so
  // this is the only way out once one has been armed. Called with mutex_
  // already held.
  void CancelCrossfadeLocked();

  // Retires the outgoing source and makes the incoming one current, exactly
  // as OpenAsync would once a track finishes on its own — the queue, index
  // and completion token all end up in the same shape either way. Called with
  // mutex_ already held, from the platform thread inside Tick().
  void PromoteCrossfadeLocked();

  bool EnsureGraphLocked();

  void Play();
  void Pause();
  void SeekTo(int64_t position_us);

  // The per-quantum pump: pull decoded audio, filter it, hand it back.
  void ProcessQuantum();

  void BroadcastPlaybackEvent();
  void BroadcastDataEvent();

  int ProcessingStateLocked() const;
  int64_t PositionMicroseconds() const;
  int64_t DurationMicroseconds() const;

  std::string id_;
  DspChain* chain_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>> event_channel_;
  std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>> data_channel_;
  std::shared_ptr<flutter::EventSink<flutter::EncodableValue>> event_sink_;
  std::shared_ptr<flutter::EventSink<flutter::EncodableValue>> data_sink_;

  winrt::Windows::Media::Audio::AudioGraph graph_{nullptr};
  winrt::Windows::Media::Audio::AudioDeviceOutputNode device_output_{nullptr};
  winrt::Windows::Media::Audio::AudioFrameOutputNode frame_output_{nullptr};
  winrt::Windows::Media::Audio::AudioFrameInputNode frame_input_{nullptr};
  // Stable copies used by the graph callback. The callback must never wait on
  // mutex_ because a short platform-thread operation would become an audible
  // missing quantum.
  winrt::Windows::Media::Audio::AudioFrameOutputNode process_output_{nullptr};
  winrt::Windows::Media::Audio::AudioFrameInputNode process_input_{nullptr};
  std::atomic<bool> process_nodes_ready_{false};
  winrt::Windows::Media::Audio::MediaSourceAudioInputNode source_{nullptr};
  winrt::event_token quantum_token_{};
  winrt::event_token completed_token_{};

  // The next track, connected to the same frame_output_ as [source_] so
  // AudioGraph mixes the two — the actual crossfade — before either one
  // reaches the filter. No completion token of its own: it isn't "current"
  // until PromoteCrossfadeLocked says so.
  winrt::Windows::Media::Audio::MediaSourceAudioInputNode incoming_source_{
      nullptr};
  std::atomic<bool> crossfade_active_{false};
  size_t crossfade_target_index_ = 0;
  std::chrono::steady_clock::time_point crossfade_start_{};
  std::chrono::milliseconds crossfade_duration_{0};
  // Set by the audio thread once the ramp reaches its end, read by Tick() on
  // the platform thread — promotion itself touches channels and a completion
  // token, which the audio thread must never do. Atomic because that read
  // crosses threads outside mutex_'s protection, matching disposed_ below.
  std::atomic<bool> crossfade_finished_{false};

  mutable std::mutex mutex_;

  std::vector<std::string> queue_;
  size_t current_index_ = 0;

  bool graph_ready_ = false;
  bool raw_signal_path_ = false;
  bool playing_ = false;
  bool loading_ = false;
  bool track_ended_ = false;
  bool reached_end_ = false;

  // Bumped on every load or track change so a slow open can tell it has been
  // overtaken and quietly drop its result.
  uint64_t generation_ = 0;

  // Read by the audio thread without the lock, so it must be atomic.
  std::atomic<bool> disposed_{false};
  std::atomic<int> channel_count_{2};

  double volume_ = 1.0;
  double speed_ = 1.0;
  int loop_mode_ = 0;  // 0 off, 1 one, 2 all
  int shuffle_mode_ = 0;
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_AUDIO_GRAPH_PLAYER_H_
