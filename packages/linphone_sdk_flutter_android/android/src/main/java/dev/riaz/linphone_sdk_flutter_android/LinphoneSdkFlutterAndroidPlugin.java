package dev.riaz.linphone_sdk_flutter_android;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;

import java.util.HashMap;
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
                   EventChannel.StreamHandler, PluginRegistry.RequestPermissionsResultListener {
    private static final String METHODS = "linphone_sdk_flutter/methods";
    private static final String EVENTS = "linphone_sdk_flutter/events";
    private static final int SDK_PERMISSION_REQUEST = 57081;
    private final Handler main = new Handler(Looper.getMainLooper());

    // Flutter lifecycle, permission callbacks and the sink are owned by main.
    private Context context;
    private ActivityPluginBinding activity;
    private MethodChannel methods;
    private EventChannel events;
    private EventChannel.EventSink sink;
    private MethodChannel.Result permissionResult;
    private String pendingPermission;
    private Handler worker;
    private HandlerThread thread;
    private LinphoneSipEngine engine;
    private AndroidPublicSdkChannel publicSdk;
    private volatile long listenerGeneration;

    @Override public void onAttachedToEngine(FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        thread = new HandlerThread("linphone-flutter");
        thread.start();
        Handler attachedWorker = new Handler(thread.getLooper());
        worker = attachedWorker;
        engine = new LinphoneSipEngine(context, attachedWorker,
                (kind, state) -> queueEvent(attachedWorker, kind, state));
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
        LinphoneSipEngine closingEngine = engine;
        AndroidPublicSdkChannel closingPublicSdk = publicSdk;
        closingPublicSdk.detach();
        worker.post(() -> {
            try {
                try {
                    closingPublicSdk.disposeOnWorker();
                } finally {
                    closingEngine.close();
                }
            } catch (RuntimeException | LinkageError failure) {
                // The Flutter engine has detached; there is no caller to signal.
            } finally {
                closingThread.quitSafely();
            }
        });
        context = null;
        worker = null;
        thread = null;
        engine = null;
        publicSdk = null;
    }

    @Override public void onAttachedToActivity(ActivityPluginBinding binding) {
        activity = binding;
        binding.addRequestPermissionsResultListener(this);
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
        if (activity != null) activity.removeRequestPermissionsResultListener(this);
        activity = null;
        if (permissionResult != null) {
            permissionResult.error(
                    "ACTIVITY_UNAVAILABLE", "The permission request was interrupted.", null);
            permissionResult = null;
            pendingPermission = null;
        }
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
        LinphoneSipEngine attachedEngine = engine;
        if (worker != null) worker.post(() -> {
            if (generation != listenerGeneration) return;
            try {
                attachedEngine.replayState(
                        (kind, state) -> main.post(() -> publish(generation, kind, state)));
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

    private void queueEvent(Handler origin, String kind, String state) {
        long generation = listenerGeneration;
        main.post(() -> {
            if (worker == origin) publish(generation, kind, state);
        });
    }

    private void publish(long generation, String kind, String state) {
        if (sink == null || generation != listenerGeneration) return;
        Map<String, String> event = new HashMap<>(2);
        event.put("kind", kind);
        event.put("state", state);
        sink.success(event);
    }

    @Override public void onMethodCall(MethodCall method, MethodChannel.Result result) {
        if (worker == null) {
            result.error("SDK_UNAVAILABLE", "The Flutter engine is detached.", null);
            return;
        }

        try {
            LinphoneSipEngine attachedEngine = engine;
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
                case "register": {
                    String identity = requiredString(method, "identity", true);
                    String registrar = requiredString(method, "registrar", true);
                    String username = requiredString(method, "username", true);
                    String password = requiredString(method, "password", false);
                    String transport = requiredString(method, "transport", true);
                    dispatch(result, () -> attachedEngine.register(
                            identity, registrar, username, password, transport));
                    break;
                }
                case "unregister":
                    dispatch(result, attachedEngine::unregister);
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
                    Object muted = readArgument(method, "muted");
                    if (!(muted instanceof Boolean)) {
                        throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "muted must be a boolean.");
                    }
                    dispatch(result, () -> attachedEngine.mute((Boolean) muted));
                    break;
                }
                case "shutdown":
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
        if (!worker.post(() -> {
            try {
                command.run();
                result.success(null);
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
