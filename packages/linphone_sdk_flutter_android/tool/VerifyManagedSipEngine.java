package dev.riaz.linphone_sdk_flutter_android;

import org.linphone.core.Account;
import org.linphone.core.Address;
import org.linphone.core.Call;
import org.linphone.core.CallParams;
import org.linphone.core.Conference;
import org.linphone.core.ConferenceParams;
import org.linphone.core.Core;
import org.linphone.core.CoreListenerStub;
import org.linphone.core.Reason;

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
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Tests managed dispatch/state with SDK interface fakes, not native SIP. */
public final class VerifyManagedSipEngine {
    private final List<String> events = new ArrayList<>();
    private final List<Map<String, Object>> snapshots = new ArrayList<>();
    private final List<Call> members = new ArrayList<>();
    private final List<Call> stuck = new ArrayList<>();
    private final LinphoneSipEngine engine = new LinphoneSipEngine(null, null,
            (kind, state, id, uri, name, conference) -> {
                events.add(kind + ":" + state + ":" + id);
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
    private int leaves;
    private int terminating;
    private Call rejectedAdd;
    private String mixerPath;
    private boolean mixerStartFails;
    private boolean mixerWritesAudio = true;
    private int mixerStops;
    private final ConferenceParams conferenceParams = proxy(ConferenceParams.class, (o, m, a) -> {
        if ("setOneParticipantConferenceEnabled".equals(m.getName())) oneParticipantEnabled = (Boolean) a[0];
        return null;
    });
    private final Conference mixer = proxy(Conference.class, this::conference);
    private final Core core = proxy(Core.class, this::core);
    private Account account = proxy(Account.class, (self, method, args) -> null);

    public static void main(String[] args) throws Exception {
        new VerifyManagedSipEngine().verify();
        System.out.println("PASS: managed Android call IDs, controls, DND selection, conference and call/conference recording fixtures.");
    }

    private void verify() throws Exception {
        field("core").set(engine, core);
        String firstId = engine.getCalls().get(0).get("id");
        String secondId = engine.getCalls().get(1).get("id");
        check(!firstId.equals(secondId) && firstId.equals(engine.getCalls().get(0).get("id")),
                "stable call IDs");
        engine.sendDtmf(firstId, "#");
        check(first.lastTone == '#', "addressed DTMF");
        engine.holdCall(firstId);
        check(first.state == Call.State.Paused, "hold");
        engine.resumeCall(firstId);
        check(first.state == Call.State.StreamsRunning, "resume");
        expectFailure("NO_CALL", () -> engine.hangUpCall("stale"));
        expectFailure("INVALID_ARGUMENT", () -> engine.createConference(List.of(firstId, firstId)));

        verifyConference(firstId, secondId);
        verifyConferenceRecording(firstId, secondId);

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
    }

    private void verifyConference(String firstId, String secondId) throws Exception {
        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        String thirdId = null;
        for (Map<String, String> info : engine.getCalls()) {
            if ("Paused".equals(info.get("state")) && !secondId.equals(info.get("id"))) thirdId = info.get("id");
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
            engine.replayState((kind, state, eventId, uri, name, conference) ->
                    replayed.add(kind + ":" + state + ":" + eventId));
            check(replayed.contains("conferenceRecording:Started:" + id), "replayed recording");

            engine.stopConferenceRecording(id);
            check(Files.size(file) > 44 && mixerPath == null && lastEvent()
                    .equals("conferenceRecording:Stopped:" + id), "finalized mixed WAV");
            expectFailure("NO_RECORDING", () -> engine.stopConferenceRecording(id));
            replayed.clear();
            engine.replayState((kind, state, eventId, uri, name, conference) -> replayed.add(kind));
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
            // The fixture has no Looper: close() finalizes first, then stops at the null Handler.
            try {
                engine.shutdown();
                throw new AssertionError("Expected the missing Handler");
            } catch (NullPointerException expected) {
                // Nothing after finalization is under test here.
            }
            check(events.get(before).equals("conferenceRecording:Stopped:" + last) && mixerPath == null
                    && events.stream().filter(("conferenceRecording:Stopped:" + last)::equals).count() == 1,
                    "shutdown finalizes once: " + events);
            members.clear();
            terminated(listener);
        } finally {
            Files.deleteIfExists(file);
            Files.deleteIfExists(folder);
        }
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

    private Object conference(Object o, Method m, Object[] a) throws IOException {
        switch (m.getName()) {
            case "getNativePointer": return 101L;
            case "getState": return mixerState;
            case "isIn": return joined;
            case "enter":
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
            case "createConferenceParams": return conferenceParams;
            case "createConferenceWithParams":
                created++;
                members.clear();
                joined = false;
                mixerState = Conference.State.Created;
                return mixer;
            case "disableCallRinging": ringingDisabled = (Boolean) a[0]; return null;
            default: throw new AssertionError("Unexpected Core: " + m);
        }
    }

    private final class FakeCall {
        final long pointer;
        Call.State state;
        Reason reason;
        char lastTone;
        String recordPath;
        Address remote;
        boolean recording;
        final CallParams params = proxy(CallParams.class, (o, m, a) -> {
            if ("getRecordFile".equals(m.getName())) return recordPath;
            if ("isRecording".equals(m.getName())) return recording;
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
                case "getCurrentParams":
                case "getParams": return params;
                case "pause": state = Call.State.Paused; return 0;
                case "resume": state = Call.State.StreamsRunning; return 0;
                case "sendDtmf": lastTone = (Character) a[0]; return 0;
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
