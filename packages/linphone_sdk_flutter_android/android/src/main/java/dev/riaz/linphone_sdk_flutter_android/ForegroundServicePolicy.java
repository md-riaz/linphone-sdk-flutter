package dev.riaz.linphone_sdk_flutter_android;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;

/** The decisions of the foreground service that need no Android classes. */
final class ForegroundServicePolicy {
    // The values of ServiceInfo.FOREGROUND_SERVICE_TYPE_*.
    static final int PHONE_CALL = 1 << 2;
    static final int MICROPHONE = 1 << 7;

    private ForegroundServicePolicy() {}

    /** Without a call. Android 15 does not start the other two after boot. */
    static int idleTypes(int declared) {
        return declared & ~(PHONE_CALL | MICROPHONE);
    }

    /**
     * The types to try, best first. Android refuses the microphone while the app
     * is in the background, and phoneCall without its permissions.
     *
     * @param talking a call other than a ringing incoming one exists
     */
    static List<Integer> typeAttempts(int declared, boolean hasCall, boolean talking, boolean microphoneGranted) {
        List<Integer> attempts = new ArrayList<>();
        int idle = idleTypes(declared);
        if (talking && microphoneGranted) attempts.add(idle | declared & (PHONE_CALL | MICROPHONE));
        if (hasCall && !attempts.contains(idle | declared & PHONE_CALL)) {
            attempts.add(idle | declared & PHONE_CALL);
        }
        if (!attempts.contains(idle)) attempts.add(idle);
        return attempts;
    }

    /** The permission Android 14 requires for each declared type that is used without a call. */
    static List<String> typePermissions(int types) {
        String[] names = {"DATA_SYNC", "MEDIA_PLAYBACK", "PHONE_CALL", "LOCATION", "CONNECTED_DEVICE",
                "MEDIA_PROJECTION", "CAMERA", "MICROPHONE", "HEALTH", "REMOTE_MESSAGING", "SYSTEM_EXEMPTED"};
        List<String> permissions = new ArrayList<>();
        for (int bit = 0; bit < names.length; bit++) {
            if ((types & 1 << bit) != 0) permissions.add("android.permission.FOREGROUND_SERVICE_" + names[bit]);
        }
        if ((types & 1 << 30) != 0) permissions.add("android.permission.FOREGROUND_SERVICE_SPECIAL_USE");
        return permissions;
    }

    static boolean isRinging(Map<String, Object> call) {
        Object state = call.get("state");
        return "incoming".equals(call.get("direction"))
                && ("IncomingReceived".equals(state) || "IncomingEarlyMedia".equals(state));
    }

    /** The first ringing call of the snapshot, or null. */
    static Map<String, Object> ringingCall(List<Map<String, Object>> calls) {
        for (Map<String, Object> call : calls) if (isRinging(call)) return call;
        return null;
    }

    /** The call to show as active: the one with media, else any that is not ringing. */
    static Map<String, Object> activeCall(List<Map<String, Object>> calls) {
        Map<String, Object> other = null;
        for (Map<String, Object> call : calls) {
            if (isRinging(call)) continue;
            if (Objects.equals(call.get("state"), "StreamsRunning")) return call;
            if (other == null) other = call;
        }
        return other;
    }

    /**
     * Proves that an Answer intent comes from this plugin's notification: other
     * apps can start the launch activity. Each token works once.
     */
    static final class AnswerTokens {
        private final Map<String, String> byCall = new HashMap<>();

        String tokenFor(String callId) {
            return byCall.computeIfAbsent(callId, key -> UUID.randomUUID().toString());
        }

        /** The call of the token, or null. */
        String consume(String token) {
            if (token == null) return null;
            for (Map.Entry<String, String> entry : byCall.entrySet()) {
                if (entry.getValue().equals(token)) {
                    String callId = entry.getKey();
                    byCall.remove(callId);
                    return callId;
                }
            }
            return null;
        }

        void retain(Set<String> callIds) {
            byCall.keySet().retainAll(callIds);
        }
    }
}
