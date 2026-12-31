package dev.riaz.linphone_sdk_flutter_android;

import java.util.Map;

/** Which Flutter engine gets the host that the foreground service keeps. */
public final class VerifySipHost {
    private static final class Engine implements SipHost.Client {
        SipHost host;

        /** What the plugin does when it needs its host. */
        SipHost use() {
            host = SipHost.use(null, host, this);
            return host;
        }

        @Override public void queueEvent(SipHost origin, String kind, String state, String id,
                String remoteUri, String remoteDisplayName, Map<String, Object> conference,
                Map<String, Object> details, String accountId) {}

        @Override public void onKeptHostFree() {
            use();
        }

        void detach() {
            host.detach();
            host = null;
        }
    }

    public static void main(String[] args) {
        Engine first = new Engine();
        SipHost.kept = first.use(); // As startService does.

        Engine second = new Engine();
        Engine third = new Engine();
        check(second.use() != SipHost.kept && third.use() != SipHost.kept, "a used host is not shared");
        check(second.use() != SipHost.kept, "nor taken while it is used");

        first.detach();
        check(second.host == SipHost.kept && SipHost.kept.client == second,
                "a waiting engine takes over without having to call");
        check(third.host != SipHost.kept, "only one takes over");

        second.detach();
        check(third.host == SipHost.kept && SipHost.kept.client == third, "then the next one");

        third.detach();
        check(SipHost.kept.client == null, "the service keeps the host without an engine");
        check(new Engine().use() == SipHost.kept, "a later engine takes it over");

        System.out.println("Verified the handover of the kept SIP host between Flutter engines.");
    }

    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }
}
