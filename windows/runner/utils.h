#ifndef RUNNER_UTILS_H_
#define RUNNER_UTILS_H_

#include <string>
#include <vector>

// Creates a console for the process, and redirects stdout and stderr to
// it for both the runner and the Flutter library.
void CreateAndAttachConsole();

// Takes a null-terminated wchar_t* encoded in UTF-16 and returns a std::string
// encoded in UTF-8. Returns an empty std::string on failure.
std::string Utf8FromUtf16(const wchar_t* utf16_string);

// Gets the command line arguments passed in as a std::vector<std::string>,
// encoded in UTF-8. Returns an empty std::vector<std::string> on failure.
std::vector<std::string> GetCommandLineArguments();

// Tells the Flutter engine to fall back to its software rasterizer instead
// of hardware D3D11/ANGLE, when the environment suggests hardware rendering
// will not work: a Remote Desktop session, where there is no real GPU to
// hand ANGLE, or the SWAYVE_FORCE_SOFTWARE_RENDERING override for a GPU
// driver that is present but too old or broken to render correctly.
//
// Returns true when the fallback was enabled. Software rendering is
// incompatible with Impeller (the engine refuses to combine them), so the
// caller must also pass flutter::ImpellerSwitch::Disabled to DartProject
// when this returns true.
//
// Must be called before the engine is created (i.e. before constructing
// flutter::DartProject / FlutterViewController) -- the engine only reads its
// FLUTTER_ENGINE_SWITCHES environment variables once, at startup.
bool EnableSoftwareRenderingIfNeeded();

#endif  // RUNNER_UTILS_H_
