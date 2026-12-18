package dev.riaz.linphone_sdk_flutter_android;

import android.content.res.AssetManager;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Callers only resolve exact Java signatures present in the pinned build asset. */
final class AndroidPublicSdkCatalog {
    static final String SDK_VERSION = "5.5.49";
    private static final String PACKAGE = "org.linphone.core.";
    private static final String ASSET = "linphone_sdk_flutter_android/public-sdk-catalog.json";

    final String version;
    final String aarSha256;
    final Map<String, Set<String>> operations;
    final Map<String, Set<String>> callbacks;
    final Map<String, String> listenerTypes;
    private final Map<String, Set<Integer>> nullableArguments;
    final int excludedCount;
    private final Map<String, Method> cache = new LinkedHashMap<>();

    AndroidPublicSdkCatalog(AssetManager assets) throws IOException, JSONException {
        JSONObject manifest;
        try (InputStream stream = assets.open(ASSET);
                ByteArrayOutputStream bytes = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[8192];
            for (int n; (n = stream.read(buffer)) != -1;) bytes.write(buffer, 0, n);
            manifest = new JSONObject(new String(bytes.toByteArray(), StandardCharsets.UTF_8));
        }
        version = manifest.getString("sdkVersion");
        aarSha256 = manifest.getString("aarSha256");
        if (!SDK_VERSION.equals(version)
                || !"8e4af381eabe8e330f52dbad795aa0190b328878ecf4861088bd66ff6ecd8ff1".equals(aarSha256)) {
            throw new IOException("Android SDK catalog does not match its pinned artifact");
        }
        operations = readSets(manifest.getJSONObject("operations"));
        callbacks = readSets(manifest.getJSONObject("callbacks"));
        listenerTypes = new LinkedHashMap<>();
        JSONObject types = manifest.getJSONObject("listenerTypes");
        for (java.util.Iterator<String> it = types.keys(); it.hasNext();) {
            String key = it.next();
            listenerTypes.put(key, types.getString(key));
        }
        nullableArguments = new LinkedHashMap<>();
        JSONObject nullable = manifest.getJSONObject("nullableArguments");
        for (java.util.Iterator<String> it = nullable.keys(); it.hasNext();) {
            String key = it.next();
            JSONArray indexes = nullable.getJSONArray(key);
            Set<Integer> allowed = new LinkedHashSet<>();
            for (int i = 0; i < indexes.length(); i++) allowed.add(indexes.getInt(i));
            nullableArguments.put(key, allowed);
        }
        excludedCount = manifest.getJSONArray("excluded").length();
    }

    Map<String, Object> describe() {
        Map<String, Object> data = new LinkedHashMap<>();
        data.put("sdkVersion", version);
        data.put("aarSha256", aarSha256);
        data.put("operations", describeSets(operations));
        data.put("callbacks", describeSets(callbacks));
        data.put("listenerTypes", new LinkedHashMap<>(listenerTypes));
        data.put("operationCount", count(operations));
        data.put("callbackCount", count(callbacks));
        data.put("excludedCount", excludedCount);
        return data;
    }

    boolean acceptsNull(String operation, int index) {
        Set<Integer> indexes = nullableArguments.get(operation);
        return indexes != null && indexes.contains(index);
    }

    Method resolve(String owner, String operation) throws ReflectiveOperationException {
        Set<String> allowlist = operations.get(owner);
        if (allowlist == null || !allowlist.contains(operation)) return null;
        Method cached = cache.get(operation);
        if (cached != null) return cached;
        for (Method method : trustedClass(owner).getMethods()) {
            if (!Modifier.isStatic(method.getModifiers()) && id(owner, method).equals(operation)) {
                cache.put(operation, method);
                return method;
            }
        }
        throw new NoSuchMethodException("Pinned Android SDK operation is missing");
    }

    Class<?> ownerClass(String owner) throws ClassNotFoundException {
        if (!operations.containsKey(owner) && !callbacks.containsKey(owner)) {
            throw new ClassNotFoundException("Unlisted Android SDK object");
        }
        return trustedClass(owner);
    }

    Class<?> listenerClass(String owner) throws ClassNotFoundException {
        String type = listenerTypes.get(owner);
        if (type == null) throw new ClassNotFoundException("Unlisted Android SDK listener");
        return trustedClass(type);
    }

    static String sdkType(Class<?> type) {
        String name = type.getName();
        return name.startsWith(PACKAGE) ? name.substring(PACKAGE.length()) : name;
    }

    static String id(String owner, Method method) {
        StringBuilder id = new StringBuilder(owner).append('#').append(method.getName()).append('(');
        for (Class<?> parameter : method.getParameterTypes()) id.append(descriptor(parameter));
        return id.append(')').append(descriptor(method.getReturnType())).toString();
    }

    private static String descriptor(Class<?> type) {
        if (type.isArray()) return type.getName().replace('.', '/');
        if (type == void.class) return "V";
        if (type == boolean.class) return "Z";
        if (type == byte.class) return "B";
        if (type == char.class) return "C";
        if (type == short.class) return "S";
        if (type == int.class) return "I";
        if (type == long.class) return "J";
        if (type == float.class) return "F";
        if (type == double.class) return "D";
        return "L" + type.getName().replace('.', '/') + ";";
    }

    private static Class<?> trustedClass(String name) throws ClassNotFoundException {
        // Only called with bridge-defined or generated catalog values, not caller selectors.
        return Class.forName(PACKAGE + name, false, AndroidPublicSdkCatalog.class.getClassLoader());
    }

    private static Map<String, Set<String>> readSets(JSONObject input) throws JSONException {
        Map<String, Set<String>> result = new LinkedHashMap<>();
        for (java.util.Iterator<String> it = input.keys(); it.hasNext();) {
            String type = it.next();
            JSONArray values = input.getJSONArray(type);
            Set<String> entries = new LinkedHashSet<>();
            for (int i = 0; i < values.length(); i++) entries.add(values.getString(i));
            result.put(type, entries);
        }
        return result;
    }

    private static Map<String, List<String>> describeSets(Map<String, Set<String>> entries) {
        Map<String, List<String>> result = new LinkedHashMap<>();
        for (Map.Entry<String, Set<String>> entry : entries.entrySet()) {
            result.put(entry.getKey(), new ArrayList<>(entry.getValue()));
        }
        return result;
    }

    private static int count(Map<String, Set<String>> entries) {
        int total = 0;
        for (Set<String> values : entries.values()) total += values.size();
        return total;
    }
}
