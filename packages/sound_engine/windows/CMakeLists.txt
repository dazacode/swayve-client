cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "sound_engine")
project(${PROJECT_NAME} LANGUAGES CXX)

# The plugin name is used by the Flutter tool to find the built artefact.
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")

add_library(${PLUGIN_NAME} SHARED
  "sound_engine_plugin.cpp"
  "sound_engine_plugin_c_api.cpp"
  "audio_output.cpp"
  "audio_graph_player.cpp"
  "equalizer_bank.cpp"
)

apply_standard_settings(${PLUGIN_NAME})

set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden
  # C++20 for coroutines: the WinRT audio APIs are asynchronous, and the
  # platform thread is an STA that must never be blocked waiting on them.
  CXX_STANDARD 20
  CXX_STANDARD_REQUIRED ON
)
target_compile_definitions(${PLUGIN_NAME} PRIVATE
  FLUTTER_PLUGIN_IMPL
  # windows.h defines min and max as macros, which breaks every use of
  # std::min and std::max in the same translation unit.
  NOMINMAX
)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")

target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  flutter_wrapper_plugin
  # Core Audio, for finding out what the music is coming out of.
  ole32
  propsys
  # C++/WinRT, for the AudioGraph that decodes and plays it.
  windowsapp
)

set(sound_engine_bundled_libraries "" PARENT_SCOPE)
