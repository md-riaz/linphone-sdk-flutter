package dev.riaz.linphone_sdk_flutter_android;

import android.os.Handler;

import org.linphone.core.Account;
import org.linphone.core.AccountParams;
import org.linphone.core.Address;
import org.linphone.core.AudioDevice;
import org.linphone.core.AuthInfo;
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
import org.linphone.core.GlobalState;
import org.linphone.core.LogLevel;
import org.linphone.core.LoggingService;
import org.linphone.core.MediaDirection;
import org.linphone.core.MediaEncryption;
import org.linphone.core.NatPolicy;
import org.linphone.core.PayloadType;
import org.linphone.core.Player;
import org.linphone.core.PlayerListener;
import org.linphone.core.Reason;
import org.linphone.core.RegistrationState;
import org.linphone.core.TransportType;

import java.io.File;
import java.io.IOException;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Tests managed dispatch/state with SDK interface fakes, not native SIP. */
public final class VerifyManagedSipEngine {
    private final List<String> events = new ArrayList<>();
    private final List<Map<String, Object>> snapshots = new ArrayList<>();
    private final List<Call> members = new ArrayList<>();
    private final List<Call> stuck = new ArrayList<>();
    private final Handler worker = new Handler();
    private Map<String, Object> lastDetails;
    private final LinphoneSipEngine engine = new LinphoneSipEngine(null, worker,
            (kind, state, id, uri, name, conference, details, accountId) -> {
                events.add(kind + ":" + state + ":" + id);
                lastDetails = details;
                if (conference != null) snapshots.add(conference);
            });
    private final FakeCall first = new FakeCall(11L, Call.State.StreamsRunning);
    private final FakeCall second = new FakeCall(22L, Call.State.Paused);
    private final FakeCall incoming = new FakeCall(33L, Call.State.IncomingReceived);
    private final FakeCall third = new FakeCall(44L, Call.State.Paused);
    private Call currentCall;
    private boolean ringingDisabled;
    private boolean oneParticipantEnabled;
    private boolean joined;
    private boolean refuseEnter;
    private boolean ignoreEnter;
    private Conference.State mixerState = Conference.State.Created;
    private int removeResult;
    private int created;
    private int adds;
    private int enters;
    private boolean soundLocked;
    private int leaves;
    private int terminating;
    private Call rejectedAdd;
    private String mixerPath;
    private boolean mixerStartFails;
    private boolean mixerWritesAudio = true;
    private int mixerStops;
    private String echoFilter = "MSSpeexEC";
    private boolean webRtcAvailable;
    private boolean mixerMuted;
    private boolean micEnabled = true;
    private float micGain;
    private float mixerInputVolume = -120f;
    // Core and NAT setters of the newer settings, by method name.
    private final Map<String, Object> applied = new HashMap<>();
    private final Map<String, Object> natSettings = new HashMap<>();
    private final Set<String> filters = new HashSet<>(Set.of("MSVolume"));
    private boolean encryptionSupported = true;
    private String rootCa = "/sdk/rootca.pem";
    private final List<AuthInfo> coreCredentials = new ArrayList<>();
    private int incomingTimeout;
    private String ring;
    private String userAgent;
    private String nat;
    private final List<PayloadType> codecs = new ArrayList<>(List.of(
            codec("opus", 48000, 2, true), codec("PCMU", 8000, 1, true), codec("G722", 8000, 1, false)));
    private FakePlayer lastPlayer;
    private boolean coreListening = true;
    private boolean coreStopped;
    private boolean logListening = true;
    private int logLevels = LogLevel.Warning.toInt() | LogLevel.Error.toInt();
    private final LoggingService logs = proxy(LoggingService.class, (o, m, a) -> {
        switch (m.getName()) {
            case "getLogLevelMask": return logLevels;
            case "removeListener": logListening = false; return null;
            case "setLogLevelMask": logLevels = (Integer) a[0]; return null;
            default: throw new AssertionError("Unexpected LoggingService: " + m);
        }
    });
    private final ConferenceParams conferenceParams = proxy(ConferenceParams.class, (o, m, a) -> {
        if ("setOneParticipantConferenceEnabled".equals(m.getName())) oneParticipantEnabled = (Boolean) a[0];
        return null;
    });
    private final Conference mixer = proxy(Conference.class, this::conference);
    private final Core core = proxy(Core.class, this::core);
    private Account account = proxy(Account.class, (self, method, args) -> {
        switch (method.getName()) {
            case "getNativePointer": return 7L;
            default: return null;
        }
    });

    public static void main(String[] args) throws Exception {
        new VerifyManagedSipEngine().verify();
        System.out.println("PASS: managed Android call IDs, controls, DND selection, conference, call/conference recording and conference statistics fixtures.");
    }

    private void verify() throws Exception {
        field("core").set(engine, core);
        field("loggingService").set(engine, logs);
        String firstId = (String) engine.getCalls().get(0).get("id");
        String secondId = (String) engine.getCalls().get(1).get("id");
        check(!firstId.equals(secondId) && firstId.equals(engine.getCalls().get(0).get("id")),
                "stable call IDs");
        engine.sendDtmf(firstId, "#");
        check(first.lastTone == '#', "addressed DTMF");
        engine.holdCall(firstId);
        check(first.state == Call.State.Paused, "hold");
        engine.resumeCall(firstId);
        check(first.state == Call.State.StreamsRunning, "resume");
        engine.endFromNotification(firstId);
        check(first.state == Call.State.End, "notification hang up of a single call");
        first.state = Call.State.StreamsRunning;
        check(engine.hasCore(), "a Core exists");
        expectFailure("NO_CALL", () -> engine.hangUpCall("stale"));
        expectFailure("INVALID_ARGUMENT", () -> engine.createConference(List.of(firstId, firstId)));

        verifyConference(firstId, secondId);
        verifyConferenceStatistics(firstId, secondId);
        verifyConferenceMicrophone(firstId, secondId);
        verifyConferenceAudioSummary(firstId, secondId);
        verifyCallDetails(firstId);
        verifySettings();
        verifyRingtoneAndPlayback();
        verifyCallMicrophone(firstId, secondId);
        verifyRecordingDirectory(firstId);
        verifyEndedCalls(firstId);
        verifySpeakers(firstId, secondId);
        verifyCallAudio(firstId, secondId);
        verifyNewSettings();
        verifyLogs();

        engine.setDoNotDisturb(true);
        check(ringingDisabled, "DND disables ringing only on managed Core");
        // Exercise the post-callback function without an Android Handler Looper.
        @SuppressWarnings("unchecked")
        Set<Long> suppressed = (Set<Long>) field("dndCalls").get(engine);
        suppressed.add(33L);
        Method decline = LinphoneSipEngine.class.getDeclaredMethod("declineDoNotDisturb", Core.class, Call.class);
        decline.setAccessible(true);
        decline.invoke(engine, core, incoming.call);
        check(incoming.reason == Reason.DoNotDisturb && first.reason == null, "DND rejects only pending inbound");
        engine.setDoNotDisturb(false);
        check(!ringingDisabled, "DND off resets Core ringtone policy");

        Path folder = Files.createTempDirectory("linphone-managed-");
        Path file = folder.resolve("record.wav");
        try {
            expectFailure("RECORDING_NOT_ARMED", () -> engine.startRecording(firstId, file.toString()));
            first.recordPath = file.toString();
            engine.startRecording(firstId, file.toString());
            check(first.recording && Files.size(file) == 0, "native recording starts with separately reserved file");
            expectFailure("RECORDING_ACTIVE", () -> engine.holdCall(firstId));
            engine.stopRecording(firstId);
            check(!first.recording && Files.size(file) > 44, "finalized WAV");
            check(events.contains("recording:Started:" + firstId)
                    && events.contains("recording:Stopped:" + firstId), "recording lifecycle events");
            expectFailure("RECORDING_FILE_EXISTS", () -> engine.startRecording(firstId, file.toString()));
        } finally {
            Files.deleteIfExists(file);
            Files.deleteIfExists(folder);
        }
        // Last, because it shuts the engine down.
        verifyConferenceRecording(firstId, secondId);
        new Accounts().verify();
    }

    private void verifyConference(String firstId, String secondId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        String thirdId = null;
        for (Map<String, Object> info : engine.getCalls()) {
            if ("Paused".equals(info.get("state")) && !secondId.equals(info.get("id"))) thirdId = (String) info.get("id");
        }
        check(thirdId != null, "held third call");
        String addedId = thirdId;
        check(engine.getConference() == null, "no conference snapshot before creation");

        // The native SDK crashes here instead of returning null.
        Account registered = account;
        account = null;
        expectFailure("NOT_REGISTERED", () -> engine.createConference(List.of(firstId, secondId)));
        check(created == 0, "no native conference without an account");
        account = registered;

        // Same peer on two legs is rejected before the mixer is created.
        first.remote = address("alice");
        second.remote = address("alice");
        expectFailure("INVALID_CALL_STATE", () -> engine.createConference(List.of(firstId, secondId)));
        check(created == 0 && adds == 0 && engine.getConference() == null, "duplicate peers leave mixer alone");
        first.remote = null;
        second.remote = null;

        // Removing the last admitted leg ends the mixer without terminate().
        rejectedAdd = second.call;
        expectFailure("SDK_REJECTED", () -> engine.createConference(List.of(firstId, secondId)));
        check(members.isEmpty() && terminating == 0 && mixerState == Conference.State.TerminationPending,
                "partial conference rollback");
        terminated(listener);
        check(engine.getConference() == null, "rolled back conference cleared");

        // A mixer which never admitted a leg is still Created and must be terminated.
        rejectedAdd = first.call;
        expectFailure("SDK_REJECTED", () -> engine.createConference(List.of(firstId, secondId)));
        check(terminating == 1, "terminate empty failed mixer");
        terminated(listener);

        // A leg which cannot be removed stays connected and is reported.
        rejectedAdd = second.call;
        stuck.add(first.call);
        int previousTerminating = terminating;
        expectFailure("SDK_REJECTED", () -> engine.createConference(List.of(firstId, secondId)));
        check(terminating == previousTerminating && members.equals(List.of(first.call)),
                "never terminate a mixer with members");
        Map<String, Object> failed = engine.getConference();
        check(failed != null && List.of(firstId).equals(failed.get("callIds")), "failed rollback snapshot");
        String failedId = (String) failed.get("id");
        check(events.contains("conference:RollbackFailed:" + failedId)
                && failed.equals(lastSnapshot()), "RollbackFailed carries the snapshot");
        stuck.clear();
        engine.endConference(failedId);
        terminated(listener);

        // Partial rollback removes the admitted legs even when removal returns 1.
        rejectedAdd = third.call;
        removeResult = 1;
        previousTerminating = terminating;
        expectFailure("SDK_REJECTED", () -> engine.createConference(List.of(firstId, secondId, addedId)));
        check(members.isEmpty() && terminating == previousTerminating, "rollback accepts removal result 1");
        terminated(listener);
        removeResult = 0;
        rejectedAdd = null;

        oneParticipantEnabled = false;
        String conferenceId = engine.createConference(List.of(firstId, secondId));
        check(oneParticipantEnabled, "one-participant conference enabled");
        check(members.size() == 2, "exact two selected conference calls");
        check(conferenceId.equals(engine.getCalls().get(0).get("conferenceId")), "conference membership snapshot");
        checkSnapshot(conferenceId, true, firstId, secondId);
        check(engine.getConference().equals(lastSnapshot()), "creation reports the snapshot");

        int before = events.size();
        engine.syncConference();
        check(events.size() == before, "unchanged conference is not reported again");

        expectFailure("NO_CONFERENCE", () -> engine.leaveConference("stale"));
        expectFailure("NO_CONFERENCE", () -> engine.rejoinConference("stale"));
        engine.leaveConference(conferenceId);
        check(leaves == 1 && !joined && members.size() == 2, "leave keeps both members");
        checkSnapshot(conferenceId, false, firstId, secondId);
        check(events.size() == before + 1 && engine.getConference().equals(lastSnapshot()), "leave reported once");
        engine.leaveConference(conferenceId);
        check(leaves == 1 && events.size() == before + 1, "second leave is a no-op");

        // A new speaker gain reaches the mixer only when the local user joins again.
        engine.setSpeakerGain(-3);
        check(leaves == 1 && !joined, "a gain change does not join a user who left");
        engine.rejoinConference(conferenceId);
        int entered = enters;
        engine.setSpeakerGain(-6);
        engine.setSpeakerGain(-6);
        check(leaves == 2 && enters == entered + 1 && joined, "a new speaker gain rejoins once");
        soundLocked = true;
        engine.setSpeakerGain(0);
        soundLocked = false;
        check(leaves == 2 && joined, "locked audio keeps the local user in");
        engine.leaveConference(conferenceId);
        leaves = 1;
        events.subList(before + 1, events.size()).clear();

        refuseEnter = true;
        expectFailure("SDK_REJECTED", () -> engine.rejoinConference(conferenceId));
        refuseEnter = false;
        ignoreEnter = true;
        expectFailure("SDK_REJECTED", () -> engine.rejoinConference(conferenceId));
        ignoreEnter = false;
        check(!joined && events.size() == before + 1, "refused rejoin changes nothing");

        currentCall = third.call;
        third.recording = true;
        int previousEnters = enters;
        expectFailure("RECORDING_ACTIVE", () -> engine.rejoinConference(conferenceId));
        check(enters == previousEnters && !joined, "recording blocks rejoin before enter");
        third.recording = false;
        currentCall = null;

        engine.rejoinConference(conferenceId);
        check(joined && events.size() == before + 2, "rejoin");
        checkSnapshot(conferenceId, true, firstId, secondId);

        // The SDK can move the local user out on its own.
        joined = false;
        engine.syncConference();
        engine.syncConference();
        check(events.size() == before + 3, "SDK-initiated leave reported exactly once");
        checkSnapshot(conferenceId, false, firstId, secondId);
        check(engine.getConference().equals(lastSnapshot()), "SDK-initiated leave snapshot");
        engine.rejoinConference(conferenceId);

        mixerState = Conference.State.CreationPending;
        expectFailure("INVALID_CONFERENCE_STATE", () -> engine.leaveConference(conferenceId));
        expectFailure("INVALID_CONFERENCE_STATE", () -> engine.rejoinConference(conferenceId));
        expectFailure("INVALID_CONFERENCE_STATE", () -> engine.addConferenceCall(conferenceId, addedId));
        mixerState = Conference.State.Created;

        first.remote = address("alice");
        third.remote = address("alice");
        int previousAdds = adds;
        expectFailure("INVALID_CALL_STATE", () -> engine.addConferenceCall(conferenceId, addedId));
        check(adds == previousAdds && members.size() == 2, "duplicate peer add leaves mixer alone");
        first.remote = null;
        third.remote = null;

        engine.leaveConference(conferenceId);
        previousEnters = enters;
        engine.addConferenceCall(conferenceId, addedId);
        check(enters == previousEnters + 1 && joined, "adding a held call while parked enters the mixer");
        checkSnapshot(conferenceId, true, firstId, secondId, addedId);

        engine.removeConferenceCall(conferenceId, addedId);
        removeResult = 1;
        engine.removeConferenceCall(conferenceId, secondId);
        check(members.size() == 1, "remove only addressed conference leg; result 1 is success");
        checkSnapshot(conferenceId, true, firstId);
        removeResult = 0;
        engine.addConferenceCall(conferenceId, secondId);
        check(members.size() == 2, "add addressed conference leg");
        engine.removeConferenceCall(conferenceId, secondId);
        check(members.size() == 1, "removal result 0 is success");
        engine.addConferenceCall(conferenceId, secondId);
        stuck.add(second.call);
        expectFailure("SDK_REJECTED", () -> engine.removeConferenceCall(conferenceId, secondId));
        removeResult = 1;
        expectFailure("SDK_REJECTED", () -> engine.removeConferenceCall(conferenceId, secondId));
        removeResult = 0;
        stuck.clear();
        check(members.size() == 2, "attached call is a failed removal");

        previousTerminating = terminating;
        engine.endFromNotification(firstId);
        check(terminating == previousTerminating + 1, "notification hang up ends the conference");
        previousTerminating = terminating;
        engine.endConference(conferenceId);
        check(terminating == previousTerminating + 1, "end selected conference");
        terminated(listener);
        check(engine.getConference() == null, "no conference snapshot after termination");
        expectFailure("NO_CONFERENCE", () -> engine.endConference(conferenceId));
        expectFailure("NO_CONFERENCE", () -> engine.leaveConference(conferenceId));
        expectFailure("NO_CONFERENCE", () -> engine.rejoinConference(conferenceId));
    }

    private void verifyConferenceRecording(String firstId, String secondId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        Path folder = Files.createTempDirectory("linphone-mixed-");
        Path file = folder.resolve("mixed.wav");
        try {
            check(engine.getManagedCapabilities().contains("conferenceRecording"), "capability");
            String id = engine.createConference(List.of(firstId, secondId));
            expectFailure("NO_CONFERENCE", () -> engine.startConferenceRecording("stale", file.toString()));
            expectFailure("NO_CONFERENCE", () -> engine.stopConferenceRecording("stale"));
            expectFailure("NO_RECORDING", () -> engine.stopConferenceRecording(id));
            mixerState = Conference.State.CreationPending;
            expectFailure("INVALID_CONFERENCE_STATE",
                    () -> engine.startConferenceRecording(id, file.toString()));
            mixerState = Conference.State.Created;
            expectFailure("RECORDING_PATH", () -> engine.startConferenceRecording(id, "mixed.wav"));

            Files.write(file, new byte[]{1});
            expectFailure("RECORDING_FILE_EXISTS",
                    () -> engine.startConferenceRecording(id, file.toString()));
            check(Files.size(file) == 1 && mixerPath == null, "existing file untouched");
            Files.delete(file);

            mixerStartFails = true;
            int before = events.size();
            expectFailure("RECORDING_FAILED", () -> engine.startConferenceRecording(id, file.toString()));
            check(!Files.exists(file) && events.subList(before, events.size())
                    .equals(List.of("conferenceRecording:Failed:" + id)), "start failure cleanup");
            mixerStartFails = false;

            // Starting while the local user has left is allowed.
            engine.leaveConference(id);
            engine.startConferenceRecording(id, file.toString());
            check(mixerPath != null && Files.size(file) == 0 && lastEvent()
                    .equals("conferenceRecording:Started:" + id), "start while left");
            expectFailure("RECORDING_ACTIVE",
                    () -> engine.startConferenceRecording(id, folder.resolve("other.wav").toString()));
            check(!Files.exists(folder.resolve("other.wav")), "second start reserves nothing");

            int stops = mixerStops;
            engine.rejoinConference(id);
            engine.leaveConference(id);
            engine.rejoinConference(id);
            engine.removeConferenceCall(id, secondId);
            engine.addConferenceCall(id, secondId);
            check(mixerStops == stops && mixerPath != null, "membership changes do not interrupt");

            List<String> replayed = new ArrayList<>();
            engine.replayState((kind, state, eventId, uri, name, conference, details, accountId) ->
                    replayed.add(kind + ":" + state + ":" + eventId));
            check(replayed.contains("conferenceRecording:Started:" + id), "replayed recording");

            engine.stopConferenceRecording(id);
            check(Files.size(file) > 44 && mixerPath == null && lastEvent()
                    .equals("conferenceRecording:Stopped:" + id), "finalized mixed WAV");
            expectFailure("NO_RECORDING", () -> engine.stopConferenceRecording(id));
            replayed.clear();
            engine.replayState((kind, state, eventId, uri, name, conference, details, accountId) -> replayed.add(kind));
            check(!replayed.contains("conferenceRecording"), "no replay after stop");
            Files.delete(file);

            mixerWritesAudio = false;
            engine.startConferenceRecording(id, file.toString());
            expectFailure("RECORDING_EMPTY", () -> engine.stopConferenceRecording(id));
            check(lastEvent().equals("conferenceRecording:Failed:" + id), "empty file is Failed");
            mixerWritesAudio = true;
            Files.delete(file);

            // The app ends the conference: stop, then terminate, then ended.
            engine.startConferenceRecording(id, file.toString());
            before = events.size();
            stops = mixerStops;
            engine.endConference(id);
            check(mixerStops == stops + 1 && events.subList(before, events.size())
                    .equals(List.of("conferenceRecording:Stopped:" + id)), "stopped before terminate");
            terminated(listener);
            check(events.subList(before, events.size()).equals(List.of("conferenceRecording:Stopped:" + id,
                    "conference:Terminated:" + id)), "Stopped precedes ended exactly once");
            Files.delete(file);

            // The SDK ends the conference on its own.
            for (Conference.State ending : new Conference.State[]{
                    Conference.State.TerminationPending, Conference.State.CreationFailed}) {
                String next = engine.createConference(List.of(firstId, secondId));
                engine.startConferenceRecording(next, file.toString());
                before = events.size();
                mixerState = ending;
                listener.onConferenceStateChanged(core, mixer, ending);
                check(events.subList(before, events.size()).equals(List.of(
                        "conferenceRecording:Stopped:" + next, "conference:" + ending.name() + ":" + next)),
                        "SDK ending: " + events);
                if (ending == Conference.State.TerminationPending) terminated(listener);
                check(engine.getConference() == null && events.stream()
                        .filter(("conferenceRecording:Stopped:" + next)::equals).count() == 1, "once");
                Files.delete(file);
                members.clear();
            }

            // Shutdown finalizes before the mixer is released.
            String last = engine.createConference(List.of(firstId, secondId));
            engine.startConferenceRecording(last, file.toString());
            before = events.size();
            check(engine.getConferenceAudioSummary() != null, "summary before shutdown");
            startFakePlayback(file);
            engine.shutdown();
            check(coreStopped && !coreListening && !logListening, "shutdown removes both SDK listeners");
            check(!engine.isPlaybackActive() && engine.getConferenceAudioSummary() == null
                    && worker.runDelayed() == 0, "shutdown ends playback, summary and sampling");
            check(events.get(before).equals("conferenceRecording:Stopped:" + last) && mixerPath == null
                    && events.stream().filter(("conferenceRecording:Stopped:" + last)::equals).count() == 1,
                    "shutdown finalizes once: " + events);
            expectFailure("NOT_REGISTERED", () -> engine.refreshRegistration(null));
            expectFailure("NO_CALL", () -> engine.getCallStatistics(firstId));
        } finally {
            Files.deleteIfExists(file);
            Files.deleteIfExists(folder);
        }
    }

    private void verifyConferenceStatistics(String firstId, String secondId) throws Exception {
        check(engine.getManagedCapabilities().contains("conferenceStatistics"), "statistics capability");
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        String id = engine.createConference(List.of(firstId, secondId));
        int before = events.size();
        expectFailure("NO_CONFERENCE", () -> engine.getConferenceStatistics("stale"));

        first.codec = "opus";
        first.stats = stats(Map.ofEntries(Map.entry("getRtpPacketSent", 50L),
                Map.entry("getRtpPacketRecv", 40L), Map.entry("getRtpCumPacketLoss", -1),
                Map.entry("getLatePacketsCumulativeNumber", 3L), Map.entry("getLocalLossRate", 1.5f),
                Map.entry("getLocalLateRate", 2.5f), Map.entry("getReceiverLossRate", 4f),
                Map.entry("getRoundTripDelay", 0.25f), Map.entry("getJitterBufferSizeMs", 60f),
                Map.entry("getDownloadBandwidth", 32f), Map.entry("getUploadBandwidth", 24f)));
        Map<String, Object> statistics = engine.getConferenceStatistics(id);
        check(id.equals(statistics.get("conferenceId")) && Boolean.TRUE.equals(statistics.get("joined"))
                && Boolean.TRUE.equals(statistics.get("echoCancellationEnabled"))
                && "MSSpeexEC".equals(statistics.get("echoCancellerFilter"))
                && "Microphone".equals(statistics.get("inputRoute"))
                && "Speaker".equals(statistics.get("outputRoute")), "conference values: " + statistics);
        List<?> legs = (List<?>) statistics.get("legs");
        check(legs.size() == 2 && engine.getConference().get("callIds")
                .equals(List.of(leg(statistics, 0).get("callId"), leg(statistics, 1).get("callId"))),
                "legs follow callIds");
        Map<String, Object> expected = new HashMap<>();
        expected.put("callId", firstId);
        expected.put("codec", "opus");
        expected.put("clockRateHz", 48000);
        expected.put("packetsSent", 50L);
        expected.put("packetsReceived", 40L);
        expected.put("packetsLost", -1);
        expected.put("packetsLate", 3L);
        expected.put("lossPercent", 1.5);
        expected.put("latePercent", 2.5);
        expected.put("remoteLossPercent", 4.0);
        expected.put("roundTripMs", 250.0);
        expected.put("jitterBufferMs", 60.0);
        expected.put("receiveKbps", 32.0);
        expected.put("sendKbps", 24.0);
        check(expected.equals(leg(statistics, 0)), "all known values: " + leg(statistics, 0));
        check(leg(statistics, 1).equals(Map.of("callId", secondId)), "no stats object");

        // No packets or RTCP yet: the fake fails on any getter it was not given.
        first.stats = stats(Map.of("getRtpPacketSent", 0L, "getRtpPacketRecv", 0L,
                "getRoundTripDelay", 0f, "getJitterBufferSizeMs", 0f));
        Map<String, Object> waiting = leg(engine.getConferenceStatistics(id), 0);
        check(waiting.keySet().equals(Set.of("callId", "codec", "clockRateHz",
                "packetsSent", "packetsReceived")) && waiting.get("packetsSent").equals(0L),
                "unknown values are null: " + waiting);

        first.stats = stats(Map.of("getRtpPacketSent", 0L, "getRtpPacketRecv", 9L,
                "getRtpCumPacketLoss", 0, "getLatePacketsCumulativeNumber", 0L,
                "getLocalLossRate", 0f, "getLocalLateRate", Float.NaN,
                "getDownloadBandwidth", Float.POSITIVE_INFINITY, "getRoundTripDelay", Float.NaN,
                "getJitterBufferSizeMs", Float.NaN));
        webRtcAvailable = true;
        statistics = engine.getConferenceStatistics(id);
        Map<String, Object> zero = leg(statistics, 0);
        check(Integer.valueOf(0).equals(zero.get("packetsLost"))
                && Double.valueOf(0).equals(zero.get("lossPercent")), "real zero loss");
        for (String key : new String[]{"latePercent", "receiveKbps", "sendKbps", "roundTripMs",
                "remoteLossPercent", "jitterBufferMs"}) {
            check(zero.get(key) == null, key + " is null");
        }
        check("MSWebRTCAEC".equals(statistics.get("echoCancellerFilter")), "the mixer uses WebRTC when it is available");
        check("MSSpeexEC".equals(echoFilter), "reading statistics keeps Speex selected");
        check(events.size() == before, "statistics emit no event");

        engine.leaveConference(id);
        before = events.size();
        statistics = engine.getConferenceStatistics(id);
        check(Boolean.FALSE.equals(statistics.get("joined")) && statistics.get("inputRoute") == null
                && statistics.get("outputRoute") == null && events.size() == before,
                "local user left");
        engine.endConference(id);
        terminated(listener);
        expectFailure("NO_CONFERENCE", () -> engine.getConferenceStatistics(id));
        first.stats = null;
        first.codec = null;
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> leg(Map<String, Object> statistics, int index) {
        return ((List<Map<String, Object>>) statistics.get("legs")).get(index);
    }

    private static CallStats stats(Map<String, Object> values) {
        return proxy(CallStats.class, (o, m, a) -> {
            Object value = values.get(m.getName());
            if (value == null) throw new AssertionError("Unexpected CallStats: " + m);
            return value;
        });
    }

    private static AudioDevice device(AudioDevice.Type type) {
        return proxy(AudioDevice.class, (o, m, a) -> {
            switch (m.getName()) {
                case "getType": return type;
                case "getId": return "dev-" + type.name();
                case "getDeviceName": return "device";
                case "hasCapability": return true;
                default: break;
            }
            throw new AssertionError("Unexpected AudioDevice: " + m);
        });
    }

    private void verifyConferenceMicrophone(String firstId, String secondId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        expectFailure("NO_CONFERENCE", () -> engine.setConferenceMicrophoneMuted("stale", true));
        String id = engine.createConference(List.of(firstId, secondId));
        check(Boolean.FALSE.equals(engine.getConference().get("microphoneMuted")), "microphone starts open");
        mixerState = Conference.State.CreationPending;
        expectFailure("INVALID_CONFERENCE_STATE", () -> engine.setConferenceMicrophoneMuted(id, true));
        mixerState = Conference.State.Created;

        int before = events.size();
        engine.setConferenceMicrophoneMuted(id, true);
        engine.setConferenceMicrophoneMuted(id, true);
        check(mixerMuted && events.size() == before + 1
                && Boolean.TRUE.equals(lastSnapshot().get("microphoneMuted")), "a change is reported once");
        check(!first.muted && !second.muted, "no leg stays muted for a later standalone call");
        engine.leaveConference(id);
        engine.rejoinConference(id);
        check(Boolean.TRUE.equals(engine.getConference().get("microphoneMuted")), "mute survives leave and rejoin");

        // The Core switch and the gain both make the SDK mute the legs again.
        engine.mute(true);
        check(!micEnabled && !first.muted, "the Core switch does not mute a leg for good");
        engine.setMicrophoneGain(3);
        check(!micEnabled && mixerMuted && !first.muted && micGain == 3f, "gain keeps every mute");
        engine.mute(false);
        engine.endConference(id);
        terminated(listener);
        String next = engine.createConference(List.of(firstId, secondId));
        check(Boolean.FALSE.equals(engine.getConference().get("microphoneMuted")), "a new conference is not muted");
        engine.endConference(next);
        terminated(listener);
    }

    private void verifyConferenceAudioSummary(String firstId, String secondId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        ConferenceAudioSummary.Faults log =
                (ConferenceAudioSummary.Faults) field("audioFaults").get(engine);
        log.onLogMessageWritten(null, "x", LogLevel.Warning, "Too much data in channel 1, 90 ms in excess dropped");
        String id = engine.createConference(List.of(firstId, secondId));
        Map<String, Object> summary = engine.getConferenceAudioSummary();
        check(id.equals(summary.get("conferenceId")) && summary.get("legCount").equals(2)
                && summary.get("mixerCuts").equals(0) && !summary.containsKey("worstLossPercent"),
                "counts start with the conference: " + summary);

        first.stats = leg(2f, 40f, 0.1f);
        second.stats = leg(5f, 60f, 0f);
        check(worker.runDelayed() == 2, "one task per sampler");
        first.stats = leg(1f, 90f, 0.05f);
        second.stats = null;
        check(worker.runDelayed() == 2, "sampling repeats");
        // The texts of audiomixer.c, jitterctl.c and msticker.c in the pinned SDK.
        log.onLogMessageWritten(null, "x", LogLevel.Warning, "Too much data in channel 2, 480 ms in excess dropped");
        log.onLogMessageWritten(null, "x", LogLevel.Warning, "Too much data in channel 12, 20 ms in excess dropped");
        log.onLogMessageWritten(null, "x", LogLevel.Error,
                "Jitter buffer stays unconverged for one second, reset it.");
        log.onLogMessageWritten(null, "x", LogLevel.Warning, "Audio MSTicker: We are late of 130 miliseconds.");
        log.onLogMessageWritten(null, "x", LogLevel.Warning, "Audio MSTicker: We are late of 70 miliseconds.");
        for (String other : new String[]{"Too much data in channel 1, many", "We are late of ", "", "text 99"}) {
            log.onLogMessageWritten(null, "x", LogLevel.Warning, other);
        }
        log.onLogMessageWritten(null, "x", LogLevel.Message, "Too much data in channel 1, 5 ms");
        log.onLogMessageWritten(null, null, LogLevel.Error, null);
        engine.removeConferenceCall(id, secondId);
        engine.endConference(id);
        listener.onConferenceStateChanged(core, mixer, Conference.State.TerminationPending);
        summary = engine.getConferenceAudioSummary();
        log.onLogMessageWritten(null, "x", LogLevel.Warning, "Too much data in channel 2, 10 ms in excess dropped");
        terminated(listener);
        Thread.sleep(2);
        check(summary.equals(engine.getConferenceAudioSummary()), "the summary is frozen at the end");
        Map<String, Object> expected = new HashMap<>(Map.of("conferenceId", id, "legCount", 2,
                "worstLossPercent", 5.0, "worstLatePercent", 0.0, "worstRemoteLossPercent", 4.0,
                "worstRoundTripMs", 100.0, "worstJitterBufferMs", 90.0));
        expected.putAll(Map.of("mixerCuts", 2, "mixerCutMs", 500L, "jitterBufferResets", 1,
                "worstTickerDelayMs", 130, "durationMs", summary.get("durationMs")));
        check(expected.equals(summary), "summary: " + summary);
        check(worker.runDelayed() == 1 && worker.runDelayed() == 0, "sampling stops with the conference");

        rejectedAdd = second.call;
        expectFailure("SDK_REJECTED", () -> engine.createConference(List.of(firstId, secondId)));
        terminated(listener);
        rejectedAdd = null;
        check(id.equals(engine.getConferenceAudioSummary().get("conferenceId")), "a failed creation is not reported");

        // The app can hide the messages; then their counts are unknown, not zero.
        first.stats = null;
        String hidden = engine.createConference(List.of(firstId, secondId));
        check(engine.getConferenceAudioSummary().containsKey("mixerCuts"), "readable log");
        logLevels = LogLevel.Error.toInt();
        worker.runDelayed();
        logLevels |= LogLevel.Warning.toInt();
        summary = engine.getConferenceAudioSummary();
        for (String key : new String[]{"mixerCuts", "mixerCutMs", "jitterBufferResets", "worstTickerDelayMs"}) {
            check(!summary.containsKey(key), key + " is left out");
        }
        engine.endConference(hidden);
        terminated(listener);
        worker.runDelayed();
    }

    private void verifySpeakers(String firstId, String secondId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        first.state = Call.State.StreamsRunning;
        second.state = Call.State.StreamsRunning;
        worker.runDelayed();
        check(worker.runDelayed() == 0, "no sampling without a conference");
        String id = engine.createConference(List.of(firstId, secondId));
        checkSpeakers(List.of(), false);
        int before = events.size();
        worker.runDelayed();
        check(events.size() == before, "silence is not reported");

        first.playVolume = -20f;
        mixerInputVolume = -30f;
        worker.runDelayed();
        checkSpeakers(List.of(firstId), true);
        check(events.size() == before + 1 && lastSnapshot().equals(engine.getConference()), "one event");
        first.playVolume = -36f;
        mixerInputVolume = -120f;
        worker.runDelayed();
        worker.runDelayed();
        checkSpeakers(List.of(firstId), true);
        check(events.size() == before + 1, "a short pause is not silence");
        worker.runDelayed();
        checkSpeakers(List.of(), false);
        check(events.size() == before + 2, "silent after three samples");

        mixerInputVolume = -10f;
        second.playVolume = -10f;
        worker.runDelayed();
        checkSpeakers(List.of(secondId), true);
        engine.mute(true);
        check(Boolean.FALSE.equals(engine.getConference().get("localSpeaking")), "the Core microphone is off");
        engine.mute(false);
        engine.setConferenceMicrophoneMuted(id, true);
        check(Boolean.FALSE.equals(engine.getConference().get("localSpeaking")), "muted does not speak");
        engine.setConferenceMicrophoneMuted(id, false);
        engine.leaveConference(id);
        // The fake, like the SDK, would answer with a level that is not one.
        mixerInputVolume = 0f;
        worker.runDelayed();
        checkSpeakers(List.of(secondId), false);

        Map<String, Object> level = leg(engine.getConferenceStatistics(id), 1);
        check(Double.valueOf(-10).equals(level.get("receivedLevelDb"))
                && !level.containsKey("sentLevelDb"), "levels of a conference leg: " + level);
        engine.endConference(id);
        terminated(listener);
        check(worker.runDelayed() == 1 && worker.runDelayed() == 0, "sampling ends with the conference");
        first.playVolume = -120f;
        second.playVolume = -120f;
        mixerInputVolume = -120f;
    }

    private void checkSpeakers(List<String> calls, boolean local) {
        Map<String, Object> snapshot = engine.getConference();
        check(calls.equals(snapshot.get("speakingCallIds"))
                && Boolean.valueOf(local).equals(snapshot.get("localSpeaking")), "speakers: " + snapshot);
    }

    private void verifyCallAudio(String firstId, String secondId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        first.state = Call.State.StreamsRunning;
        second.state = Call.State.Paused;

        first.playVolume = -18f;
        first.recordVolume = -25f;
        first.quality = 4.5f;
        first.encryption = MediaEncryption.DTLS;
        Map<String, Object> row = engine.getCallStatistics(firstId);
        check(Double.valueOf(-18).equals(row.get("receivedLevelDb"))
                && Double.valueOf(-25).equals(row.get("sentLevelDb"))
                && Double.valueOf(4.5).equals(row.get("quality"))
                && "dtlsSrtp".equals(row.get("mediaEncryption")), "levels: " + row);
        first.quality = -1f;
        first.playVolume = -120f;
        first.state = Call.State.OutgoingRinging;
        row = engine.getCallStatistics(firstId);
        check(!row.containsKey("quality") && !row.containsKey("mediaEncryption")
                && !row.containsKey("sentLevelDb"), "no media yet: " + row);
        first.state = Call.State.StreamsRunning;
        row = engine.getCallStatistics(firstId);
        check(!row.containsKey("quality") && !row.containsKey("receivedLevelDb"), "without a value: " + row);
        first.recordVolume = -120f;
        first.encryption = null;

        first.headers.put("X-Lab", "one");
        check("one".equals(engine.getCallHeader(firstId, "X-Lab"))
                && engine.getCallHeader(firstId, "X-Other") == null
                && engine.getCallHeader(secondId, "X-Lab") == null, "call headers");
        expectFailure("INVALID_ARGUMENT", () -> engine.getCallHeader(firstId, "X Lab"));
        expectFailure("NO_CALL", () -> engine.getCallHeader("stale", "X-Lab"));
        first.headers.clear();

        check(Boolean.FALSE.equals(engine.getCalls().get(0).get("speakerMuted")), "speaker starts on");
        engine.setCallSpeakerMuted(firstId, true);
        check(first.speakerMuted && !second.speakerMuted
                && Boolean.TRUE.equals(engine.getCalls().get(0).get("speakerMuted")), "speaker mute");
        // A new audio stream starts unmuted.
        first.speakerMuted = false;
        listener.onCallStateChanged(core, first.call, Call.State.StreamsRunning, "");
        check(first.speakerMuted, "the mute is applied to new media");
        int mutes = first.speakerMutes;
        engine.setSpeakerGain(6);
        check(Float.valueOf(6).equals(applied.get("setPlaybackGainDb"))
                && first.speakerMutes == mutes + 1 && first.speakerMuted, "gain keeps the speaker mute");
        for (double invalid : new double[]{Double.NaN, Double.NEGATIVE_INFINITY, 1e300}) {
            expectFailure("INVALID_ARGUMENT", () -> engine.setSpeakerGain(invalid));
        }

        applied.clear();
        engine.setCallAudioDevices(firstId, "dev-Speaker", "dev-Speaker");
        check("in=dev-Speaker;out=dev-Speaker;".equals(first.deviceChanges) && applied.isEmpty(),
                "one call changes, the defaults do not: " + applied);
        expectFailure("AUDIO_DEVICE_UNAVAILABLE", () -> engine.setCallAudioDevices(firstId, null, "none"));
        expectFailure("INVALID_ARGUMENT", () -> engine.setCallAudioDevices(firstId, null, null));

        String id = engine.createConference(List.of(firstId, secondId));
        check(!first.speakerMuted && Boolean.FALSE.equals(engine.getCalls().get(0).get("speakerMuted")),
                "merging ends the speaker mute");
        expectFailure("INVALID_CALL_STATE", () -> engine.setCallSpeakerMuted(firstId, true));
        expectFailure("INVALID_CALL_STATE", () -> engine.setCallAudioDevices(firstId, null, "dev-Speaker"));
        engine.endConference(id);
        terminated(listener);
    }

    private void verifyNewSettings() throws Exception {
        field("sdk").set(engine, new LinphoneSipEngine.Sdk() {
            @Override public Address address(String uri) { throw new AssertionError("No address"); }
            @Override public AuthInfo credential(String username, String userId, String password,
                                                 String realm, String domain) {
                return credentialOf(username, realm, domain);
            }
        });
        for (String capability : new String[]{"audioLevels", "logs", "mediaEncryption", "turn",
                "accountRouting", "callHeaders", "audioProcessing", "callSpeaker", "dtmfMode", "tlsPolicy",
                "callAudioDevices"}) {
            check(engine.getManagedCapabilities().contains(capability), capability);
        }
        check(!engine.getManagedCapabilities().contains("audioFaults"), "audio faults are Windows only");

        applied.clear();
        engine.setMediaEncryption("dtlsSrtp", true);
        check(applied.equals(Map.of("setMediaEncryption", MediaEncryption.DTLS,
                "setMediaEncryptionMandatory", true)), "encryption: " + applied);
        encryptionSupported = false;
        expectFailure("UNSUPPORTED", () -> engine.setMediaEncryption("srtp", false));
        engine.setMediaEncryption("none", false);
        encryptionSupported = true;
        applied.clear();
        expectFailure("INVALID_ARGUMENT", () -> engine.setMediaEncryption("zrtp", false));
        expectFailure("INVALID_ARGUMENT", () -> engine.setMediaEncryption("none", true));

        expectFailure("UNSUPPORTED", () -> engine.setAudioProcessing(false, true, true));
        expectFailure("INVALID_ARGUMENT", () -> engine.setAudioProcessing(null, null, null));
        check(applied.isEmpty(), "a refusal changes nothing: " + applied);
        engine.setAudioProcessing(false, false, null);
        check(applied.equals(Map.of("setEchoCancellationEnabled", false,
                "setNoiseSuppressionEnabled", false)), "processing: " + applied);
        applied.clear();
        engine.setAudioProcessing(null, null, true);
        check(applied.equals(Map.of("setAgcEnabled", true)), "gain control: " + applied);

        applied.clear();
        engine.setDtmfMode("sipInfo");
        check(applied.equals(Map.of("setUseRfc2833ForDtmf", false, "setUseInfoForDtmf", true)), "INFO");
        engine.setDtmfMode("rfc4733");
        check(applied.equals(Map.of("setUseRfc2833ForDtmf", true, "setUseInfoForDtmf", false)), "RTP");
        expectFailure("INVALID_ARGUMENT", () -> engine.setDtmfMode("inband"));

        Path pem = Files.createTempFile("linphone-ca-", ".pem");
        try {
            applied.clear();
            engine.setTlsPolicy(null, true);
            check("/sdk/rootca.pem".equals(rootCa), "the SDK roots are left alone");
            engine.setTlsPolicy(pem.toString(), false);
            engine.setTlsPolicy(pem.toString(), false);
            check(pem.toString().equals(rootCa) && applied.equals(Map.of("verifyServerCertificates", false,
                    "verifyServerCn", false)), "own roots, unverified");
            engine.setTlsPolicy(null, true);
            check("/sdk/rootca.pem".equals(rootCa) && applied.equals(Map.of("verifyServerCertificates", true,
                    "verifyServerCn", true)), "the SDK roots are restored");
            for (String invalid : new String[]{"ca.pem", pem + ".none", pem.getParent().toString(), pem + "\n"}) {
                expectFailure("INVALID_ARGUMENT", () -> engine.setTlsPolicy(invalid, false));
            }
        } finally {
            Files.delete(pem);
        }

        for (String transport : new String[]{"udp", "tcp", "tls"}) {
            engine.setTurnNatPolicy(null, true, "turn.example.test", 3478, "relay", "secret", transport);
            check("turn.example.test:3478".equals(natSettings.get("setStunServer"))
                    && "relay".equals(natSettings.get("setStunServerUsername"))
                    && Boolean.TRUE.equals(natSettings.get("setTurnEnabled"))
                    && Boolean.TRUE.equals(natSettings.get("setIceEnabled"))
                    && natSettings.get("setUdpTurnTransportEnabled").equals("udp".equals(transport))
                    && natSettings.get("setTcpTurnTransportEnabled").equals("tcp".equals(transport))
                    && natSettings.get("setTlsTurnTransportEnabled").equals("tls".equals(transport))
                    && coreCredentials.size() == 1, "TURN over " + transport + ": " + natSettings);
        }
        expectFailure("INVALID_ARGUMENT", () -> engine.setTurnNatPolicy(
                null, false, "turn.example.test", 3478, "relay", "secret", "udp"));
        expectFailure("INVALID_ARGUMENT", () -> engine.setTurnNatPolicy(
                "stun.example.test", true, "turn.example.test", 3478, "relay", "secret", "udp"));
        expectFailure("INVALID_ARGUMENT", () -> engine.setTurnNatPolicy(
                null, true, "turn example", 3478, "relay", "secret", "udp"));
        expectFailure("INVALID_ARGUMENT", () -> engine.setTurnNatPolicy(
                null, true, "turn.example.test", 65536, "relay", "secret", "udp"));
        expectFailure("INVALID_ARGUMENT", () -> engine.setTurnNatPolicy(
                null, true, "turn.example.test", 3478, "relay", "se\ncret", "udp"));
        expectFailure("INVALID_ARGUMENT", () -> engine.setTurnNatPolicy(
                null, true, "turn.example.test", 3478, "relay", "secret", "sctp"));
        check(coreCredentials.size() == 1, "a refused TURN server changes nothing");
        engine.setNatPolicy(null, false);
        check(coreCredentials.isEmpty(), "the password goes with its policy");
        // An account's credential has its server's realm once it was challenged.
        coreCredentials.add(credentialOf("relay", "sip.example.test", "sip.example.test"));
        engine.setTurnNatPolicy(null, true, "turn.example.test", 3478, "relay", "secret", "udp");
        check(coreCredentials.size() == 2 && coreCredentials.get(1).getDomain() != null,
                "the TURN credential comes first: " + coreCredentials);
        engine.setNatPolicy(null, false);
        coreCredentials.clear();
    }

    private static AuthInfo credentialOf(String username, String realm, String domain) {
        return proxy(AuthInfo.class, (o, m, a) -> {
            switch (m.getName()) {
                case "equals": return o == a[0];
                case "getUsername": return username;
                case "getRealm": return realm;
                case "getDomain": return domain;
                case "toString": return username + "@" + domain;
                default: throw new AssertionError("Unexpected AuthInfo: " + m);
            }
        });
    }

    private void verifyLogs() throws Exception {
        String message = "REGISTER sip:example.test SIP/2.0\r\n"
                + "Authorization: Digest username=\"a\", response=\"0f\"\r\n"
                + "proxy-authorization : Digest nonce=\"n\",\r\n response=\"1e\"\r\n"
                + "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:c2VjcmV0\r\n"
                + "a=acap:1 crypto:1 AES_CM_128_HMAC_SHA1_80 inline:c2VjcmV0\r\n"
                + "Via: SIP/2.0/UDP host\r\n";
        check(SipLogs.redact(message).equals("REGISTER sip:example.test SIP/2.0\r\n"
                + "Authorization: <removed>\r\nproxy-authorization : <removed>\r\n"
                + "a=acap:1 crypto:1 AES_CM_128_HMAC_SHA1_80 inline: <removed>\r\nVia: SIP/2.0/UDP host\r\n"),
                "redaction: " + SipLogs.redact(message));

        int[] wakes = {0};
        SipLogs queue = new SipLogs(() -> wakes[0]++);
        queue.onLogMessageWritten(null, "d", LogLevel.Error, "off");
        check(queue.isEmpty() && wakes[0] == 0, "off by default");
        queue.setLevel("warning");
        queue.onLogMessageWritten(null, "d", LogLevel.Message, "too detailed");
        queue.onLogMessageWritten(null, null, LogLevel.Warning, "kept");
        queue.onLogMessageWritten(null, "belle-sip", LogLevel.Fatal, "Authorization: x");
        List<Map<String, Object>> batch = queue.drain(10);
        check(wakes[0] == 1 && batch.size() == 2 && "warning".equals(batch.get(0).get("level"))
                && "log".equals(batch.get(0).get("type")) && !batch.get(0).containsKey("domain")
                && "error".equals(batch.get(1).get("level")) && "belle-sip".equals(batch.get(1).get("domain"))
                && "Authorization: <removed>".equals(batch.get(1).get("message"))
                && batch.get(1).get("timeMs") instanceof Long, "entries: " + batch);
        queue.setLevel("debug");
        for (int i = 0; i < SipLogs.LIMIT + 5; i++) {
            queue.onLogMessageWritten(null, "d", LogLevel.Debug, "n" + i);
        }
        batch = queue.drain(3);
        check(wakes[0] == 2 && batch.size() == 3 && "5 log entries were dropped".equals(batch.get(0).get("message"))
                && "n5".equals(batch.get(1).get("message")) && !queue.isEmpty(), "newest kept: " + batch);
        check(queue.drain(2000).size() == SipLogs.LIMIT - 2 && queue.isEmpty(), "the rest");

        // On the engine the SDK's mask is only ever added to, and then restored.
        int sdkMask = logLevels;
        engine.setLogLevel("error");
        check((logLevels & sdkMask) == sdkMask && (logLevels & LogLevel.Message.toInt()) == 0, "warnings stay counted");
        engine.setLogLevel("debug");
        check((logLevels & LogLevel.Debug.toInt()) != 0 && (logLevels & sdkMask) == sdkMask, "debug mask");
        engine.setLogLevel("info");
        check((logLevels & LogLevel.Debug.toInt()) == 0 && (logLevels & LogLevel.Message.toInt()) != 0, "info");
        expectFailure("INVALID_ARGUMENT", () -> engine.setLogLevel("trace"));
        engine.setLogLevel(null);
        check(logLevels == sdkMask, "the SDK mask is restored");
    }

    private static CallStats leg(float loss, float jitterBuffer, float roundTrip) {
        return stats(Map.ofEntries(Map.entry("getRtpPacketSent", 0L), Map.entry("getRtpPacketRecv", 9L),
                Map.entry("getRtpCumPacketLoss", 0), Map.entry("getLatePacketsCumulativeNumber", 0L),
                Map.entry("getLocalLossRate", loss), Map.entry("getLocalLateRate", 0f),
                Map.entry("getReceiverLossRate", 4f), Map.entry("getRoundTripDelay", roundTrip),
                Map.entry("getJitterBufferSizeMs", jitterBuffer), Map.entry("getDownloadBandwidth", 0f)));
    }

    private void verifyCallDetails(String firstId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        first.state = Call.State.StreamsRunning;
        check(detailsOf(firstId).equals(Map.of("inputDeviceId", "dev-Microphone",
                "outputDeviceId", "dev-Speaker")), "no negotiated media: " + detailsOf(firstId));
        first.remoteDirection = MediaDirection.SendRecv;
        check(Boolean.FALSE.equals(detailsOf(firstId).get("remoteHeld")), "running");
        for (MediaDirection held : new MediaDirection[]{MediaDirection.SendOnly, MediaDirection.Inactive}) {
            first.remoteDirection = held;
            check(Boolean.TRUE.equals(detailsOf(firstId).get("remoteHeld")), "remote " + held);
        }
        first.remoteDirection = MediaDirection.RecvOnly;
        first.state = Call.State.Paused;
        check(Boolean.FALSE.equals(detailsOf(firstId).get("remoteHeld")), "a local hold is not a remote hold");
        first.state = Call.State.PausedByRemote;
        check(Boolean.TRUE.equals(detailsOf(firstId).get("remoteHeld")), "PausedByRemote");
        incoming.remoteDirection = MediaDirection.SendOnly;
        for (Map<String, Object> info : engine.getCalls()) {
            if ("IncomingReceived".equals(info.get("state"))) {
                check(!((Map<?, ?>) info.get("details")).containsKey("remoteHeld"), "an offer is not negotiated");
            }
        }
        first.state = Call.State.StreamsRunning;
        first.remoteDirection = MediaDirection.SendRecv;

        first.transfer = Call.State.OutgoingProgress;
        listener.onTransferStateChanged(core, first.call, Call.State.OutgoingProgress);
        check(lastEvent().equals("call:StreamsRunning:" + firstId)
                && "OutgoingProgress".equals(lastDetails.get("transferState")), "transfer event");
        first.transfer = Call.State.Idle;

        int before = events.size();
        @SuppressWarnings("unchecked")
        Set<Long> hidden = (Set<Long>) field("dndCalls").get(engine);
        hidden.add(incoming.pointer);
        listener.onAudioDeviceChanged(core, device(AudioDevice.Type.Speaker));
        check(events.size() == before + 3, "a device change reports each visible live call");
        listener.onTransferStateChanged(core, incoming.call, Call.State.Connected);
        check(events.size() == before + 3, "a do-not-disturb call stays hidden");
        hidden.clear();
        listener.onAudioDevicesListUpdated(core);
        check(lastEvent().equals("audioDevices:Changed:null"), "device list event");
        check("Speaker".equals(engine.getAudioDevices().get(0).get("type")), "device type");

        // The fake fails when the phrase or the warnings are read.
        first.error = error(603, Reason.Declined, 30);
        first.state = Call.State.End;
        listener.onCallStateChanged(core, first.call, Call.State.End, "private text");
        check(lastDetails.equals(Map.of("outcome", "DeclinedElsewhere", "result", Map.of("sipCode", 603,
                "reason", "Declined", "retryAfterSeconds", 30))), "result: " + lastDetails);
        first.error = error(0, Reason.None, 0);
        listener.onCallStateChanged(core, first.call, Call.State.Error, "");
        check(!lastDetails.containsKey("result"), "an empty result is left out");
        first.error = null;
        first.state = Call.State.StreamsRunning;

        check(firstId.equals(engine.getCallStatistics(firstId).get("callId")), "standalone statistics");
        expectFailure("NO_CALL", () -> engine.getCallStatistics("stale"));
        String incomingId = null;
        for (Map<String, Object> info : engine.getCalls()) {
            if ("IncomingReceived".equals(info.get("state"))) incomingId = (String) info.get("id");
        }
        String ringingId = incomingId;
        expectFailure("INVALID_ARGUMENT", () -> engine.rejectCall(ringingId, "later"));
        check(incoming.reason == null, "an unknown reason rejects nothing");
        engine.rejectCall(ringingId, "busy");
        check(incoming.reason == Reason.Busy, "busy");
        incoming.state = Call.State.IncomingReceived;
        engine.rejectCall(ringingId, null);
        check(incoming.reason == Reason.Declined, "declined is the default");
        incoming.state = Call.State.IncomingReceived;
        incoming.reason = null;
    }

    private void verifyCallMicrophone(String firstId, String secondId) {
        first.state = Call.State.StreamsRunning;
        second.state = Call.State.Paused;
        engine.setCallMicrophoneMuted(secondId, true);
        check(second.muted && !first.muted && micEnabled, "one held call only");
        check(Boolean.TRUE.equals(rowOf(secondId).get("microphoneMuted"))
                && Boolean.FALSE.equals(rowOf(firstId).get("microphoneMuted")), "own flag in the rows");
        // The SDK forgets the mute of a call without a stream when it re-applies the Core switch.
        second.muted = false;
        engine.mute(true);
        check(second.muted && !micEnabled, "Core mute keeps the call mute");
        second.muted = false;
        engine.mute(false);
        check(second.muted && !first.muted && micEnabled, "Core unmute does not open a muted call");
        second.muted = false;
        engine.setMicrophoneGain(0);
        check(second.muted, "gain keeps the call mute");
        engine.resumeCall(secondId);
        second.muted = false;
        engine.syncConference();
        engine.setCallMicrophoneMuted(secondId, false);
        check(!second.muted && Boolean.FALSE.equals(rowOf(secondId).get("microphoneMuted")), "unmuted");
        second.state = Call.State.Paused;

        engine.setCallMicrophoneMuted(firstId, true);
        String id = engine.createConference(List.of(firstId, secondId));
        check(!first.muted && Boolean.FALSE.equals(rowOf(firstId).get("microphoneMuted")),
                "merging clears the call mute");
        expectFailure("INVALID_CALL_STATE", () -> engine.setCallMicrophoneMuted(firstId, true));
        engine.endConference(id);
        members.clear();
        try {
            terminated((CoreListenerStub) field("nativeListener").get(engine));
        } catch (ReflectiveOperationException failure) {
            throw new AssertionError(failure);
        }
        expectFailure("NO_CALL", () -> engine.setCallMicrophoneMuted("stale", true));

        // Muted while ringing: the answer must not open the microphone.
        String ringing = idOfState("IncomingReceived");
        engine.setCallMicrophoneMuted(ringing, true);
        check(((Long) rowOf(ringing).get("durationMs")) == 0L, "no connected time before the answer");
        engine.answerCall(ringing, null);
        check(!incoming.micOpenOnAccept && incoming.muted, "answered muted");
        check(((Long) rowOf(ringing).get("durationMs")) == 7000L
                && ((Long) rowOf(ringing).get("startedAtMs")) == 1700000000000L, "times of a running call");
        engine.setCallMicrophoneMuted(ringing, false);
        incoming.micOpenOnAccept = true;
        incoming.state = Call.State.IncomingReceived;

        engine.setIncomingCallTimeout(20);
        check(incomingTimeout == 20, "incoming call timeout");
        for (long invalid : new long[]{0, -1, 1L + Integer.MAX_VALUE}) {
            expectFailure("INVALID_ARGUMENT", () -> engine.setIncomingCallTimeout(invalid));
        }
        check(incomingTimeout == 20, "an invalid timeout changes nothing");
    }

    private void verifyRecordingDirectory(String firstId) throws Exception {
        Path folder = Files.createTempDirectory("linphone-armed-").toRealPath();
        Path wavNamed = Files.createDirectory(folder.resolve("x.wav"));
        try {
            for (String invalid : new String[]{"relative", folder.resolve("missing").toString(),
                    wavNamed.toString(), folder + "\0"}) {
                expectFailure("RECORDING_PATH", () -> engine.setRecordingDirectory(invalid));
            }
            String ringing = idOfState("IncomingReceived");
            engine.answerCall(ringing, null);
            check(!rowOf(ringing).containsKey("recordFilePath"), "nothing is armed without a directory");
            incoming.state = Call.State.IncomingReceived;

            engine.setRecordingDirectory(folder.toString());
            // What SipHost.answerCall, the notification's Answer, calls.
            engine.answerCall(ringing, null);
            String armed = (String) rowOf(ringing).get("recordFilePath");
            check(armed != null && armed.equals(incoming.recordPath)
                    && armed.startsWith(folder + "/call-") && armed.endsWith(".wav"), "armed: " + armed);
            check(!Files.exists(Path.of(armed)), "arming creates no file");
            incoming.state = Call.State.IncomingReceived;
            engine.answerCall(ringing, null);
            check(!armed.equals(rowOf(ringing).get("recordFilePath")), "a new name each time");
            incoming.state = Call.State.IncomingReceived;
            String explicit = folder.resolve("chosen.wav").toString();
            engine.answerCall(ringing, explicit);
            check(explicit.equals(rowOf(ringing).get("recordFilePath")), "an explicit path wins");
            incoming.state = Call.State.IncomingReceived;

            engine.setRecordingDirectory(null);
            incoming.recordPath = null;
            engine.answerCall(ringing, null);
            check(incoming.recordPath == null, "turned off");
            incoming.state = Call.State.IncomingReceived;

            // A directory that is gone when the call is answered does not fail the call.
            Path gone = Files.createDirectory(folder.resolve("gone"));
            engine.setRecordingDirectory(gone.toString());
            Files.delete(gone);
            engine.answerCall(ringing, null);
            check(incoming.state == Call.State.StreamsRunning && incoming.recordPath == null,
                    "answered unarmed");
            incoming.state = Call.State.IncomingReceived;
            engine.setRecordingDirectory(null);
        } finally {
            Files.deleteIfExists(wavNamed);
            Files.deleteIfExists(folder);
        }
    }

    private void verifyEndedCalls(String firstId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        // The call details check reported this call as End and then as Error.
        check(engine.takeEndedCalls().size() == 2, "kept from the earlier check");
        check(engine.takeEndedCalls().isEmpty(), "each call once");

        first.state = Call.State.StreamsRunning;
        first.recordPath = null;
        Path folder = Files.createTempDirectory("linphone-ended-").toRealPath();
        Path file = folder.resolve("ended.wav");
        try {
            first.recordPath = file.toString();
            engine.startRecording(firstId, file.toString());
            engine.stopRecording(firstId);
            first.state = Call.State.End;
            first.error = error(486, Reason.Busy, 0);
            listener.onCallStateChanged(core, first.call, Call.State.End, "");
            List<Map<String, Object>> ended = engine.takeEndedCalls();
            check(ended.equals(List.of(Map.of("id", firstId, "direction", "outgoing",
                    "startedAtMs", 1700000000000L, "durationMs", 7000L, "outcome", "DeclinedElsewhere",
                    "result", Map.of("sipCode", 486, "reason", "Busy"),
                    "recordFilePath", file.toString()))), "ended call: " + ended);
        } finally {
            Files.deleteIfExists(file);
            Files.deleteIfExists(folder);
        }

        for (int i = 0; i < 101; i++) {
            first.duration = i;
            listener.onCallStateChanged(core, first.call, Call.State.Error, "");
        }
        List<Map<String, Object>> last = engine.takeEndedCalls();
        check(last.size() == 100 && ((Long) last.get(0).get("durationMs")) == 1000L,
                "the last hundred, oldest first");
        first.duration = 7;

        @SuppressWarnings("unchecked")
        Set<Long> hidden = (Set<Long>) field("dndCalls").get(engine);
        hidden.add(first.pointer);
        listener.onCallStateChanged(core, first.call, Call.State.End, "");
        check(engine.takeEndedCalls().isEmpty(), "a do-not-disturb call is not kept");
        hidden.clear();
        first.error = null;
        first.state = Call.State.StreamsRunning;
    }

    private String idOfState(String state) {
        for (Map<String, Object> info : engine.getCalls()) {
            if (state.equals(info.get("state"))) return (String) info.get("id");
        }
        throw new AssertionError("No call " + state);
    }

    private Map<String, Object> rowOf(String id) {
        for (Map<String, Object> info : engine.getCalls()) {
            if (id.equals(info.get("id"))) return info;
        }
        throw new AssertionError("No call " + id);
    }

    private Map<?, ?> detailsOf(String id) {
        for (Map<String, Object> info : engine.getCalls()) {
            if (id.equals(info.get("id"))) return (Map<?, ?>) info.get("details");
        }
        throw new AssertionError("No call " + id);
    }

    private static ErrorInfo error(int code, Reason reason, int retryAfter) {
        return proxy(ErrorInfo.class, (o, m, a) -> {
            switch (m.getName()) {
                case "getProtocolCode": return code;
                case "getPhrase": return code == 503 ? "Service Unavailable" : "";
                case "getReason": return reason;
                case "getRetryAfter": return retryAfter;
                default: throw new AssertionError("Unexpected ErrorInfo: " + m);
            }
        });
    }

    private void verifySettings() throws Exception {
        Map<String, String> config = new HashMap<>();
        Method configure = LinphoneSipEngine.class.getDeclaredMethod("configureMedia", Config.class);
        configure.setAccessible(true);
        configure.invoke(null, proxy(Config.class, (o, m, a) -> config.put(a[0] + "/" + a[1], (String) a[2])));
        check("basic".equals(config.get("rtp/jitter_buffer_algorithm"))
                && "local".equals(config.get("misc/conference_type")), "Core configuration");

        for (String capability : new String[]{"callDetails", "callStatistics", "audioCodecs", "natPolicy",
                "microphoneGain", "ringtone", "conferenceMicrophone", "conferenceAudioSummary", "playback",
                "userAgent", "registrationRefresh", "foregroundService"}) {
            check(engine.getManagedCapabilities().contains(capability), capability);
        }
        check(!engine.getManagedCapabilities().contains("ringerDevice"), "a phone picks its ringer");
        expectFailure("UNSUPPORTED", engine::setRingerDevice);

        check(engine.getAudioCodecs().get(0).equals(Map.of("id", "opus/48000/2", "name", "opus",
                "clockRateHz", 48000, "channels", 2, "enabled", true)), "codec row");
        String before = codecOrder();
        for (List<String> invalid : List.of(List.<String>of(), List.of("PCMU/8000/1", "PCMU/8000/1"),
                List.of("PCMU/8000/1", "none/1/1"))) {
            expectFailure("INVALID_ARGUMENT", () -> engine.setAudioCodecs(invalid));
        }
        check(before.equals(codecOrder()), "an invalid list changes nothing");
        engine.setAudioCodecs(List.of("G722/8000/1", "opus/48000/2"));
        check("G722+opus+PCMU-".equals(codecOrder()), "codec order: " + codecOrder());

        engine.setNatPolicy("stun.example.test:3478", true);
        check("ICE=true STUN=true TURN=false UPnP=false stun.example.test:3478".equals(nat), nat);
        engine.setNatPolicy(null, false);
        check("ICE=false STUN=false TURN=false UPnP=false null".equals(nat), nat);
        expectFailure("INVALID_ARGUMENT", () -> engine.setNatPolicy("stun host", true));

        engine.setMicrophoneGain(-1.5);
        check(micGain == -1.5f, "gain");
        for (double invalid : new double[]{Double.NaN, Double.POSITIVE_INFINITY, 1e300}) {
            expectFailure("INVALID_ARGUMENT", () -> engine.setMicrophoneGain(invalid));
        }

        engine.setUserAgent("LabPhone", "1.0+2");
        check("LabPhone/1.0+2".equals(userAgent), "user agent");
        for (String invalid : new String[]{"", "a b", "a\r\nX: 1", "a\u00a0b", "\u0000"}) {
            expectFailure("INVALID_ARGUMENT", () -> engine.setUserAgent("LabPhone", invalid));
            expectFailure("INVALID_ARGUMENT", () -> engine.setUserAgent(invalid, "1"));
        }
        check("LabPhone/1.0+2".equals(userAgent), "an invalid user agent changes nothing");
    }

    private String codecOrder() {
        StringBuilder order = new StringBuilder();
        for (Map<String, Object> codec : engine.getAudioCodecs()) {
            order.append(codec.get("name")).append(Boolean.TRUE.equals(codec.get("enabled")) ? '+' : '-');
        }
        return order.toString();
    }

    private void verifyRingtoneAndPlayback() throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        Path folder = Files.createTempDirectory("linphone-play-");
        Path file = folder.resolve("a.WAV");
        try {
            writeWav(file.toString());
            String path = file.toString();
            for (String invalid : new String[]{"a.WAV", "wav", folder.toString(), path + ".wav"}) {
                expectFailure("INVALID_RINGTONE", () -> engine.setRingtone(invalid));
                expectFailure("PLAYBACK_FILE_ERROR", () -> engine.startPlayback(invalid, 0, null));
            }
            engine.setDoNotDisturb(true);
            engine.setRingtone(path);
            engine.setRingtone(path);
            check(path.equals(ring) && ringingDisabled, "a ringtone does not end do-not-disturb");
            engine.setDoNotDisturb(false);
            check(path.equals(ring) && !ringingDisabled, "the newest ringtone rings again");
            engine.setRingtone(null);
            check(ring == null, "system ringtone again");

            expectFailure("CALL_ACTIVE", () -> engine.startPlayback(path, 0, null));
            check(lastPlayer == null, "no player during a call");
            Call.State[] states = {first.state, second.state, incoming.state, third.state};
            for (FakeCall call : new FakeCall[]{first, second, incoming, third}) call.state = Call.State.End;
            expectFailure("INVALID_ARGUMENT", () -> engine.startPlayback(path, 50, 50L));
            expectFailure("INVALID_ARGUMENT", () -> engine.startPlayback(path, -1, null));
            expectFailure("INVALID_ARGUMENT", () -> engine.startPlayback(path, 1000, null));
            check(lastPlayer.closed && !engine.isPlaybackActive(), "a refused player is closed");

            engine.startPlayback(path, 130, 500L);
            FakePlayer playing = lastPlayer;
            check(playing.position == 120 && playing.started && engine.isPlaybackActive(), "whole samples");
            expectFailure("INVALID_ARGUMENT", () -> engine.startPlayback(path, 5000, null));
            check(engine.isPlaybackActive() && !playing.closed, "a refused start keeps the current file");
            playing.position = 490;
            check(worker.runDelayed() == 1 && engine.isPlaybackActive(), "not yet at the end");
            playing.position = 500;
            check(worker.runDelayed() == 1 && !engine.isPlaybackActive() && playing.closed, "stops at the end");

            engine.startPlayback(path, 0, 99999L);
            playing = lastPlayer;
            check(worker.runDelayed() == 0, "the file ends first");
            PlayerListener oldListener = playing.listener;
            engine.startPlayback(path, 0, null);
            check(playing.closed && playing.listener == null && lastPlayer != playing, "a second start replaces");
            oldListener.onEofReached(playing.player);
            worker.runPosted();
            check(engine.isPlaybackActive(), "a late end of the old file is ignored");
            lastPlayer.listener.onEofReached(lastPlayer.player);
            check(!lastPlayer.closed, "never closed inside its own callback");
            worker.runPosted();
            check(lastPlayer.closed && !engine.isPlaybackActive(), "end of the file");
            engine.stopPlayback();

            startFakePlayback(file);
            engine.setDoNotDisturb(true);
            listener.onCallCreated(core, incoming.call);
            check(engine.isPlaybackActive(), "a do-not-disturb call is not noticed");
            listener.onCallCreated(core, first.call);
            check(!engine.isPlaybackActive(), "an outgoing call stops playback");
            engine.setDoNotDisturb(false);
            startFakePlayback(file);
            listener.onCallCreated(core, incoming.call);
            check(!engine.isPlaybackActive(), "an incoming call stops playback");

            first.state = states[0];
            second.state = states[1];
            incoming.state = states[2];
            third.state = states[3];
        } finally {
            Files.deleteIfExists(file);
            Files.deleteIfExists(folder);
        }
    }

    /** Starts below the file and call checks, which other cases cover. */
    private void startFakePlayback(Path file) throws ReflectiveOperationException {
        ((ManagedPlayback) field("playback").get(engine)).start(core, file.toString(), 0, null);
    }

    private String lastEvent() {
        return events.get(events.size() - 1);
    }

    private void terminated(CoreListenerStub listener) {
        mixerState = Conference.State.Terminated;
        listener.onConferenceStateChanged(core, mixer, Conference.State.Terminated);
    }

    private Map<String, Object> lastSnapshot() {
        return snapshots.get(snapshots.size() - 1);
    }

    private void checkSnapshot(String id, boolean expectedJoined, String... callIds) {
        Map<String, Object> snapshot = engine.getConference();
        check(snapshot != null && id.equals(snapshot.get("id")) && "Created".equals(snapshot.get("state"))
                && Boolean.valueOf(expectedJoined).equals(snapshot.get("joined"))
                && List.of(callIds).equals(snapshot.get("callIds")), "conference snapshot: " + snapshot);
    }

    private static Address address(String peer) {
        return proxy(Address.class, (o, m, a) -> {
            switch (m.getName()) {
                case "toString": return peer;
                case "weakEqual": return peer.equals(a[0].toString());
                default: throw new AssertionError("Unexpected Address: " + m);
            }
        });
    }

    private void checkMixerEcho() {
        check(echoFilter.equals(webRtcAvailable ? "MSWebRTCAEC" : "MSSpeexEC"), "canceller while joining");
    }

    private Object conference(Object o, Method m, Object[] a) throws IOException {
        switch (m.getName()) {
            case "getNativePointer": return 101L;
            case "getState":
                check("MSSpeexEC".equals(echoFilter), "Speex is selected outside mixer joins");
                return mixerState;
            case "isIn": return joined;
            case "getMicrophoneMuted": return mixerMuted;
            case "getInputVolume": return mixerInputVolume;
            case "setMicrophoneMuted":
                // Liblinphone also mutes every leg.
                mixerMuted = (Boolean) a[0];
                for (FakeCall leg : legs()) leg.muted = mixerMuted;
                return null;
            case "getInputAudioDevice": return joined ? device(AudioDevice.Type.Microphone) : null;
            case "getOutputAudioDevice": return joined ? device(AudioDevice.Type.Speaker) : null;
            case "enter":
                checkMixerEcho();
                enters++;
                if (refuseEnter) return -1;
                if (!ignoreEnter) joined = true;
                return 0;
            case "leave": leaves++; joined = false; return 0;
            case "startRecording":
                if (mixerStartFails) return -1;
                mixerPath = (String) a[0];
                return 0;
            case "isRecording": return mixerPath != null;
            case "stopRecording":
                mixerStops++;
                if (mixerWritesAudio) writeWav(mixerPath);
                mixerPath = null;
                return 0;
            case "getParticipantCount": return members.size();
            case "addParticipant":
                checkMixerEcho();
                adds++;
                if (rejectedAdd == a[0]) return -1;
                members.add((Call) a[0]);
                // Liblinphone joins the local user for a running leg, not a held one.
                if (((Call) a[0]).getState() == Call.State.StreamsRunning) joined = true;
                return 0;
            case "removeParticipant":
                // Liblinphone 5.5.49 returns 0 or 1 here; only membership tells the outcome.
                if (!stuck.contains(a[0]) && members.remove(a[0]) && members.isEmpty()) {
                    mixerState = Conference.State.TerminationPending;
                    joined = false;
                }
                return removeResult;
            case "terminate":
                terminating++;
                members.clear();
                joined = false;
                mixerState = Conference.State.TerminationPending;
                return 0;
            default: throw new AssertionError("Unexpected Conference: " + m);
        }
    }

    private Object core(Object o, Method m, Object[] a) {
        switch (m.getName()) {
            case "getNativePointer": return 1L;
            case "getCalls": return new Call[]{first.call, second.call, incoming.call, third.call};
            case "getCurrentCall": return currentCall;
            case "getDefaultAccount": return account;
            case "isEchoCancellationEnabled": return true;
            case "isMediaFilterSupported":
                return webRtcAvailable && "MSWebRTCAEC".equals(a[0]) || filters.contains(a[0]);
            case "setEchoCancellerFilterName": echoFilter = (String) a[0]; return null;
            case "createConferenceParams": return conferenceParams;
            case "createCallParams": return fakeOf((Call) a[0]).params;
            case "setIncTimeout": incomingTimeout = (Integer) a[0]; return null;
            case "createConferenceWithParams":
                created++;
                members.clear();
                joined = false;
                mixerMuted = false;
                mixerState = Conference.State.Created;
                return mixer;
            case "isMicEnabled": return micEnabled;
            case "setMicEnabled":
                micEnabled = (Boolean) a[0];
                for (FakeCall leg : legs()) leg.muted = mixerMuted;
                return null;
            case "setMicGainDb": micGain = (Float) a[0]; return null;
            case "getPlaybackGainDb": return applied.getOrDefault("setPlaybackGainDb", 0f);
            case "soundResourcesLocked": return soundLocked;
            case "getRing": return ring;
            case "setRing": ring = (String) a[0]; return null;
            case "setUserAgent": userAgent = a[0] + "/" + a[1]; return null;
            case "createNatPolicy":
                natSettings.clear();
                return natPolicy(natSettings);
            case "getAuthInfoList": return coreCredentials.toArray(new AuthInfo[0]);
            case "addAuthInfo": coreCredentials.add((AuthInfo) a[0]); return null;
            case "removeAuthInfo": coreCredentials.remove(a[0]); return null;
            case "isMediaEncryptionSupported": return encryptionSupported;
            case "setMediaEncryption": applied.put(m.getName(), a[0]); return 0;
            case "setMediaEncryptionMandatory":
            case "setEchoCancellationEnabled":
            case "setNoiseSuppressionEnabled":
            case "setAgcEnabled":
            case "setUseRfc2833ForDtmf":
            case "setUseInfoForDtmf":
            case "verifyServerCertificates":
            case "verifyServerCn":
            case "setPlaybackGainDb":
            case "setInputAudioDevice":
            case "setOutputAudioDevice":
            case "setDefaultInputAudioDevice":
            case "setDefaultOutputAudioDevice": applied.put(m.getName(), a[0]); return null;
            case "getRootCa": return rootCa;
            case "setRootCa": rootCa = (String) a[0]; return null;
            case "setNatPolicy": nat = a[0].toString(); return null;
            case "getAudioPayloadTypes": return codecs.toArray(new PayloadType[0]);
            case "setAudioPayloadTypes": {
                List<PayloadType> rest = new ArrayList<>(codecs);
                List<PayloadType> chosen = Arrays.asList((PayloadType[]) a[0]);
                rest.removeAll(chosen);
                codecs.clear();
                codecs.addAll(chosen);
                codecs.addAll(rest);
                return null;
            }
            case "getDefaultOutputAudioDevice": return device(AudioDevice.Type.Speaker);
            case "getExtendedAudioDevices": return new AudioDevice[]{device(AudioDevice.Type.Speaker)};
            case "createLocalPlayer":
                check("dev-Speaker".equals(a[0]), "playback uses the selected speaker");
                lastPlayer = new FakePlayer();
                return lastPlayer.player;
            case "removeListener": coreListening = false; return null;
            case "getGlobalState": return coreStopped ? GlobalState.Off : GlobalState.On;
            case "stop":
                check(logListening, "the log listener outlives the media threads");
                coreStopped = true;
                return null;
            case "disableCallRinging": ringingDisabled = (Boolean) a[0]; return null;
            default: throw new AssertionError("Unexpected Core: " + m);
        }
    }

    private FakeCall fakeOf(Call call) {
        for (FakeCall fake : new FakeCall[]{first, second, incoming, third}) {
            if (fake.call == call) return fake;
        }
        throw new AssertionError("Unknown call");
    }

    private List<FakeCall> legs() {
        List<FakeCall> legs = new ArrayList<>();
        for (FakeCall call : new FakeCall[]{first, second, incoming, third}) {
            if (members.contains(call.call)) legs.add(call);
        }
        return legs;
    }

    private static NatPolicy natPolicy(Map<String, Object> set) {
        return proxy(NatPolicy.class, (o, m, a) -> {
            if ("toString".equals(m.getName())) {
                return "ICE=" + set.get("setIceEnabled") + " STUN=" + set.get("setStunEnabled")
                        + " TURN=" + set.get("setTurnEnabled") + " UPnP=" + set.get("setUpnpEnabled")
                        + " " + set.get("setStunServer");
            }
            if (!m.getName().startsWith("set")) throw new AssertionError("Unexpected NatPolicy: " + m);
            set.put(m.getName(), a[0]);
            return null;
        });
    }

    private static PayloadType codec(String name, int rate, int channels, boolean initial) {
        boolean[] enabled = {initial};
        return proxy(PayloadType.class, (o, m, a) -> {
            switch (m.getName()) {
                case "getMimeType": return name;
                case "getClockRate": return rate;
                case "getChannels": return channels;
                case "enabled": return enabled[0];
                case "enable": enabled[0] = (Boolean) a[0]; return 0;
                case "equals": return o == a[0];
                case "hashCode": return name.hashCode();
                default: throw new AssertionError("Unexpected PayloadType: " + m);
            }
        });
    }

    private static final class FakePlayer {
        PlayerListener listener;
        boolean started;
        boolean closed;
        int position;
        final Player player = proxy(Player.class, (o, m, a) -> {
            switch (m.getName()) {
                case "open": return 0;
                case "getDuration": return 1000;
                case "getCurrentPosition": return position;
                case "seek": position = (Integer) a[0]; return 0;
                case "start": started = true; return 0;
                case "close": closed = true; return null;
                case "addListener": listener = (PlayerListener) a[0]; return null;
                case "removeListener":
                    check(listener == a[0], "the added listener");
                    listener = null;
                    return null;
                default: throw new AssertionError("Unexpected Player: " + m);
            }
        });
    }

    private static PayloadType payload(String codec) {
        return codec == null ? null : proxy(PayloadType.class, (o, m, a) -> {
            switch (m.getName()) {
                case "getMimeType": return codec;
                case "getClockRate": return 48000;
                default: throw new AssertionError("Unexpected PayloadType: " + m);
            }
        });
    }

    private final class FakeCall {
        final long pointer;
        Call.State state;
        Reason reason;
        char lastTone;
        String recordPath;
        Address remote;
        boolean recording;
        String codec;
        CallStats stats;
        boolean muted;
        MediaDirection remoteDirection;
        Call.State transfer = Call.State.Idle;
        ErrorInfo error;
        boolean micOpenOnAccept = true;
        int duration = 7;
        float playVolume = -120f;
        float recordVolume = -120f;
        float quality = -1f;
        MediaEncryption encryption;
        boolean speakerMuted;
        int speakerMutes;
        String deviceChanges = "";
        final Map<String, String> headers = new HashMap<>();
        final CallParams params = proxy(CallParams.class, (o, m, a) -> {
            if ("getRecordFile".equals(m.getName())) return recordPath;
            if ("isRecording".equals(m.getName())) return recording;
            if ("getUsedAudioPayloadType".equals(m.getName())) return payload(codec);
            if ("isAudioEnabled".equals(m.getName())) return true;
            if ("getAudioDirection".equals(m.getName())) return remoteDirection;
            if ("getAccount".equals(m.getName())) return null;
            if ("getMediaEncryption".equals(m.getName())) return encryption;
            if ("getCustomHeader".equals(m.getName())) return headers.get((String) a[0]);
            if ("setRecordFile".equals(m.getName())) { recordPath = (String) a[0]; return null; }
            if ("setAudioEnabled".equals(m.getName()) || "setVideoEnabled".equals(m.getName())) return null;
            if ("setMicEnabled".equals(m.getName())) { micOpenOnAccept = (Boolean) a[0]; return null; }
            throw new AssertionError("Unexpected CallParams: " + m);
        });
        final Call call = proxy(Call.class, (o, m, a) -> invoke(o, m, a));

        FakeCall(long pointer, Call.State state) { this.pointer = pointer; this.state = state; }

        private Object invoke(Object o, Method m, Object[] a) throws IOException {
            switch (m.getName()) {
                case "equals": return o == a[0];
                case "getNativePointer": return pointer;
                case "getState": return state;
                case "getDir": return pointer == 33L ? Call.Dir.Incoming : Call.Dir.Outgoing;
                case "getRemoteAddress": return remote;
                case "getConference": return members.contains(call) ? mixer : null;
                case "getAudioStats": return stats;
                case "getDuration": return duration;
                case "acceptWithParams": state = Call.State.StreamsRunning; return 0;
                case "getMicrophoneMuted": return muted;
                case "setMicrophoneMuted": muted = (Boolean) a[0]; return null;
                case "getRemoteParams": return remoteDirection == null && headers.isEmpty() ? null : params;
                case "getPlayVolume": return playVolume;
                case "getRecordVolume": return recordVolume;
                case "getCurrentQuality": return quality;
                case "getSpeakerMuted": return speakerMuted;
                case "setSpeakerMuted": speakerMuted = (Boolean) a[0]; speakerMutes++; return null;
                case "setInputAudioDevice":
                    deviceChanges += "in=" + ((AudioDevice) a[0]).getId() + ";";
                    return null;
                case "setOutputAudioDevice":
                    deviceChanges += "out=" + ((AudioDevice) a[0]).getId() + ";";
                    return null;
                case "getTransferState": return transfer;
                case "getErrorInfo": return error;
                case "getCallLog": return proxy(CallLog.class, (p, method, args) -> {
                    if ("getStatus".equals(method.getName())) return Call.Status.DeclinedElsewhere;
                    if ("getStartDate".equals(method.getName())) return 1700000000L;
                    if ("getDuration".equals(method.getName())) return duration;
                    throw new AssertionError("Unexpected CallLog: " + method);
                });
                case "getInputAudioDevice": return device(AudioDevice.Type.Microphone);
                case "getOutputAudioDevice": return device(AudioDevice.Type.Speaker);
                case "getCurrentParams":
                case "getParams": return params;
                case "pause": state = Call.State.Paused; return 0;
                case "resume": state = Call.State.StreamsRunning; return 0;
                case "sendDtmf": lastTone = (Character) a[0]; return 0;
                case "terminate": state = Call.State.End; return 0;
                case "decline": reason = (Reason) a[0]; state = Call.State.End; return 0;
                case "startRecording": recording = true; return null;
                case "stopRecording":
                    recording = false;
                    writeWav(recordPath);
                    return null;
                default: throw new AssertionError("Unexpected Call: " + m);
            }
        }
    }

    /** Several accounts on an engine of their own, with a Core that keeps them. */
    private static final class Accounts {
        private final List<String> events = new ArrayList<>();
        private final Map<String, Object> results = new HashMap<>();
        private final Handler worker = new Handler();
        private final LinphoneSipEngine engine = new LinphoneSipEngine(null, worker,
                (kind, state, id, uri, name, conference, details, accountId) -> {
                    events.add(kind + ":" + state + ":" + accountId);
                    if (details != null) results.put(accountId, details);
                });
        private final List<FakeAccount> added = new ArrayList<>();
        private final List<FakeAccount> removed = new ArrayList<>();
        private final List<AuthInfo> credentials = new ArrayList<>();
        private final List<Call> calls = new ArrayList<>();
        private Account defaultAccount;
        private final List<String> routes = new ArrayList<>();
        private final List<String> servers = new ArrayList<>();
        private final List<Object> expiries = new ArrayList<>();
        private final List<String> displayNames = new ArrayList<>();
        private boolean rejectAccount;
        private boolean reportWhileAdding;
        private boolean reportNoneOnRemove;
        private int clearedAll;
        private long pointers = 100L;
        private Account dialedFrom;
        private final List<Object> outboundProxy = new ArrayList<>();
        private CoreListenerStub listener;
        private final Core core = proxy(Core.class, this::core);

        private final class FakeAccount {
            final long pointer = pointers++;
            final Address identity;
            RegistrationState state = RegistrationState.None;
            ErrorInfo error;
            int refreshes;
            final Map<String, String> headers = new HashMap<>();
            final Account account = proxy(Account.class, (o, m, a) -> {
                switch (m.getName()) {
                    case "equals": return o == a[0];
                    case "getNativePointer": return pointer;
                    case "getState": return state;
                    case "getErrorInfo": return error;
                    case "refreshRegister": refreshes++; return null;
                    case "addCustomHeader": headers.put((String) a[0], (String) a[1]); return null;
                    default: throw new AssertionError("Unexpected Account: " + m);
                }
            });

            FakeAccount(Address identity) { this.identity = identity; }
        }

        void verify() throws Exception {
            field("core").set(engine, core);
            field("sdk").set(engine, new LinphoneSipEngine.Sdk() {
                @Override public Address address(String uri) { return sipAddress(uri); }
                @Override public AuthInfo credential(String username, String userId, String password,
                                                     String realm, String domain) {
                    return credentialOf(username, realm, domain);
                }
            });
            listener = (CoreListenerStub) field("nativeListener").get(engine);
            check(engine.getManagedCapabilities().contains("multipleAccounts"), "capability");
            expectFailure("NOT_REGISTERED", () -> engine.refreshRegistration(null));
            expectFailure("NOT_REGISTERED", () -> engine.dialCall("sip:bob@example.test", null, null));

            String first = add("sip:alice@a.example.test", "alice");
            check(events.isEmpty(), "nothing to report before the SDK has a state");
            check(engine.getAccounts().equals(List.of(Map.of("id", first,
                    "identity", "sip:alice@a.example.test", "state", "None"))), "account row");
            check(defaultAccount == added.get(0).account, "the first account is the default");
            check(outboundProxy.equals(List.of(true)), "addAccount routes every call through its registrar");

            // A rejected account leaves no account, credential or event.
            rejectAccount = true;
            expectFailure("SDK_REJECTED", () -> add("sip:carol@a.example.test", "carol"));
            rejectAccount = false;
            check(engine.getAccounts().size() == 1 && events.isEmpty()
                    && credentials.toString().equals("[alice@a.example.test]"), "rollback");

            // The same username on another server, with a synchronous state callback.
            reportWhileAdding = true;
            engine.register("sip:alice@b.example.test", "sip:b.example.test", "alice", "secret", "tls",
                    null, null);
            reportWhileAdding = false;
            String second = (String) engine.getAccounts().get(1).get("id");
            check(!first.equals(second) && events.equals(List.of("registration:Progress:" + second)),
                    "one event per accepted account: " + events);
            check(credentials.toString().equals("[alice@a.example.test, alice@b.example.test]"),
                    "a credential per account");
            check(defaultAccount == added.get(0).account, "a second account leaves the default");
            expectFailure("ACCOUNT_EXISTS", () -> add("sip:alice@A.example.test", "other"));
            expectFailure("ACCOUNT_EXISTS", () -> add("sip:alice@b.example.test", "alice"));
            expectFailure("ACCOUNT_EXISTS", () -> engine.register(
                    "sip:dan@example.test", "sip:example.test", "dan", "secret", "tls", null, null));

            FakeAccount a = added.get(0);
            FakeAccount b = added.get(added.size() - 1);
            a.state = RegistrationState.Failed;
            a.error = error(503, Reason.ServerTimeout, 0);
            listener.onAccountRegistrationStateChanged(core, a.account, RegistrationState.Failed, "private");
            check(lastEvent().equals("registration:Failed:" + first) && results.get(first)
                    .equals(Map.of("sipCode", 503, "reason", "ServerTimeout", "message", "Service Unavailable")),
                    "registration result");
            check(engine.getAccounts().get(0).containsKey("result"), "result in the account row");
            engine.refreshRegistration(null);
            engine.refreshRegistration(first);
            check(a.refreshes == 2 && b.refreshes == 1, "refresh all or one");
            expectFailure("NOT_FOUND", () -> engine.refreshRegistration("account-0"));

            expectFailure("ACCOUNT_REQUIRED", () -> engine.dialCall("sip:bob@example.test", null, null));
            expectFailure("ACCOUNT_REQUIRED", () -> engine.dial("sip:bob@example.test"));
            expectFailure("NOT_FOUND", () -> engine.dialCall("sip:bob@example.test", null, "account-0"));
            expectFailure("NOT_REGISTERED", () -> engine.dialCall("sip:bob@example.test", null, first));
            a.state = RegistrationState.Ok;
            b.state = RegistrationState.Ok;
            String outgoing = engine.dialCall("sip:bob@example.test", null, first);
            check(dialedFrom == a.account, "the call uses the chosen account");
            check(first.equals(engine.getCalls().get(0).get("accountId")), "call snapshot account");

            // An incoming call reports the account that the SDK matched.
            Call incoming = call(55L, b.account);
            calls.add(incoming);
            check(second.equals(engine.getCalls().get(1).get("accountId")), "incoming account");
            listener.onCallStateChanged(core, incoming, Call.State.IncomingReceived, "");
            check(lastEvent().equals("call:IncomingReceived:" + second), "call event account: " + lastEvent());
            calls.add(call(66L, null));
            check(!engine.getCalls().get(2).containsKey("accountId"), "unknown account");
            calls.remove(2);
            expectFailure("ACCOUNT_IN_USE", () -> engine.removeAccount(first));
            expectFailure("ACCOUNT_IN_USE", () -> engine.removeAccount(second));
            expectFailure("CALL_ACTIVE", engine::unregister);
            calls.remove(incoming);

            // A call of another account does not block unregister.
            engine.unregister();
            check(ids().equals(List.of(first, second)) && removed.equals(List.of(b)), "unregister removes its own");
            check(credentials.size() == 2, "the credential stays for the unregister challenge");
            expectFailure("UNREGISTER_PENDING", () -> engine.register(
                    "sip:dan@example.test", "sip:example.test", "dan", "secret", "tls", null, null));
            expectFailure("UNREGISTER_PENDING", () -> add("sip:alice@b.example.test", "alice"));
            engine.removeAccount(second);
            check(removed.equals(List.of(b)), "removing it again does nothing");
            expectFailure("NOT_REGISTERED", () -> engine.dialCall("sip:bob@example.test", null, second));
            expectFailure("NOT_REGISTERED", () -> engine.refreshRegistration(second));
            events.clear();
            engine.replayState((kind, state, id, uri, name, conference, details, accountId) ->
                    events.add(kind + ":" + state + ":" + accountId));
            check(events.equals(List.of("registration:Ok:" + first, "registration:Ok:" + second,
                    "call:StreamsRunning:" + first)), "replay per account: " + events);
            events.clear();
            listener.onAccountRegistrationStateChanged(core, b.account, RegistrationState.Cleared, "");
            worker.runPosted();
            check(events.equals(List.of("registration:Cleared:" + second, "registration:None:" + second)),
                    "cleared keeps the account ID: " + events);
            check(credentials.toString().equals("[alice@a.example.test]") && clearedAll == 0,
                    "only its credential is removed");
            check(worker.runDelayed() == 0, "the timeout is cancelled");
            expectFailure("NOT_FOUND", () -> engine.dialCall("sip:bob@example.test", null, second));

            // Removing the default leaves a default; the timeout ends an unanswered unregister.
            String third = add("sip:erin@a.example.test", "alice");
            calls.clear();
            engine.removeAccount(first);
            check(defaultAccount == added.get(added.size() - 1).account, "a new default");
            events.clear();
            check(worker.runDelayed() == 1 && events.equals(List.of("registration:Failed:" + first)), "timeout");
            check(credentials.toString().equals("[erin@a.example.test]"), "the other credential stays");
            engine.removeAccount(third);
            worker.runPosted();
            check(clearedAll == 1 && credentials.isEmpty() && engine.getAccounts().isEmpty(), "all gone");
            check(outgoing != null && defaultAccount == null, "no default without accounts");

            verifyRemoval();
            verifyUnregisterWithUnknownCall();
            verifyAccountOptions();
            verifyRouting();

            String fourth = add("sip:alice@a.example.test", "alice");
            String fifth = add("sip:alice@b.example.test", "alice");
            events.clear();
            engine.shutdown();
            check(events.equals(List.of("registration:None:" + fourth, "registration:None:" + fifth,
                    "call:Idle:null")), "shutdown: " + events);
            check(engine.getAccounts().isEmpty(), "shutdown forgets the accounts");
        }

        private void verifyAccountOptions() {
            for (long invalid : new long[]{0, -5, 1L + Integer.MAX_VALUE}) {
                expectFailure("INVALID_ARGUMENT", () -> engine.addAccount("sip:max@a.example.test",
                        "sip:a.example.test", "max", "secret", "tls", null, invalid));
            }
            check(engine.getAccounts().isEmpty() && expiries.isEmpty() && displayNames.isEmpty(),
                    "nothing set without options");
            engine.register("sip:max@a.example.test", "sip:a.example.test", "max", "secret", "tls",
                    "  M\u00e4x \"M\" ", 120L);
            check(displayNames.equals(List.of("M\u00e4x \"M\"")) && expiries.equals(List.of(120)),
                    "trimmed name and expiry: " + displayNames + expiries);
            check("sip:max@a.example.test".equals(engine.getAccounts().get(0).get("identity")),
                    "identity without the name");
            engine.unregister();
            worker.runPosted();
            worker.runDelayed();
            String plain = engine.addAccount("sip:max@a.example.test", "sip:a.example.test", "max",
                    "secret", "tls", "   ", null);
            check(displayNames.size() == 1 && expiries.size() == 1, "blank means none");
            engine.removeAccount(plain);
            worker.runPosted();
            worker.runDelayed();
            check(engine.getAccounts().isEmpty(), "removed");
        }

        // Run on an engine that already has accounts.
        private void verifyRouting() {
            routes.clear();
            String plain = engine.addAccount("sip:route@a.example.test", "sip:a.example.test", "route",
                    "secret", "tls", null, null, null, null);
            check(routes.isEmpty() && added.get(added.size() - 1).headers.isEmpty(), "no routing by itself");
            String routed = engine.addAccount("sip:proxy@a.example.test", "sip:a.example.test", "proxy",
                    "secret", "tls", null, null, "sip:edge.example.test;transport=tls",
                    Map.of("X-Lab", "one"));
            check(routes.equals(List.of("sip:edge.example.test;transport=tls"))
                    && added.get(added.size() - 1).headers.equals(Map.of("X-Lab", "one")),
                    "outbound proxy and headers: " + routes);
            check(servers.get(servers.size() - 1).equals("sip:edge.example.test;transport=tls"),
                    "REGISTER goes to the proxy: " + servers);
            int accounts = added.size();
            for (Map<String, String> refused : List.of(Map.of("From", "x"), Map.of("call-id", "x"),
                    Map.of("m", "x"), Map.of("Authorization", "x"), Map.of("X Lab", "x"),
                    Map.of("X-Lab", "a\r\nTo: b"), Map.of("X-Lab", "a\u0000"))) {
                expectFailure("INVALID_ARGUMENT", () -> engine.addAccount("sip:no@a.example.test",
                        "sip:a.example.test", "no", "secret", "tls", null, null, null, refused));
                expectFailure("INVALID_ARGUMENT",
                        () -> engine.dialCall("sip:bob@example.test", null, routed, refused));
            }
            for (String refused : new String[]{"edge.example.test", "sip:edge example", "<sip:edge>"}) {
                expectFailure("INVALID_ARGUMENT", () -> engine.addAccount("sip:no@a.example.test",
                        "sip:a.example.test", "no", "secret", "tls", null, null, refused, null));
            }
            // Neither transport mismatch may send a request unencrypted or fail to.
            expectFailure("INVALID_ARGUMENT", () -> engine.addAccount("sip:no@a.example.test",
                    "sip:a.example.test", "no", "secret", "tls", null, null,
                    "sip:edge.example.test;transport=udp", null));
            expectFailure("INVALID_ARGUMENT", () -> engine.addAccount("sip:no@a.example.test",
                    "sip:a.example.test", "no", "secret", "udp", null, null,
                    "sips:edge.example.test", null));
            check(added.size() == accounts, "a refused account is not added");
            // The TURN password must outlive the last account.
            engine.setTurnNatPolicy(null, true, "turn.example.test", 3478, "route", "secret", "udp");
            int cleared = clearedAll;
            engine.removeAccount(plain);
            engine.removeAccount(routed);
            worker.runPosted();
            worker.runDelayed();
            check(engine.getAccounts().isEmpty() && clearedAll == cleared
                    && credentials.toString().equals("[route@null]"), "TURN credential kept: " + credentials);
            engine.setNatPolicy(null, false);
            check(credentials.isEmpty(), "and removed with its policy");
        }

        private void verifyRemoval() {
            String kept = add("sip:frank@a.example.test", "frank");
            String going = add("sip:grace@a.example.test", "grace");
            String last = add("sip:heidi@a.example.test", "heidi");
            FakeAccount keptAccount = added.get(added.size() - 3);
            FakeAccount goingAccount = added.get(added.size() - 2);
            FakeAccount lastAccount = added.get(added.size() - 1);
            keptAccount.state = RegistrationState.Ok;
            // Its first REGISTER is unanswered: the SDK unregisters after the answer.
            goingAccount.state = RegistrationState.Progress;
            engine.removeAccount(going);
            check(ids().equals(List.of(kept, going, last)), "listed in its place until it is gone");
            int removals = removed.size();
            engine.removeAccount(going);
            check(removed.size() == removals, "removed once");
            expectFailure("NOT_REGISTERED", () -> engine.dialCall("sip:bob@example.test", null, going));
            expectFailure("NOT_REGISTERED", () -> engine.refreshRegistration(going));
            events.clear();
            engine.replayState((kind, state, id, uri, name, conference, details, accountId) ->
                    events.add(kind + ":" + state + ":" + accountId));
            check(events.equals(List.of("registration:Ok:" + kept, "registration:Progress:" + going,
                    "registration:None:" + last, "call:Idle:null")), "replay while removing: " + events);
            engine.removeAccount(last);
            worker.runPosted();
            expectFailure("NOT_FOUND", () -> engine.removeAccount(last));
            // It is no choice: the only other account is used.
            engine.dialCall("sip:bob@example.test", null, null);
            check(dialedFrom == keptAccount.account, "the account being removed is ignored");
            calls.clear();

            events.clear();
            goingAccount.state = RegistrationState.Ok;
            listener.onAccountRegistrationStateChanged(core, goingAccount.account, RegistrationState.Ok, "");
            goingAccount.state = RegistrationState.Cleared;
            listener.onAccountRegistrationStateChanged(core, goingAccount.account, RegistrationState.Cleared, "");
            listener.onAccountRegistrationStateChanged(core, goingAccount.account, RegistrationState.None, "");
            check(ids().equals(List.of(kept)), "gone with its last event");
            worker.runPosted();
            check(worker.runDelayed() == 0 && events.equals(List.of("registration:Ok:" + going,
                    "registration:Cleared:" + going)), "one last event: " + events);

            // The SDK clears a failed account with None while it removes it.
            String failed = add("sip:ivan@a.example.test", "ivan");
            FakeAccount failedAccount = added.get(added.size() - 1);
            failedAccount.state = RegistrationState.Failed;
            reportNoneOnRemove = true;
            events.clear();
            engine.removeAccount(failed);
            reportNoneOnRemove = false;
            worker.runPosted();
            check(worker.runDelayed() == 0 && events.equals(List.of("registration:None:" + failed)),
                    "one None: " + events);

            // Never sent: nothing to wait for, and one None.
            String unsent = add("sip:judy@a.example.test", "judy");
            events.clear();
            engine.removeAccount(unsent);
            worker.runPosted();
            check(events.equals(List.of("registration:None:" + unsent)), "never registered: " + events);
            check(lastAccount.state == RegistrationState.None, "untouched");
            engine.removeAccount(kept);
            worker.runDelayed();
            check(engine.getAccounts().isEmpty() && credentials.isEmpty(), "removed");
        }

        private void verifyUnregisterWithUnknownCall() {
            engine.register("sip:ken@a.example.test", "sip:a.example.test", "ken", "secret", "tls",
                    null, null);
            String own = ids().get(0);
            String other = add("sip:liz@a.example.test", "liz");
            calls.add(call(66L, null));
            expectFailure("CALL_ACTIVE", engine::unregister);
            engine.removeAccount(other);
            worker.runPosted();
            calls.clear();
            engine.removeAccount(own);
            worker.runPosted();
            check(engine.getAccounts().isEmpty(), "removed");
        }

        private List<String> ids() {
            List<String> ids = new ArrayList<>();
            for (Map<String, Object> item : engine.getAccounts()) ids.add((String) item.get("id"));
            return ids;
        }

        private String add(String identity, String username) {
            return engine.addAccount(identity, "sip:registrar.example.test", username, "secret", "tcp",
                    null, null);
        }

        private String lastEvent() {
            return events.get(events.size() - 1);
        }

        private Address sipAddress(String uri) {
            String[] parts = uri.substring(uri.indexOf(':') + 1).split("@");
            TransportType[] set = new TransportType[1];
            return proxy(Address.class, (o, m, a) -> {
                switch (m.getName()) {
                    case "getUsername": return parts.length == 2 ? parts[0] : null;
                    case "getDomain": return parts[parts.length - 1];
                    case "setTransport": set[0] = (TransportType) a[0]; return 0;
                    case "getTransport":
                        return set[0] != null ? set[0]
                                : uri.contains(";transport=tls") ? TransportType.Tls : TransportType.Udp;
                    case "clone": return o;
                    case "setPassword": return 0;
                    case "asStringUriOnly": return uri;
                    case "getDisplayName": return null;
                    case "setDisplayName": displayNames.add((String) a[0]); return 0;
                    default: throw new AssertionError("Unexpected Address: " + m);
                }
            });
        }

        private Call call(long pointer, Account account) {
            CallParams params = proxy(CallParams.class, (o, m, a) -> {
                if ("getAccount".equals(m.getName())) return account;
                if ("isAudioEnabled".equals(m.getName()) || "isRecording".equals(m.getName())) return false;
                throw new AssertionError("Unexpected CallParams: " + m);
            });
            return proxy(Call.class, (o, m, a) -> {
                switch (m.getName()) {
                    case "equals": return o == a[0];
                    case "getNativePointer": return pointer;
                    case "getState": return pointer == 55L ? Call.State.IncomingReceived : Call.State.StreamsRunning;
                    case "getDir": return pointer == 55L ? Call.Dir.Incoming : Call.Dir.Outgoing;
                    case "getParams": return params;
                    default: return null;
                }
            });
        }

        private Object core(Object o, Method m, Object[] a) {
            switch (m.getName()) {
                case "getNativePointer": return 1L;
                case "createAccountParams": {
                    Address[] identity = new Address[1];
                    return proxy(AccountParams.class, (p, method, args) -> {
                        if ("setIdentityAddress".equals(method.getName())) identity[0] = (Address) args[0];
                        if ("getIdentityAddress".equals(method.getName())) return identity[0];
                        if ("setOutboundProxyEnabled".equals(method.getName())) outboundProxy.add(args[0]);
                        if ("setExpires".equals(method.getName())) expiries.add(args[0]);
                        if ("setServerAddress".equals(method.getName())) {
                            servers.add(((Address) args[0]).asStringUriOnly());
                        }
                        if ("setRoutesAddresses".equals(method.getName())) {
                            routes.add(((Address[]) args[0])[0].asStringUriOnly());
                        }
                        return method.getReturnType() == int.class ? 0 : null;
                    });
                }
                case "createAccount": {
                    FakeAccount created = new FakeAccount(((AccountParams) a[0]).getIdentityAddress());
                    added.add(created);
                    return created.account;
                }
                case "addAuthInfo": credentials.add((AuthInfo) a[0]); return null;
                case "getAuthInfoList": return credentials.toArray(new AuthInfo[0]);
                case "removeAuthInfo": credentials.remove(a[0]); return null;
                case "clearAllAuthInfo": clearedAll++; credentials.clear(); return null;
                case "addAccount": {
                    if (rejectAccount) return -1;
                    if (reportWhileAdding) {
                        FakeAccount adding = added.get(added.size() - 1);
                        adding.state = RegistrationState.Progress;
                        listener.onAccountRegistrationStateChanged(
                                (Core) o, adding.account, RegistrationState.Progress, "");
                    }
                    return 0;
                }
                case "getDefaultAccount": return defaultAccount;
                case "setDefaultAccount": defaultAccount = (Account) a[0]; return null;
                case "createNatPolicy": return natPolicy(new HashMap<>());
                case "setNatPolicy": return null;
                case "removeAccount": {
                    for (FakeAccount entry : added) if (entry.account == a[0]) removed.add(entry);
                    if (defaultAccount == a[0]) defaultAccount = null;
                    if (reportNoneOnRemove) {
                        for (FakeAccount entry : added) {
                            if (entry.account != a[0]) continue;
                            entry.state = RegistrationState.None;
                            listener.onAccountRegistrationStateChanged(
                                    (Core) o, entry.account, RegistrationState.None, "");
                        }
                    }
                    return null;
                }
                case "getCalls": return calls.toArray(new Call[0]);
                case "getCurrentCall": return calls.isEmpty() ? null : calls.get(0);
                case "createCallParams":
                    return proxy(CallParams.class, (p, method, args) -> {
                        if ("setAccount".equals(method.getName())) dialedFrom = (Account) args[0];
                        return null;
                    });
                case "setMicEnabled": return null;
                case "inviteAddressWithParams": {
                    Call outgoing = call(44L, dialedFrom);
                    calls.add(outgoing);
                    return outgoing;
                }
                case "removeListener": return null;
                case "getGlobalState": return GlobalState.Off;
                default: throw new AssertionError("Unexpected Core: " + m);
            }
        }
    }

    private static void writeWav(String path) throws IOException {
        Files.write(new File(path).toPath(), ByteBuffer.allocate(46)
                .order(ByteOrder.LITTLE_ENDIAN)
                .putInt(0x46464952).putInt(34).putInt(0x45564157)
                .putInt(0x20746D66).putInt(16).putShort((short) 1)
                .putShort((short) 1).putInt(8000).putInt(16000).putShort((short) 2)
                .putShort((short) 16).putInt(0x61746164).putInt(2).array());
    }

    private static Field field(String name) throws ReflectiveOperationException {
        Field result = LinphoneSipEngine.class.getDeclaredField(name);
        result.setAccessible(true);
        return result;
    }

    private static <T> T proxy(Class<T> type, InvocationHandler handler) {
        return type.cast(Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[]{type}, handler));
    }

    private static void expectFailure(String code, Runnable action) {
        try {
            action.run();
            throw new AssertionError("Expected " + code);
        } catch (LinphoneSipEngine.Failure error) {
            check(code.equals(error.code), "Expected " + code + ", got " + error.code);
        }
    }

    private static void check(boolean value, String label) {
        if (!value) throw new AssertionError(label);
    }
}
