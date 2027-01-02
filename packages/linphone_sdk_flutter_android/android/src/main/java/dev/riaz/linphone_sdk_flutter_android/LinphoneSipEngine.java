package dev.riaz.linphone_sdk_flutter_android;

import android.content.Context;
import android.os.Handler;

import java.io.File;
import java.io.IOException;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicLong;
import java.util.regex.Pattern;

import org.linphone.core.Account;
import org.linphone.core.AccountParams;
import org.linphone.core.Address;
import org.linphone.core.AuthInfo;
import org.linphone.core.AudioDevice;
import org.linphone.core.Call;
import org.linphone.core.CallLog;
import org.linphone.core.CallParams;
import org.linphone.core.CallStats;
import org.linphone.core.Conference;
import org.linphone.core.ConferenceParams;
import org.linphone.core.Config;
import org.linphone.core.Core;
import org.linphone.core.CoreListenerStub;
import org.linphone.core.ErrorInfo;
import org.linphone.core.Factory;
import org.linphone.core.GlobalState;
import org.linphone.core.LoggingService;
import org.linphone.core.MediaDirection;
import org.linphone.core.MediaEncryption;
import org.linphone.core.NatPolicy;
import org.linphone.core.PayloadType;
import org.linphone.core.Reason;
import org.linphone.core.RegistrationState;
import org.linphone.core.TransportType;
import org.linphone.core.VideoActivationPolicy;

/** Access only on the owning Android looper, including SDK callbacks. */
final class LinphoneSipEngine {
    interface Listener {
        /** The details of a registration are its SIP result. */
        void stateChanged(String kind, String state, String id, String remoteUri,
                          String remoteDisplayName, Map<String, Object> conference,
                          Map<String, Object> details, String accountId);
        default void stateChanged(String kind, String state, String id) {
            stateChanged(kind, state, id, null, null, null, null, null);
        }
        default void conferenceChanged(String state, String id, Map<String, Object> conference) {
            stateChanged("conference", state, id, null, null, conference, null, null);
        }
        // A separate internal kind keeps the ID apart from per-call recording events.
        default void conferenceRecordingChanged(String state, String conferenceId) {
            stateChanged("conferenceRecording", state, conferenceId);
        }
        default void registrationChanged(String state, String accountId, Map<String, Object> result) {
            stateChanged("registration", state, null, null, null, null, result, accountId);
        }
        default void stateChanged(String kind, String state) {
            stateChanged(kind, state, null, null, null, null, null, null);
        }
        /** Entries wait in {@link LinphoneSipEngine#logs}. Called on any thread. */
        default void logsAvailable() {}
    }

    /** The two SDK objects made from text. Host tests replace them: the SDK factory is native. */
    interface Sdk {
        Address address(String uri);
        AuthInfo credential(String username, String userId, String password, String realm, String domain);
    }

    private static final Sdk LIBLINPHONE = new Sdk() {
        @Override public Address address(String uri) {
            return Factory.instance().createAddress(uri);
        }
        @Override public AuthInfo credential(
                String username, String userId, String password, String realm, String domain) {
            return Factory.instance().createAuthInfo(username, userId, password, null, realm, domain);
        }
    };

    /** One account of the private Core. It keeps no username or password of the caller. */
    private static final class SipAccount {
        // Also the order in which the accounts were added.
        final long number = NEXT_ID.getAndIncrement();
        final String id = "account-" + number;
        final Account account;
        final String identity;
        // The identity's user and domain, which also index its credential.
        final String user;
        final String domain;
        // Set when the account starts to unregister.
        Runnable expire;
        // Set when removeAccount removes it, and when its last event was reported.
        boolean removedById;
        boolean ended;

        SipAccount(Account account, String identity, String user, String domain) {
            this.account = account;
            this.identity = identity;
            this.user = user;
            this.domain = domain;
        }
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
    private static final long AUDIO_SAMPLE_MS = 1000L;
    private static final int MAX_CALLS = 8;
    private static final int MAX_ENDED_CALLS = 100;
    private static final Pattern STUN_SERVER = Pattern.compile("[A-Za-z0-9.\\-]+(:\\d{1,5})?");
    private static final String STANDALONE_ECHO_CANCELLER = "MSSpeexEC";
    private static final String MIXER_ECHO_CANCELLER = "MSWebRTCAEC";
    private static final String NOISE_SUPPRESSOR = "MSNoiseSuppressor";
    // Marks the TURN credential, which has no realm of its own. The SDK never
    // answers a SIP challenge with it.
    private static final String TURN_REALM = "linphone_sdk_flutter.turn";
    private static final Pattern TURN_HOST = Pattern.compile("[A-Za-z0-9.\\-]+");
    private static final Pattern HEADER_NAME = Pattern.compile("[A-Za-z0-9\\-.!%*_+`'~]+");
    // Headers that the SIP stack writes itself, with their compact forms.
    private static final Set<String> STACK_HEADERS = new HashSet<>(Arrays.asList(
            "from", "f", "to", "t", "via", "v", "contact", "m", "call-id", "i", "cseq", "route",
            "record-route", "max-forwards", "authorization", "proxy-authorization",
            "content-length", "l", "content-type", "c", "expires", "allow", "supported", "k", "require"));
    // Who speaks in the conference: a level above this in dBm0, until so many
    // samples below it. The key of the local user is no call's pointer.
    private static final long SPEAKER_SAMPLE_MS = 200L;
    private static final float SPEAKING_DB = -35f;
    private static final int QUIET_SAMPLES = 3;
    private static final long LOCAL_USER = 0L;
    // What the SDK returns when it has no level.
    private static final float NO_LEVEL = -120f;
    // Never expose SDK memory addresses or reuse a public ID after shutdown.
    private static final AtomicLong NEXT_ID = new AtomicLong(1L);

    private final Context context;
    private final Handler worker;
    private final Listener listener;
    // Volatile for hasCore.
    private volatile Core core;
    private boolean ownershipFenced;
    private Sdk sdk = LIBLINPHONE;
    // In the order added, and those that are still unregistering.
    private final List<SipAccount> accounts = new ArrayList<>();
    private final List<SipAccount> retiring = new ArrayList<>();
    // The account that register added and unregister removes.
    private SipAccount registered;
    private SipAccount unregistering;
    private final Map<Long, String> callAccounts = new HashMap<>();
    private final Map<Long, String> callIds = new HashMap<>();
    private final Set<Long> dndCalls = new HashSet<>();
    private final Map<Long, File> recordings = new HashMap<>();
    // The path each call was armed with, and of those, where a recording was started.
    private final Map<Long, String> armedPaths = new HashMap<>();
    private final Map<Long, String> recordedPaths = new HashMap<>();
    // The calls that setCallMicrophoneMuted muted.
    private final Set<Long> mutedCalls = new HashSet<>();
    // The calls that setCallSpeakerMuted muted.
    private final Set<Long> speakerMutedCalls = new HashSet<>();
    // Those speaking in the conference, with their quiet samples since.
    private final Map<Long, Integer> speakers = new HashMap<>();
    private boolean turnConfigured;
    private boolean rootCaReplaced;
    private String defaultRootCa;
    // Set while logs are on.
    private Integer savedLogMask;
    /** Safe on any thread. */
    final SipLogs logs;
    // Oldest first, until taken. It outlives the Flutter engine with this engine.
    private final ArrayDeque<Map<String, Object>> endedCalls = new ArrayDeque<>();
    private File recordingDirectory;
    private boolean doNotDisturb;
    private Conference conference;
    private String conferenceId;
    private Map<String, Object> reportedConference;
    private File conferenceRecording;
    private LoggingService loggingService;
    private final ConferenceAudioSummary.Faults audioFaults = new ConferenceAudioSummary.Faults();
    // The first exists as long as the conference. The second is the one to report.
    private ConferenceAudioSummary runningAudio;
    private ConferenceAudioSummary audioSummary;
    private final ManagedPlayback playback;
    private boolean ringtoneReplaced;
    private String defaultRingtone;
    private final Runnable sampleAudio = this::sampleConferenceAudio;
    private final Runnable sampleSpeakers = this::sampleConferenceSpeakers;

    LinphoneSipEngine(Context context, Handler worker, Listener listener) {
        this.context = context;
        this.worker = worker;
        this.listener = listener;
        playback = new ManagedPlayback(worker);
        logs = new SipLogs(listener::logsAvailable);
    }

    private final CoreListenerStub nativeListener = new CoreListenerStub() {
        @Override public void onAccountRegistrationStateChanged(
                Core source, Account changed, RegistrationState state, String message) {
            if (source.getNativePointer() != pointer(core)) return;
            SipAccount active = find(accounts, changed);
            SipAccount removed = active == null ? find(retiring, changed) : null;
            SipAccount known = active == null ? removed : active;
            if (known == null || known.ended) return;
            listener.registrationChanged(state.name(), known.id, registrationResult(changed));
            // The SDK ends a removed account that was not registered with None.
            if (removed != null &&
                    (state == RegistrationState.Cleared || state == RegistrationState.Failed
                            || state == RegistrationState.None && removed.removedById)) {
                removed.ended = removed.removedById;
                // Do not mutate the core from inside its native notification.
                worker.removeCallbacks(removed.expire);
                worker.post(removed.expire);
            }
        }

        @Override public void onCallCreated(Core source, Call call) {
            if (source.getNativePointer() != pointer(core)) return;
            // Free the speaker before the SDK rings. A call that do-not-disturb
            // rejects does not ring and must not be noticed.
            if (!doNotDisturb || call.getDir() != Call.Dir.Incoming) playback.stop();
        }

        @Override public void onTransferStateChanged(Core source, Call call, Call.State state) {
            if (source.getNativePointer() != pointer(core) || ownershipFenced) return;
            long pointer = call.getNativePointer();
            if (callIds.containsKey(pointer) && !dndCalls.contains(pointer)) emitCall(listener, call);
        }

        @Override public void onAudioDeviceChanged(Core source, AudioDevice device) {
            if (source.getNativePointer() != pointer(core) || ownershipFenced) return;
            for (Call call : core.getCalls()) if (isLive(call)) emitCall(listener, call);
        }

        @Override public void onAudioDevicesListUpdated(Core source) {
            if (source.getNativePointer() != pointer(core) || ownershipFenced) return;
            listener.stateChanged("audioDevices", "Changed");
        }

        @Override public void onCallStateChanged(
                Core source, Call call, Call.State state, String message) {
            if (source.getNativePointer() != pointer(core) || ownershipFenced) return;
            long pointer = call.getNativePointer();
            if (doNotDisturb && isIncomingRinging(state) && dndCalls.add(pointer)) {
                // Do not reenter the SIP engine while it dispatches a callback.
                worker.post(() -> declineDoNotDisturb(source, call));
            }
            if (!dndCalls.contains(pointer)) {
                // Before the event, so that its handler can take the call.
                if (state == Call.State.End || state == Call.State.Error) keepEndedCall(call);
                // The SDK can lose the mute while it sets up the call's media.
                else if (isLive(call)) {
                    applyCallMute(call);
                    applySpeakerMute(call);
                }
                emitCall(listener, call, state.name(), state);
            }
            if (state == Call.State.Released) {
                dndCalls.remove(pointer);
                File output = recordings.remove(pointer);
                if (output != null) {
                    // SDK closes the recorder with the call's media stream.
                    listener.stateChanged("recording", ManagedRecordingWav.isFinalized(output) ? "Stopped" : "Failed",
                            idFor(call));
                }
                callIds.remove(pointer);
                callAccounts.remove(pointer);
                armedPaths.remove(pointer);
                recordedPaths.remove(pointer);
                mutedCalls.remove(pointer);
                speakerMutedCalls.remove(pointer);
            }
            // Another call can take the audio and leave the mixer. The SDK updates
            // conference membership and the joined flag around this callback.
            if (conference != null) worker.post(LinphoneSipEngine.this::syncConference);
        }

        @Override public void onConferenceStateChanged(
                Core source, Conference changed, Conference.State state) {
            if (source.getNativePointer() != pointer(core) || !ownsConference(changed)) return;
            emitConference(state.name(), state);
            if (state == Conference.State.Deleted || state == Conference.State.Terminated
                    || state == Conference.State.CreationFailed) clearConference();
        }
    };

    void replayState(Listener target) {
        List<SipAccount> listed = listedAccounts();
        for (SipAccount entry : listed) replayAccount(target, entry);
        if (listed.isEmpty()) {
            target.stateChanged("registration", RegistrationState.None.name());
        }
        if (activeCall() == null) {
            target.stateChanged("call", Call.State.Idle.name());
        } else {
            for (Call call : core.getCalls()) {
                if (isLive(call)) emitCall(target, call);
            }
        }
        if (conference != null) {
            Conference.State state = conference.getState();
            target.conferenceChanged(state.name(), conferenceId, conferenceSnapshot(state));
            if (conferenceRecording != null) target.conferenceRecordingChanged("Started", conferenceId);
        }
        for (long pointer : recordings.keySet()) {
            String id = callIds.get(pointer);
            if (id != null) target.stateChanged("recording", "Started", id);
        }
    }

    /** Also those that are still being removed, in the order added. */
    private List<SipAccount> listedAccounts() {
        List<SipAccount> listed = new ArrayList<>(accounts);
        for (SipAccount entry : retiring) if (!entry.ended) listed.add(entry);
        listed.sort(Comparator.comparingLong(entry -> entry.number));
        return listed;
    }

    private static void replayAccount(Listener target, SipAccount entry) {
        target.registrationChanged(entry.account.getState().name(), entry.id,
                registrationResult(entry.account));
    }

    void register(String identityValue, String registrarValue, String username,
                  String password, String transportValue, String displayName, Long expirySeconds) {
        register(identityValue, registrarValue, username, password, transportValue, displayName,
                expirySeconds, null, null);
    }

    void register(String identityValue, String registrarValue, String username,
                  String password, String transportValue, String displayName, Long expirySeconds,
                  String outboundProxy, Map<String, String> headers) {
        if (registered != null) {
            throw new Failure("ACCOUNT_EXISTS", "Unregister the current SIP account first.");
        }
        if (retiring.contains(unregistering)) {
            throw new Failure("UNREGISTER_PENDING", "The previous account is still unregistering.");
        }
        ensureNoCall();
        registered = add(identityValue, registrarValue, username, password, transportValue,
                displayName, expirySeconds, outboundProxy, headers);
        announce(registered);
    }

    String addAccount(String identityValue, String registrarValue, String username,
                      String password, String transportValue, String displayName, Long expirySeconds) {
        return addAccount(identityValue, registrarValue, username, password, transportValue,
                displayName, expirySeconds, null, null);
    }

    String addAccount(String identityValue, String registrarValue, String username,
                      String password, String transportValue, String displayName, Long expirySeconds,
                      String outboundProxy, Map<String, String> headers) {
        SipAccount added = add(identityValue, registrarValue, username, password, transportValue,
                displayName, expirySeconds, outboundProxy, headers);
        announce(added);
        return added.id;
    }

    // The SDK may report a state while it adds the account. Nothing is reported
    // for an account that is not accepted, so report the state it has now.
    private void announce(SipAccount added) {
        RegistrationState state = added.account.getState();
        if (state != null && state != RegistrationState.None) replayAccount(listener, added);
    }

    private SipAccount add(String identityValue, String registrarValue, String username,
                           String password, String transportValue, String displayName,
                           Long expirySeconds, String outboundProxy,
                           Map<String, String> headers) {
        requireHeaders(headers);
        if (outboundProxy != null && outboundProxy.chars().anyMatch(
                c -> c == 0 || c == '<' || c == '>' || Character.isWhitespace(c))) {
            throw new Failure("INVALID_ARGUMENT", "Use a SIP or SIPS URI as the outbound proxy.");
        }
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
        int expiry = expirySeconds == null ? 0 : wholeSeconds(expirySeconds);
        Core engine = startCore();
        Address identity = parseAddress(identityValue, true);
        Address registrar = parseAddress(registrarValue, false);
        String identityUser = identity.getUsername();
        String domain = identity.getDomain();
        if (hasIdentity(accounts, identityUser, domain)) {
            throw new Failure("ACCOUNT_EXISTS", "This SIP identity already has an account.");
        }
        if (hasIdentity(retiring, identityUser, domain)) {
            throw new Failure("UNREGISTER_PENDING", "The previous account is still unregistering.");
        }
        check(registrar.setTransport(transport), "The registrar transport could not be applied.");
        Address proxy = outboundProxy == null ? null : proxyAddress(outboundProxy, transport);
        String shownName = displayName == null ? "" : displayName.trim();
        if (!shownName.isEmpty()) {
            check(identity.setDisplayName(shownName), "The SDK rejected the display name.");
        }

        AccountParams parameters = engine.createAccountParams();
        check(parameters.setIdentityAddress(identity), "The SDK rejected the SIP identity.");
        // The SDK always sends a REGISTER to the server address, whatever the
        // routes say, so an outbound proxy takes the registrar's place there.
        check(parameters.setServerAddress(proxy == null ? registrar : proxy),
                "The SDK rejected the SIP registrar.");
        parameters.setOutboundProxyEnabled(true);
        if (proxy != null) {
            check(parameters.setRoutesAddresses(new Address[] {proxy}),
                    "The SDK rejected the outbound proxy.");
        }
        parameters.setPushNotificationAllowed(false);
        parameters.setRemotePushNotificationAllowed(false);
        parameters.setRegisterEnabled(true);
        if (expirySeconds != null) parameters.setExpires(expiry);

        // Match SDK account lookup by SIP identity user; the supplied
        // username is the actual Digest authentication user ID.
        AuthInfo credential = sdk.credential(identityUser,
                identityUser.equals(username) ? null : username, password, null, domain);
        Account candidate = engine.createAccount(parameters);
        if (headers != null) headers.forEach(candidate::addCustomHeader);
        SipAccount entry = new SipAccount(candidate, remoteUri(identity), identityUser, domain);
        boolean added = false;
        try {
            engine.addAuthInfo(credential);
            check(engine.addAccount(candidate), "The SDK rejected the SIP account.");
            added = true;
            if (engine.getDefaultAccount() == null) engine.setDefaultAccount(candidate);
        } catch (RuntimeException | LinkageError failure) {
            if (added) engine.removeAccount(candidate);
            removeCredential(entry);
            throw failure;
        }
        accounts.add(entry);
        return entry;
    }

    // Only this plugin supplies credentials to its private core. The identity is
    // unique, so this leaves the credential of every other account alone.
    private void removeCredential(SipAccount entry) {
        for (AuthInfo info : core.getAuthInfoList()) {
            if (entry.user.equals(info.getUsername()) && entry.domain.equals(info.getDomain())) {
                core.removeAuthInfo(info);
            }
        }
    }

    /** Null refreshes every account. */
    void refreshRegistration(String accountId) {
        if (accountId != null) {
            requireAccount(accountId).account.refreshRegister();
            return;
        }
        if (accounts.isEmpty()) throw new Failure("NOT_REGISTERED", "Register a SIP account first.");
        for (SipAccount entry : accounts) entry.account.refreshRegister();
    }

    void unregister() {
        if (registered == null) return;
        // A call of an unknown account may belong to this one.
        for (Call call : liveCalls()) {
            String owner = accountIdOf(call);
            if (owner == null || owner.equals(registered.id)) ensureNoCall();
        }
        SipAccount removing = registered;
        remove(removing);
        unregistering = removing;
    }

    void removeAccount(String accountId) {
        for (SipAccount entry : retiring) {
            if (!entry.ended && entry.id.equals(accountId)) return;
        }
        SipAccount removing = requireAccount(accountId);
        for (Call call : liveCalls()) {
            if (removing.id.equals(accountIdOf(call))) {
                throw new Failure("ACCOUNT_IN_USE", "End the calls of this account first.");
            }
        }
        removing.removedById = true;
        remove(removing);
    }

    private void remove(SipAccount removing) {
        int position = accounts.indexOf(removing);
        accounts.remove(position);
        retiring.add(removing);
        removing.expire = () -> retire(removing);
        try {
            // SDK removeAccount sends an unregister. Keep the credential for
            // potential challenge/response until the operation ends.
            core.removeAccount(removing.account);
        } catch (RuntimeException | LinkageError failure) {
            removing.removedById = false;
            retiring.remove(removing);
            accounts.add(position, removing);
            throw failure;
        }
        if (registered == removing) registered = null;
        if (!removing.ended) {
            // removeAccount of an account with nothing at the server does not wait.
            if (removing.removedById && !awaitsServer(removing.account)) worker.post(removing.expire);
            else worker.postDelayed(removing.expire, UNREGISTER_TIMEOUT_MS);
        }
        // The SDK clears a removed default, and it crashes on a conference without one.
        if (!accounts.isEmpty() && core.getDefaultAccount() == null) {
            core.setDefaultAccount(accounts.get(0).account);
        }
    }

    // Registered, or a REGISTER is unanswered. In the latter case the SDK sends
    // the unregister of a removed account when the answer arrives.
    private static boolean awaitsServer(Account account) {
        RegistrationState state = account.getState();
        return state == RegistrationState.Ok || state == RegistrationState.Progress
                || state == RegistrationState.Refreshing;
    }

    private void retire(SipAccount removed) {
        if (!retiring.remove(removed)) return;
        worker.removeCallbacks(removed.expire);
        // removeAccount ends with Failed when the server did not answer in time.
        boolean unanswered = removed.removedById && !removed.ended && awaitsServer(removed.account);
        List<SipAccount> closed = new ArrayList<>();
        try {
            if (core != null) {
                // Clearing all of them would take the TURN credential too.
                if (accounts.isEmpty() && retiring.isEmpty() && !turnConfigured) core.clearAllAuthInfo();
                else removeCredential(removed);
            }
        } catch (RuntimeException | LinkageError failure) {
            // Do not reuse a core that may still contain a stale credential.
            closed.addAll(accounts);
            closed.addAll(retiring);
            try {
                close();
            } catch (RuntimeException | LinkageError suppressed) {
                // The Flutter side still receives local cleared/idle states.
            }
        }
        closed.add(removed);
        // None is local state only. A native Cleared callback is the SDK's
        // deregistration status and is passed through unchanged above.
        for (SipAccount entry : closed) {
            if (entry.ended) continue;
            RegistrationState last = entry == removed && unanswered
                    ? RegistrationState.Failed : RegistrationState.None;
            listener.registrationChanged(last.name(), entry.id, null);
        }
    }

    /** In the order added. */
    List<Map<String, Object>> getAccounts() {
        List<Map<String, Object>> result = new ArrayList<>();
        for (SipAccount entry : listedAccounts()) {
            Map<String, Object> item = new HashMap<>();
            item.put("id", entry.id);
            item.put("identity", entry.identity);
            item.put("state", entry.account.getState().name());
            Map<String, Object> last = registrationResult(entry.account);
            if (last != null) item.put("result", last);
            result.add(item);
        }
        return result;
    }

    private SipAccount requireAccount(String accountId) {
        for (SipAccount entry : accounts) if (entry.id.equals(accountId)) return entry;
        for (SipAccount entry : retiring) {
            if (!entry.ended && entry.id.equals(accountId)) {
                throw new Failure("NOT_REGISTERED", "This SIP account is being removed.");
            }
        }
        throw new Failure("NOT_FOUND", "This SIP account does not exist.");
    }

    private static boolean hasIdentity(List<SipAccount> entries, String user, String domain) {
        for (SipAccount entry : entries) {
            if (entry.user.equals(user) && entry.domain.equalsIgnoreCase(domain)) return true;
        }
        return false;
    }

    private static SipAccount find(List<SipAccount> entries, Account account) {
        if (account == null) return null;
        for (SipAccount entry : entries) {
            if (entry.account.getNativePointer() == account.getNativePointer()) return entry;
        }
        return null;
    }

    /** Null when the SDK matched no account of this plugin. */
    private String accountIdOf(Call call) {
        long pointer = call.getNativePointer();
        String known = callAccounts.get(pointer);
        if (known != null) return known;
        try {
            CallParams params = call.getParams();
            Account account = params == null ? null : params.getAccount();
            SipAccount entry = find(accounts, account);
            if (entry == null) entry = find(retiring, account);
            if (entry == null) return null;
            callAccounts.put(pointer, entry.id);
            return entry.id;
        } catch (RuntimeException | LinkageError ignored) {
            // Optional like the other call metadata.
            return null;
        }
    }

    private List<Call> liveCalls() {
        List<Call> live = new ArrayList<>();
        if (core == null || ownershipFenced) return live;
        for (Call call : core.getCalls()) if (isLive(call)) live.add(call);
        return live;
    }

    List<String> getManagedCapabilities() {
        return Arrays.asList("multiCall", "recording", "doNotDisturb", "conference", "audioDevices", "transfer",
                "conferencePresence", "conferenceRecording", "conferenceStatistics", "callDetails",
                "callStatistics", "audioCodecs", "natPolicy", "microphoneGain", "ringtone",
                "conferenceMicrophone", "conferenceAudioSummary", "playback", "userAgent",
                "registrationRefresh", "multipleAccounts", "foregroundService", "recordingDirectory",
                "endedCalls", "accountOptions", "incomingCallTimeout", "callMicrophone", "audioLevels",
                "logs", "mediaEncryption", "turn", "accountRouting", "callHeaders", "audioProcessing",
                "callSpeaker", "dtmfMode", "tlsPolicy", "callAudioDevices");
    }

    List<Map<String, Object>> getCalls() {
        List<Map<String, Object>> calls = new ArrayList<>();
        if (core == null || ownershipFenced) return calls;
        for (Call call : core.getCalls()) {
            if (!isLive(call)) continue;
            Map<String, Object> info = new HashMap<>();
            info.put("id", idFor(call));
            info.put("state", call.getState().name());
            info.put("direction", call.getDir() == Call.Dir.Incoming ? "incoming" : "outgoing");
            if (ownsConference(call.getConference())) info.put("conferenceId", conferenceId);
            Address remote = call.getRemoteAddress();
            if (remote != null) {
                String uri = remoteUri(remote);
                if (uri != null) info.put("remoteUri", uri);
                String displayName = remote.getDisplayName();
                if (displayName != null) info.put("remoteDisplayName", displayName);
            }
            info.put("details", callDetails(call, call.getState()));
            String accountId = accountIdOf(call);
            if (accountId != null) info.put("accountId", accountId);
            String armed = armedPaths.get(call.getNativePointer());
            if (armed != null) info.put("recordFilePath", armed);
            putTimes(info, call);
            info.put("microphoneMuted", isCallMuted(call));
            info.put("speakerMuted", speakerMutedCalls.contains(call.getNativePointer()));
            calls.add(info);
        }
        return calls;
    }

    void dial(String uri) {
        ensureNoCall(); // The original single-call method keeps its behavior.
        dialCall(uri, null, null);
    }

    String dialCall(String uri, String recordFilePath, String accountId) {
        return dialCall(uri, recordFilePath, accountId, null);
    }

    String dialCall(String uri, String recordFilePath, String accountId, Map<String, String> headers) {
        requireHeaders(headers);
        if (accountId == null && accounts.size() > 1) {
            throw new Failure("ACCOUNT_REQUIRED", "Choose the SIP account for this call.");
        }
        SipAccount from = accountId != null ? requireAccount(accountId)
                : accounts.isEmpty() ? null : accounts.get(0);
        if (from == null || from.account.getState() != RegistrationState.Ok) {
            throw new Failure("NOT_REGISTERED", "Wait for SIP registration to succeed.");
        }
        if (core.getCalls().length >= MAX_CALLS) {
            throw new Failure("CALL_LIMIT", "The maximum number of SIP calls is active.");
        }
        Address destination = parseAddress(uri, true);
        CallParams params = audioParams(null);
        // The account gives the call its identity, route and transport.
        params.setAccount(from.account);
        if (headers != null) headers.forEach(params::addCustomHeader);
        String armed = armRecording(params, recordFilePath);
        if (activeCall() == null) {
            core.setMicEnabled(true);
            restoreCallMutes();
        }
        Call call = core.inviteAddressWithParams(destination, params);
        if (call == null) throw new Failure("SDK_REJECTED", "The SDK could not start the call.");
        callAccounts.put(call.getNativePointer(), from.id);
        if (armed != null) armedPaths.put(call.getNativePointer(), armed);
        return idFor(call);
    }

    /** From the latest SIP message of the other side that the SDK keeps, or null. */
    String getCallHeader(String callId, String name) {
        requireHeaderName(name);
        CallParams remote = requireCall(callId).getRemoteParams();
        return remote == null ? null : remote.getCustomHeader(name);
    }

    private static void requireHeaderName(String name) {
        if (!HEADER_NAME.matcher(name).matches()) {
            throw new Failure("INVALID_ARGUMENT", "A header name must be a SIP token.");
        }
    }

    private static void requireHeaders(Map<String, String> headers) {
        if (headers == null) return;
        headers.forEach((name, value) -> {
            requireHeaderName(name);
            if (STACK_HEADERS.contains(name.toLowerCase(Locale.ROOT))) {
                throw new Failure("INVALID_ARGUMENT", "This header belongs to the SIP stack.");
            }
            requireOneLine(value);
        });
    }

    private static void requireOneLine(String value) {
        if (value.indexOf('\r') >= 0 || value.indexOf('\n') >= 0 || value.indexOf('\0') >= 0) {
            throw new Failure("INVALID_ARGUMENT", "A value for SIP cannot hold CR, LF or NUL.");
        }
    }

    void answer() {
        accept(requireCall(), null);
    }

    void answerCall(String callId, String recordFilePath) {
        accept(requireCall(callId), recordFilePath);
    }

    private void accept(Call call, String recordFilePath) {
        requireIncoming(call);
        CallParams params = audioParams(call);
        String armed = armRecording(params, recordFilePath);
        // Muted while it rang: answering must not open the microphone.
        if (mutedCalls.contains(call.getNativePointer())) params.setMicEnabled(false);
        boolean anotherLiveCall = false;
        for (Call other : core.getCalls()) {
            if (other.getNativePointer() != call.getNativePointer() && isLive(other)) {
                anotherLiveCall = true;
                break;
            }
        }
        if (!anotherLiveCall) {
            core.setMicEnabled(true);
            restoreCallMutes();
        }
        check(call.acceptWithParams(params), "The SDK could not answer the call.");
        if (armed != null) armedPaths.put(call.getNativePointer(), armed);
    }

    void rejectCall(String callId, String reasonValue) {
        Reason reason;
        switch (reasonValue == null ? "declined" : reasonValue) {
            case "declined": reason = Reason.Declined; break;
            case "busy": reason = Reason.Busy; break;
            default: throw new Failure("INVALID_ARGUMENT", "Reject a call as declined or busy.");
        }
        Call call = requireCall(callId);
        requireIncoming(call);
        check(call.decline(reason), "The SDK could not reject the call.");
    }

    void hangUp() {
        check(requireCall().terminate(), "The SDK could not end the call.");
    }

    void hangUpCall(String callId) {
        check(requireCall(callId).terminate(), "The SDK could not end the call.");
    }

    /** Hang up of the notification, which stands for the whole conference. */
    void endFromNotification(String callId) {
        Call call = requireCall(callId);
        if (ownsConference(call.getConference())) endConference(conferenceId);
        else hangUpCall(callId);
    }

    /** May be read from another thread. */
    boolean hasCore() {
        return core != null;
    }

    void holdCall(String callId) {
        Call call = requireCall(callId);
        if (call.getState() != Call.State.StreamsRunning || call.getConference() != null) {
            throw new Failure("INVALID_CALL_STATE", "Only an active standalone call can be held.");
        }
        requireNoRecording(call);
        check(call.pause(), "The SDK could not hold the call.");
    }

    void resumeCall(String callId) {
        Call call = requireCall(callId);
        if (call.getState() != Call.State.Paused || call.getConference() != null) {
            throw new Failure("INVALID_CALL_STATE", "Only a locally held standalone call can resume.");
        }
        check(call.resume(), "The SDK could not resume the call.");
    }

    void sendDtmf(String callId, String tone) {
        if (tone.length() != 1 || "0123456789*#ABCD".indexOf(tone.charAt(0)) < 0) {
            throw new Failure("INVALID_ARGUMENT", "DTMF is one digit, *, #, or A-D.");
        }
        Call call = requireCall(callId);
        requireStreaming(call);
        check(call.sendDtmf(tone.charAt(0)), "The SDK could not send the DTMF tone.");
    }

    void transferCall(String callId, String uri) {
        Call call = requireTransferLeg(callId);
        Address destination = parseAddress(uri, true);
        check(call.transferTo(destination), "The SDK could not request the blind transfer.");
    }

    void transferCallToCall(String callId, String targetCallId) {
        if (callId.equals(targetCallId)) {
            throw new Failure("INVALID_ARGUMENT", "Transfer between two different established calls.");
        }
        Call call = requireTransferLeg(callId);
        Call target = requireTransferLeg(targetCallId);
        check(call.transferToAnother(target), "The SDK could not request the attended transfer.");
    }

    private Call requireTransferLeg(String callId) {
        Call call = requireCall(callId);
        Call.State state = call.getState();
        if ((state != Call.State.StreamsRunning && state != Call.State.Paused)
                || call.getConference() != null) {
            throw new Failure("INVALID_CALL_STATE", "Transfer requires an established standalone call.");
        }
        requireNoRecording(call);
        return call;
    }

    void setDoNotDisturb(boolean enabled) {
        // The plugin's private Core only. Do not touch Android system DND.
        if (core != null && !ownershipFenced) core.disableCallRinging(enabled);
        doNotDisturb = enabled;
    }

    private void declineDoNotDisturb(Core source, Call call) {
        if (source.getNativePointer() != pointer(core) || ownershipFenced) return;
        long pointer = call.getNativePointer();
        if (!dndCalls.contains(pointer) || !isIncomingRinging(call.getState())) return;
        boolean succeeded = false;
        try {
            succeeded = call.decline(Reason.DoNotDisturb) == 0;
        } catch (RuntimeException | LinkageError ignored) {
            // Do not let a failed vendor operation terminate the owner Looper.
        } finally {
            if (!succeeded && dndCalls.remove(pointer)) {
                playback.stop();
                emitCall(listener, call, "DndRejectFailed", call.getState());
            }
        }
    }

    void startRecording(String callId, String filePath) {
        Call call = requireCall(callId);
        requireStreaming(call);
        if (call.getConference() != null) {
            throw new Failure("INVALID_CALL_STATE", "Use a standalone call for this recording API.");
        }
        if (sdkReportsRecording(call) || recordings.containsKey(call.getNativePointer())) {
            throw new Failure("RECORDING_ACTIVE", "This call is already recording.");
        }
        File output = recordingFile(filePath);
        CallParams params = call.getCurrentParams();
        if (params == null || !output.getPath().equals(params.getRecordFile())) {
            throw new Failure("RECORDING_NOT_ARMED", "Use this recording path when dialing or answering.");
        }
        reserveRecording(output);
        try {
            call.startRecording();
            if (!sdkReportsRecording(call)) {
                call.stopRecording();
                throw new Failure("RECORDING_FAILED", "The SDK did not start the audio recorder.");
            }
            recordings.put(call.getNativePointer(), output);
            recordedPaths.put(call.getNativePointer(), output.getPath());
        } catch (RuntimeException | LinkageError failure) {
            if (output.length() == 0) output.delete();
            throw failure;
        }
        listener.stateChanged("recording", "Started", callId);
    }

    void stopRecording(String callId) {
        Call call = requireCall(callId);
        long pointer = call.getNativePointer();
        File output = recordings.get(pointer);
        if (output == null) {
            throw new Failure("NO_RECORDING", "This call is not recording.");
        }
        call.stopRecording();
        if (sdkReportsRecording(call)) {
            throw new Failure("RECORDING_FAILED", "The SDK did not stop the audio recorder.");
        }
        recordings.remove(pointer);
        if (!ManagedRecordingWav.isFinalized(output)) {
            listener.stateChanged("recording", "Failed", callId);
            throw new Failure("RECORDING_EMPTY", "The SDK did not produce a finalized audio recording.");
        }
        listener.stateChanged("recording", "Stopped", callId);
    }

    void startConferenceRecording(String id, String filePath) {
        Conference current = requireActiveConference(id);
        if (conferenceRecording != null || current.isRecording()) {
            throw new Failure("RECORDING_ACTIVE", "This conference is already recording.");
        }
        File output = recordingFile(filePath);
        reserveRecording(output);
        boolean started = false;
        try {
            // 5.5.49 returns 0 even when the file cannot be opened, so only the
            // finalized file proves that audio was recorded.
            started = current.startRecording(output.getPath()) == 0 && current.isRecording();
        } finally {
            if (!started) {
                try {
                    if (current.isRecording()) current.stopRecording();
                } finally {
                    if (output.length() == 0) output.delete();
                    listener.conferenceRecordingChanged("Failed", id);
                }
            }
        }
        if (!started) throw new Failure("RECORDING_FAILED", "The SDK did not start the audio recorder.");
        conferenceRecording = output;
        listener.conferenceRecordingChanged("Started", id);
    }

    void stopConferenceRecording(String id) {
        Conference current = requireConference(id);
        if (conferenceRecording == null) {
            throw new Failure("NO_RECORDING", "This conference is not recording.");
        }
        current.stopRecording();
        if (current.isRecording()) {
            throw new Failure("RECORDING_FAILED", "The SDK did not stop the audio recorder.");
        }
        if (!reportConferenceRecording()) {
            throw new Failure("RECORDING_EMPTY", "The SDK did not produce a finalized audio recording.");
        }
    }

    /** Closes the recorder while its mixer still exists. Does nothing when idle. */
    private void finalizeConferenceRecording() {
        if (conferenceRecording == null) return;
        try {
            conference.stopRecording();
        } catch (RuntimeException | LinkageError ignored) {
            // Teardown continues; the file check below decides the outcome.
        }
        reportConferenceRecording();
    }

    private boolean reportConferenceRecording() {
        File output = conferenceRecording;
        // Cleared first so that a reentrant SDK callback cannot report it again.
        conferenceRecording = null;
        boolean valid = ManagedRecordingWav.isFinalized(output);
        listener.conferenceRecordingChanged(valid ? "Stopped" : "Failed", conferenceId);
        return valid;
    }

    // Exclusively reserve a new file. Liblinphone accepts an empty WAV as a new
    // output; existing user recordings must never be overwritten.
    private static void reserveRecording(File output) {
        try {
            if (!output.createNewFile()) {
                throw new Failure("RECORDING_FILE_EXISTS", "Choose a new recording file.");
            }
        } catch (IOException e) {
            throw new Failure("RECORDING_PATH", "The recording file could not be created.");
        }
    }

    /** The armed path, or null. Without a path, a new file in the recording directory. */
    private String armRecording(CallParams params, String filePath) {
        File file;
        if (filePath != null) {
            file = recordingFile(filePath);
            if (file.exists()) throw new Failure("RECORDING_FILE_EXISTS", "Choose a new recording file.");
        } else {
            if (recordingDirectory == null) return null;
            try {
                file = recordingFile(
                        new File(recordingDirectory, "call-" + UUID.randomUUID() + ".wav").getPath());
            } catch (Failure unusable) {
                return null; // Recording never fails a call.
            }
        }
        params.setRecordFile(file.getPath());
        return file.getPath();
    }

    /** Arms every later call that has no path of its own. Null turns that off. */
    void setRecordingDirectory(String directoryPath) {
        if (directoryPath == null) {
            recordingDirectory = null;
            return;
        }
        File supplied = new File(directoryPath);
        if (supplied.isAbsolute() && directoryPath.indexOf('\0') < 0) {
            try {
                File directory = supplied.getCanonicalFile();
                // The writer takes the first ".wav" in the whole path as the end.
                if (!directory.getPath().contains(".wav") && directory.isDirectory()
                        && directory.canWrite()) {
                    recordingDirectory = directory;
                    return;
                }
            } catch (IOException ignored) {
                // Reported below.
            }
        }
        throw new Failure("RECORDING_PATH", "Use an existing writable directory without .wav in its path.");
    }

    /** Each ended call once, oldest first. Does not start a Core. */
    List<Map<String, Object>> takeEndedCalls() {
        List<Map<String, Object>> taken = new ArrayList<>(endedCalls);
        endedCalls.clear();
        return taken;
    }

    // At End and Error the SDK has completed the call log, so its duration is final.
    private void keepEndedCall(Call call) {
        Map<String, Object> ended = new HashMap<>();
        ended.put("id", idFor(call));
        ended.put("direction", call.getDir() == Call.Dir.Incoming ? "incoming" : "outgoing");
        putRemote(ended, call);
        String accountId = accountIdOf(call);
        if (accountId != null) ended.put("accountId", accountId);
        long startedAtMs = System.currentTimeMillis();
        long durationMs = 0;
        try {
            CallLog log = call.getCallLog();
            if (log != null) {
                startedAtMs = log.getStartDate() * 1000L;
                durationMs = log.getDuration() * 1000L;
                ended.put("outcome", log.getStatus().name());
            }
            Map<String, Object> result = sipResult(call.getErrorInfo());
            if (result != null) ended.put("result", result);
        } catch (RuntimeException | LinkageError ignored) {
            // The entry matters more than what the SDK cannot read now.
        }
        ended.put("startedAtMs", startedAtMs);
        ended.put("durationMs", durationMs);
        String recorded = recordedPaths.get(call.getNativePointer());
        if (recorded != null) ended.put("recordFilePath", recorded);
        if (endedCalls.size() == MAX_ENDED_CALLS) endedCalls.removeFirst();
        endedCalls.addLast(ended);
    }

    private static void putRemote(Map<String, Object> target, Call call) {
        try {
            Address remote = call.getRemoteAddress();
            if (remote == null) return;
            String uri = remoteUri(remote);
            if (uri != null) target.put("remoteUri", uri);
            String displayName = remote.getDisplayName();
            if (displayName != null) target.put("remoteDisplayName", displayName);
        } catch (RuntimeException | LinkageError ignored) {
            // Optional peer metadata can disappear during a terminal callback.
        }
    }

    private static void putTimes(Map<String, Object> target, Call call) {
        try {
            CallLog log = call.getCallLog();
            if (log != null) target.put("startedAtMs", log.getStartDate() * 1000L);
            // Before the answer the SDK counts from the start of the call instead.
            target.put("durationMs", isUnanswered(call.getState()) ? 0L : call.getDuration() * 1000L);
        } catch (RuntimeException | LinkageError ignored) {
            // Optional like the other call metadata.
        }
    }

    private static boolean isUnanswered(Call.State state) {
        switch (state) {
            case Idle:
            case PushIncomingReceived:
            case IncomingReceived:
            case IncomingEarlyMedia:
            case OutgoingInit:
            case OutgoingProgress:
            case OutgoingRinging:
            case OutgoingEarlyMedia:
            case EarlyUpdatedByRemote:
            case EarlyUpdating: return true;
            default: return false;
        }
    }

    void setIncomingCallTimeout(long seconds) {
        int timeout = wholeSeconds(seconds);
        startCore().setIncTimeout(timeout);
    }

    private static int wholeSeconds(long seconds) {
        if (seconds < 1 || seconds > Integer.MAX_VALUE) {
            throw new Failure("INVALID_ARGUMENT", "Use a whole number of seconds, at least 1.");
        }
        return (int) seconds;
    }

    /** The local microphone of one call. It is heard only when the Core's is on too. */
    void setCallMicrophoneMuted(String callId, boolean muted) {
        Call call = requireCall(callId);
        if (call.getConference() != null) {
            throw new Failure("INVALID_CALL_STATE", "Use the conference microphone for this call.");
        }
        if (muted) mutedCalls.add(call.getNativePointer());
        else mutedCalls.remove(call.getNativePointer());
        call.setMicrophoneMuted(muted);
    }

    // The SDK also mutes a call itself, such as one that replaces a muted call.
    private boolean isCallMuted(Call call) {
        if (mutedCalls.contains(call.getNativePointer())) return true;
        try {
            return call.getConference() == null && call.getMicrophoneMuted();
        } catch (RuntimeException | LinkageError ignored) {
            return false;
        }
    }

    // Without an audio stream the SDK reads a muted call as open, and re-applying
    // the Core microphone then writes that back.
    private void applyCallMute(Call call) {
        if (mutedCalls.contains(call.getNativePointer()) && call.getConference() == null
                && !call.getMicrophoneMuted()) {
            call.setMicrophoneMuted(true);
        }
    }

    private void restoreCallMutes() {
        if (mutedCalls.isEmpty()) return;
        for (Call call : liveCalls()) applyCallMute(call);
    }

    // In the conference its microphone rules, so a call's own mutes end here.
    private void clearCallMute(Call call) {
        mutedCalls.remove(call.getNativePointer());
        if (call.getMicrophoneMuted()) call.setMicrophoneMuted(false);
        if (speakerMutedCalls.remove(call.getNativePointer())) call.setSpeakerMuted(false);
    }

    /** Not playing one call here. The other side still hears the user. */
    void setCallSpeakerMuted(String callId, boolean muted) {
        Call call = requireCall(callId);
        if (call.getConference() != null) {
            throw new Failure("INVALID_CALL_STATE", "A call in the conference cannot be muted on its own.");
        }
        if (muted) speakerMutedCalls.add(call.getNativePointer());
        else speakerMutedCalls.remove(call.getNativePointer());
        call.setSpeakerMuted(muted);
    }

    // The SDK keeps this in the audio stream, so it is lost while there is none.
    private void applySpeakerMute(Call call) {
        if (speakerMutedCalls.contains(call.getNativePointer()) && call.getConference() == null
                && !call.getSpeakerMuted()) {
            call.setSpeakerMuted(true);
        }
    }

    private static File recordingFile(String filePath) {
        File supplied = new File(filePath);
        if (!supplied.isAbsolute() || !filePath.endsWith(".wav")
                || filePath.indexOf('\0') >= 0) {
            throw new Failure("RECORDING_PATH", "Use an absolute local .wav recording path.");
        }
        try {
            File rawParent = supplied.getParentFile();
            File parent = rawParent == null ? null : rawParent.getCanonicalFile();
            File file = new File(parent, supplied.getName());
            // The pinned writer recognizes WAV only if the first ".wav"
            // substring in the entire path is its final four characters.
            String canonicalPath = file.getPath();
            if (canonicalPath.indexOf(".wav") != canonicalPath.length() - 4
                    || parent == null || !file.equals(file.getCanonicalFile())
                    || !parent.isDirectory() || !parent.canWrite() || file.isDirectory()) {
                throw new Failure("RECORDING_PATH", "Use a writable, canonical local recording path.");
            }
            return file;
        } catch (IOException e) {
            throw new Failure("RECORDING_PATH", "The recording path is not valid.");
        }
    }

    String createConference(List<String> callIds) {
        if (conference != null) {
            throw new Failure("CONFERENCE_ACTIVE", "End the current local conference first.");
        }
        if (callIds.size() < 2 || callIds.size() > MAX_CALLS
                || new HashSet<>(callIds).size() != callIds.size()) {
            throw new Failure("INVALID_ARGUMENT", "Choose at least two distinct current calls.");
        }
        List<Call> selected = new ArrayList<>();
        for (String id : callIds) {
            Call call = requireConferenceLeg(id);
            for (Call other : selected) requireDistinctRemote(other, call);
            selected.add(call);
        }
        requireCurrentCallNotRecording();
        // SDK 5.5.49 crashes when it creates a conference without an account.
        if (core.getDefaultAccount() == null) {
            throw new Failure("NOT_REGISTERED", "Register the SIP account before creating a conference.");
        }
        ConferenceParams params = core.createConferenceParams(null);
        if (params == null) throw new Failure("SDK_REJECTED", "The SDK could not configure a conference.");
        params.setAudioEnabled(true);
        params.setVideoEnabled(false);
        params.setLocalParticipantEnabled(true);
        // Keep the mixer when one leg remains instead of ending the conference.
        params.setOneParticipantConferenceEnabled(true);
        Conference candidate = core.createConferenceWithParams(params);
        if (candidate == null) throw new Failure("SDK_REJECTED", "The SDK could not create a conference.");
        final String id = "conference-" + NEXT_ID.getAndIncrement();
        conference = candidate;
        conferenceId = id;
        audioFaults.reset();
        runningAudio = new ConferenceAudioSummary(id, audioFaults,
                ConferenceAudioSummary.Faults.readable(loggingService));
        List<Call> added = new ArrayList<>();
        try {
            for (Call call : selected) {
                check(addToMixer(candidate, call), "The SDK could not add a call to the conference.");
                added.add(call);
            }
            if (!candidate.isIn()) check(enterMixer(candidate), "The SDK could not join the local mixer.");
            if (candidate.getState() == Conference.State.CreationFailed || conference == null) {
                throw new Failure("SDK_REJECTED", "The SDK could not activate the conference.");
            }
        } catch (RuntimeException | LinkageError failure) {
            // Roll back admitted legs before terminating an empty failed mixer.
            // A failed rollback leaves the mixer exposed through conference events.
            rollbackConference(candidate, added);
            throw failure;
        }
        for (Call call : selected) clearCallMute(call);
        reportConferenceAudio();
        syncConference();
        return id;
    }

    // Without a hardware echo canceller the SDK uses WebRTC by default. That needs
    // at least 16 kHz, so 8 kHz calls (PCMU, PCMA) would get none. A stream picks
    // its canceller when it is created, so Speex stays selected and WebRTC is
    // selected only while the SDK creates the 16 kHz mixer's local stream.
    private String mixerEchoCanceller() {
        return core.isMediaFilterSupported(MIXER_ECHO_CANCELLER)
                ? MIXER_ECHO_CANCELLER : STANDALONE_ECHO_CANCELLER;
    }

    /** Also joins the local user when the call is running. */
    private int addToMixer(Conference target, Call call) {
        final Core owner = core;
        owner.setEchoCancellerFilterName(mixerEchoCanceller());
        try {
            return target.addParticipant(call);
        } finally {
            owner.setEchoCancellerFilterName(STANDALONE_ECHO_CANCELLER);
        }
    }

    private int enterMixer(Conference target) {
        final Core owner = core;
        owner.setEchoCancellerFilterName(mixerEchoCanceller());
        try {
            return target.enter();
        } finally {
            owner.setEchoCancellerFilterName(STANDALONE_ECHO_CANCELLER);
        }
    }

    private void rollbackConference(Conference candidate, List<Call> added) {
        for (int i = added.size() - 1; i >= 0; --i) {
            try {
                removeConferenceLeg(candidate, added.get(i));
            } catch (RuntimeException | LinkageError ignored) {
                // The snapshot below decides whether this leg is still a member.
            }
        }
        if (!ownsConference(candidate)) return;
        try {
            Conference.State state = candidate.getState();
            // Terminating a mixer that still has legs would hang them up.
            if (candidate.getParticipantCount() == 0 && (state == Conference.State.TerminationPending
                    || candidate.terminate() == 0)) return;
        } catch (RuntimeException | LinkageError ignored) {
            // Report the remaining mixer below.
        }
        if (ownsConference(candidate)) {
            reportConferenceAudio();
            emitConference("RollbackFailed", candidate.getState());
        }
    }

    void addConferenceCall(String id, String callId) {
        Conference current = requireActiveConference(id);
        Call call = requireConferenceLeg(callId);
        for (Call member : core.getCalls()) {
            if (isLive(member) && ownsConference(member.getConference())) requireDistinctRemote(member, call);
        }
        requireCurrentCallNotRecording();
        check(addToMixer(current, call), "The SDK could not add the call to the conference.");
        clearCallMute(call);
        // The SDK joins the local user for a running leg but not for a held one.
        // The snapshot stays the authority when another call blocks the audio.
        if (ownsConference(current) && !current.isIn()) enterMixer(current);
        syncConference();
    }

    void removeConferenceCall(String id, String callId) {
        Conference current = requireConference(id);
        Call call = requireCall(callId);
        if (!ownsConference(call.getConference())) {
            throw new Failure("INVALID_CALL_STATE", "This call is not part of that conference.");
        }
        if (!removeConferenceLeg(current, call)) {
            throw new Failure("SDK_REJECTED", "The SDK could not remove the call from the conference.");
        }
        syncConference();
    }

    void leaveConference(String id) {
        Conference current = requireActiveConference(id);
        if (current.isIn()) current.leave();
        if (ownsConference(current) && current.isIn()) {
            throw new Failure("SDK_REJECTED", "The SDK could not leave the conference.");
        }
        syncConference();
    }

    void rejoinConference(String id) {
        Conference current = requireActiveConference(id);
        if (!current.isIn()) {
            requireCurrentCallNotRecording();
            check(enterMixer(current), "The SDK could not rejoin the conference while another call uses the audio.");
            if (!current.isIn()) throw new Failure("SDK_REJECTED", "The SDK did not rejoin the conference.");
        }
        syncConference();
    }

    void setConferenceMicrophoneMuted(String id, boolean muted) {
        Conference current = requireActiveConference(id);
        current.setMicrophoneMuted(muted);
        unmuteConferenceLegs();
        if (current.getMicrophoneMuted() != muted) {
            throw new Failure("SDK_REJECTED", "The SDK could not change the conference microphone.");
        }
        syncConference();
    }

    // The conference setter also mutes each leg, and re-enabling the Core
    // microphone repeats that. The mix does not use the microphone of a leg, but
    // the leg would stay muted as a standalone call.
    private void unmuteConferenceLegs() {
        for (Call call : conferenceCalls()) {
            if (call.getMicrophoneMuted()) call.setMicrophoneMuted(false);
        }
    }

    /** The current conference, or the last one that was really created. */
    Map<String, Object> getConferenceAudioSummary() {
        return audioSummary == null ? null : audioSummary.toMap();
    }

    private void reportConferenceAudio() {
        audioSummary = runningAudio;
        worker.removeCallbacks(sampleAudio);
        worker.postDelayed(sampleAudio, AUDIO_SAMPLE_MS);
        worker.removeCallbacks(sampleSpeakers);
        worker.postDelayed(sampleSpeakers, SPEAKER_SAMPLE_MS);
    }

    // The SDK's own speaking callback needs a remote mixer, so the levels are read.
    private void sampleConferenceSpeakers() {
        if (conference == null || core == null || ownershipFenced) return;
        boolean active = conference.getState() == Conference.State.Created;
        Set<Long> present = new HashSet<>();
        for (Call call : conferenceCalls()) {
            long pointer = call.getNativePointer();
            present.add(pointer);
            if (active && call.getState() == Call.State.StreamsRunning) hear(pointer, call.getPlayVolume());
            else speakers.remove(pointer);
        }
        // Without the local user in the mixer the SDK reports 0 dBm0, not silence.
        if (active && localUserCanSpeak()) {
            present.add(LOCAL_USER);
            hear(LOCAL_USER, conference.getInputVolume());
        }
        speakers.keySet().retainAll(present);
        syncConference();
        worker.postDelayed(sampleSpeakers, SPEAKER_SAMPLE_MS);
    }

    private boolean localUserCanSpeak() {
        return conference.isIn() && !conference.getMicrophoneMuted() && core.isMicEnabled();
    }

    private void hear(long who, float level) {
        if (level > SPEAKING_DB) {
            speakers.put(who, 0);
            return;
        }
        Integer quiet = speakers.get(who);
        if (quiet == null) return;
        if (quiet + 1 >= QUIET_SAMPLES) speakers.remove(who);
        else speakers.put(who, quiet + 1);
    }

    private void sampleConferenceAudio() {
        if (runningAudio == null || core == null || ownershipFenced) return;
        for (Call call : conferenceCalls()) runningAudio.sample(callStatistics(call));
        if (!ConferenceAudioSummary.Faults.readable(loggingService)) runningAudio.hideFaults();
        worker.postDelayed(sampleAudio, AUDIO_SAMPLE_MS);
    }

    Map<String, Object> getConference() {
        return conference == null || core == null || ownershipFenced
                ? null : conferenceSnapshot(conference.getState());
    }

    private Map<String, Object> conferenceSnapshot(Conference.State state) {
        List<String> members = new ArrayList<>();
        List<String> speaking = new ArrayList<>();
        boolean active = state == Conference.State.Created;
        for (Call call : conferenceCalls()) {
            members.add(idFor(call));
            if (active && speakers.containsKey(call.getNativePointer())) speaking.add(idFor(call));
        }
        Map<String, Object> snapshot = new HashMap<>();
        snapshot.put("id", conferenceId);
        snapshot.put("state", state.name());
        snapshot.put("joined", conference.isIn());
        snapshot.put("callIds", members);
        snapshot.put("microphoneMuted", conference.getMicrophoneMuted());
        snapshot.put("speakingCallIds", speaking);
        snapshot.put("localSpeaking",
                active && speakers.containsKey(LOCAL_USER) && localUserCanSpeak());
        return snapshot;
    }

    private List<Call> conferenceCalls() {
        List<Call> attached = new ArrayList<>();
        if (core == null) return attached;
        for (Call call : core.getCalls()) {
            if (isLive(call) && ownsConference(call.getConference())) attached.add(call);
        }
        return attached;
    }

    /** A read-only snapshot taken on request; it emits nothing. */
    Map<String, Object> getConferenceStatistics(String id) {
        Conference current = requireConference(id);
        List<Map<String, Object>> legs = new ArrayList<>();
        for (Call call : conferenceCalls()) legs.add(callStatistics(call));
        Map<String, Object> statistics = new HashMap<>();
        statistics.put("conferenceId", conferenceId);
        statistics.put("joined", current.isIn());
        statistics.put("echoCancellationEnabled", core.isEchoCancellationEnabled());
        statistics.put("echoCancellerFilter", mixerEchoCanceller());
        statistics.put("inputRoute", route(current.getInputAudioDevice()));
        statistics.put("outputRoute", route(current.getOutputAudioDevice()));
        statistics.put("legs", legs);
        return statistics;
    }

    Map<String, Object> getCallStatistics(String callId) {
        return callStatistics(requireCall(callId));
    }

    // Only the type: device names can identify people.
    private static String route(AudioDevice device) {
        return device == null ? null : device.getType().name();
    }

    // The SDK returns 0 for values it does not know yet, so those stay null.
    private Map<String, Object> callStatistics(Call call) {
        Map<String, Object> leg = new HashMap<>();
        leg.put("callId", idFor(call));
        CallParams params = call.getCurrentParams();
        PayloadType payload = params == null ? null : params.getUsedAudioPayloadType();
        if (payload != null) {
            String codec = payload.getMimeType();
            if (codec != null && !codec.isEmpty()) leg.put("codec", codec);
            if (payload.getClockRate() > 0) leg.put("clockRateHz", payload.getClockRate());
        }
        putMedia(leg, call, params);
        CallStats stats = call.getAudioStats();
        if (stats == null) return leg;
        long sent = stats.getRtpPacketSent();
        long received = stats.getRtpPacketRecv();
        leg.put("packetsSent", sent);
        leg.put("packetsReceived", received);
        if (received != 0) {
            leg.put("packetsLost", stats.getRtpCumPacketLoss());
            leg.put("packetsLate", stats.getLatePacketsCumulativeNumber());
            leg.put("lossPercent", finite(stats.getLocalLossRate()));
            leg.put("latePercent", finite(stats.getLocalLateRate()));
            leg.put("receiveKbps", finite(stats.getDownloadBandwidth()));
        }
        if (sent != 0) leg.put("sendKbps", finite(stats.getUploadBandwidth()));
        Double roundTrip = finite(stats.getRoundTripDelay() * 1000);
        if (roundTrip != null && roundTrip > 0) {
            leg.put("roundTripMs", roundTrip);
            // Without a usable RTCP report this getter only logs a warning.
            leg.put("remoteLossPercent", finite(stats.getReceiverLossRate()));
        }
        Double jitterBuffer = finite(stats.getJitterBufferSizeMs());
        if (jitterBuffer != null && jitterBuffer > 0) leg.put("jitterBufferMs", jitterBuffer);
        return leg;
    }

    // Levels, quality and encryption, while the call has media.
    private static void putMedia(Map<String, Object> leg, Call call, CallParams params) {
        switch (call.getState()) {
            case StreamsRunning:
            case Pausing:
            case Paused:
            case PausedByRemote:
            case Resuming:
            case Updating:
            case UpdatedByRemote:
            case Referred: break;
            default: return;
        }
        putLevel(leg, "receivedLevelDb", call.getPlayVolume());
        // A leg in the mixer sends the mix; its own level meter stands still then.
        if (call.getConference() == null) putLevel(leg, "sentLevelDb", call.getRecordVolume());
        Double quality = finite(call.getCurrentQuality());
        if (quality != null && quality >= 0) leg.put("quality", quality);
        MediaEncryption encryption = params == null ? null : params.getMediaEncryption();
        if (encryption == null) return;
        switch (encryption) {
            case None: leg.put("mediaEncryption", "none"); break;
            case SRTP: leg.put("mediaEncryption", "srtp"); break;
            case DTLS: leg.put("mediaEncryption", "dtlsSrtp"); break;
            case ZRTP: leg.put("mediaEncryption", "zrtp"); break;
            default: break;
        }
    }

    private static void putLevel(Map<String, Object> leg, String key, float level) {
        Double value = finite(level);
        if (value != null && value > NO_LEVEL) leg.put(key, value);
    }

    private static Double finite(float value) {
        return Float.isNaN(value) || Float.isInfinite(value) ? null : Double.valueOf(value);
    }

    private void emitConference(String event, Conference.State state) {
        // The recording result precedes the ending state.
        if (state == Conference.State.TerminationPending || state == Conference.State.Terminated
                || state == Conference.State.Deleted || state == Conference.State.CreationFailed) {
            finalizeConferenceRecording();
            runningAudio.end();
        }
        reportedConference = conferenceSnapshot(state);
        runningAudio.addLegs((List<?>) reportedConference.get("callIds"));
        listener.conferenceChanged(event, conferenceId, reportedConference);
    }

    /** Reports membership or joined changes, which have no conference state of their own. */
    void syncConference() {
        if (conference == null || core == null || ownershipFenced) return;
        Conference.State state = conference.getState();
        if (!conferenceSnapshot(state).equals(reportedConference)) emitConference(state.name(), state);
    }

    // The deprecated overload is the only one that selects a participant by call
    // session rather than by peer SIP address. Its 5.5.49 result is not a status
    // (0 and 1 both follow successful removals), so check the membership instead.
    @SuppressWarnings("deprecation")
    private boolean removeConferenceLeg(Conference target, Call call) {
        long pointer = target.getNativePointer();
        target.removeParticipant(call);
        Conference remaining = call.getConference();
        return remaining == null || remaining.getNativePointer() != pointer;
    }

    // The SDK hangs up an existing leg when another call to the same peer joins.
    private static void requireDistinctRemote(Call first, Call second) {
        Address left = first.getRemoteAddress();
        Address right = second.getRemoteAddress();
        if (left != null && right != null && left.weakEqual(right)) {
            throw new Failure("INVALID_CALL_STATE", "Conference calls need different remote SIP addresses.");
        }
    }

    // Joining the mixer makes the SDK hold the current standalone call.
    private void requireCurrentCallNotRecording() {
        Call current = core.getCurrentCall();
        if (current != null) requireNoRecording(current);
    }

    private void requireNoRecording(Call call) {
        if (recordings.containsKey(call.getNativePointer()) || sdkReportsRecording(call)) {
            throw new Failure("RECORDING_ACTIVE", "Stop recording before changing this call's media.");
        }
    }

    private static boolean sdkReportsRecording(Call call) {
        CallParams params = call.getParams();
        return params != null && params.isRecording();
    }

    void endConference(String id) {
        Conference current = requireConference(id);
        finalizeConferenceRecording();
        check(current.terminate(), "The SDK could not end the conference.");
    }

    private Call requireConferenceLeg(String id) {
        Call call = requireCall(id);
        Call.State state = call.getState();
        if ((state != Call.State.StreamsRunning && state != Call.State.Paused)
                || call.getConference() != null || recordings.containsKey(call.getNativePointer())
                || sdkReportsRecording(call)) {
            throw new Failure("INVALID_CALL_STATE",
                    "Join active or locally held standalone calls only, after stopping any recording.");
        }
        return call;
    }

    private Conference requireConference(String id) {
        if (conference == null || !id.equals(conferenceId)) {
            throw new Failure("NO_CONFERENCE", "This local conference no longer exists.");
        }
        return conference;
    }

    private Conference requireActiveConference(String id) {
        Conference current = requireConference(id);
        if (current.getState() != Conference.State.Created) {
            throw new Failure("INVALID_CONFERENCE_STATE", "This local conference is not active.");
        }
        return current;
    }

    private boolean ownsConference(Conference changed) {
        return changed != null && conference != null
                && changed.getNativePointer() == conference.getNativePointer();
    }

    private void clearConference() {
        if (runningAudio != null) runningAudio.end();
        worker.removeCallbacks(sampleSpeakers);
        speakers.clear();
        runningAudio = null;
        conference = null;
        conferenceId = null;
        reportedConference = null;
    }

    List<Map<String, Object>> getAudioDevices() {
        List<Map<String, Object>> result = new ArrayList<>();
        if (core == null || ownershipFenced) return result;
        Set<String> seen = new HashSet<>();
        for (AudioDevice device : core.getExtendedAudioDevices()) {
            if (!seen.add(device.getId())) continue;
            Map<String, Object> item = new HashMap<>();
            item.put("id", device.getId());
            item.put("name", device.getDeviceName());
            item.put("type", device.getType().name());
            item.put("canRecord", device.hasCapability(AudioDevice.Capabilities.CapabilityRecord));
            item.put("canPlay", device.hasCapability(AudioDevice.Capabilities.CapabilityPlay));
            result.add(item);
        }
        return result;
    }

    void setAudioDevices(String inputId, String outputId) {
        if (core == null || ownershipFenced) throw new Failure("SDK_UNAVAILABLE", "Start the SIP Core first.");
        if (inputId == null && outputId == null) {
            throw new Failure("INVALID_ARGUMENT", "Specify a microphone or speaker device ID.");
        }
        AudioDevice input = findAudioDevice(inputId, AudioDevice.Capabilities.CapabilityRecord);
        AudioDevice output = findAudioDevice(outputId, AudioDevice.Capabilities.CapabilityPlay);
        if (input != null) {
            core.setDefaultInputAudioDevice(input);
            if (activeCall() != null) core.setInputAudioDevice(input);
        }
        if (output != null) {
            core.setDefaultOutputAudioDevice(output);
            if (activeCall() != null) core.setOutputAudioDevice(output);
        }
    }

    /** Only this call; the devices of later calls stay as they are. */
    void setCallAudioDevices(String callId, String inputId, String outputId) {
        Call call = requireCall(callId);
        if (call.getConference() != null) {
            throw new Failure("INVALID_CALL_STATE", "The conference chooses the devices of this call.");
        }
        if (inputId == null && outputId == null) {
            throw new Failure("INVALID_ARGUMENT", "Specify a microphone or speaker device ID.");
        }
        AudioDevice input = findAudioDevice(inputId, AudioDevice.Capabilities.CapabilityRecord);
        AudioDevice output = findAudioDevice(outputId, AudioDevice.Capabilities.CapabilityPlay);
        if (input != null) call.setInputAudioDevice(input);
        if (output != null) call.setOutputAudioDevice(output);
    }

    private AudioDevice findAudioDevice(String id, AudioDevice.Capabilities capability) {
        if (id == null) return null;
        for (AudioDevice device : core.getExtendedAudioDevices()) {
            if (id.equals(device.getId()) && device.hasCapability(capability)) return device;
        }
        throw new Failure("AUDIO_DEVICE_UNAVAILABLE", "The requested audio device is not available.");
    }

    void mute(boolean muted) {
        requireCall();
        core.setMicEnabled(!muted);
        unmuteConferenceLegs();
        restoreCallMutes();
    }

    List<Map<String, Object>> getAudioCodecs() {
        List<Map<String, Object>> codecs = new ArrayList<>();
        for (Map.Entry<String, PayloadType> entry : codecsById(startCore()).entrySet()) {
            PayloadType codec = entry.getValue();
            Map<String, Object> item = new HashMap<>();
            item.put("id", entry.getKey());
            item.put("name", codec.getMimeType());
            item.put("clockRateHz", codec.getClockRate());
            item.put("channels", codec.getChannels());
            item.put("enabled", codec.enabled());
            codecs.add(item);
        }
        return codecs;
    }

    void setAudioCodecs(List<String> codecIds) {
        if (codecIds.isEmpty() || new HashSet<>(codecIds).size() != codecIds.size()) {
            throw new Failure("INVALID_ARGUMENT", "Choose at least one codec, each only once.");
        }
        Core engine = startCore();
        Map<String, PayloadType> known = codecsById(engine);
        List<PayloadType> selected = new ArrayList<>();
        for (String id : codecIds) {
            PayloadType codec = known.get(id);
            if (codec == null) throw new Failure("INVALID_ARGUMENT", "The SDK does not have this codec.");
            selected.add(codec);
        }
        // The SDK keeps every codec that is not in this list behind it.
        engine.setAudioPayloadTypes(selected.toArray(new PayloadType[0]));
        int position = 0;
        for (PayloadType codec : engine.getAudioPayloadTypes()) {
            check(codec.enable(position++ < selected.size()), "The SDK could not change an audio codec.");
        }
    }

    /** In SDK priority order. */
    private static Map<String, PayloadType> codecsById(Core engine) {
        Map<String, PayloadType> codecs = new LinkedHashMap<>();
        for (PayloadType codec : engine.getAudioPayloadTypes()) {
            String name = codec.getMimeType();
            if (name == null || name.isEmpty()) continue;
            codecs.putIfAbsent(name + "/" + codec.getClockRate() + "/" + codec.getChannels(), codec);
        }
        return codecs;
    }

    void setNatPolicy(String stunServer, boolean iceEnabled) {
        if (stunServer != null && !STUN_SERVER.matcher(stunServer).matches()) {
            throw new Failure("INVALID_ARGUMENT", "Use a STUN server as host or host:port.");
        }
        Core engine = startCore();
        // A new policy, so that nothing of the previous one stays.
        NatPolicy policy = engine.createNatPolicy();
        if (policy == null) throw new Failure("SDK_REJECTED", "The SDK could not create a NAT policy.");
        policy.setStunServer(stunServer);
        policy.setStunEnabled(stunServer != null);
        policy.setIceEnabled(iceEnabled);
        policy.setTurnEnabled(false);
        policy.setUpnpEnabled(false);
        removeTurnCredential(engine);
        engine.setNatPolicy(policy);
    }

    /** ICE with a TURN server, which the SDK also uses as the STUN server. */
    void setTurnNatPolicy(String stunServer, boolean iceEnabled, String host, long port,
                          String username, String password, String transport) {
        if (!iceEnabled || stunServer != null) {
            throw new Failure("INVALID_ARGUMENT", "A TURN server needs ICE and no separate STUN server.");
        }
        if (!TURN_HOST.matcher(host).matches() || port < 1 || port > 65535) {
            throw new Failure("INVALID_ARGUMENT", "Use a TURN host and a port from 1 to 65535.");
        }
        requireOneLine(username);
        requireOneLine(password);
        if (!"udp".equals(transport) && !"tcp".equals(transport) && !"tls".equals(transport)) {
            throw new Failure("INVALID_ARGUMENT", "Use TURN transport udp, tcp, or tls.");
        }
        Core engine = startCore();
        NatPolicy policy = engine.createNatPolicy();
        if (policy == null) throw new Failure("SDK_REJECTED", "The SDK could not create a NAT policy.");
        policy.setStunServer(host + ":" + port);
        policy.setStunServerUsername(username);
        policy.setStunEnabled(true);
        policy.setIceEnabled(true);
        policy.setTurnEnabled(true);
        policy.setUdpTurnTransportEnabled("udp".equals(transport));
        policy.setTcpTurnTransportEnabled("tcp".equals(transport));
        policy.setTlsTurnTransportEnabled("tls".equals(transport));
        policy.setUpnpEnabled(false);
        removeTurnCredential(engine);
        engine.addAuthInfo(sdk.credential(username, null, password, TURN_REALM, null));
        turnConfigured = true;
        // The SDK looks TURN up by the user name alone and takes the first entry
        // with a realm other than the TURN server's: ours, or an account's once
        // its server has asked for it. So the others go behind ours.
        for (AuthInfo info : engine.getAuthInfoList()) {
            if (username.equals(info.getUsername()) && !TURN_REALM.equals(info.getRealm())) {
                engine.removeAuthInfo(info);
                engine.addAuthInfo(info);
            }
        }
        engine.setNatPolicy(policy);
    }

    private void removeTurnCredential(Core engine) {
        if (!turnConfigured) return;
        for (AuthInfo info : engine.getAuthInfoList()) {
            if (TURN_REALM.equals(info.getRealm())) engine.removeAuthInfo(info);
        }
        turnConfigured = false;
    }

    /** Null turns logs off. */
    void setLogLevel(String level) {
        if (level != null) SipLogs.mask(level); // Rejects other values.
        logs.setLevel(level);
        if (level != null) startCore();
        applyLogLevel();
    }

    // Only ever adds to the SDK's own mask, so that audio faults stay counted.
    private void applyLogLevel() {
        if (loggingService == null) return;
        String level = logs.level();
        if (level == null) {
            if (savedLogMask != null) loggingService.setLogLevelMask(savedLogMask);
            savedLogMask = null;
            return;
        }
        if (savedLogMask == null) savedLogMask = loggingService.getLogLevelMask();
        loggingService.setLogLevelMask(savedLogMask | SipLogs.mask(level));
    }

    void setMediaEncryption(String value, boolean mandatory) {
        MediaEncryption encryption;
        switch (value) {
            case "none": encryption = MediaEncryption.None; break;
            case "srtp": encryption = MediaEncryption.SRTP; break;
            case "dtlsSrtp": encryption = MediaEncryption.DTLS; break;
            default: throw new Failure("INVALID_ARGUMENT", "Use media encryption none, srtp, or dtlsSrtp.");
        }
        if (mandatory && encryption == MediaEncryption.None) {
            throw new Failure("INVALID_ARGUMENT", "Mandatory encryption needs an encryption.");
        }
        Core engine = startCore();
        if (encryption != MediaEncryption.None && !engine.isMediaEncryptionSupported(encryption)) {
            throw new Failure("UNSUPPORTED", "This SDK was built without that media encryption.");
        }
        check(engine.setMediaEncryption(encryption), "The SDK could not set the media encryption.");
        engine.setMediaEncryptionMandatory(mandatory);
    }

    /** Null leaves a setting as it is. */
    void setAudioProcessing(Boolean echoCancellation, Boolean noiseSuppression, Boolean automaticGain) {
        if (echoCancellation == null && noiseSuppression == null && automaticGain == null) {
            throw new Failure("INVALID_ARGUMENT", "Choose at least one audio processing setting.");
        }
        Core engine = startCore();
        // Checked first, so that a refusal changes nothing.
        if (Boolean.TRUE.equals(noiseSuppression) && !engine.isMediaFilterSupported(NOISE_SUPPRESSOR)) {
            throw new Failure("UNSUPPORTED", "This SDK has no noise suppression filter.");
        }
        if (Boolean.TRUE.equals(automaticGain) && !engine.isMediaFilterSupported("MSVolume")) {
            throw new Failure("UNSUPPORTED", "This SDK has no automatic gain filter.");
        }
        if (echoCancellation != null) engine.setEchoCancellationEnabled(echoCancellation);
        if (noiseSuppression != null) engine.setNoiseSuppressionEnabled(noiseSuppression);
        if (automaticGain != null) engine.setAgcEnabled(automaticGain);
    }

    void setSpeakerGain(double decibels) {
        float gain = (float) decibels;
        if (finite(gain) == null) throw new Failure("INVALID_ARGUMENT", "The speaker gain must be finite.");
        Core engine = startCore();
        boolean changed = engine.getPlaybackGainDb() != gain;
        engine.setPlaybackGainDb(gain);
        // The SDK applies the gain to a muted current call too, which would play it.
        for (Call call : liveCalls()) {
            if (speakerMutedCalls.contains(call.getNativePointer())) call.setSpeakerMuted(true);
        }
        // The mixer's local stream reads the gain only when it is created, so
        // join again. While another call locks the audio the SDK would not let
        // the local user back in; the gain then applies at the next join.
        if (changed && conference != null && conference.isIn() && !engine.soundResourcesLocked()) {
            conference.leave();
            enterMixer(conference);
            syncConference();
        }
    }

    void setDtmfMode(String mode) {
        if (!"rfc4733".equals(mode) && !"sipInfo".equals(mode)) {
            throw new Failure("INVALID_ARGUMENT", "Use DTMF mode rfc4733 or sipInfo.");
        }
        Core engine = startCore();
        engine.setUseRfc2833ForDtmf("rfc4733".equals(mode));
        engine.setUseInfoForDtmf("sipInfo".equals(mode));
    }

    /** A null path restores the SDK's own roots. */
    void setTlsPolicy(String rootCertificatesPath, boolean verifyServer) {
        if (rootCertificatesPath != null) {
            File file = new File(rootCertificatesPath);
            requireOneLine(rootCertificatesPath);
            if (!file.isAbsolute() || !file.isFile() || !file.canRead()) {
                throw new Failure("INVALID_ARGUMENT", "Use an absolute path to an existing PEM file.");
            }
        }
        Core engine = startCore();
        if (rootCertificatesPath != null) {
            if (!rootCaReplaced) defaultRootCa = engine.getRootCa();
            rootCaReplaced = true;
            engine.setRootCa(rootCertificatesPath);
        } else if (rootCaReplaced) {
            rootCaReplaced = false;
            engine.setRootCa(defaultRootCa);
        }
        engine.verifyServerCertificates(verifyServer);
        engine.verifyServerCn(verifyServer);
    }

    void setMicrophoneGain(double decibels) {
        float gain = (float) decibels;
        if (finite(gain) == null) throw new Failure("INVALID_ARGUMENT", "The microphone gain must be finite.");
        Core engine = startCore();
        engine.setMicGainDb(gain);
        // The SDK sets the gain of a muted stream too, which would open its
        // microphone. Setting the same Core state again restores every mute.
        engine.setMicEnabled(engine.isMicEnabled());
        unmuteConferenceLegs();
        restoreCallMutes();
    }

    // With native ringing, the default on Android, the SDK's AudioHelper plays the
    // Core ring file and falls back to the system ringtone when there is none.
    // Without it, liblinphone plays the same file. Do-not-disturb is a separate
    // Core setting, so either order works.
    void setRingtone(String filePath) {
        File file = filePath == null ? null : wavFile(filePath);
        if (filePath != null && file == null) {
            throw new Failure("INVALID_RINGTONE", "Use an absolute path to an existing .wav file.");
        }
        Core engine = startCore();
        if (!ringtoneReplaced) defaultRingtone = engine.getRing();
        ringtoneReplaced = file != null;
        engine.setRing(file == null ? defaultRingtone : file.getPath());
    }

    /** An absolute, existing and readable .wav file, or null. */
    private static File wavFile(String filePath) {
        File file = new File(filePath);
        return file.isAbsolute() && filePath.regionMatches(true, filePath.length() - 4, ".wav", 0, 4)
                && file.isFile() && file.canRead() ? file : null;
    }

    void setRingerDevice() {
        throw new Failure("UNSUPPORTED", "Android selects the device that rings.");
    }

    void startPlayback(String filePath, long startMs, Long endMs) {
        if (startMs < 0 || (endMs != null && endMs <= startMs)) {
            throw new Failure("INVALID_ARGUMENT", "The end of the playback must be after its start.");
        }
        File file = wavFile(filePath);
        if (file == null) {
            throw new Failure("PLAYBACK_FILE_ERROR", "Use an absolute path to an existing .wav file.");
        }
        ensureNoCall();
        playback.start(startCore(), file.getPath(), startMs, endMs);
    }

    void stopPlayback() {
        playback.stop();
    }

    boolean isPlaybackActive() {
        return playback.isActive();
    }

    void setUserAgent(String name, String version) {
        requireProductToken(name);
        requireProductToken(version);
        startCore().setUserAgent(name, version);
    }

    private static void requireProductToken(String value) {
        if (value.isEmpty() || value.chars().anyMatch(c -> Character.isWhitespace(c)
                || Character.isSpaceChar(c) || Character.isISOControl(c))) {
            throw new Failure("INVALID_ARGUMENT", "Use a name and version without spaces.");
        }
    }

    void shutdown() {
        Map<String, File> finalizeFiles = new HashMap<>();
        for (Map.Entry<Long, File> entry : recordings.entrySet()) {
            String id = callIds.get(entry.getKey());
            if (id != null) finalizeFiles.put(id, entry.getValue());
        }
        List<SipAccount> closing = listedAccounts();
        // These last until shutdown, unlike a Core that failed and was closed.
        recordingDirectory = null;
        endedCalls.clear();
        try {
            logs.setLevel(null);
            close();
            logs.clear();
            for (Map.Entry<String, File> entry : finalizeFiles.entrySet()) {
                listener.stateChanged("recording",
                        ManagedRecordingWav.isFinalized(entry.getValue()) ? "Stopped" : "Failed",
                        entry.getKey());
            }
        } finally {
            if (closing.isEmpty()) listener.stateChanged("registration", RegistrationState.None.name());
            for (SipAccount entry : closing) {
                listener.registrationChanged(RegistrationState.None.name(), entry.id, null);
            }
            listener.stateChanged("call", Call.State.Idle.name());
        }
    }

    void close() {
        // Shutdown and detach: close the mixed file while the Core still runs.
        finalizeConferenceRecording();
        playback.stop();
        for (SipAccount entry : retiring) worker.removeCallbacks(entry.expire);
        worker.removeCallbacks(sampleAudio);
        Core closing = core;
        core = null;
        accounts.clear();
        retiring.clear();
        registered = null;
        unregistering = null;
        callAccounts.clear();
        callIds.clear();
        dndCalls.clear();
        recordings.clear();
        armedPaths.clear();
        recordedPaths.clear();
        mutedCalls.clear();
        speakerMutedCalls.clear();
        turnConfigured = false;
        rootCaReplaced = false;
        defaultRootCa = null;
        clearConference();
        audioSummary = null;
        ringtoneReplaced = false;
        defaultRingtone = null;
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
                // Only now: the SDK does not lock its list of log listeners
                // against its media threads.
                removeLogListener();
                AndroidCoreOwnership.release(this);
            } else {
                // Never hand the process-global Android SDK to the public adapter
                // while this Core might still be active.
                core = closing;
            }
        }
    }

    private void removeLogListener() {
        if (loggingService == null) return;
        if (savedLogMask != null) loggingService.setLogLevelMask(savedLogMask);
        savedLogMask = null;
        loggingService.removeListener(logs);
        loggingService.removeListener(audioFaults);
        loggingService = null;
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
            if (!AndroidPublicSdkCatalog.SDK_VERSION.equals(starting.getVersion())) {
                throw new Failure("SDK_VERSION_MISMATCH", "The loaded Android SDK does not match its pin.");
            }
            starting.setAutoIterateEnabled(true);
            starting.setPushNotificationEnabled(false);
            starting.verifyServerCertificates(true);
            starting.verifyServerCn(true);
            starting.setMaxCalls(MAX_CALLS);
            starting.disableCallRinging(doNotDisturb);
            configureMedia(starting.getConfig());
            starting.setVideoCaptureEnabled(false);
            starting.setVideoDisplayEnabled(false);
            VideoActivationPolicy video = factory.createVideoActivationPolicy();
            video.setAutomaticallyAccept(false);
            video.setAutomaticallyInitiate(false);
            starting.setVideoActivationPolicy(video);
            starting.addListener(nativeListener);
            starting.setEchoCancellerFilterName(STANDALONE_ECHO_CANCELLER);
            // Reads audio faults only and leaves the log level alone. The SDK turns its
            // logcat output off when a listener is added; a host that wants it calls
            // Factory.enableLogcatLogs(true) after the Core has started.
            loggingService = factory.getLoggingService();
            loggingService.addListener(audioFaults);
            // Added once: removing a listener of a running Core is not safe.
            loggingService.addListener(logs);
            applyLogLevel();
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

    private static void configureMedia(Config config) {
        // This facade mixes existing call legs on-device, without a SIP
        // conference-factory server or a second SDK Core.
        config.setString("misc", "conference_type", "local");
        // With the default "rls", two swapped first packets after a stream
        // (re)start raise the jitter buffer to its 500 ms limit, and the mixer
        // then drops about half a second of speech.
        config.setString("rtp", "jitter_buffer_algorithm", "basic");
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
        Call current = core.getCurrentCall();
        if (current != null && isLive(current)) return current;
        for (Call call : core.getCalls()) if (isLive(call)) return call;
        return null;
    }

    private Call requireCall() {
        Call call = activeCall();
        if (call == null) throw new Failure("NO_CALL", "There is no active call.");
        return call;
    }

    private void emitCall(Listener target, Call call) {
        Call.State state = call.getState();
        emitCall(target, call, state.name(), state);
    }

    private void emitCall(Listener target, Call call, String event, Call.State state) {
        String uri = null;
        String name = null;
        try {
            Address remote = call.getRemoteAddress();
            if (remote != null) {
                uri = remoteUri(remote);
                name = remote.getDisplayName();
            }
        } catch (RuntimeException | LinkageError ignored) {
            // Optional peer metadata can disappear during a terminal callback.
        }
        target.stateChanged("call", event, idFor(call), uri, name, null, callDetails(call, state),
                accountIdOf(call));
    }

    private static Map<String, Object> callDetails(Call call, Call.State state) {
        Map<String, Object> details = new HashMap<>();
        try {
            Call.State transfer = call.getTransferState();
            if (transfer != null && transfer != Call.State.Idle) details.put("transferState", transfer.name());
            Map<String, Object> result = sipResult(call.getErrorInfo());
            if (result != null) details.put("result", result);
            if (state == Call.State.End || state == Call.State.Error || state == Call.State.Released) {
                CallLog log = call.getCallLog();
                if (log != null) details.put("outcome", log.getStatus().name());
            } else {
                Boolean held = remoteHeld(call, state);
                if (held != null) details.put("remoteHeld", held);
                AudioDevice input = call.getInputAudioDevice();
                if (input != null) details.put("inputDeviceId", input.getId());
                AudioDevice output = call.getOutputAudioDevice();
                if (output != null) details.put("outputDeviceId", output.getId());
            }
        } catch (RuntimeException | LinkageError ignored) {
            // The state event matters more than details the SDK cannot read now.
        }
        return details;
    }

    // Reads the direction in the remote's own SDP. During a local hold that is
    // RecvOnly, unless the remote holds too. Null until media is negotiated.
    private static Boolean remoteHeld(Call call, Call.State state) {
        switch (state) {
            case PausedByRemote: return true;
            case StreamsRunning:
            case Pausing:
            case Paused:
            case Resuming:
            case Updating:
            case UpdatedByRemote:
            case Referred: break;
            default: return null;
        }
        CallParams remote = call.getRemoteParams();
        if (remote == null || !remote.isAudioEnabled()) return null;
        MediaDirection direction = remote.getAudioDirection();
        return direction == MediaDirection.SendOnly || direction == MediaDirection.Inactive;
    }

    private static Map<String, Object> registrationResult(Account source) {
        try {
            return sipResult(source.getErrorInfo());
        } catch (RuntimeException | LinkageError ignored) {
            return null;
        }
    }

    /** The phrase is the server's text: it can carry personal data. */
    private static Map<String, Object> sipResult(ErrorInfo info) {
        if (info == null) return null;
        Map<String, Object> result = new HashMap<>();
        if (info.getProtocolCode() > 0) {
            result.put("sipCode", info.getProtocolCode());
            // Without a code there was no SIP answer to quote.
            String phrase = info.getPhrase();
            if (phrase != null && !phrase.isEmpty()) result.put("message", phrase);
        }
        Reason reason = info.getReason();
        if (reason != null && reason != Reason.None) result.put("reason", reason.name());
        if (info.getRetryAfter() > 0) result.put("retryAfterSeconds", info.getRetryAfter());
        return result.isEmpty() ? null : result;
    }

    private static String remoteUri(Address remote) {
        if (remote == null) return null;
        Address clean = remote.clone();
        if (clean == null) return null;
        clean.setPassword(null);
        return clean.asStringUriOnly();
    }

    private String idFor(Call call) {
        return callIds.computeIfAbsent(call.getNativePointer(),
                key -> "call-" + NEXT_ID.getAndIncrement());
    }

    private Call requireCall(String id) {
        if (core != null && !ownershipFenced) {
            for (Call call : core.getCalls()) {
                if (isLive(call) && id.equals(idFor(call))) return call;
            }
        }
        throw new Failure("NO_CALL", "This SIP call no longer exists.");
    }

    private boolean isLive(Call call) {
        Call.State state = call.getState();
        return !dndCalls.contains(call.getNativePointer()) && state != Call.State.Idle
                && state != Call.State.End && state != Call.State.Error && state != Call.State.Released;
    }

    private static boolean isIncomingRinging(Call.State state) {
        return state == Call.State.IncomingReceived || state == Call.State.IncomingEarlyMedia;
    }

    private static void requireIncoming(Call call) {
        if (!isIncomingRinging(call.getState())) {
            throw new Failure("CALL_NOT_RINGING", "There is no incoming call to answer or reject.");
        }
    }

    private static void requireStreaming(Call call) {
        if (call.getState() != Call.State.StreamsRunning) {
            throw new Failure("INVALID_CALL_STATE", "Wait until this call has active media.");
        }
    }

    private void ensureNoCall() {
        if (activeCall() != null) {
            throw new Failure("CALL_ACTIVE", "End the current call first.");
        }
    }

    /** The account's transport applies unless the proxy names its own. */
    private Address proxyAddress(String uri, TransportType transport) {
        Address proxy = parseAddress(uri, false);
        boolean secure = uri.regionMatches(true, 0, "sips:", 0, 5);
        if (secure && transport != TransportType.Tls) {
            throw new Failure("INVALID_ARGUMENT", "A SIPS outbound proxy requires TLS.");
        }
        if (!secure && !uri.toLowerCase(Locale.ROOT).contains(";transport=")) {
            check(proxy.setTransport(transport), "The proxy transport could not be applied.");
        }
        // Otherwise a TLS account would send its REGISTER unencrypted.
        if (!secure && transport == TransportType.Tls && proxy.getTransport() != TransportType.Tls) {
            throw new Failure("INVALID_ARGUMENT", "A TLS account requires a TLS outbound proxy.");
        }
        return proxy;
    }

    private Address parseAddress(String uri, boolean requireUser) {
        if (uri.indexOf('\r') >= 0 || uri.indexOf('\n') >= 0 ||
                (!uri.regionMatches(true, 0, "sip:", 0, 4) &&
                 !uri.regionMatches(true, 0, "sips:", 0, 5))) {
            throw new Failure("INVALID_ARGUMENT", "Use a valid SIP or SIPS URI.");
        }
        Address address = sdk.address(uri);
        if (address == null || address.getDomain() == null ||
                (requireUser && address.getUsername() == null)) {
            throw new Failure("INVALID_ARGUMENT", "Use a valid SIP or SIPS URI.");
        }
        return address;
    }

    private static long pointer(Core core) {
        return core == null ? 0L : core.getNativePointer();
    }

    private static void check(int result, String message) {
        if (result != 0) throw new Failure("SDK_REJECTED", message);
    }
}
