/// Expert Flutter access to the pinned Android Liblinphone Java SDK.
///
/// This API owns native objects on the Android SDK thread. It is separate from
/// the managed Flutter client and from the C ABI exported by `native.dart`.
library;

export 'src/android_sdk.dart'
    show
        AndroidLinphoneEvent,
        AndroidLinphoneObject,
        AndroidLinphoneCatalog,
        AndroidLinphoneSession,
        describeAndroidLinphone,
        openAndroidLinphone;
