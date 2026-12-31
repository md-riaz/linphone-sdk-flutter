package dev.riaz.linphone_sdk_flutter_android;

import android.Manifest;
import android.app.Activity;
import android.app.ActivityManager;
import android.app.Application;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Person;
import android.app.Service;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.content.pm.ServiceInfo;
import android.graphics.drawable.Icon;
import android.os.Build;
import android.os.Bundle;
import android.os.IBinder;

import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Keeps the SIP Core, its accounts and calls while no Flutter engine runs, and
 * shows the call notifications.
 *
 * <p>The app declares this class, or its own subclass, with the intent filter
 * action {@code dev.riaz.linphone_sdk_flutter.CALL_SERVICE} and
 * {@code android:exported="false"}. A subclass may override the notification
 * methods. Every method runs on the main thread.
 */
public class LinphoneCallService extends Service {
    static final String ACTION_CALL_SERVICE = "dev.riaz.linphone_sdk_flutter.CALL_SERVICE";
    static final String ACTION_ANSWER = "dev.riaz.linphone_sdk_flutter.ANSWER";
    static final String EXTRA_TOKEN = "dev.riaz.linphone_sdk_flutter.TOKEN";
    private static final String ACTION_SHOW = "dev.riaz.linphone_sdk_flutter.SHOW_CALL";
    private static final String ACTION_DECLINE = "dev.riaz.linphone_sdk_flutter.DECLINE";
    private static final String ACTION_HANG_UP = "dev.riaz.linphone_sdk_flutter.HANG_UP";
    private static final String EXTRA_CALL_ID = "dev.riaz.linphone_sdk_flutter.CALL_ID";
    private static final int SERVICE_NOTIFICATION = 0x6c700001;
    private static final int INCOMING_NOTIFICATION = 0x6c700002;

    /** The quiet channel of the service and active-call notifications (API 26). */
    protected static final String SERVICE_CHANNEL = "linphone_sdk_flutter_service";
    /** The high-importance channel of incoming calls (API 26). It vibrates; the SDK rings. */
    protected static final String INCOMING_CHANNEL = "linphone_sdk_flutter_incoming";

    private static final long[] RING_VIBRATION = {0, 1000, 1000};

    /** What a notification may show about one call, and what its buttons do. */
    public static final class CallDescription {
        public final String callId;
        /** May be null. */
        public final String remoteUri;
        /** May be null. */
        public final String remoteDisplayName;
        /** Null when the SDK does not know the account. */
        public final String accountId;
        /** An incoming call that still rings. */
        public final boolean ringing;
        public final boolean appInForeground;
        /** Opens the launch activity. Null when the app has none. */
        public final PendingIntent openIntent;
        /** Opens the launch activity and answers. Null unless ringing. */
        public final PendingIntent answerIntent;
        /** Declines a ringing call, and hangs up any other. */
        public final PendingIntent endIntent;
        /** Null unless ringing and Android allows a full-screen incoming call. */
        public final PendingIntent fullScreenIntent;

        private CallDescription(Map<String, Object> call, boolean ringing, boolean appInForeground,
                                PendingIntent openIntent, PendingIntent answerIntent,
                                PendingIntent endIntent, PendingIntent fullScreenIntent) {
            callId = (String) call.get("id");
            remoteUri = (String) call.get("remoteUri");
            remoteDisplayName = (String) call.get("remoteDisplayName");
            accountId = (String) call.get("accountId");
            this.ringing = ringing;
            this.appInForeground = appInForeground;
            this.openIntent = openIntent;
            this.answerIntent = answerIntent;
            this.endIntent = endIntent;
            this.fullScreenIntent = fullScreenIntent;
        }
    }

    private final Set<Activity> resumed = new HashSet<>();
    private boolean appInForeground;
    private int foregroundId;
    private int foregroundTypes;
    private int declaredTypes;

    private final Application.ActivityLifecycleCallbacks activities =
            new Application.ActivityLifecycleCallbacks() {
                @Override public void onActivityResumed(Activity activity) {
                    resumed.add(activity);
                    appInForeground = true;
                    refresh();
                }
                @Override public void onActivityStopped(Activity activity) {
                    resumed.remove(activity);
                    if (resumed.isEmpty()) appInForeground = false;
                    refresh();
                }
                @Override public void onActivityDestroyed(Activity activity) {
                    resumed.remove(activity);
                }
                @Override public void onActivityCreated(Activity activity, Bundle state) {}
                @Override public void onActivityStarted(Activity activity) {}
                @Override public void onActivityPaused(Activity activity) {}
                @Override public void onActivitySaveInstanceState(Activity activity, Bundle state) {}
            };

    /** The one service of this app with the plugin's action. */
    @SuppressWarnings("deprecation") // The int flags are the only form below API 33.
    static ServiceInfo declaredService(Context context) {
        List<ResolveInfo> found = context.getPackageManager().queryIntentServices(
                new Intent(ACTION_CALL_SERVICE).setPackage(context.getPackageName()), 0);
        ServiceInfo info = found.size() == 1 ? found.get(0).serviceInfo : null;
        if (info == null || info.exported || !isCallService(info.name)) {
            throw new LinphoneSipEngine.Failure("SERVICE_NOT_DECLARED",
                    "Declare exactly one non-exported LinphoneCallService in the app manifest.");
        }
        checkPermissions(context, info);
        return info;
    }

    private static boolean isCallService(String name) {
        try {
            return LinphoneCallService.class.isAssignableFrom(Class.forName(name));
        } catch (ClassNotFoundException missing) {
            return false;
        }
    }

    // A refused startForeground can crash an app that was started in the
    // background, so fail before the start for what can be checked.
    private static void checkPermissions(Context context, ServiceInfo info) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return;
        boolean allowed = granted(context, Manifest.permission.FOREGROUND_SERVICE);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            int idle = ForegroundServicePolicy.idleTypes(info.getForegroundServiceType());
            allowed &= idle != 0;
            for (String permission : ForegroundServicePolicy.typePermissions(idle)) {
                allowed &= granted(context, permission);
            }
        }
        if (!allowed) {
            throw new LinphoneSipEngine.Failure("FOREGROUND_SERVICE_NOT_ALLOWED",
                    "Declare the foreground service type for idle use and its permissions.");
        }
    }

    private static boolean granted(Context context, String permission) {
        return context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    static boolean canUseFullScreenIntent(Context context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            return context.getSystemService(NotificationManager.class).canUseFullScreenIntent();
        }
        return true;
    }

    @Override public void onCreate() {
        super.onCreate();
        ActivityManager.RunningAppProcessInfo process = new ActivityManager.RunningAppProcessInfo();
        ActivityManager.getMyMemoryState(process);
        appInForeground = process.importance
                == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND;
        getApplication().registerActivityLifecycleCallbacks(activities);
        createChannels();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                declaredTypes = getPackageManager().getServiceInfo(
                        new ComponentName(this, getClass()), 0).getForegroundServiceType();
            } catch (PackageManager.NameNotFoundException missing) {
                declaredTypes = 0;
            }
        }
    }

    private void createChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        NotificationManager manager = getSystemService(NotificationManager.class);
        NotificationChannel service = new NotificationChannel(SERVICE_CHANNEL,
                getString(R.string.linphone_sdk_flutter_service_channel), NotificationManager.IMPORTANCE_LOW);
        service.setShowBadge(false);
        manager.createNotificationChannel(service);
        NotificationChannel incoming = new NotificationChannel(INCOMING_CHANNEL,
                getString(R.string.linphone_sdk_flutter_incoming_channel), NotificationManager.IMPORTANCE_HIGH);
        incoming.setSound(null, null);
        incoming.setVibrationPattern(RING_VIBRATION);
        manager.createNotificationChannel(incoming);
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        SipHost host = SipHost.kept;
        if (host == null) {
            // A button of a notification that outlived its service.
            stopSelf(startId);
            return START_NOT_STICKY;
        }
        String action = intent == null ? null : intent.getAction();
        if (ACTION_DECLINE.equals(action) || ACTION_HANG_UP.equals(action)) {
            host.endCall(intent.getStringExtra(EXTRA_CALL_ID), ACTION_DECLINE.equals(action));
        } else {
            host.onServiceStarted(this);
        }
        return START_NOT_STICKY;
    }

    /** Android 15 limits how long some types may run and requires a stop. */
    @Override public void onTimeout(int startId, int foregroundServiceType) {
        SipHost host = SipHost.kept;
        if (host != null) host.stopService();
    }

    @Override public void onDestroy() {
        getApplication().unregisterActivityLifecycleCallbacks(activities);
        SipHost host = SipHost.kept;
        if (host != null) host.onServiceDestroyed(this);
        getSystemService(NotificationManager.class).cancel(INCOMING_NOTIFICATION);
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent intent) {
        return null;
    }

    void end() {
        stopForeground(STOP_FOREGROUND_REMOVE);
        NotificationManager manager = getSystemService(NotificationManager.class);
        manager.cancel(INCOMING_NOTIFICATION);
        manager.cancel(SERVICE_NOTIFICATION);
        stopSelf();
    }

    private void refresh() {
        SipHost host = SipHost.kept;
        if (host != null) host.refresh();
    }

    /** Shows the current calls. False when Android refuses the foreground. */
    boolean show() {
        SipHost host = SipHost.kept;
        if (host == null) return false;
        Map<String, Object> ringing = ForegroundServicePolicy.ringingCall(host.calls);
        Map<String, Object> active = ForegroundServicePolicy.activeCall(host.calls);
        host.tokens.retain(ringing == null ? Collections.emptySet()
                : Collections.singleton((String) ringing.get("id")));

        Notification incoming = ringing == null ? null
                : createIncomingCallNotification(describe(host, ringing, true));
        Notification base = active == null ? createServiceNotification()
                : createActiveCallNotification(describe(host, active, false));
        if (base == null) base = defaultNotification(SERVICE_CHANNEL).build();

        List<Integer> types = ForegroundServicePolicy.typeAttempts(declaredTypes, !host.calls.isEmpty(),
                active != null, granted(this, Manifest.permission.RECORD_AUDIO));
        // CallStyle is only accepted on the foreground notification or with a
        // full-screen intent, so a ringing call takes the foreground.
        boolean foreground = incoming != null
                ? moveForeground(INCOMING_NOTIFICATION, incoming, types)
                : moveForeground(SERVICE_NOTIFICATION, base, types);
        if (!foreground) return false;
        if (incoming == null) {
            getSystemService(NotificationManager.class).cancel(INCOMING_NOTIFICATION);
        } else if (active != null) {
            post(SERVICE_NOTIFICATION, base);
        } else {
            getSystemService(NotificationManager.class).cancel(SERVICE_NOTIFICATION);
        }
        return true;
    }

    private boolean moveForeground(int id, Notification notification, List<Integer> types) {
        int wanted = types.get(0);
        if (id == foregroundId && wanted == foregroundTypes) {
            post(id, notification);
            return true;
        }
        // Do not give up a microphone that the service already holds.
        boolean keepMicrophone = (wanted & foregroundTypes & ForegroundServicePolicy.MICROPHONE) != 0;
        for (int type : types) {
            if (keepMicrophone && (type & ForegroundServicePolicy.MICROPHONE) == 0) break;
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(id, notification, type);
                } else {
                    startForeground(id, notification);
                }
                foregroundId = id;
                foregroundTypes = type;
                return true;
            } catch (RuntimeException refused) {
                // Try the next, smaller set of types.
            }
        }
        if (foregroundId == 0) return false;
        post(id, notification);
        return true;
    }

    private void post(int id, Notification notification) {
        try {
            getSystemService(NotificationManager.class).notify(id, notification);
        } catch (RuntimeException rejected) {
            // Android refuses some styles. The call itself is not affected.
        }
    }

    private CallDescription describe(SipHost host, Map<String, Object> call, boolean ringing) {
        String callId = (String) call.get("id");
        // Intents that differ only in extras would replace each other.
        int request = callId.hashCode();
        Intent open = getPackageManager().getLaunchIntentForPackage(getPackageName());
        PendingIntent content = open == null ? null : activity(request, open);
        PendingIntent answer = null;
        PendingIntent fullScreen = null;
        if (ringing && open != null) {
            answer = activity(request, new Intent(open).setAction(ACTION_ANSWER)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(EXTRA_TOKEN, host.tokens.tokenFor(callId)));
            // Below API 29 the permission does not exist.
            if (canUseFullScreenIntent(this) && (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q
                    || granted(this, Manifest.permission.USE_FULL_SCREEN_INTENT))) {
                fullScreen = activity(request, new Intent(open).setAction(ACTION_SHOW)
                        .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP));
            }
        }
        Intent end = new Intent(ringing ? ACTION_DECLINE : ACTION_HANG_UP)
                .setClass(this, getClass()).putExtra(EXTRA_CALL_ID, callId);
        return new CallDescription(call, ringing, appInForeground, content, answer,
                PendingIntent.getService(this, request, end,
                        PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT),
                fullScreen);
    }

    private PendingIntent activity(int request, Intent intent) {
        return PendingIntent.getActivity(this, request, intent,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    /** The notification while there is no call. Must not return null. */
    protected Notification createServiceNotification() {
        Intent open = getPackageManager().getLaunchIntentForPackage(getPackageName());
        Notification.Builder builder = defaultNotification(SERVICE_CHANNEL);
        if (open != null) builder.setContentIntent(activity(0, open));
        return builder.build();
    }

    /**
     * The notification of a ringing call, or null to show none. The default shows
     * none while the app is in the foreground.
     */
    protected Notification createIncomingCallNotification(CallDescription call) {
        if (call.appInForeground) return null;
        String title = getString(R.string.linphone_sdk_flutter_incoming_title);
        Notification.Builder builder = callNotification(INCOMING_CHANNEL, title, caller(call), call);
        if (call.fullScreenIntent != null) builder.setFullScreenIntent(call.fullScreenIntent, true);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && call.answerIntent != null) {
            Person person = new Person.Builder().setName(caller(call)).setImportant(true).build();
            builder.setStyle(Notification.CallStyle.forIncomingCall(person, call.endIntent, call.answerIntent));
        } else {
            addActions(builder, call);
        }
        Notification.Builder hidden = defaultNotification(INCOMING_CHANNEL).setContentTitle(title)
                .setContentText(null).setContentIntent(call.openIntent);
        addActions(hidden, call);
        Notification notification = builder.setPublicVersion(hidden.build()).build();
        // Repeats the vibration until the call is answered or ends.
        notification.flags |= Notification.FLAG_INSISTENT;
        return notification;
    }

    /** The notification of a call that does not ring. */
    protected Notification createActiveCallNotification(CallDescription call) {
        String title = getString(R.string.linphone_sdk_flutter_active_title);
        Notification.Builder builder = callNotification(SERVICE_CHANNEL, title, caller(call), call);
        addActions(builder, call);
        Notification.Builder hidden = defaultNotification(SERVICE_CHANNEL).setContentTitle(title)
                .setContentText(null).setContentIntent(call.openIntent);
        addActions(hidden, call);
        return builder.setPublicVersion(hidden.build()).build();
    }

    private String caller(CallDescription call) {
        if (call.remoteDisplayName != null && !call.remoteDisplayName.trim().isEmpty()) {
            return call.remoteDisplayName;
        }
        return call.remoteUri != null ? call.remoteUri
                : getString(R.string.linphone_sdk_flutter_unknown_caller);
    }

    private Notification.Builder callNotification(String channel, String title, String text,
                                                  CallDescription call) {
        return defaultNotification(channel).setContentTitle(title).setContentText(text)
                .setContentIntent(call.openIntent).setVisibility(Notification.VISIBILITY_PRIVATE);
    }

    private void addActions(Notification.Builder builder, CallDescription call) {
        builder.addAction(action(call.ringing ? R.string.linphone_sdk_flutter_decline
                : R.string.linphone_sdk_flutter_hang_up, call.endIntent));
        if (call.answerIntent != null) {
            builder.addAction(action(R.string.linphone_sdk_flutter_answer, call.answerIntent));
        }
    }

    private Notification.Action action(int title, PendingIntent intent) {
        return new Notification.Action.Builder(
                Icon.createWithResource(this, R.drawable.linphone_sdk_flutter_notification),
                getString(title), intent).build();
    }

    @SuppressWarnings("deprecation") // Channels replace these from API 26.
    private Notification.Builder defaultNotification(String channel) {
        boolean incoming = INCOMING_CHANNEL.equals(channel);
        Notification.Builder builder;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder = new Notification.Builder(this, channel);
        } else {
            builder = new Notification.Builder(this);
            builder.setPriority(incoming ? Notification.PRIORITY_MAX : Notification.PRIORITY_LOW);
            if (incoming) builder.setVibrate(RING_VIBRATION);
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        }
        return builder.setSmallIcon(R.drawable.linphone_sdk_flutter_notification)
                .setContentTitle(getString(R.string.linphone_sdk_flutter_service_title))
                .setContentText(getString(R.string.linphone_sdk_flutter_service_text))
                .setCategory(incoming ? Notification.CATEGORY_CALL : Notification.CATEGORY_SERVICE)
                .setOngoing(true).setOnlyAlertOnce(true);
    }
}
