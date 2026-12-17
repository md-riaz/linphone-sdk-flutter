package dev.riaz.linphone_sdk_flutter_android;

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
import java.util.Set;

/** Tests managed dispatch/state with SDK interface fakes, not native SIP. */
public final class VerifyManagedSipEngine {
    private final List<String> events = new ArrayList<>();
    private final List<Call> members = new ArrayList<>();
    private final LinphoneSipEngine engine = new LinphoneSipEngine(null, null,
            (kind, state, id, uri, name) -> events.add(kind + ":" + state + ":" + id));
    private final FakeCall first = new FakeCall(11L, Call.State.StreamsRunning);
    private final FakeCall second = new FakeCall(22L, Call.State.Paused);
    private final FakeCall incoming = new FakeCall(33L, Call.State.IncomingReceived);
    private boolean ringingDisabled;
    private int terminating;
    private boolean rejectSecondAdd;
    private final ConferenceParams conferenceParams = proxy(ConferenceParams.class, (o, m, a) -> null);
    private final Conference mixer = proxy(Conference.class, this::conference);
    private final Core core = proxy(Core.class, this::core);

    public static void main(String[] args) throws Exception {
        new VerifyManagedSipEngine().verify();
        System.out.println("PASS: managed Android call IDs, controls, DND selection, conference and recording fixtures.");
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

        CoreListenerStub listener = (CoreListenerStub) field("nativeListener").get(engine);
        rejectSecondAdd = true;
        expectFailure("SDK_REJECTED", () -> engine.createConference(List.of(firstId, secondId)));
        check(members.isEmpty() && terminating == 1, "partial conference rollback");
        listener.onConferenceStateChanged(core, mixer, Conference.State.Terminated);
        rejectSecondAdd = false;
        String conferenceId = engine.createConference(List.of(firstId, secondId));
        check(members.size() == 2, "exact two selected conference calls");
        check(conferenceId.equals(engine.getCalls().get(0).get("conferenceId")), "conference membership snapshot");
        engine.removeConferenceCall(conferenceId, secondId);
        check(members.size() == 1, "remove only addressed conference leg");
        engine.addConferenceCall(conferenceId, secondId);
        check(members.size() == 2, "add addressed conference leg");
        engine.endConference(conferenceId);
        check(terminating == 2, "end selected conference");
        listener.onConferenceStateChanged(core, mixer, Conference.State.Terminated);
        expectFailure("NO_CONFERENCE", () -> engine.endConference(conferenceId));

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

    private Object conference(Object o, Method m, Object[] a) {
        switch (m.getName()) {
            case "getNativePointer": return 101L;
            case "getState": return Conference.State.Created;
            case "isIn": return true;
            case "addParticipant":
                if (rejectSecondAdd && a[0] == second.call) return -1;
                members.add((Call) a[0]); return 0;
            case "removeParticipant": return members.remove(a[0]) ? 0 : -1;
            case "terminate": terminating++; members.clear(); return 0;
            default: throw new AssertionError("Unexpected Conference: " + m);
        }
    }

    private Object core(Object o, Method m, Object[] a) {
        switch (m.getName()) {
            case "getNativePointer": return 1L;
            case "getCalls": return new Call[]{first.call, second.call, incoming.call};
            case "createConferenceParams": return conferenceParams;
            case "createConferenceWithParams": return mixer;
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
                case "getRemoteAddress": return null;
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
                    Files.write(new File(recordPath).toPath(), ByteBuffer.allocate(46)
                            .order(ByteOrder.LITTLE_ENDIAN)
                            .putInt(0x46464952).putInt(34).putInt(0x45564157)
                            .putInt(0x20746D66).putInt(16).putShort((short) 1)
                            .putShort((short) 1).putInt(8000).putInt(16000).putShort((short) 2)
                            .putShort((short) 16).putInt(0x61746164).putInt(2).array());
                    return null;
                default: throw new AssertionError("Unexpected Call: " + m);
            }
        }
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
