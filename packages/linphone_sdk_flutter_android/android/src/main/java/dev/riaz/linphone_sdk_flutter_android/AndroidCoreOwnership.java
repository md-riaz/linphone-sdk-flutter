package dev.riaz.linphone_sdk_flutter_android;

/** AndroidPlatformHelper and the vendor factory are process-global. */
final class AndroidCoreOwnership {
    private static Object owner;

    private AndroidCoreOwnership() {}

    static synchronized boolean claim(Object candidate) {
        if (owner != null) return false;
        owner = candidate;
        return true;
    }

    static synchronized void release(Object candidate) {
        if (owner == candidate) owner = null;
    }
}
