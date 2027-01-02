package dev.riaz.linphone_sdk_flutter_android;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;

/**
 * The managed engine with its thread. It lives as long as the Flutter engine
 * that uses it, and longer while the foreground service runs.
 *
 * <p>Everything here is used on the main thread, except the engine, which is used
 * on its worker only.
 */
final class SipHost {
    /** The side of one Flutter engine. */
    interface Client {
        /** Called on the worker of the origin. */
        void queueEvent(SipHost origin, String kind, String state, String id,
                        String remoteUri, String remoteDisplayName,
                        Map<String, Object> conference, Map<String, Object> details,
                        String accountId);

        /** The origin has log entries to read. Called on any thread. */
        default void logsAvailable(SipHost origin) {}

        /** The engine that used the kept host is gone. */
        void onKeptHostFree();
    }

    /** The host that the running or starting service keeps. There is at most one. */
    static SipHost kept;
    /** The Flutter engines that use a host, in the order they got it. */
    private static final List<Client> clients = new ArrayList<>();

    private final Handler main = new Handler(Looper.getMainLooper());
    private final HandlerThread thread = new HandlerThread("linphone-sip");
    final Handler worker;
    final LinphoneSipEngine engine;
    final ForegroundServicePolicy.AnswerTokens tokens = new ForegroundServicePolicy.AnswerTokens();
    /** The Flutter engine that uses this host, or null. */
    volatile Client client;
    /** The calls as last read on the worker. */
    List<Map<String, Object>> calls = new ArrayList<>();
    private LinphoneCallService service;
    private final List<Consumer<LinphoneSipEngine.Failure>> starting = new ArrayList<>();
    private boolean stopRequested;
    private boolean readingCalls; // Worker only.

    private SipHost(Context context) {
        thread.start();
        worker = new Handler(thread.getLooper());
        engine = new LinphoneSipEngine(context, worker, new LinphoneSipEngine.Listener() {
            @Override public void stateChanged(String kind, String state, String id, String uri,
                    String name, Map<String, Object> conference, Map<String, Object> details,
                    String accountId) {
                Client target = client;
                if (target != null) {
                    target.queueEvent(SipHost.this, kind, state, id, uri, name, conference, details,
                            accountId);
                }
                if ("call".equals(kind) || "conference".equals(kind)) readCalls();
            }

            // The entries stay in the engine, so none are tied to a Flutter engine.
            @Override public void logsAvailable() {
                Client target = client;
                if (target != null) target.logsAvailable(SipHost.this);
            }
        });
    }

    /**
     * The host for {@code client}, which has {@code current} or none yet. The
     * host that no Flutter engine uses is taken over, unless {@code current}
     * already has a Core of its own.
     */
    static SipHost use(Context context, SipHost current, Client client) {
        boolean free = kept != null && kept.client == null;
        if (current != null) {
            if (!free || current.engine.hasCore()) return current;
            current.detach();
        }
        SipHost host = free ? kept : new SipHost(context);
        host.client = client;
        clients.add(client);
        return host;
    }

    /** The Flutter engine of this host is gone. */
    void detach() {
        clients.remove(client);
        client = null;
        if (kept != this) {
            close();
            return;
        }
        // An engine that started meanwhile must get the events from now on.
        for (Client waiting : new ArrayList<>(clients)) waiting.onKeptHostFree();
    }

    private void close() {
        worker.post(() -> {
            try {
                engine.close();
            } catch (RuntimeException | LinkageError failure) {
                // The Flutter engine has detached; there is no caller to signal.
            } finally {
                thread.quitSafely();
            }
        });
    }

    // Posted, so that the SDK is not read from inside its own callback.
    private void readCalls() {
        if (readingCalls) return;
        readingCalls = true;
        worker.post(() -> {
            readingCalls = false;
            List<Map<String, Object>> snapshot;
            try {
                snapshot = engine.getCalls();
            } catch (RuntimeException | LinkageError failure) {
                return;
            }
            main.post(() -> {
                calls = snapshot;
                refresh();
            });
        });
    }

    void refresh() {
        if (service != null) service.show();
    }

    static boolean isServiceRunning() {
        return kept != null && kept.service != null && !kept.stopRequested;
    }

    /** Reports null to {@code done} once the service runs in the foreground. */
    void startService(Context context, Consumer<LinphoneSipEngine.Failure> done) {
        if (kept != null && kept != this) {
            throw new LinphoneSipEngine.Failure("SDK_IN_USE", "Another Flutter engine runs the service.");
        }
        if (kept == this) {
            stopRequested = false;
            if (service != null) done.accept(null);
            else starting.add(done);
            return;
        }
        ServiceInfo declared = LinphoneCallService.declaredService(context);
        Intent intent = new Intent(LinphoneCallService.ACTION_CALL_SERVICE)
                .setComponent(new ComponentName(declared.packageName, declared.name));
        kept = this;
        starting.add(done);
        try {
            try {
                // Allowed while the app is visible, and leaves no deadline that
                // could end in a crash when Android refuses the foreground.
                context.startService(intent);
            } catch (IllegalStateException background) {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) throw background;
                context.startForegroundService(intent);
            }
        } catch (RuntimeException refused) {
            kept = null;
            starting.clear();
            throw notAllowed();
        }
    }

    private static LinphoneSipEngine.Failure notAllowed() {
        return new LinphoneSipEngine.Failure("FOREGROUND_SERVICE_NOT_ALLOWED",
                "Android did not allow the foreground service. Check its permissions, "
                        + "and start it while the app is visible.");
    }

    void onServiceStarted(LinphoneCallService started) {
        service = started;
        if (!started.show()) {
            stopRequested = false;
            finishStart(notAllowed());
            stopService();
            return;
        }
        finishStart(null);
        if (stopRequested) stopService();
    }

    private void finishStart(LinphoneSipEngine.Failure failure) {
        List<Consumer<LinphoneSipEngine.Failure>> waiting = new ArrayList<>(starting);
        starting.clear();
        for (Consumer<LinphoneSipEngine.Failure> done : waiting) done.accept(failure);
    }

    void stopService() {
        if (kept != this) return;
        // A service that was started must reach the foreground before it stops.
        if (service == null) {
            stopRequested = true;
            return;
        }
        LinphoneCallService stopping = service;
        releaseService();
        stopping.end();
    }

    void onServiceDestroyed(LinphoneCallService destroyed) {
        if (service == destroyed) releaseService();
    }

    private void releaseService() {
        service = null;
        kept = null;
        stopRequested = false;
        tokens.retain(Collections.emptySet());
        if (client == null) close();
    }

    /** Decline or Hang up of a notification. A call that is gone is ignored. */
    void endCall(String callId, boolean decline) {
        if (callId == null) return;
        worker.post(() -> {
            try {
                if (decline) engine.rejectCall(callId, null);
                else engine.endFromNotification(callId);
            } catch (RuntimeException | LinkageError ignored) {
                // The next call event updates the notification.
            }
        });
    }

    void answerCall(String callId) {
        worker.post(() -> {
            try {
                engine.answerCall(callId, null);
            } catch (RuntimeException | LinkageError ignored) {
                // The call keeps ringing in the app, or it is gone.
            }
        });
    }
}
