#ifndef SOUND_ENGINE_AUDIO_OUTPUT_H_
#define SOUND_ENGINE_AUDIO_OUTPUT_H_

#include <functional>
#include <memory>
#include <string>

namespace sound_engine {

// What the music is currently coming out of.
struct OutputDevice {
  // A hint in the same vocabulary the Dart side classifies on: it looks for
  // "bluetooth", "usb", "headphone", "speaker" and so on. Deliberately the
  // same words iOS reports, so one classifier serves both platforms.
  std::string type_hint = "unknown";

  // What the device calls itself, e.g. "Headphones (WH-1000XM5 Stereo)".
  std::string name = "Default output";

  // The rate the shared mixer is running at. Everything an app plays is
  // converted to this, so it is the honest answer to "what rate am I hearing?"
  double sample_rate = 0;

  bool valid = false;
};

// Reads the current default playback endpoint from Core Audio.
//
// Returns an invalid device rather than throwing when there is no sound card,
// which is a normal state on a machine with every output disabled.
OutputDevice CurrentOutputDevice();

// Calls back whenever the default playback device changes — headphones plugged
// in, a Bluetooth speaker connected, a monitor woken up.
class OutputDeviceWatcher {
 public:
  using Callback = std::function<void(const OutputDevice&)>;

  OutputDeviceWatcher();
  ~OutputDeviceWatcher();

  OutputDeviceWatcher(const OutputDeviceWatcher&) = delete;
  OutputDeviceWatcher& operator=(const OutputDeviceWatcher&) = delete;

  // Starts watching. Replacing an existing callback is fine.
  void Start(Callback callback);
  void Stop();

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace sound_engine

#endif  // SOUND_ENGINE_AUDIO_OUTPUT_H_
