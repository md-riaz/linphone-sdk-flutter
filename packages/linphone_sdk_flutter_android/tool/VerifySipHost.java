package dev.riaz.linphone_sdk_flutter_android;

import java.lang.reflect.Field;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Proxy;
import java.util.List;
import java.util.Map;

import org.linphone.core.Call;
import org.linphone.core.Core;
import org.linphone.core.CoreListenerStub;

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

    public static void main(String[] args) throws Exception {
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
        Engine later = new Engine();
        check(later.use() == SipHost.kept, "a later engine takes it over");

        later.detach();
        endCall(SipHost.kept.engine);
        Engine after = new Engine();
        List<Map<String, Object>> ended = after.use().engine.takeEndedCalls();
        check(ended.size() == 1 && "incoming".equals(ended.get(0).get("direction")),
                "a call that ended without a Flutter engine is there for the next one: " + ended);
        check(after.host.engine.takeEndedCalls().isEmpty(), "and is taken once");

        System.out.println("Verified the handover of the kept SIP host between Flutter engines.");
    }

    /** An incoming call that the SDK reports as ended. */
    private static void endCall(LinphoneSipEngine engine) throws ReflectiveOperationException {
        Core core = proxy(Core.class, (o, m, a) -> {
            if ("getNativePointer".equals(m.getName())) return 1L;
            throw new AssertionError("Unexpected Core: " + m);
        });
        Call call = proxy(Call.class, (o, m, a) -> {
            switch (m.getName()) {
                case "getNativePointer": return 2L;
                case "getDir": return Call.Dir.Incoming;
                case "getState": return Call.State.End;
                default: return null;
            }
        });
        Field owned = LinphoneSipEngine.class.getDeclaredField("core");
        owned.setAccessible(true);
        owned.set(engine, core);
        Field listener = LinphoneSipEngine.class.getDeclaredField("nativeListener");
        listener.setAccessible(true);
        ((CoreListenerStub) listener.get(engine)).onCallStateChanged(core, call, Call.State.End, "");
    }

    private static <T> T proxy(Class<T> type, InvocationHandler handler) {
        return type.cast(Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[]{type}, handler));
    }

    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }
}
