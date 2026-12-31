package dev.riaz.linphone_sdk_flutter_android;

import android.content.Context;
import android.content.pm.ServiceInfo;

/** Host stand-in for the Android service, so that SipHost compiles and runs. */
class LinphoneCallService {
    static final String ACTION_CALL_SERVICE = "call-service";

    static ServiceInfo declaredService(Context context) {
        throw new UnsupportedOperationException();
    }

    boolean show() {
        return true;
    }

    void end() {}
}
