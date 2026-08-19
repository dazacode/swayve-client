cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "sound_engine")
project(${PROJECT_NAME} LANGUAGES CXX)

# The plugin name is used by the Flutter tool to find the built artefact.
set(PLUGIN_NAME "sound_engine_plugin")

add_library(${PLUGIN_NAME} SHARED
  "sound_engine_plugin.cc"
  "gst_player.cc"
  "audio_output.cc"
  "dsp_chain.cc"
)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden
  CXX_STANDARD 17
  CXX_STANDARD_REQUIRED ON
)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} PUBLIC
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}")

find_package(PkgConfig REQUIRED)
# The vendored playback + DSP-injection backend decided in
# docs/linux-audio.md: GStreamer's playbin owns playback, its audio-filter
# property is where DspChain gets a seam, and its device monitor covers
# route detection uniformly across PipeWire and PulseAudio.
pkg_check_modules(GSTREAMER REQUIRED IMPORTED_TARGET gstreamer-1.0)
pkg_check_modules(GSTREAMER_BASE REQUIRED IMPORTED_TARGET gstreamer-base-1.0)

target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GSTREAMER)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GSTREAMER_BASE)

# No prebuilt libraries are bundled — GStreamer itself is a declared package
# dependency of the .deb/.rpm and a bundled .so set in the AppImage (Phase 8),
# not something this plugin ships.
set(sound_engine_bundled_libraries "" PARENT_SCOPE)
