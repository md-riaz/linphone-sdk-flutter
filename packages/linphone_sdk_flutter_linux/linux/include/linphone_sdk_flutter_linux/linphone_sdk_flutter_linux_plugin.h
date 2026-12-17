#ifndef LINPHONE_SDK_FLUTTER_LINUX_PLUGIN_H_
#define LINPHONE_SDK_FLUTTER_LINUX_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

G_MODULE_EXPORT void linphone_sdk_flutter_linux_plugin_register_with_registrar(
    FlPluginRegistrar* registrar);

G_END_DECLS

#endif  // LINPHONE_SDK_FLUTTER_LINUX_PLUGIN_H_
