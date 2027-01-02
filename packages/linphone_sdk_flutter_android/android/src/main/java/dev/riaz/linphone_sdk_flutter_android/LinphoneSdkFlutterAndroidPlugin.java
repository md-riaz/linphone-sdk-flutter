package dev.riaz.linphone_sdk_flutter_android;

import android.Manifest;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.provider.Settings;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.function.Supplier;
import java.util.Map;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.PluginRegistry;

/** Flutter channel and Android permission adapter for the Liblinphone engine. */
public final class LinphoneSdkFlutterAndroidPlugin
        implements FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
                   EventChannel.StreamHandler, PluginRegistry.RequestPermissionsResultListener,
                   PluginRegistry.NewIntentListener, SipHost.Client {
    private static final String METHODS = "linphone_sdk_flutter/methods";
    private static final String EVENTS = "linphone_sdk_flutter/events";
    private static final int SDK_PERMISSION_REQUEST = 57081;
    private static final int LOG_BATCH = 100;
    private final Handler main = new Handler(Looper.getMainLooper());

    // Flutter lifecycle, permission callbacks and the sink are owned by main.
    private Context context;
    private ActivityPluginBinding activity;
    private MethodChannel methods;
    private EventChannel events;
    private EventChannel.EventSink sink;
    private MethodChannel.Result permissionResult;
    private String pendingPermission;
    // The thread of the expert SDK channel. The managed engine has its own.
    private Handler worker;
    private HandlerThread thread;
    // Null until the managed API is used.
    private SipHost host;
    private AndroidPublicSdkChannel publicSdk;
    private volatile long listenerGeneration;

    @Override public void onAttachedToEngine(FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        thread = new HandlerThread("linphone-flutter");
        thread.start();
        Handler attachedWorker = new Handler(thread.getLooper());
        worker = attachedWorker;
        publicSdk = new AndroidPublicSdkChannel(context, binding.getBinaryMessenger(),
                attachedWorker, main, this::completePublicPermissionRequest);
        methods = new MethodChannel(binding.getBinaryMessenger(), METHODS);
        events = new EventChannel(binding.getBinaryMessenger(), EVENTS);
        methods.setMethodCallHandler(this);
        events.setStreamHandler(this);
    }

    @Override public void onDetachedFromEngine(FlutterPluginBinding binding) {
        methods.setMethodCallHandler(null);
        events.setStreamHandler(null);
        listenerGeneration++;
        sink = null;
        detachActivity();

        HandlerThread closingThread = thread;
        AndroidPublicSdkChannel closingPublicSdk = publicSdk;
        closingPublicSdk.detach();
        worker.post(() -> {
            try {
                closingPublicSdk.disposeOnWorker();
            } catch (RuntimeException | LinkageError failure) {
                // The Flutter engine has detached; there is no caller to signal.
            } finally {
                closingThread.quitSafely();
            }
        });
        if (host != null) host.detach();
        context = null;
        worker = null;
        thread = null;
        host = null;
        publicSdk = null;
    }

    // The host of this Flutter engine. An engine takes over what the service
    // kept when it first uses the managed API, so that engines which never use
    // it, such as those of background isolates, do not.
    private SipHost host() {
        SipHost before = host;
        host = SipHost.use(context, before, this);
        // onListen replays the first host itself.
        if (before != null && before != host && sink != null) replay(host, listenerGeneration);
        return host;
    }

    @Override public void onKeptHostFree() {
        host();
    }

    @Override public void onAttachedToActivity(ActivityPluginBinding binding) {
        activity = binding;
        binding.addRequestPermissionsResultListener(this);
        binding.addOnNewIntentListener(this);
        onNewIntent(binding.getActivity().getIntent());
    }

    @Override public void onReattachedToActivityForConfigChanges(ActivityPluginBinding binding) {
        onAttachedToActivity(binding);
    }

    @Override public void onDetachedFromActivityForConfigChanges() {
        detachActivity();
    }

    @Override public void onDetachedFromActivity() {
        detachActivity();
    }

    private void detachActivity() {
        if (activity != null) {
            activity.removeRequestPermissionsResultListener(this);
            activity.removeOnNewIntentListener(this);
        }
        activity = null;
        if (permissionResult != null) {
            permissionResult.error(
                    "ACTIVITY_UNAVAILABLE", "The permission request was interrupted.", null);
            permissionResult = null;
            pendingPermission = null;
        }
    }

    // The Answer button of the incoming-call notification.
    @Override public boolean onNewIntent(Intent intent) {
        if (intent == null || !LinphoneCallService.ACTION_ANSWER.equals(intent.getAction())) return false;
        SipHost ringing = SipHost.kept;
        if (ringing == null) return true;
        String callId = ringing.tokens.consume(intent.getStringExtra(LinphoneCallService.EXTRA_TOKEN));
        if (callId == null) return true;
        if (hasPermission(Manifest.permission.RECORD_AUDIO)) ringing.answerCall(callId);
        // Without it the call keeps ringing; the button needs a new token.
        else ringing.refresh();
        return true;
    }

    @Override public boolean onRequestPermissionsResult(int request, String[] permissions, int[] grants) {
        if (request != SDK_PERMISSION_REQUEST || permissionResult == null) return false;
        MethodChannel.Result pending = permissionResult;
        String permission = pendingPermission;
        permissionResult = null;
        pendingPermission = null;
        pending.success(hasPermission(permission));
        return true;
    }

    @Override public void onListen(Object arguments, EventChannel.EventSink listener) {
        long generation = ++listenerGeneration;
        sink = listener;
        if (context == null) return;
        SipHost before = host;
        SipHost current = host();
        // Taking over a kept host already replayed it.
        if (before == null || before == current) replay(current, generation);
    }

    @Override public void logsAvailable(SipHost origin) {
        main.post(() -> {
            if (host == origin) sendLogs(origin);
        });
    }

    // In batches, so that a busy log does not hold the main thread.
    private void sendLogs(SipHost source) {
        if (sink == null || host != source) return;
        for (Map<String, Object> entry : source.engine.logs.drain(LOG_BATCH)) sink.success(entry);
        if (!source.engine.logs.isEmpty()) main.post(() -> sendLogs(source));
    }

    private void replay(SipHost source, long generation) {
        // Those that waited for a listener.
        main.post(() -> sendLogs(source));
        source.worker.post(() -> {
            if (generation != listenerGeneration) return;
            try {
                source.engine.replayState(
                        (kind, state, id, uri, name, conference, details, accountId) -> main.post(
                                () -> publish(generation, kind, state, id, uri, name, conference, details,
                                        accountId)));
            } catch (RuntimeException | LinkageError failure) {
                main.post(() -> {
                    if (generation == listenerGeneration && sink != null) {
                        sink.error("SDK_ERROR", "Could not read the current SIP state.", null);
                    }
                });
            }
        });
    }

    @Override public void onCancel(Object arguments) {
        listenerGeneration++;
        sink = null;
    }

    @Override public void queueEvent(SipHost origin, String kind, String state, String id,
                    String remoteUri, String remoteDisplayName,
                    Map<String, Object> conference, Map<String, Object> details,
                    String accountId) {
        long generation = listenerGeneration;
        main.post(() -> {
            if (host == origin) {
                publish(generation, kind, state, id, remoteUri, remoteDisplayName, conference, details,
                        accountId);
            }
        });
    }

    private void publish(long generation, String kind, String state, String id,
                         String remoteUri, String remoteDisplayName,
                         Map<String, Object> conference, Map<String, Object> details,
                         String accountId) {
        if (sink == null || generation != listenerGeneration) return;
        Map<String, Object> event = new HashMap<>();
        boolean conferenceRecording = "conferenceRecording".equals(kind);
        event.put("kind", conferenceRecording ? "recording" : kind);
        event.put("state", state);
        if (id != null) {
            event.put(conferenceRecording || "conference".equals(kind) ? "conferenceId" : "callId", id);
        }
        if (remoteUri != null) event.put("remoteUri", remoteUri);
        if (remoteDisplayName != null) event.put("remoteDisplayName", remoteDisplayName);
        if (conference != null) event.put("conference", conference);
        if (details != null) event.put("registration".equals(kind) ? "result" : "details", details);
        if (accountId != null) event.put("accountId", accountId);
        sink.success(event);
    }

    @Override public void onMethodCall(MethodCall method, MethodChannel.Result result) {
        if (worker == null) {
            result.error("SDK_UNAVAILABLE", "The Flutter engine is detached.", null);
            return;
        }

        try {
            LinphoneSipEngine attachedEngine = host().engine;
            switch (method.method) {
                case "prepareNativeSdk":
                    // Opening the ELF does not give Dart a JNI Context or access
                    // to the Android Looper which must own SDK calls and iterate.
                    // Fail before loading/creating another core or changing the
                    // lifecycle of the existing Android SIP adapter.
                    result.error("ANDROID_FFI_CORE_UNSUPPORTED",
                            "Direct Liblinphone core access is not supported on Android. "
                            + "Use the managed Android SIP adapter.", null);
                    break;
                case "requestMicrophonePermission":
                    requestPermission(Manifest.permission.RECORD_AUDIO, result);
                    break;
                case "register":
                case "addAccount": {
                    String identity = requiredString(method, "identity", true);
                    String registrar = requiredString(method, "registrar", true);
                    String username = requiredString(method, "username", true);
                    String password = requiredString(method, "password", false);
                    String transport = requiredString(method, "transport", true);
                    // Blank means none, which the engine decides.
                    Object name = readArgument(method, "displayName");
                    if (name != null && !(name instanceof String)) {
                        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Invalid displayName.");
                    }
                    String displayName = (String) name;
                    Long expiry = optionalInteger(method, "expirySeconds");
                    String outboundProxy = optionalString(method, "outboundProxy");
                    Map<String, String> headers = optionalHeaders(method);
                    if ("register".equals(method.method)) {
                        dispatch(result, () -> attachedEngine.register(identity, registrar, username,
                                password, transport, displayName, expiry, outboundProxy, headers));
                    } else {
                        dispatchValue(result, () -> attachedEngine.addAccount(identity, registrar, username,
                                password, transport, displayName, expiry, outboundProxy, headers));
                    }
                    break;
                }
                case "unregister":
                    dispatch(result, attachedEngine::unregister);
                    break;
                case "removeAccount": {
                    String accountId = requiredString(method, "accountId", true);
                    dispatch(result, () -> attachedEngine.removeAccount(accountId));
                    break;
                }
                case "getAccounts":
                    dispatchValue(result, attachedEngine::getAccounts);
                    break;
                case "dial": {
                    ensureMicrophone();
                    String uri = requiredString(method, "uri", true);
                    dispatch(result, () -> attachedEngine.dial(uri));
                    break;
                }
                case "answer":
                    ensureMicrophone();
                    dispatch(result, attachedEngine::answer);
                    break;
                case "hangUp":
                    dispatch(result, attachedEngine::hangUp);
                    break;
                case "mute": {
                    boolean muted = requiredBoolean(method, "muted");
                    dispatch(result, () -> attachedEngine.mute(muted));
                    break;
                }
                case "getManagedCapabilities":
                    dispatchValue(result, attachedEngine::getManagedCapabilities);
                    break;
                case "getCalls":
                    dispatchValue(result, attachedEngine::getCalls);
                    break;
                case "dialCall": {
                    ensureMicrophone();
                    String uri = requiredString(method, "uri", true);
                    String filePath = optionalString(method, "recordFilePath");
                    String accountId = optionalString(method, "accountId");
                    Map<String, String> headers = optionalHeaders(method);
                    dispatchValue(result, () -> attachedEngine.dialCall(uri, filePath, accountId, headers));
                    break;
                }
                case "answerCall": {
                    ensureMicrophone();
                    String id = requiredString(method, "callId", true);
                    String filePath = optionalString(method, "recordFilePath");
                    dispatch(result, () -> attachedEngine.answerCall(id, filePath));
                    break;
                }
                case "rejectCall": {
                    String id = requiredString(method, "callId", true);
                    String reason = optionalString(method, "reason");
                    dispatch(result, () -> attachedEngine.rejectCall(id, reason));
                    break;
                }
                case "hangUpCall":
                case "holdCall":
                case "resumeCall":
                case "stopRecording": {
                    String id = requiredString(method, "callId", true);
                    dispatch(result, () -> {
                        switch (method.method) {
                            case "hangUpCall": attachedEngine.hangUpCall(id); break;
                            case "holdCall": attachedEngine.holdCall(id); break;
                            case "resumeCall": attachedEngine.resumeCall(id); break;
                            case "stopRecording": attachedEngine.stopRecording(id); break;
                            default: throw new AssertionError("Unreachable addressed call operation");
                        }
                    });
                    break;
                }
                case "sendDtmf": {
                    String id = requiredString(method, "callId", true);
                    String tone = requiredString(method, "tone", false);
                    dispatch(result, () -> attachedEngine.sendDtmf(id, tone));
                    break;
                }
                case "transferCall": {
                    String id = requiredString(method, "callId", true);
                    String uri = requiredString(method, "uri", true);
                    dispatch(result, () -> attachedEngine.transferCall(id, uri));
                    break;
                }
                case "transferCallToCall": {
                    String id = requiredString(method, "callId", true);
                    String target = requiredString(method, "targetCallId", true);
                    dispatch(result, () -> attachedEngine.transferCallToCall(id, target));
                    break;
                }
                case "setDoNotDisturb": {
                    boolean enabled = requiredBoolean(method, "enabled");
                    dispatch(result, () -> attachedEngine.setDoNotDisturb(enabled));
                    break;
                }
                case "startRecording": {
                    String id = requiredString(method, "callId", true);
                    String filePath = requiredString(method, "filePath", false);
                    dispatch(result, () -> attachedEngine.startRecording(id, filePath));
                    break;
                }
                case "startConferenceRecording": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    String filePath = requiredString(method, "filePath", false);
                    dispatch(result, () -> attachedEngine.startConferenceRecording(conferenceId, filePath));
                    break;
                }
                case "stopConferenceRecording": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    dispatch(result, () -> attachedEngine.stopConferenceRecording(conferenceId));
                    break;
                }
                case "getConferenceStatistics": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    dispatchValue(result, () -> attachedEngine.getConferenceStatistics(conferenceId));
                    break;
                }
                case "createConference": {
                    List<String> ids = requiredStringList(method, "callIds", 8);
                    dispatchValue(result, () -> attachedEngine.createConference(ids));
                    break;
                }
                case "addConferenceCall":
                case "removeConferenceCall": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    String callId = requiredString(method, "callId", true);
                    dispatch(result, () -> {
                        if ("addConferenceCall".equals(method.method)) {
                            attachedEngine.addConferenceCall(conferenceId, callId);
                        } else {
                            attachedEngine.removeConferenceCall(conferenceId, callId);
                        }
                    });
                    break;
                }
                case "leaveConference": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    dispatch(result, () -> attachedEngine.leaveConference(conferenceId));
                    break;
                }
                case "rejoinConference": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    dispatch(result, () -> attachedEngine.rejoinConference(conferenceId));
                    break;
                }
                case "getConference":
                    dispatchValue(result, attachedEngine::getConference);
                    break;
                case "endConference": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    dispatch(result, () -> attachedEngine.endConference(conferenceId));
                    break;
                }
                case "getAudioDevices":
                    dispatchValue(result, attachedEngine::getAudioDevices);
                    break;
                case "setAudioDevices": {
                    String inputId = optionalString(method, "inputId");
                    String outputId = optionalString(method, "outputId");
                    String callId = optionalString(method, "callId");
                    dispatch(result, () -> {
                        if (callId == null) attachedEngine.setAudioDevices(inputId, outputId);
                        else attachedEngine.setCallAudioDevices(callId, inputId, outputId);
                    });
                    break;
                }
                case "getCallStatistics": {
                    String id = requiredString(method, "callId", true);
                    dispatchValue(result, () -> attachedEngine.getCallStatistics(id));
                    break;
                }
                case "getAudioCodecs":
                    dispatchValue(result, attachedEngine::getAudioCodecs);
                    break;
                case "setAudioCodecs": {
                    List<String> ids = requiredStringList(method, "codecIds", 256);
                    dispatch(result, () -> attachedEngine.setAudioCodecs(ids));
                    break;
                }
                case "setNatPolicy": {
                    String stunServer = optionalString(method, "stunServer");
                    boolean iceEnabled = requiredBoolean(method, "iceEnabled");
                    String turnHost = optionalString(method, "turnHost");
                    if (turnHost == null) {
                        dispatch(result, () -> attachedEngine.setNatPolicy(stunServer, iceEnabled));
                        break;
                    }
                    Long port = optionalInteger(method, "turnPort");
                    if (port == null) {
                        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Missing turnPort.");
                    }
                    String username = requiredString(method, "turnUsername", false);
                    String password = requiredString(method, "turnPassword", false);
                    String transport = requiredString(method, "turnTransport", false);
                    dispatch(result, () -> attachedEngine.setTurnNatPolicy(
                            stunServer, iceEnabled, turnHost, port, username, password, transport));
                    break;
                }
                case "setLogLevel": {
                    String level = optionalString(method, "level");
                    dispatch(result, () -> attachedEngine.setLogLevel(level));
                    break;
                }
                case "setMediaEncryption": {
                    String encryption = requiredString(method, "encryption", false);
                    boolean mandatory = requiredBoolean(method, "mandatory");
                    dispatch(result, () -> attachedEngine.setMediaEncryption(encryption, mandatory));
                    break;
                }
                case "getCallHeader": {
                    String id = requiredString(method, "callId", true);
                    String name = requiredString(method, "name", false);
                    dispatchValue(result, () -> attachedEngine.getCallHeader(id, name));
                    break;
                }
                case "setAudioProcessing": {
                    Boolean echo = optionalBoolean(method, "echoCancellation");
                    Boolean noise = optionalBoolean(method, "noiseSuppression");
                    Boolean gain = optionalBoolean(method, "automaticGain");
                    dispatch(result, () -> attachedEngine.setAudioProcessing(echo, noise, gain));
                    break;
                }
                case "setSpeakerGain": {
                    double decibels = requiredNumber(method, "decibels");
                    dispatch(result, () -> attachedEngine.setSpeakerGain(decibels));
                    break;
                }
                case "setCallSpeakerMuted": {
                    String id = requiredString(method, "callId", true);
                    boolean muted = requiredBoolean(method, "muted");
                    dispatch(result, () -> attachedEngine.setCallSpeakerMuted(id, muted));
                    break;
                }
                case "setDtmfMode": {
                    String mode = requiredString(method, "mode", false);
                    dispatch(result, () -> attachedEngine.setDtmfMode(mode));
                    break;
                }
                case "setTlsPolicy": {
                    String path = optionalString(method, "rootCertificatesPath");
                    boolean verifyServer = requiredBoolean(method, "verifyServer");
                    dispatch(result, () -> attachedEngine.setTlsPolicy(path, verifyServer));
                    break;
                }
                case "setMicrophoneGain": {
                    double decibels = requiredNumber(method, "decibels");
                    dispatch(result, () -> attachedEngine.setMicrophoneGain(decibels));
                    break;
                }
                case "setRingtone": {
                    String filePath = optionalString(method, "filePath");
                    dispatch(result, () -> attachedEngine.setRingtone(filePath));
                    break;
                }
                case "setRingerDevice":
                    dispatch(result, attachedEngine::setRingerDevice);
                    break;
                case "setConferenceMicrophoneMuted": {
                    String conferenceId = requiredString(method, "conferenceId", true);
                    boolean muted = requiredBoolean(method, "muted");
                    dispatch(result, () -> attachedEngine.setConferenceMicrophoneMuted(conferenceId, muted));
                    break;
                }
                case "getConferenceAudioSummary":
                    dispatchValue(result, attachedEngine::getConferenceAudioSummary);
                    break;
                case "startPlayback": {
                    String filePath = requiredString(method, "filePath", false);
                    Long startMs = optionalInteger(method, "startMs");
                    Long endMs = optionalInteger(method, "endMs");
                    dispatch(result, () -> attachedEngine.startPlayback(
                            filePath, startMs == null ? 0L : startMs, endMs));
                    break;
                }
                case "stopPlayback":
                    dispatch(result, attachedEngine::stopPlayback);
                    break;
                case "isPlaybackActive":
                    dispatchValue(result, attachedEngine::isPlaybackActive);
                    break;
                case "setUserAgent": {
                    String name = requiredString(method, "name", false);
                    String version = requiredString(method, "version", false);
                    dispatch(result, () -> attachedEngine.setUserAgent(name, version));
                    break;
                }
                case "refreshRegistration": {
                    // Dart sends no arguments to refresh every account.
                    String accountId = method.arguments == null ? null : optionalString(method, "accountId");
                    dispatch(result, () -> attachedEngine.refreshRegistration(accountId));
                    break;
                }
                case "startForegroundService":
                    host().startService(context, failure -> {
                        if (failure == null) result.success(null);
                        else result.error(failure.code, failure.getMessage(), null);
                    });
                    break;
                case "stopForegroundService":
                    if (SipHost.kept != null) SipHost.kept.stopService();
                    result.success(null);
                    break;
                case "isForegroundServiceRunning":
                    result.success(SipHost.isServiceRunning());
                    break;
                case "requestNotificationPermission":
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) result.success(true);
                    else requestPermission(Manifest.permission.POST_NOTIFICATIONS, result);
                    break;
                case "canUseFullScreenIntent":
                    result.success(LinphoneCallService.canUseFullScreenIntent(context));
                    break;
                case "openFullScreenIntentSettings":
                    openFullScreenIntentSettings();
                    result.success(null);
                    break;
                case "setRecordingDirectory": {
                    String directoryPath = optionalString(method, "directoryPath");
                    dispatch(result, () -> attachedEngine.setRecordingDirectory(directoryPath));
                    break;
                }
                case "takeEndedCalls":
                    dispatchValue(result, attachedEngine::takeEndedCalls);
                    break;
                case "setIncomingCallTimeout": {
                    Long seconds = optionalInteger(method, "seconds");
                    if (seconds == null) {
                        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Missing seconds.");
                    }
                    dispatch(result, () -> attachedEngine.setIncomingCallTimeout(seconds));
                    break;
                }
                case "setCallMicrophoneMuted": {
                    String id = requiredString(method, "callId", true);
                    boolean muted = requiredBoolean(method, "muted");
                    dispatch(result, () -> attachedEngine.setCallMicrophoneMuted(id, muted));
                    break;
                }
                case "shutdown":
                    host().stopService();
                    dispatch(result, attachedEngine::shutdown);
                    break;
                default:
                    result.notImplemented();
            }
        } catch (LinphoneSipEngine.Failure failure) {
            result.error(failure.code, failure.getMessage(), null);
        } catch (RuntimeException | LinkageError failure) {
            result.error("SDK_ERROR", "Could not complete the SIP operation.", null);
        }
    }

    private void dispatch(MethodChannel.Result result, Runnable command) {
        dispatchValue(result, () -> {
            command.run();
            return null;
        });
    }

    private void dispatchValue(MethodChannel.Result result, Supplier<Object> command) {
        if (!host.worker.post(() -> {
            try {
                result.success(command.get());
            } catch (LinphoneSipEngine.Failure failure) {
                result.error(failure.code, failure.getMessage(), null);
            } catch (RuntimeException | LinkageError failure) {
                // Do not leak SDK messages that might contain SIP identifiers.
                result.error("SDK_ERROR", "Liblinphone could not complete the operation.", null);
            }
        })) {
            result.error("SDK_UNAVAILABLE", "The SIP worker has stopped.", null);
        }
    }

    // Below API 34 there is no such setting: full screen is always allowed.
    private void openFullScreenIntentSettings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return;
        Intent settings = new Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                Uri.fromParts("package", context.getPackageName(), null));
        try {
            if (activity != null) activity.getActivity().startActivity(settings);
            else context.startActivity(settings.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        } catch (ActivityNotFoundException missing) {
            throw new LinphoneSipEngine.Failure("UNSUPPORTED", "This device has no full-screen call setting.");
        }
    }

    private void completePublicPermissionRequest(String permission, MethodChannel.Result result) {
        try {
            requestPermission(permission, result);
        } catch (LinphoneSipEngine.Failure failure) {
            result.error(failure.code, failure.getMessage(), null);
        } catch (RuntimeException failure) {
            result.error("SDK_ERROR", "Could not request an Android SDK permission.", null);
        }
    }

    private void requestPermission(String permission, MethodChannel.Result result) {
        if (hasPermission(permission)) {
            result.success(true);
            return;
        }
        if (activity == null) {
            throw new LinphoneSipEngine.Failure(
                    "ACTIVITY_UNAVAILABLE", "Open the app to grant the requested permission.");
        }
        if (permissionResult != null) {
            throw new LinphoneSipEngine.Failure(
                    "PERMISSION_PENDING", "An Android SDK permission request is already open.");
        }
        permissionResult = result;
        pendingPermission = permission;
        try {
            activity.getActivity().requestPermissions(
                    new String[] {permission}, SDK_PERMISSION_REQUEST);
        } catch (RuntimeException failure) {
            permissionResult = null;
            pendingPermission = null;
            throw failure;
        }
    }

    private boolean hasPermission(String permission) {
        return permission != null && context != null && context.checkSelfPermission(permission)
                == PackageManager.PERMISSION_GRANTED;
    }

    private void ensureMicrophone() {
        if (!hasPermission(Manifest.permission.RECORD_AUDIO)) {
            throw new LinphoneSipEngine.Failure(
                    "MIC_PERMISSION", "Grant microphone permission before calling.");
        }
    }

    private static Object readArgument(MethodCall method, String name) {
        if (!(method.arguments instanceof Map)) {
            throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Expected a map of arguments.");
        }
        return ((Map<?, ?>) method.arguments).get(name);
    }

    private static String optionalString(MethodCall method, String name) {
        Object argument = readArgument(method, name);
        if (argument == null) return null;
        if (argument instanceof String && !((String) argument).trim().isEmpty()) {
            return (String) argument;
        }
        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Invalid " + name + ".");
    }

    private static boolean requiredBoolean(MethodCall method, String name) {
        Object argument = readArgument(method, name);
        if (argument instanceof Boolean) return (Boolean) argument;
        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", name + " must be a boolean.");
    }

    private static Boolean optionalBoolean(MethodCall method, String name) {
        return readArgument(method, name) == null ? null : requiredBoolean(method, name);
    }

    private static double requiredNumber(MethodCall method, String name) {
        Object argument = readArgument(method, name);
        if (argument instanceof Number) return ((Number) argument).doubleValue();
        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", name + " must be a number.");
    }

    // The engine checks the names and values.
    private static Map<String, String> optionalHeaders(MethodCall method) {
        Object argument = readArgument(method, "headers");
        if (argument == null) return null;
        if (!(argument instanceof Map)) {
            throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Invalid headers.");
        }
        Map<String, String> headers = new LinkedHashMap<>();
        for (Map.Entry<?, ?> entry : ((Map<?, ?>) argument).entrySet()) {
            if (!(entry.getKey() instanceof String) || !(entry.getValue() instanceof String)) {
                throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Invalid headers.");
            }
            headers.put((String) entry.getKey(), (String) entry.getValue());
        }
        return headers;
    }

    // Dart integers arrive as Integer or Long, depending on their size.
    private static Long optionalInteger(MethodCall method, String name) {
        Object argument = readArgument(method, name);
        if (argument == null) return null;
        if (argument instanceof Integer || argument instanceof Long) return ((Number) argument).longValue();
        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", name + " must be an integer.");
    }

    private static List<String> requiredStringList(MethodCall method, String name, int limit) {
        Object argument = readArgument(method, name);
        if (!(argument instanceof List) || ((List<?>) argument).size() > limit) {
            throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Choose up to " + limit + " IDs.");
        }
        List<String> result = new ArrayList<>();
        for (Object item : (List<?>) argument) {
            if (!(item instanceof String) || ((String) item).trim().isEmpty()) {
                throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Invalid " + name + ".");
            }
            result.add((String) item);
        }
        return result;
    }

    private static String requiredString(MethodCall method, String name, boolean trim) {
        Object argument = readArgument(method, name);
        if (argument instanceof String) {
            String value = (String) argument;
            if (trim) value = value.trim();
            if (!value.isEmpty()) return value;
        }
        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "Missing or invalid " + name + ".");
    }
}
