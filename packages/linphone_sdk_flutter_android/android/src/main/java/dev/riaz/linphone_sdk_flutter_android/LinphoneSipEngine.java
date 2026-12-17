package dev.riaz.linphone_sdk_flutter_android;

import android.content.Context;
import android.os.Handler;

import org.linphone.core.Account;
import org.linphone.core.AccountParams;
import org.linphone.core.Address;
import org.linphone.core.AuthInfo;
import org.linphone.core.Call;
import org.linphone.core.CallParams;
import org.linphone.core.Core;
import org.linphone.core.CoreListenerStub;
import org.linphone.core.Factory;
import org.linphone.core.GlobalState;
import org.linphone.core.RegistrationState;
import org.linphone.core.TransportType;
import org.linphone.core.VideoActivationPolicy;

/** Access only on the owning Android looper, including SDK callbacks. */
final class LinphoneSipEngine {
    interface Listener {
        void stateChanged(String kind, String state);
    }

    static final class Failure extends RuntimeException {
        private static final long serialVersionUID = 1L;
        final String code;

        Failure(String code, String message) {
            super(message);
            this.code = code;
        }
    }

    private static final long UNREGISTER_TIMEOUT_MS = 8000L;

    private final Context context;
    private final Handler worker;
    private final Listener listener;
    private Core core;
    private boolean ownershipFenced;
    private Account account;
    private Account retiring;
    private final Runnable expireRetiring = this::clearRetiring;

    LinphoneSipEngine(Context context, Handler worker, Listener listener) {
        this.context = context;
        this.worker = worker;
        this.listener = listener;
    }

    private final CoreListenerStub nativeListener = new CoreListenerStub() {
        @Override public void onAccountRegistrationStateChanged(
                Core source, Account changed, RegistrationState state, String message) {
            if (source.getNativePointer() != pointer(core)) return;
            if (same(account, changed) || same(retiring, changed)) {
                listener.stateChanged("registration", state.name());
            }
            if (same(retiring, changed) &&
                    (state == RegistrationState.Cleared || state == RegistrationState.Failed)) {
                // Do not mutate the core from inside its native notification.
                worker.removeCallbacks(expireRetiring);
                worker.post(expireRetiring);
            }
        }

        @Override public void onCallStateChanged(
                Core source, Call call, Call.State state, String message) {
            if (source.getNativePointer() == pointer(core)) {
                listener.stateChanged("call", state.name());
            }
        }
    };

    void replayState(Listener target) {
        if (account != null) {
            target.stateChanged("registration", account.getState().name());
        } else if (retiring != null) {
            target.stateChanged("registration", retiring.getState().name());
        } else {
            target.stateChanged("registration", RegistrationState.None.name());
        }
        Call call = activeCall();
        target.stateChanged("call", call == null ? Call.State.Idle.name() : call.getState().name());
    }

    void register(String identityValue, String registrarValue, String username,
                  String password, String transportValue) {
        if (account != null) {
            throw new Failure("ACCOUNT_EXISTS", "Unregister the current SIP account first.");
        }
        if (retiring != null) {
            throw new Failure("UNREGISTER_PENDING", "The previous account is still unregistering.");
        }
        ensureNoCall();
        TransportType transport;
        switch (transportValue) {
            case "udp": transport = TransportType.Udp; break;
            case "tcp": transport = TransportType.Tcp; break;
            case "tls": transport = TransportType.Tls; break;
            default: throw new Failure("INVALID_ARGUMENT", "Use SIP transport udp, tcp, or tls.");
        }
        if (registrarValue.regionMatches(true, 0, "sips:", 0, 5) && transport != TransportType.Tls) {
            throw new Failure("INVALID_ARGUMENT", "A SIPS registrar requires TLS.");
        }
        Core engine = startCore();
        Factory factory = Factory.instance();
        Address identity = parseAddress(factory, identityValue, true);
        Address registrar = parseAddress(factory, registrarValue, false);
        check(registrar.setTransport(transport), "The registrar transport could not be applied.");

        AccountParams parameters = engine.createAccountParams();
        check(parameters.setIdentityAddress(identity), "The SDK rejected the SIP identity.");
        check(parameters.setServerAddress(registrar), "The SDK rejected the SIP registrar.");
        parameters.setOutboundProxyEnabled(true);
        parameters.setPushNotificationAllowed(false);
        parameters.setRemotePushNotificationAllowed(false);
        parameters.setRegisterEnabled(true);

        // Match SDK account lookup by SIP identity user; the supplied
        // username is the actual Digest authentication user ID.
        String identityUser = identity.getUsername();
        AuthInfo credential = factory.createAuthInfo(identityUser,
                identityUser.equals(username) ? null : username,
                password, null, null, identity.getDomain());
        Account candidate = engine.createAccount(parameters);
        // Set these before addAccount: registration callbacks may be synchronous.
        account = candidate;
        boolean added = false;
        try {
            engine.addAuthInfo(credential);
            check(engine.addAccount(candidate), "The SDK rejected the SIP account.");
            added = true;
            engine.setDefaultAccount(candidate);
        } catch (RuntimeException | LinkageError failure) {
            account = null;
            if (added) engine.removeAccount(candidate);
            // Only this plugin supplies credentials to its private core.
            engine.clearAllAuthInfo();
            throw failure;
        }
    }

    void unregister() {
        if (account == null) return;
        ensureNoCall();
        Account removing = account;
        account = null;
        retiring = removing;
        try {
            // SDK removeAccount sends an unregister. Keep the credential for
            // potential challenge/response until the operation ends.
            core.removeAccount(removing);
        } catch (RuntimeException | LinkageError failure) {
            retiring = null;
            account = removing;
            throw failure;
        }
        worker.postDelayed(expireRetiring, UNREGISTER_TIMEOUT_MS);
    }

    private void clearRetiring() {
        if (retiring == null) return;
        worker.removeCallbacks(expireRetiring);
        retiring = null;
        try {
            if (core != null) core.clearAllAuthInfo();
        } catch (RuntimeException | LinkageError failure) {
            // Do not reuse a core that may still contain a stale credential.
            try {
                close();
            } catch (RuntimeException | LinkageError suppressed) {
                // The Flutter side still receives local cleared/idle states.
            }
        }
        // None is local state only. A native Cleared callback is the SDK's
        // deregistration status and is passed through unchanged above.
        listener.stateChanged("registration", RegistrationState.None.name());
    }

    void dial(String uri) {
        if (account == null || account.getState() != RegistrationState.Ok) {
            throw new Failure("NOT_REGISTERED", "Wait for SIP registration to succeed.");
        }
        ensureNoCall();
        Address destination = parseAddress(Factory.instance(), uri, true);
        core.setMicEnabled(true);
        if (core.inviteAddressWithParams(destination, audioParams(null)) == null) {
            throw new Failure("SDK_REJECTED", "The SDK could not start the call.");
        }
    }

    void answer() {
        Call call = requireCall();
        if (call.getState() != Call.State.IncomingReceived) {
            throw new Failure("CALL_NOT_RINGING", "There is no incoming call to answer.");
        }
        core.setMicEnabled(true);
        check(call.acceptWithParams(audioParams(call)), "The SDK could not answer the call.");
    }

    void hangUp() {
        check(requireCall().terminate(), "The SDK could not end the call.");
    }

    void mute(boolean muted) {
        requireCall();
        core.setMicEnabled(!muted);
    }

    void shutdown() {
        try {
            close();
        } finally {
            listener.stateChanged("registration", RegistrationState.None.name());
            listener.stateChanged("call", Call.State.Idle.name());
        }
    }

    void close() {
        worker.removeCallbacks(expireRetiring);
        Core closing = core;
        core = null;
        account = null;
        retiring = null;
        if (closing == null) {
            AndroidCoreOwnership.release(this);
            return;
        }
        boolean stopped = false;
        try {
            try {
                closing.removeListener(nativeListener);
            } finally {
                if (closing.getGlobalState() == GlobalState.On) closing.stop();
                GlobalState state = closing.getGlobalState();
                stopped = state == GlobalState.Off || state == GlobalState.Ready;
                if (!stopped) throw new Failure("SDK_STOP_FAILED", "The SIP Core did not finish stopping.");
            }
        } finally {
            ownershipFenced = !stopped;
            if (stopped) {
                AndroidCoreOwnership.release(this);
            } else {
                // Never hand the process-global Android SDK to the public adapter
                // while this Core might still be active.
                core = closing;
            }
        }
    }

    private Core startCore() {
        if (ownershipFenced) throw new Failure("SDK_STOP_FAILED", "Shut down the previous SIP Core first.");
        if (core != null) return core;
        if (!AndroidCoreOwnership.claim(this)) {
            throw new Failure("SDK_IN_USE", "Another session is using the Android SIP SDK.");
        }
        Core starting = null;
        try {
            Factory factory = Factory.instance();
            starting = factory.createCoreWithConfig(factory.createConfig(null), context);
            core = starting;
            starting.setAutoIterateEnabled(true);
            starting.setPushNotificationEnabled(false);
            starting.verifyServerCertificates(true);
            starting.verifyServerCn(true);
            starting.setMaxCalls(1);
            starting.setVideoCaptureEnabled(false);
            starting.setVideoDisplayEnabled(false);
            VideoActivationPolicy video = factory.createVideoActivationPolicy();
            video.setAutomaticallyAccept(false);
            video.setAutomaticallyInitiate(false);
            starting.setVideoActivationPolicy(video);
            starting.addListener(nativeListener);
            check(starting.start(), "Liblinphone could not start.");
            return starting;
        } catch (RuntimeException | LinkageError failure) {
            try {
                close();
            } catch (RuntimeException | LinkageError suppressed) {
                // If stop failed, retain the owner fence rather than running two Cores.
            }
            throw failure;
        }
    }

    private CallParams audioParams(Call call) {
        CallParams parameters = core.createCallParams(call);
        if (parameters == null) throw new Failure("SDK_REJECTED", "Could not configure call audio.");
        parameters.setAudioEnabled(true);
        parameters.setVideoEnabled(false);
        return parameters;
    }

    private Call activeCall() {
        if (core == null || ownershipFenced) return null;
        for (Call call : core.getCalls()) {
            Call.State state = call.getState();
            if (state != Call.State.End && state != Call.State.Error && state != Call.State.Released) {
                return call;
            }
        }
        return null;
    }

    private Call requireCall() {
        Call call = activeCall();
        if (call == null) throw new Failure("NO_CALL", "There is no active call.");
        return call;
    }

    private void ensureNoCall() {
        if (activeCall() != null) {
            throw new Failure("CALL_ACTIVE", "End the current call first.");
        }
    }

    private static Address parseAddress(Factory factory, String uri, boolean requireUser) {
        if (uri.indexOf('\r') >= 0 || uri.indexOf('\n') >= 0 ||
                (!uri.regionMatches(true, 0, "sip:", 0, 4) &&
                 !uri.regionMatches(true, 0, "sips:", 0, 5))) {
            throw new Failure("INVALID_ARGUMENT", "Use a valid SIP or SIPS URI.");
        }
        Address address = factory.createAddress(uri);
        if (address == null || address.getDomain() == null ||
                (requireUser && address.getUsername() == null)) {
            throw new Failure("INVALID_ARGUMENT", "Use a valid SIP or SIPS URI.");
        }
        return address;
    }

    private static boolean same(Account left, Account right) {
        return left != null && right != null && left.getNativePointer() == right.getNativePointer();
    }

    private static long pointer(Core core) {
        return core == null ? 0L : core.getNativePointer();
    }

    private static void check(int result, String message) {
        if (result != 0) throw new Failure("SDK_REJECTED", message);
    }
}
