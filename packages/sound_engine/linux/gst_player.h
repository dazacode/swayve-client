#ifndef SOUND_ENGINE_LINUX_GST_PLAYER_H_
#define SOUND_ENGINE_LINUX_GST_PLAYER_H_

#include <flutter_linux/flutter_linux.h>
#include <gst/gst.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "dsp_chain.h"

namespace sound_engine {

// A just_audio player backed by a GStreamer `playbin` pipeline.
//
// Linux has no seam to tap the way iOS does (see docs/linux-audio.md), and no
// officially-maintained just_audio Linux backend exists to spoof either, so —
// like Windows and Android — this owns playback outright, on the same
// channel names just_audio's Dart client already expects
// (`com.ryanheise.just_audio.methods.<id>` and friends), the same way
// `AudioGraphPlayer` does on Windows.
//
// Where Windows had to hand-build a decode/render graph because WinRT's
// MediaPlayer has no effect slot, GStreamer already gives one: `playbin`'s
// `audio-filter` property is a bin spliced into the pipeline right before the
// built-in volume/sink stage. That bin is `dsp_bin_`, and the pad probe
// attached to its capsfilter is exactly the equivalent of ProcessQuantum on
// Windows — it runs `DspChain::Process` in place, on the streaming thread,
// once per buffer.
//
// Only the subset of just_audio's protocol this app actually sends is
// implemented — see HandleMethodCall — mirroring
// packages/sound_engine/windows/audio_graph_player.cpp's own comment that
// everything else is accepted and silently ignored rather than erroring.
//
// Known gap versus Windows/Android: `crossfadeTo` does not yet overlap two
// sources — it performs an ordinary track change instead. Both platforms
// mix through a structure playbin doesn't expose per-track control over
// (Windows: a second AudioGraph node summed before the filter; Android: a
// second ExoPlayer mixed by the OS). A GStreamer equivalent (a persistent
// `audiomixer` with dynamically requested pads per track) is real, tractable
// future work, deliberately not attempted in this first pass — see
// docs/linux-audio.md.
class GstPlayer {
 public:
  static std::shared_ptr<GstPlayer> Create(std::string id,
                                           FlBinaryMessenger* messenger,
                                           DspChain* chain);

  ~GstPlayer();

  GstPlayer(const GstPlayer&) = delete;
  GstPlayer& operator=(const GstPlayer&) = delete;

  const std::string& id() const { return id_; }

  // Advances the queue when a track has ended, and publishes state. Called
  // from a GLib timeout shared by every player, same cadence as Windows'
  // WM_TIMER (250ms — just_audio interpolates position between events from
  // `updateTime`, so this only has to notice a track ending, not animate a
  // seek bar).
  void Tick();

  void Dispose();

  // The rate the pipeline is running at, so Dart can design filters to
  // match. 0 before anything has ever played.
  double SampleRate() const { return sample_rate_.load(); }

 private:
  GstPlayer(std::string id, DspChain* chain);
  void Attach(FlBinaryMessenger* messenger);

  // Builds the persistent audio-filter bin: audioconvert ! capsfilter(F32LE
  // interleaved) ! audioconvert, with a buffer probe on the capsfilter's src
  // pad running the DSP chain, and an event probe on the same pad tracking
  // negotiated rate/channels.
  void BuildFilterBin();

  static void HandleMethodCall(FlMethodChannel* channel,
                               FlMethodCall* method_call, gpointer user_data);
  void HandleMethodCallImpl(FlMethodCall* method_call);

  static FlMethodErrorResponse* OnEventsListen(FlEventChannel* channel,
                                               FlValue* args,
                                               gpointer user_data);
  static FlMethodErrorResponse* OnEventsCancel(FlEventChannel* channel,
                                               FlValue* args,
                                               gpointer user_data);
  static FlMethodErrorResponse* OnDataListen(FlEventChannel* channel,
                                             FlValue* args, gpointer user_data);
  static FlMethodErrorResponse* OnDataCancel(FlEventChannel* channel,
                                             FlValue* args, gpointer user_data);

  static gboolean OnBusMessage(GstBus* bus, GstMessage* message,
                               gpointer user_data);
  static GstPadProbeReturn OnFilterBuffer(GstPad* pad, GstPadProbeInfo* info,
                                          gpointer user_data);
  static GstPadProbeReturn OnFilterEvent(GstPad* pad, GstPadProbeInfo* info,
                                         gpointer user_data);

  // Flattens a just_audio source description (concatenating/clipping/plain)
  // into a list of URIs — same restricted vocabulary as Windows'
  // CollectUris, because this app never sends anything else.
  static void CollectUris(FlValue* source, std::vector<std::string>* out);

  void Load(size_t index, int64_t position_us);
  void Play();
  void Pause();
  void SeekToPosition(int64_t position_us);
  void ApplySpeedLocked();

  void BroadcastPlaybackEvent();
  void BroadcastDataEvent();

  int ProcessingStateLocked() const;
  int64_t PositionMicroseconds() const;
  int64_t DurationMicroseconds() const;

  std::string id_;
  DspChain* chain_;

  FlMethodChannel* channel_ = nullptr;
  FlEventChannel* event_channel_ = nullptr;
  FlEventChannel* data_channel_ = nullptr;
  bool events_listening_ = false;
  bool data_listening_ = false;

  GstElement* playbin_ = nullptr;
  GstElement* dsp_bin_ = nullptr;
  guint bus_watch_id_ = 0;

  // Written from the pipeline's streaming thread inside OnFilterEvent, read
  // from the platform/GLib-main thread — must stay atomic.
  std::atomic<double> sample_rate_{0};
  std::atomic<int> channel_count_{2};

  mutable std::mutex mutex_;

  std::vector<std::string> queue_;
  size_t current_index_ = 0;

  bool loading_ = false;
  bool playing_ = false;
  bool track_ended_ = false;
  bool track_failed_ = false;
  bool reached_end_ = false;
  bool disposed_ = false;

  // Set when a load is prerolling and still owes an initial seek once
  // GST_MESSAGE_ASYNC_DONE arrives — playbin's own state changes are async,
  // so there is no single call that both loads a URI and lands on a
  // position the way WinRT's awaited OpenAsync could.
  bool awaiting_preroll_ = false;
  int64_t pending_seek_us_ = -1;

  double volume_ = 1.0;
  double speed_ = 1.0;
  int loop_mode_ = 0;    // 0 off, 1 one, 2 all
  int shuffle_mode_ = 0;  // recorded only, see just_audio_channel comment
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_LINUX_GST_PLAYER_H_
