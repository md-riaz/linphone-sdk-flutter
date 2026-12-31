package dev.riaz.linphone_sdk_flutter_android;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Tests the pure decisions of the foreground service. */
public final class VerifyForegroundServicePolicy {
    private static final int SPECIAL_USE = 1 << 30;
    private static final int PHONE = ForegroundServicePolicy.PHONE_CALL;
    private static final int MIC = ForegroundServicePolicy.MICROPHONE;

    public static void main(String[] args) {
        types();
        calls();
        tokens();
        System.out.println("PASS: Android foreground service types, call selection and answer tokens.");
    }

    private static void types() {
        int all = SPECIAL_USE | PHONE | MIC;
        check(ForegroundServicePolicy.idleTypes(all) == SPECIAL_USE, "idle drops phoneCall and microphone");
        check(attempts(all, false, false, true, SPECIAL_USE), "idle");
        check(attempts(all, true, false, true, SPECIAL_USE | PHONE, SPECIAL_USE), "ringing has no microphone");
        check(attempts(all, true, true, true, all, SPECIAL_USE | PHONE, SPECIAL_USE), "talking");
        check(attempts(all, true, true, false, SPECIAL_USE | PHONE, SPECIAL_USE), "no microphone permission");
        check(attempts(SPECIAL_USE, true, true, true, SPECIAL_USE), "only declared types");
        check(attempts(PHONE | MIC, true, true, true, PHONE | MIC, PHONE, 0), "no idle type");
        check(ForegroundServicePolicy.typePermissions(SPECIAL_USE | 1).equals(Arrays.asList(
                "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
                "android.permission.FOREGROUND_SERVICE_SPECIAL_USE")), "type permissions");
    }

    private static boolean attempts(int declared, boolean hasCall, boolean talking, boolean mic,
                                    Integer... expected) {
        return ForegroundServicePolicy.typeAttempts(declared, hasCall, talking, mic)
                .equals(Arrays.asList(expected));
    }

    private static void calls() {
        Map<String, Object> ringing = call("a", "incoming", "IncomingReceived");
        Map<String, Object> early = call("b", "incoming", "IncomingEarlyMedia");
        Map<String, Object> outgoing = call("c", "outgoing", "OutgoingRinging");
        Map<String, Object> held = call("d", "incoming", "Paused");
        Map<String, Object> media = call("e", "outgoing", "StreamsRunning");
        List<Map<String, Object>> none = Collections.emptyList();
        check(ForegroundServicePolicy.ringingCall(none) == null
                && ForegroundServicePolicy.activeCall(none) == null, "no calls");
        check(ForegroundServicePolicy.ringingCall(Arrays.asList(held, ringing)) == ringing
                && ForegroundServicePolicy.ringingCall(Arrays.asList(early)) == early
                && ForegroundServicePolicy.ringingCall(Arrays.asList(outgoing, held)) == null,
                "only incoming calls ring");
        check(ForegroundServicePolicy.activeCall(Arrays.asList(ringing, held, media)) == media
                && ForegroundServicePolicy.activeCall(Arrays.asList(ringing, outgoing)) == outgoing
                && ForegroundServicePolicy.activeCall(Arrays.asList(ringing)) == null, "active call");
    }

    private static Map<String, Object> call(String id, String direction, String state) {
        return Map.of("id", id, "direction", direction, "state", state);
    }

    private static void tokens() {
        ForegroundServicePolicy.AnswerTokens tokens = new ForegroundServicePolicy.AnswerTokens();
        String first = tokens.tokenFor("a");
        check(first.equals(tokens.tokenFor("a")), "a notification update keeps the token");
        check(!first.equals(tokens.tokenFor("b")), "one token per call");
        check(tokens.consume(null) == null && tokens.consume("guess") == null, "unknown token");
        check("a".equals(tokens.consume(first)) && tokens.consume(first) == null, "one use");
        check(!first.equals(tokens.tokenFor("a")), "a new token after use");
        String second = tokens.tokenFor("b");
        tokens.retain(Set.of("a"));
        check(tokens.consume(second) == null, "a call that stopped ringing");
    }

    private static void check(boolean value, String label) {
        if (!value) throw new AssertionError(label);
    }
}
