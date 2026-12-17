package dev.riaz.linphone_sdk_flutter_android;

import android.Manifest;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

import org.linphone.core.Core;
import org.linphone.core.Factory;
import org.linphone.core.GlobalState;

import java.lang.reflect.Array;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicLong;

/** Owned Android Looper bridge for the vendor's generated Java SDK. */
final class AndroidPublicSdkChannel implements MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private static final String METHODS = "linphone_sdk_flutter_android/public_sdk";
    private static final String EVENTS = "linphone_sdk_flutter_android/public_sdk/events";
    private static final AtomicLong NEXT_ID = new AtomicLong(1L);
    private static final int HANDLE_LIMIT = 65536;
    private static final int SUBSCRIPTION_LIMIT = 1024;

    interface PermissionRequest {
        void request(String permission, MethodChannel.Result result);
    }

    private final Context context;
    private final PermissionRequest permissions;
    private final Handler worker;
    private final Handler main;
    private final MethodChannel methods;
    private final EventChannel events;
    private final Map<Long, Entry> handles = new LinkedHashMap<>();
    private final IdentityHashMap<Object, Entry> byIdentity = new IdentityHashMap<>();
    private final Map<Long, Subscription> subscriptions = new LinkedHashMap<>();
    private AndroidPublicSdkCatalog catalog;
    private Core core;
    private Entry coreHandle;
    private Entry factoryHandle;
    private volatile boolean closing;
    private volatile boolean fenced;

    // Flutter sink/lifecycle are changed only on the platform thread. The generation
    // lets the worker discard events from an earlier listener without touching it.
    private EventChannel.EventSink sink;
    private volatile long sinkGeneration;
    private volatile long sessionGeneration;

    AndroidPublicSdkChannel(Context context, BinaryMessenger messenger, Handler worker, Handler main,
                            PermissionRequest permissions) {
        this.context = context;
        this.permissions = permissions;
        this.worker = worker;
        this.main = main;
        methods = new MethodChannel(messenger, METHODS);
        events = new EventChannel(messenger, EVENTS);
        methods.setMethodCallHandler(this);
        events.setStreamHandler(this);
    }

    /** Call on the Flutter platform thread before queuing final worker cleanup. */
    void detach() {
        sinkGeneration++;
        sessionGeneration++;
        sink = null;
        methods.setMethodCallHandler(null);
        events.setStreamHandler(null);
    }

    /** Call later on the SDK Looper after queued operations have finished. */
    void disposeOnWorker() {
        close();
    }

    @Override public void onListen(Object arguments, EventChannel.EventSink events) {
        sinkGeneration++;
        sink = events;
    }

    @Override public void onCancel(Object arguments) {
        sinkGeneration++;
        sink = null;
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "requestMicrophonePermission":
                permissions.request(Manifest.permission.RECORD_AUDIO, result);
                break;
            case "requestCameraPermission":
                permissions.request(Manifest.permission.CAMERA, result);
                break;
            case "describe":
            case "open":
            case "invoke":
            case "release":
            case "subscribe":
            case "unsubscribe":
            case "close":
                if (!worker.post(() -> execute(call, result))) {
                    result.error("ANDROID_SDK_UNAVAILABLE", "The Android SDK Looper has stopped.", null);
                }
                break;
            default:
                result.notImplemented();
        }
    }

    private void execute(MethodCall call, MethodChannel.Result result) {
        try {
            Object outcome;
            switch (call.method) {
                case "describe": outcome = catalog().describe(); break;
                case "open": outcome = open(); break;
                case "invoke":
                    outcome = invoke(entry(read(call, "target")), requireString(read(call, "operation")),
                            requireList(read(call, "arguments")));
                    break;
                case "release": release(entry(read(call, "target"))); outcome = null; break;
                case "subscribe": outcome = subscribe(entry(read(call, "target"))); break;
                case "unsubscribe": unsubscribe(requireId(read(call, "subscription"))); outcome = null; break;
                case "close": close(); outcome = null; break;
                default: result.notImplemented(); return;
            }
            result.success(outcome);
        } catch (Failure failure) {
            result.error(failure.code, failure.getMessage(), null);
        } catch (Exception | LinkageError failure) {
            // SDK exception messages can include credentials, contact data, or file paths.
            result.error("ANDROID_SDK_ERROR", "The Android SDK could not complete this operation.", null);
        }
    }

    private AndroidPublicSdkCatalog catalog() throws Exception {
        if (catalog == null) catalog = new AndroidPublicSdkCatalog(context.getAssets());
        return catalog;
    }

    private Map<String, Object> open() throws Exception {
        if (core != null || fenced) throw failure("ANDROID_SDK_IN_USE", "Close the previous public SDK session first.");
        catalog(); // Validate the pinned API before claiming process-wide ownership.
        if (!AndroidCoreOwnership.claim(this)) {
            throw failure("SDK_IN_USE", "Another session is using the Android SIP SDK.");
        }

        try {
            Factory factory = Factory.instance();
            Core created = factory.createCoreWithConfig(factory.createConfig(null), context);
            core = created;
            if (!catalog.version.equals(created.getVersion())) {
                throw failure("ANDROID_SDK_VERSION_MISMATCH",
                        "The loaded Android SDK version does not match the pinned public API.");
            }
            // The vendor AndroidPlatformHelper captures this worker's Looper at creation.
            created.setAutoIterateEnabled(true);
            created.setPushNotificationEnabled(false);
            created.verifyServerCertificates(true);
            created.verifyServerCn(true);
            if (created.start() != 0) {
                throw failure("ANDROID_SDK_START_FAILED", "Liblinphone could not start.");
            }
            factoryHandle = keep(factory, "Factory");
            coreHandle = keep(created, "Core");
            sessionGeneration++;
            Map<String, Object> opened = new LinkedHashMap<>();
            opened.put("core", coreHandle.wire());
            opened.put("factory", factoryHandle.wire());
            return opened;
        } catch (RuntimeException | LinkageError failure) {
            try {
                close();
            } catch (RuntimeException | LinkageError suppressed) {
                // Keep the process lease if the vendor core could not be stopped safely.
            }
            throw failure;
        }
    }

    private Entry entry(Object id) {
        requireSession();
        Entry target = handles.get(requireId(id));
        if (target == null) throw failure("ANDROID_SDK_HANDLE_INVALID", "Unknown or released SDK object handle.");
        return target;
    }

    private Object invoke(Entry target, String operation, List<?> args) throws Exception {
        AndroidPublicSdkCatalog pinned = catalog();
        Method method = pinned.resolve(target.type, operation);
        if (method == null) {
            throw failure("ANDROID_SDK_OPERATION_UNSUPPORTED", "The operation is not in the pinned SDK allowlist.");
        }
        Class<?>[] types = method.getParameterTypes();
        if (types.length != args.size()) {
            throw failure("ANDROID_SDK_ARGUMENT", "The SDK operation argument count does not match its signature.");
        }
        Object[] nativeArgs = new Object[types.length];
        for (int i = 0; i < types.length; i++) {
            Object input = args.get(i);
            if (input == null && !pinned.acceptsNull(operation, i)) {
                throw failure("ANDROID_SDK_ARGUMENT", "This SDK argument is not nullable.");
            }
            nativeArgs[i] = decode(input, types[i]);
        }
        try {
            return encode(method.invoke(target.value, nativeArgs), method.getReturnType());
        } catch (InvocationTargetException failure) {
            // Do not reveal a vendor exception or its potentially sensitive message.
            throw failure("ANDROID_SDK_CALL_FAILED", "Liblinphone rejected the selected SDK operation.");
        }
    }

    private void requireSession() {
        if (core == null || closing || fenced) {
            throw failure("ANDROID_SDK_NOT_OPEN", "Open an Android public SDK session first.");
        }
    }

    private void release(Entry target) {
        if (target == coreHandle || target == factoryHandle) {
            throw failure("ANDROID_SDK_HANDLE_PINNED", "Core and Factory handles belong to the session.");
        }
        for (Subscription subscription : subscriptions.values()) {
            if (subscription.target == target) {
                throw failure("ANDROID_SDK_SUBSCRIBED", "Unsubscribe the SDK object before releasing it.");
            }
        }
        handles.remove(target.id);
        byIdentity.remove(target.value);
    }

    private long subscribe(Entry target) throws Exception {
        if (subscriptions.size() >= SUBSCRIPTION_LIMIT) {
            throw failure("ANDROID_SDK_SUBSCRIPTION_LIMIT", "Unsubscribe before adding more SDK listeners.");
        }
        AndroidPublicSdkCatalog pinned = catalog();
        Set<String> callbacks = pinned.callbacks.get(target.type);
        if (callbacks == null) {
            throw failure("ANDROID_SDK_LISTENER_UNSUPPORTED", "This SDK object has no available listener.");
        }
        Class<?> listenerClass = pinned.listenerClass(target.type);
        Class<?> ownerClass = pinned.ownerClass(target.type);
        Method add = ownerClass.getMethod("addListener", listenerClass);
        Method remove = ownerClass.getMethod("removeListener", listenerClass);
        long id = NEXT_ID.getAndIncrement();
        String listenerName = pinned.listenerTypes.get(target.type);
        Object listener = Proxy.newProxyInstance(listenerClass.getClassLoader(), new Class<?>[] {listenerClass},
                (proxy, method, args) -> {
                    if (method.getDeclaringClass() == Object.class) {
                        switch (method.getName()) {
                            case "equals": return proxy == args[0];
                            case "hashCode": return System.identityHashCode(proxy);
                            default: return "LinphoneAndroidPublicListener";
                        }
                    }
                    String invocation = AndroidPublicSdkCatalog.id(listenerName, method);
                    if (callbacks.contains(invocation)) callback(id, invocation, method, args);
                    return null;
                });
        Subscription subscription = new Subscription(target, remove, listener);
        subscriptions.put(id, subscription);
        try {
            add.invoke(target.value, listener);
        } catch (ReflectiveOperationException | RuntimeException failure) {
            subscription.active = false;
            try {
                subscription.remove();
                subscriptions.remove(id);
            } catch (ReflectiveOperationException | RuntimeException ignored) {
                // Retain the registration so close() can retry removing it.
            }
            throw failure("ANDROID_SDK_LISTENER_FAILED", "Could not register the SDK listener.");
        }
        return id;
    }

    private void unsubscribe(long id) {
        requireSession();
        Subscription subscription = subscriptions.get(id);
        if (subscription == null) {
            throw failure("ANDROID_SDK_LISTENER_INVALID", "Unknown or removed SDK listener.");
        }
        subscription.active = false;
        try {
            subscription.remove();
            subscriptions.remove(id);
        } catch (ReflectiveOperationException | RuntimeException failure) {
            subscription.active = true;
            throw failure("ANDROID_SDK_LISTENER_FAILED", "Could not remove the SDK listener.");
        }
    }

    private void callback(long id, String methodId, Method method, Object[] args) {
        // Never serialize borrowed JNI references on a thread not owning the core.
        // Deliver an explicit event-stream diagnostic rather than a misleading payload.
        if (closing || fenced) return;
        if (Looper.myLooper() != worker.getLooper()) {
            emitError("ANDROID_SDK_CALLBACK_THREAD",
                    "A vendor SDK callback arrived outside the owning Android Looper.");
            return;
        }
        Subscription subscription = subscriptions.get(id);
        if (subscription == null || !subscription.active) return;
        try {
            Class<?>[] types = method.getParameterTypes();
            List<Object> values = new ArrayList<>(types.length);
            for (int i = 0; i < types.length; i++) values.add(encode(args[i], types[i]));
            Map<String, Object> event = new LinkedHashMap<>();
            event.put("subscription", id);
            event.put("method", methodId);
            event.put("arguments", values);
            long generation = sinkGeneration;
            long session = sessionGeneration;
            main.post(() -> {
                if (subscription.active && generation == sinkGeneration
                        && session == sessionGeneration && sink != null) {
                    sink.success(event);
                }
            });
        } catch (RuntimeException | LinkageError failure) {
            emitError("ANDROID_SDK_CALLBACK_ENCODING", "Could not encode the SDK callback.");
        }
    }

    private void emitError(String code, String message) {
        long generation = sinkGeneration;
        long session = sessionGeneration;
        main.post(() -> {
            if (generation == sinkGeneration && session == sessionGeneration && sink != null) {
                sink.error(code, message, null);
            }
        });
    }

    private void close() {
        closing = true;
        sessionGeneration++;
        try {
            // Remove callbacks before stopping the core. Always attempt all removals
            // and the stop even if an individual listener registration misbehaves.
            for (Subscription registration : subscriptions.values()) {
                registration.active = false;
                try {
                    registration.remove();
                } catch (ReflectiveOperationException | RuntimeException ignored) {
                    // The core stop below is still required.
                }
            }
            subscriptions.clear();
            if (core != null) {
                GlobalState state = core.getGlobalState();
                if (state == GlobalState.On) core.stop();
                state = core.getGlobalState();
                if (state != GlobalState.Off && state != GlobalState.Ready) {
                    throw failure("ANDROID_SDK_STOP_FAILED", "The Android Core did not finish stopping.");
                }
            }
            core = null;
            fenced = false;
            AndroidCoreOwnership.release(this);
        } catch (RuntimeException | LinkageError failure) {
            // No second Core may take over possibly live process-wide SDK structures.
            fenced = true;
            throw failure("ANDROID_SDK_STOP_FAILED", "The Android Core did not finish stopping.");
        } finally {
            handles.clear();
            byIdentity.clear();
            coreHandle = null;
            factoryHandle = null;
            closing = false;
        }
    }

    private Entry keep(Object value, String type) {
        Entry existing = byIdentity.get(value);
        if (existing != null) {
            if (!existing.type.equals(type)) {
                throw failure("ANDROID_SDK_HANDLE_TYPE_CONFLICT",
                        "Liblinphone returned one SDK object with two incompatible declared types.");
            }
            return existing;
        }
        if (handles.size() >= HANDLE_LIMIT) {
            throw failure("ANDROID_SDK_HANDLE_LIMIT", "Release unneeded SDK object handles before continuing.");
        }
        Entry entry = new Entry(NEXT_ID.getAndIncrement(), type, value);
        handles.put(entry.id, entry);
        byIdentity.put(value, entry);
        return entry;
    }

    private Object encode(Object value, Class<?> type) {
        if (value == null) return null;
        if (type.isEnum()) return ((Enum<?>) value).name();
        if (type == byte[].class) return ((byte[]) value).clone();
        if (type.isArray()) {
            int n = Array.getLength(value);
            List<Object> values = new ArrayList<>(n);
            for (int i = 0; i < n; i++) values.add(encode(Array.get(value, i), type.getComponentType()));
            return values;
        }
        if (type == char.class) return (int) ((Character) value).charValue();
        if (type == byte.class || type == short.class) return ((Number) value).intValue();
        if (type == float.class) return ((Number) value).doubleValue();
        if (type.isPrimitive() || type == String.class) return value;
        return keep(value, AndroidPublicSdkCatalog.sdkType(type)).wire();
    }

    @SuppressWarnings({"rawtypes", "unchecked"})
    private Object decode(Object input, Class<?> type) {
        if (input == null) {
            if (!type.isPrimitive()) return null;
            throw failure("ANDROID_SDK_ARGUMENT", "A primitive SDK argument cannot be null.");
        }
        if (type == String.class || type == boolean.class || type == byte[].class) {
            if (type == String.class && input instanceof String
                    || type == boolean.class && input instanceof Boolean
                    || type == byte[].class && input instanceof byte[]) return input;
            throw failure("ANDROID_SDK_ARGUMENT", "The SDK argument type does not match its signature.");
        }
        if (type.isEnum()) {
            try {
                return Enum.valueOf((Class<? extends Enum>) type, requireString(input));
            } catch (IllegalArgumentException failure) {
                throw failure("ANDROID_SDK_ARGUMENT", "Invalid SDK enum value.");
            }
        }
        if (type.isArray()) {
            List<?> inputList = requireList(input);
            Class<?> component = type.getComponentType();
            Object array = Array.newInstance(component, inputList.size());
            for (int i = 0; i < inputList.size(); i++) {
                Object element = inputList.get(i);
                if (element == null) {
                    throw failure("ANDROID_SDK_ARGUMENT", "SDK arrays cannot contain null channel values.");
                }
                Array.set(array, i, decode(element, component));
            }
            return array;
        }
        if (type == float.class || type == double.class) {
            if (!(input instanceof Number)) throw failure("ANDROID_SDK_ARGUMENT", "Expected an SDK number.");
            if (type == float.class) return ((Number) input).floatValue();
            return ((Number) input).doubleValue();
        }
        if (type.isPrimitive()) {
            long value = requireInteger(input);
            if (type == long.class) return value;
            if (type == int.class && value >= Integer.MIN_VALUE && value <= Integer.MAX_VALUE) return (int) value;
            if (type == byte.class && value >= Byte.MIN_VALUE && value <= Byte.MAX_VALUE) return (byte) value;
            if (type == short.class && value >= Short.MIN_VALUE && value <= Short.MAX_VALUE) return (short) value;
            if (type == char.class && value >= Character.MIN_VALUE && value <= Character.MAX_VALUE) return (char) value;
            throw failure("ANDROID_SDK_ARGUMENT", "The SDK integer is outside the declared type range.");
        }
        if (input instanceof Map) {
            Map<?, ?> token = (Map<?, ?>) input;
            Entry object = entry(token.get("handle"));
            if (object.type.equals(token.get("type")) && type.isInstance(object.value)) return object.value;
        }
        throw failure("ANDROID_SDK_ARGUMENT", "The SDK object handle type does not match its signature.");
    }

    private static Object read(MethodCall call, String key) {
        if (call.arguments instanceof Map) return ((Map<?, ?>) call.arguments).get(key);
        throw failure("ANDROID_SDK_ARGUMENT", "Expected a map of SDK arguments.");
    }

    private static String requireString(Object value) {
        if (value instanceof String) return (String) value;
        throw failure("ANDROID_SDK_ARGUMENT", "Expected an SDK string.");
    }

    private static List<?> requireList(Object value) {
        if (value instanceof List) return (List<?>) value;
        throw failure("ANDROID_SDK_ARGUMENT", "Expected a list of SDK arguments.");
    }

    private static long requireInteger(Object value) {
        if (value instanceof Integer || value instanceof Long) return ((Number) value).longValue();
        throw failure("ANDROID_SDK_ARGUMENT", "Expected an SDK integer.");
    }

    private static long requireId(Object value) {
        long id = requireInteger(value);
        if (id > 0) return id;
        throw failure("ANDROID_SDK_ARGUMENT", "SDK handles are positive integers.");
    }

    private static Failure failure(String code, String message) {
        return new Failure(code, message);
    }

    private static final class Failure extends RuntimeException {
        private static final long serialVersionUID = 1L;
        final String code;

        Failure(String code, String message) {
            super(message);
            this.code = code;
        }
    }

    private static final class Entry {
        final long id;
        final String type;
        final Object value;

        Entry(long id, String type, Object value) {
            this.id = id;
            this.type = type;
            this.value = value;
        }

        Map<String, Object> wire() {
            Map<String, Object> token = new LinkedHashMap<>(2);
            token.put("handle", id);
            token.put("type", type);
            return token;
        }
    }

    private static final class Subscription {
        final Entry target;
        final Method remove;
        final Object listener;
        volatile boolean active = true;

        Subscription(Entry target, Method remove, Object listener) {
            this.target = target;
            this.remove = remove;
            this.listener = listener;
        }

        void remove() throws ReflectiveOperationException {
            remove.invoke(target.value, listener);
        }
    }
}
