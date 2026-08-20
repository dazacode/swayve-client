#ifndef SOUND_ENGINE_LINUX_AUDIO_OUTPUT_H_
#define SOUND_ENGINE_LINUX_AUDIO_OUTPUT_H_

#include <functional>
#include <memory>
#include <string>

namespace sound_engine {

// What the music is currently coming out of.
//
// Mirrors packages/sound_engine/windows/audio_output.h's OutputDevice
// exactly, so RouteToValue()'s callers on both platforms produce the same
// shape of map for the Dart side's classifyOutput().
struct OutputDevice {
  std::string type_hint = "unknown";
  std::string name = "Default output";
  double sample_rate = 0;
  bool valid = false;
};

// Reads the current default playback endpoint via GStreamer's device monitor.
//
// PipeWire and PulseAudio both ship a GStreamer device provider, so this
// works identically under either — deliberately not talking to either one's
// native client library directly, per the "avoid PipeWire-only or
// PulseAudio-only assumptions" rule in docs/linux-audio.md.
//
// Returns an invalid device rather than crashing when nothing is enumerable,
// which is a normal state in a headless or audio-less environment (WSLg's
// virtual sink included).
OutputDevice CurrentOutputDevice();

// Calls back whenever the set of playback devices changes — headphones
// plugged in, a Bluetooth speaker connected, a monitor woken up.
class OutputDeviceWatcher {
 public:
  using Callback = std::function<void(const OutputDevice&)>;

  OutputDeviceWatcher();
  ~OutputDeviceWatcher();

  OutputDeviceWatcher(const OutputDeviceWatcher&) = delete;
  OutputDeviceWatcher& operator=(const OutputDeviceWatcher&) = delete;

  void Start(Callback callback);
  void Stop();

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_LINUX_AUDIO_OUTPUT_H_
