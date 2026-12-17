/// Low-level Liblinphone C ABI. Native pointer ownership and thread rules apply.
library;

export 'src/generated/liblinphone_bindings.dart';
export 'src/loader.dart'
    show
        LinphoneLoadException,
        LinphoneRuntimeInfo,
        linphoneHasSymbol,
        linphonePinnedVersion,
        linphoneRuntimeInfo,
        openLinphoneBindings;
