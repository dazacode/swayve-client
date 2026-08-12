#include "audio_output.h"

// Include order matters here and is not alphabetical on purpose.
//
// `initguid.h` has to come first so the Core Audio GUIDs are defined in this
// translation unit rather than merely declared, and the property-key header
// has to come after `mmdeviceapi.h`: `propkeydef.h` undefines
// DEFINE_PROPERTYKEY on its way out, so pulling the keys in earlier leaves the
// macro missing and the compiler reports a hundred redefinitions of something
// nobody wrote.
// clang-format off
#include <windows.h>
#include <initguid.h>
#include <mmdeviceapi.h>
#include <functiondiscoverykeys_devpkey.h>
#include <audioclient.h>
#include <wrl/client.h>
// clang-format on

#include <algorithm>
#include <atomic>
#include <mutex>

namespace sound_engine {

namespace {

using Microsoft::WRL::ComPtr;

std::string ToUtf8(const wchar_t* value) {
  if (value == nullptr) return {};
  const int length = ::WideCharToMultiByte(CP_UTF8, 0, value, -1, nullptr, 0,
                                           nullptr, nullptr);
  if (length <= 1) return {};
  std::string result(static_cast<size_t>(length - 1), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, value, -1, result.data(), length, nullptr,
                        nullptr);
  return result;
}

std::string Lowered(std::string value) {
  std::transform(value.begin(), value.end(), value.begin(),
                 [](unsigned char c) { return static_cast<char>(::tolower(c)); });
  return value;
}

// Reads one string property, returning an empty string when it isn't set.
std::string ReadStringProperty(IPropertyStore* store, const PROPERTYKEY& key) {
  if (store == nullptr) return {};
  PROPVARIANT value;
  ::PropVariantInit(&value);
  std::string result;
  if (SUCCEEDED(store->GetValue(key, &value)) && value.vt == VT_LPWSTR) {
    result = ToUtf8(value.pwszVal);
  }
  ::PropVariantClear(&value);
  return result;
}

// Turns Core Audio's form factor, plus the name of the adapter behind the
// endpoint, into the same vocabulary iOS reports.
//
// Windows describes a Bluetooth headset as "Headphones" with a form factor
// that says nothing about the radio, so the adapter name has to be consulted:
// a Bluetooth endpoint sits behind an interface called something like
// "Bluetooth Hands-free Audio". Getting this right is what lets one classifier
// in Dart serve both platforms.
std::string ClassifyEndpoint(EndpointFormFactor form_factor,
                             const std::string& device_name,
                             const std::string& interface_name) {
  const std::string haystack =
      Lowered(device_name + " " + interface_name);

  const bool looks_bluetooth = haystack.find("bluetooth") != std::string::npos ||
                               haystack.find("hands-free") != std::string::npos;
  if (looks_bluetooth) return "bluetoothA2dp";

  if (haystack.find("usb") != std::string::npos) return "usbAudio";

  switch (form_factor) {
    case Headphones:
      return "wiredHeadphones";
    case Headset:
      return "wiredHeadset";
    case Speakers:
      return "builtInSpeaker";
    case LineLevel:
      return "lineOut";
    case SPDIF:
    case DigitalAudioDisplayDevice:
      return "hdmi";
    case RemoteNetworkDevice:
      return "airPlay";
    default:
      break;
  }

  // Nothing conclusive from the form factor; the name is the last resort.
  if (haystack.find("headphone") != std::string::npos ||
      haystack.find("headset") != std::string::npos) {
    return "wiredHeadphones";
  }
  if (haystack.find("speaker") != std::string::npos) return "builtInSpeaker";
  return "unknown";
}

OutputDevice DescribeDevice(IMMDevice* device) {
  OutputDevice result;
  if (device == nullptr) return result;

  ComPtr<IPropertyStore> store;
  if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, &store))) {
    result.name = ReadStringProperty(store.Get(), PKEY_Device_FriendlyName);
    const std::string interface_name =
        ReadStringProperty(store.Get(), PKEY_DeviceInterface_FriendlyName);

    EndpointFormFactor form_factor = UnknownFormFactor;
    PROPVARIANT value;
    ::PropVariantInit(&value);
    if (SUCCEEDED(store->GetValue(PKEY_AudioEndpoint_FormFactor, &value)) &&
        value.vt == VT_UI4) {
      form_factor = static_cast<EndpointFormFactor>(value.uintVal);
    }
    ::PropVariantClear(&value);

    result.type_hint = ClassifyEndpoint(form_factor, result.name, interface_name);
  }

  if (result.name.empty()) result.name = "Default output";

  // The shared mix format is the rate everything is converted to before it
  // reaches the hardware, so it's what the listener is actually hearing.
  ComPtr<IAudioClient> client;
  if (SUCCEEDED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                 &client))) {
    WAVEFORMATEX* format = nullptr;
    if (SUCCEEDED(client->GetMixFormat(&format)) && format != nullptr) {
      result.sample_rate = static_cast<double>(format->nSamplesPerSec);
      ::CoTaskMemFree(format);
    }
  }

  result.valid = true;
  return result;
}

// COM has to be initialised on whichever thread touches it. The plugin runs on
// the platform thread, which Flutter has already initialised as STA, so this
// only ever has an effect on threads Core Audio calls us back on.
class ScopedCom {
 public:
  ScopedCom() {
    const HRESULT hr = ::CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    initialised_ = SUCCEEDED(hr);
  }
  ~ScopedCom() {
    if (initialised_) ::CoUninitialize();
  }

 private:
  bool initialised_ = false;
};

}  // namespace

OutputDevice CurrentOutputDevice() {
  ComPtr<IMMDeviceEnumerator> enumerator;
  if (FAILED(::CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
    return {};
  }

  ComPtr<IMMDevice> device;
  // eConsole is the role music plays under; eMultimedia would follow a
  // different default if the user has set one.
  if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device))) {
    return {};
  }
  return DescribeDevice(device.Get());
}

// Listens for default-device changes and reports the new one.
//
// Only the default *render* endpoint for the console role is interesting: that
// is the one playback follows. Every other notification — a microphone being
// unplugged, a volume change — is ignored.
class DeviceNotificationClient : public IMMNotificationClient {
 public:
  explicit DeviceNotificationClient(OutputDeviceWatcher::Callback callback)
      : callback_(std::move(callback)) {}

  // IUnknown. The watcher owns the lifetime, so reference counting only has to
  // be correct enough for Core Audio to hold it while registered.
  ULONG STDMETHODCALLTYPE AddRef() override { return ++ref_count_; }

  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG remaining = --ref_count_;
    if (remaining == 0) delete this;
    return remaining;
  }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** object) override {
    if (riid == __uuidof(IUnknown) || riid == __uuidof(IMMNotificationClient)) {
      *object = static_cast<IMMNotificationClient*>(this);
      AddRef();
      return S_OK;
    }
    *object = nullptr;
    return E_NOINTERFACE;
  }

  HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow, ERole role,
                                                   LPCWSTR) override {
    if (flow != eRender || role != eConsole) return S_OK;
    Notify();
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR, DWORD) override {
    Notify();
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR,
                                                   const PROPERTYKEY) override {
    return S_OK;
  }

 private:
  void Notify() {
    // Core Audio calls back on its own thread, which has no COM apartment of
    // ours, so one is set up for the duration of the query.
    ScopedCom com;
    const OutputDevice device = CurrentOutputDevice();
    if (device.valid) callback_(device);
  }

  OutputDeviceWatcher::Callback callback_;
  std::atomic<ULONG> ref_count_{1};
};

struct OutputDeviceWatcher::Impl {
  ComPtr<IMMDeviceEnumerator> enumerator;
  DeviceNotificationClient* client = nullptr;
};

OutputDeviceWatcher::OutputDeviceWatcher() : impl_(std::make_unique<Impl>()) {}

OutputDeviceWatcher::~OutputDeviceWatcher() { Stop(); }

void OutputDeviceWatcher::Start(Callback callback) {
  Stop();
  if (FAILED(::CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL,
                                IID_PPV_ARGS(&impl_->enumerator)))) {
    return;
  }

  impl_->client = new DeviceNotificationClient(std::move(callback));
  if (FAILED(impl_->enumerator->RegisterEndpointNotificationCallback(
          impl_->client))) {
    impl_->client->Release();
    impl_->client = nullptr;
  }
}

void OutputDeviceWatcher::Stop() {
  if (impl_->enumerator && impl_->client) {
    impl_->enumerator->UnregisterEndpointNotificationCallback(impl_->client);
  }
  if (impl_->client) {
    impl_->client->Release();
    impl_->client = nullptr;
  }
  impl_->enumerator.Reset();
}

}  // namespace sound_engine
