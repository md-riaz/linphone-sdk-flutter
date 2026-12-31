package dev.riaz.linphone_sdk_flutter_android;

import android.content.Context;
import android.os.Handler;

import java.io.File;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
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
                          Map<String, Object> details);
        default void stateChanged(String kind, String state, String id) {
            stateChanged(kind, state, id, null, null, null, null);
        }
        default void conferenceChanged(String state, String id, Map<String, Object> conference) {
            stateChanged("conference", state, id, null, null, conference, null);
        }
        // A separate internal kind keeps the ID apart from per-call recording events.
        default void conferenceRecordingChanged(String state, String conferenceId) {
            stateChanged("conferenceRecording", state, conferenceId);
        }
        default void registrationChanged(String state, Map<String, Object> result) {
            stateChanged("registration", state, null, null, null, null, result);
        }
        default void stateChanged(String kind, String state) {
            stateChanged(kind, state, null, null, null, null, null);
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
    private static final Pattern STUN_SERVER = Pattern.compile("[A-Za-z0-9.\\-]+(:\\d{1,5})?");
    private static final String STANDALONE_ECHO_CANCELLER = "MSSpeexEC";
    private static final String MIXER_ECHO_CANCELLER = "MSWebRTCAEC";
    // Never expose SDK memory addresses or reuse a public ID after shutdown.
    private static final AtomicLong NEXT_ID = new AtomicLong(1L);

    private final Context context;
    private final Handler worker;
    private final Listener listener;
    private Core core;
    private boolean ownershipFenced;
    private Account account;
    private Account retiring;
    private final Map<Long, String> callIds = new HashMap<>();
    private final Set<Long> dndCalls = new HashSet<>();
    private final Map<Long, File> recordings = new HashMap<>();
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
    private final Runnable expireRetiring = this::clearRetiring;
    private final Runnable sampleAudio = this::sampleConferenceAudio;

    LinphoneSipEngine(Context context, Handler worker, Listener listener) {
        this.context = context;
        this.worker = worker;
        this.listener = listener;
        playback = new ManagedPlayback(worker);
    }

    private final CoreListenerStub nativeListener = new CoreListenerStub() {
        @Override public void onAccountRegistrationStateChanged(
                Core source, Account changed, RegistrationState state, String message) {
            if (source.getNativePointer() != pointer(core)) return;
            if (same(account, changed) || same(retiring, changed)) {
                listener.registrationChanged(state.name(), registrationResult(changed));
            }
            if (same(retiring, changed) &&
                    (state == RegistrationState.Cleared || state == RegistrationState.Failed)) {
                // Do not mutate the core from inside its native notification.
                worker.removeCallbacks(expireRetiring);
                worker.post(expireRetiring);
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
        if (account != null) {
            target.registrationChanged(account.getState().name(), registrationResult(account));
        } else if (retiring != null) {
            target.registrationChanged(retiring.getState().name(), registrationResult(retiring));
        } else {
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

    void refreshRegistration() {
        if (account == null) throw new Failure("NOT_REGISTERED", "Register a SIP account first.");
        account.refreshRegister();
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

    List<String> getManagedCapabilities() {
        return Arrays.asList("multiCall", "recording", "doNotDisturb", "conference", "audioDevices", "transfer",
                "conferencePresence", "conferenceRecording", "conferenceStatistics", "callDetails",
                "callStatistics", "audioCodecs", "natPolicy", "microphoneGain", "ringtone",
                "conferenceMicrophone", "conferenceAudioSummary", "playback", "userAgent",
                "registrationRefresh");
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
            calls.add(info);
        }
        return calls;
    }

    void dial(String uri) {
        ensureNoCall(); // The original single-call method keeps its behavior.
        dialCall(uri, null);
    }

    String dialCall(String uri, String recordFilePath) {
        if (account == null || account.getState() != RegistrationState.Ok) {
            throw new Failure("NOT_REGISTERED", "Wait for SIP registration to succeed.");
        }
        if (core.getCalls().length >= MAX_CALLS) {
            throw new Failure("CALL_LIMIT", "The maximum number of SIP calls is active.");
        }
        Address destination = parseAddress(Factory.instance(), uri, true);
        CallParams params = audioParams(null);
        armRecording(params, recordFilePath);
        if (activeCall() == null) core.setMicEnabled(true);
        Call call = core.inviteAddressWithParams(destination, params);
        if (call == null) throw new Failure("SDK_REJECTED", "The SDK could not start the call.");
        return idFor(call);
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
        armRecording(params, recordFilePath);
        boolean anotherLiveCall = false;
        for (Call other : core.getCalls()) {
            if (other.getNativePointer() != call.getNativePointer() && isLive(other)) {
                anotherLiveCall = true;
                break;
            }
        }
        if (!anotherLiveCall) core.setMicEnabled(true);
        check(call.acceptWithParams(params), "The SDK could not answer the call.");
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
        Address destination = parseAddress(Factory.instance(), uri, true);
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

    private static void armRecording(CallParams params, String filePath) {
        if (filePath == null) return;
        File file = recordingFile(filePath);
        if (file.exists()) throw new Failure("RECORDING_FILE_EXISTS", "Choose a new recording file.");
        params.setRecordFile(file.getPath());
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
        for (Call call : conferenceCalls()) members.add(idFor(call));
        Map<String, Object> snapshot = new HashMap<>();
        snapshot.put("id", conferenceId);
        snapshot.put("state", state.name());
        snapshot.put("joined", conference.isIn());
        snapshot.put("callIds", members);
        snapshot.put("microphoneMuted", conference.getMicrophoneMuted());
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
        engine.setNatPolicy(policy);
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
        try {
            close();
            for (Map.Entry<String, File> entry : finalizeFiles.entrySet()) {
                listener.stateChanged("recording",
                        ManagedRecordingWav.isFinalized(entry.getValue()) ? "Stopped" : "Failed",
                        entry.getKey());
            }
        } finally {
            listener.stateChanged("registration", RegistrationState.None.name());
            listener.stateChanged("call", Call.State.Idle.name());
        }
    }

    void close() {
        // Shutdown and detach: close the mixed file while the Core still runs.
        finalizeConferenceRecording();
        playback.stop();
        worker.removeCallbacks(expireRetiring);
        worker.removeCallbacks(sampleAudio);
        Core closing = core;
        core = null;
        account = null;
        retiring = null;
        callIds.clear();
        dndCalls.clear();
        recordings.clear();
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
        target.stateChanged("call", event, idFor(call), uri, name, null, callDetails(call, state));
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

    /** Numbers and the reason name only: SIP phrases can carry personal data. */
    private static Map<String, Object> sipResult(ErrorInfo info) {
        if (info == null) return null;
        Map<String, Object> result = new HashMap<>();
        if (info.getProtocolCode() > 0) result.put("sipCode", info.getProtocolCode());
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
