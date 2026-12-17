#ifndef FLUTTER_PLUGIN_LINPHONE_SDK_FLUTTER_WINDOWS_PLUGIN_C_API_H_
#define FLUTTER_PLUGIN_LINPHONE_SDK_FLUTTER_WINDOWS_PLUGIN_C_API_H_

#include <flutter_plugin_registrar.h>

#ifdef FLUTTER_PLUGIN_IMPL
#define LINPHONE_SDK_FLUTTER_WINDOWS_EXPORT __declspec(dllexport)
#else
#define LINPHONE_SDK_FLUTTER_WINDOWS_EXPORT __declspec(dllimport)
#endif

#ifdef __cplusplus
extern "C" {
#endif

LINPHONE_SDK_FLUTTER_WINDOWS_EXPORT void
LinphoneSdkFlutterWindowsPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar);

#ifdef __cplusplus
}
#endif

#endif  // FLUTTER_PLUGIN_LINPHONE_SDK_FLUTTER_WINDOWS_PLUGIN_C_API_H_
