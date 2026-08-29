#ifndef SOUND_ENGINE_PLUGIN_H_
#define SOUND_ENGINE_PLUGIN_H_

#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <windows.h>

#include <atomic>
#include <memory>
#include <vector>

#include "audio_graph_player.h"
#include "audio_output.h"
#include "dsp_chain.h"

namespace sound_engine {

// The Windows half of the sound engine.
//
// It answers two separate contracts, and owns the audio because of it:
//
//  * `dev.seanmusic.music_sync/sound` — this app's own channel: which device is
//    connected, and the equaliser coefficients to run.
//  * `com.ryanheise.just_audio.methods` — playback, in place of
//    just_audio_windows. That package wraps the WinRT MediaPlayer, which has
//    nowhere to insert an equaliser, so playback moved to an AudioGraph where
//    the audio can actually be reached.
class SoundEnginePlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  SoundEnginePlugin();
  ~SoundEnginePlugin() override;

  SoundEnginePlugin(const SoundEnginePlugin&) = delete;
  SoundEnginePlugin& operator=(const SoundEnginePlugin&) = delete;

 private:
  void HandleSoundCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandlePlayerCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void StartWatching();
  void StopWatching();

  // Both must only run on the platform thread.
  void EmitCurrentRoute();
  void TickPlayers();

  // The level-meter timer, running only while something is listening on
  // `sound_levels` — see the event channel's stream handler.
  void StartLevelsTimer();
  void StopLevelsTimer();
  void EmitLevels();

  // Learns which window the delegate is actually attached to, and moves the
  // tick timer onto it. Guessing this from the view's HWND gets a different
  // window, whose messages nobody is listening to.
  void AdoptWindow(HWND window);
  void StartTimer();

  // The rate playback is actually running at, which is what the filters have
  // to be designed for.
  double EngineSampleRate() const;

  DspChain chain_;

  // True when the graph is running on the endpoint's raw render path, with the
  // sound card's own processing out of the way.
  bool RawSignalPath() const;
  std::vector<std::shared_ptr<AudioGraphPlayer>> players_;

  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> route_sink_;
  std::unique_ptr<OutputDeviceWatcher> watcher_;

  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> levels_sink_;

  // Read by the Core Audio callback thread, so it must be atomic.
  std::atomic<HWND> window_{nullptr};
  int window_proc_id_ = -1;
  bool timer_running_ = false;
  bool levels_timer_running_ = false;
  flutter::PluginRegistrarWindows* registrar_ = nullptr;
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_PLUGIN_H_
