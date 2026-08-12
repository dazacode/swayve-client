#include "include/sound_engine/sound_engine_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "sound_engine_plugin.h"

void SoundEnginePluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  sound_engine::SoundEnginePlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
