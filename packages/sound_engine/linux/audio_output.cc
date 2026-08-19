#include "audio_output.h"

#include <gst/gst.h>

#include <algorithm>
#include <cctype>

namespace sound_engine {

namespace {

// Same vocabulary Windows and iOS report, so one Dart classifier
// (classifyOutput in lib/core/audio/output_route.dart) serves every platform.
// Device names are provider-supplied strings ("Family 17h HD Audio",
// "WH-1000XM5 Stereo"), so this is necessarily a best-effort substring guess
// — exactly the same trade-off the Windows implementation makes.
std::string GuessTypeHint(const std::string& name) {
  std::string lower;
  lower.reserve(name.size());
  for (char c : name) lower.push_back(static_cast<char>(std::tolower(c)));

  if (lower.find("bluetooth") != std::string::npos ||
      lower.find("a2dp") != std::string::npos) {
    return "bluetooth";
  }
  if (lower.find("usb") != std::string::npos) return "usb";
  if (lower.find("hdmi") != std::string::npos ||
      lower.find("displayport") != std::string::npos) {
    return "hdmi";
  }
  if (lower.find("headphone") != std::string::npos ||
      lower.find("headset") != std::string::npos) {
    return "headphone";
  }
  if (lower.find("speaker") != std::string::npos ||
      lower.find("built-in") != std::string::npos ||
      lower.find("internal") != std::string::npos) {
    return "speaker";
  }
  return "unknown";
}

// True when the provider marked this device as the system default. Not part
// of GstDevice's stable API — PipeWire's and PulseAudio's GStreamer device
// providers both set some form of this on the properties structure, but the
// exact field is provider-specific, so several are tried before falling back
// to "first device seen", the same honest-best-effort the caller already
// expects from GuessTypeHint above.
bool LooksDefault(GstDevice* device) {
  GstStructure* props = gst_device_get_properties(device);
  if (props == nullptr) return false;
  gboolean is_default = FALSE;
  const bool found = gst_structure_get_boolean(props, "is-default", &is_default) ||
                     gst_structure_get_boolean(props, "is.default", &is_default);
  gst_structure_free(props);
  return found && is_default;
}

double SampleRateFromCaps(GstCaps* caps) {
  if (caps == nullptr || gst_caps_get_size(caps) == 0) return 0;
  const GstStructure* structure = gst_caps_get_structure(caps, 0);
  if (structure == nullptr) return 0;
  gint rate = 0;
  // Only a fixed rate is useful here; a device that merely advertises a range
  // ([44100, 192000]) hasn't told us anything the caller can design filters
  // against, so this deliberately does not try to interpret a range.
  if (gst_structure_get_int(structure, "rate", &rate)) {
    return static_cast<double>(rate);
  }
  return 0;
}

OutputDevice FromGstDevice(GstDevice* device) {
  OutputDevice result;
  if (device == nullptr) return result;

  gchar* display_name = gst_device_get_display_name(device);
  result.name = display_name != nullptr ? display_name : "Default output";
  g_free(display_name);

  result.type_hint = GuessTypeHint(result.name);

  GstCaps* caps = gst_device_get_caps(device);
  result.sample_rate = SampleRateFromCaps(caps);
  if (caps != nullptr) gst_caps_unref(caps);

  result.valid = true;
  return result;
}

// Enumerates Audio/Sink devices and picks the one most likely to be the
// system default. Caller owns the returned list's cleanup via
// gst_device_monitor's own lifetime; this only reads it.
GstDevice* PickDefaultAudioSink(GstDeviceMonitor* monitor) {
  GList* devices = gst_device_monitor_get_devices(monitor);
  if (devices == nullptr) return nullptr;

  GstDevice* chosen = nullptr;
  for (GList* item = devices; item != nullptr; item = item->next) {
    GstDevice* device = GST_DEVICE(item->data);
    if (chosen == nullptr) {
      chosen = GST_DEVICE(gst_object_ref(device));
    }
    if (LooksDefault(device)) {
      if (chosen != nullptr) gst_object_unref(chosen);
      chosen = GST_DEVICE(gst_object_ref(device));
      break;
    }
  }

  g_list_free_full(devices, reinterpret_cast<GDestroyNotify>(gst_object_unref));
  return chosen;
}

}  // namespace

OutputDevice CurrentOutputDevice() {
  GstDeviceMonitor* monitor = gst_device_monitor_new();
  GstCaps* audio_caps = gst_caps_new_empty_simple("audio/x-raw");
  gst_device_monitor_add_filter(monitor, "Audio/Sink", audio_caps);
  gst_caps_unref(audio_caps);

  // get_devices() works synchronously without start(); starting the monitor
  // is only needed for the change-notification bus, handled separately by
  // OutputDeviceWatcher.
  GstDevice* device = PickDefaultAudioSink(monitor);
  OutputDevice result = FromGstDevice(device);
  if (device != nullptr) gst_object_unref(device);
  gst_object_unref(monitor);
  return result;
}

// ------------------------------------------------------------------ watcher

struct OutputDeviceWatcher::Impl {
  GstDeviceMonitor* monitor = nullptr;
  guint bus_watch_id = 0;
  Callback callback;

  static gboolean OnBusMessage(GstBus*, GstMessage* message, gpointer data) {
    auto* impl = static_cast<Impl*>(data);
    switch (GST_MESSAGE_TYPE(message)) {
      case GST_MESSAGE_DEVICE_ADDED:
      case GST_MESSAGE_DEVICE_REMOVED:
      case GST_MESSAGE_DEVICE_CHANGED:
        if (impl->callback) impl->callback(CurrentOutputDevice());
        break;
      default:
        break;
    }
    return G_SOURCE_CONTINUE;
  }
};

OutputDeviceWatcher::OutputDeviceWatcher() : impl_(std::make_unique<Impl>()) {}

OutputDeviceWatcher::~OutputDeviceWatcher() { Stop(); }

void OutputDeviceWatcher::Start(Callback callback) {
  Stop();
  impl_->callback = std::move(callback);

  impl_->monitor = gst_device_monitor_new();
  GstCaps* audio_caps = gst_caps_new_empty_simple("audio/x-raw");
  gst_device_monitor_add_filter(impl_->monitor, "Audio/Sink", audio_caps);
  gst_caps_unref(audio_caps);

  GstBus* bus = gst_device_monitor_get_bus(impl_->monitor);
  impl_->bus_watch_id =
      gst_bus_add_watch(bus, Impl::OnBusMessage, impl_.get());
  gst_object_unref(bus);

  gst_device_monitor_start(impl_->monitor);
}

void OutputDeviceWatcher::Stop() {
  if (impl_->monitor == nullptr) return;
  gst_device_monitor_stop(impl_->monitor);
  if (impl_->bus_watch_id != 0) {
    g_source_remove(impl_->bus_watch_id);
    impl_->bus_watch_id = 0;
  }
  gst_object_unref(impl_->monitor);
  impl_->monitor = nullptr;
  impl_->callback = nullptr;
}

}  // namespace sound_engine
