package dev.riaz.linphone_sdk_flutter_android;

import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.Map;

/** JVM host contract proof. No SDK object, JNI library, or SIP connection is started. */
public final class VerifyAndroidPublicSdk {
    private static final String SDK = "org.linphone.core.";

    public static void main(String[] args) throws Exception {
        Map<String, Map<String, Method>> cache = new HashMap<>();
        int operations = 0;
        int callbacks = 0;
        int listeners = 0;
        for (String line : Files.readAllLines(Path.of(args[0]))) {
            String[] fields = line.split("\t");
            if (fields[0].equals("listener")) {
                Class<?> owner = load(fields[1]);
                Class<?> listener = load(fields[2]);
                owner.getMethod("addListener", listener);
                owner.getMethod("removeListener", listener);
                listeners++;
                continue;
            }
            String operation = fields[1];
            int split = operation.indexOf('#');
            String owner = operation.substring(0, split);
            Map<String, Method> methods = cache.get(owner);
            if (methods == null) {
                methods = new HashMap<>();
                for (Method method : load(owner).getMethods()) {
                    methods.put(AndroidPublicSdkCatalog.id(owner, method), method);
                }
                cache.put(owner, methods);
            }
            Method method = methods.get(operation);
            if (method == null || Modifier.isStatic(method.getModifiers())) {
                throw new AssertionError("Unresolvable generated signature: " + operation);
            }
            if (fields[0].equals("callback")) {
                if (method.getReturnType() != Void.TYPE) throw new AssertionError(operation);
                callbacks++;
            } else {
                operations++;
            }
        }

        // The same process-global token is used by both Android clients.
        Object first = new Object();
        Object second = new Object();
        if (!AndroidCoreOwnership.claim(first) || AndroidCoreOwnership.claim(second)) {
            throw new AssertionError("Overlapping Core owners accepted");
        }
        AndroidCoreOwnership.release(second);
        if (AndroidCoreOwnership.claim(second)) throw new AssertionError("Wrong owner released");
        AndroidCoreOwnership.release(first);
        if (!AndroidCoreOwnership.claim(second)) throw new AssertionError("Closed lease not reusable");
        AndroidCoreOwnership.release(second);
        System.out.printf("PASS: %,d operations, %,d callbacks, %d listener pairs, process owner fence%n",
                operations, callbacks, listeners);
    }

    private static Class<?> load(String type) throws ClassNotFoundException {
        return Class.forName(SDK + type, false, VerifyAndroidPublicSdk.class.getClassLoader());
    }
}
