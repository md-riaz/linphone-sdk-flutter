package dev.riaz.linphone_sdk_flutter_android;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

import org.linphone.core.LogLevel;
import org.linphone.core.LoggingService;
import org.linphone.core.LoggingServiceListener;

/**
 * SDK log entries on their way to Flutter. Any thread may use it: the SDK writes
 * from its own threads, which only queue here and never log.
 */
final class SipLogs implements LoggingServiceListener {
    static final int LIMIT = 1000;
    private static final Pattern CREDENTIALS = Pattern.compile(
            "(?im)^((?:Proxy-)?Authorization[ \\t]*:)[^\\r\\n]*(?:\\r?\\n[ \\t]+\\S[^\\r\\n]*)*");
    private static final Pattern MEDIA_KEY = Pattern.compile("(?im)^a=crypto:[^\\r\\n]*(?:\\r?\\n)?");
    // SDP capability negotiation carries the same keys in a=acap lines.
    private static final Pattern INLINE_KEY = Pattern.compile("(?i)(inline:)[^\\r\\n]*");

    private final Runnable wake;
    private final ArrayDeque<Map<String, Object>> entries = new ArrayDeque<>();
    private int dropped;
    // A wake-up that has not yet led to an empty queue.
    private boolean signalled;
    /** error, warning, info or debug; null while logs are off. */
    private volatile String level;

    /** {@code wake} runs when entries arrive in an empty queue. */
    SipLogs(Runnable wake) {
        this.wake = wake;
    }

    void setLevel(String wanted) {
        level = wanted;
    }

    String level() {
        return level;
    }

    /** The SDK levels that {@code wanted} includes. */
    static int mask(String wanted) {
        int mask = LogLevel.Fatal.toInt() | LogLevel.Error.toInt();
        int rank = rank(wanted);
        if (rank > 0) mask |= LogLevel.Warning.toInt();
        if (rank > 1) mask |= LogLevel.Message.toInt();
        if (rank > 2) mask |= LogLevel.Debug.toInt() | LogLevel.Trace.toInt();
        return mask;
    }

    private static int rank(String wanted) {
        switch (wanted) {
            case "error": return 0;
            case "warning": return 1;
            case "info": return 2;
            case "debug": return 3;
            default: throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT",
                    "Use log level error, warning, info, or debug.");
        }
    }

    private static String name(LogLevel severity) {
        if (severity == LogLevel.Error || severity == LogLevel.Fatal) return "error";
        if (severity == LogLevel.Warning) return "warning";
        return severity == LogLevel.Message ? "info" : "debug";
    }

    /** Without the values of SIP credentials and the SRTP keys of SDP. */
    static String redact(String message) {
        String clean = CREDENTIALS.matcher(message).replaceAll("$1 <removed>");
        clean = MEDIA_KEY.matcher(clean).replaceAll("");
        return INLINE_KEY.matcher(clean).replaceAll("$1 <removed>");
    }

    @Override public void onLogMessageWritten(
            LoggingService service, String domain, LogLevel severity, String message) {
        String wanted = level;
        if (wanted == null || message == null) return;
        String named = name(severity);
        if (rank(named) > rank(wanted)) return;
        Map<String, Object> entry = entry(named, domain, redact(message));
        boolean first;
        synchronized (this) {
            if (entries.size() == LIMIT) {
                entries.removeFirst();
                ++dropped;
            }
            entries.addLast(entry);
            first = !signalled;
            signalled = true;
        }
        if (first) wake.run();
    }

    private static Map<String, Object> entry(String named, String domain, String message) {
        Map<String, Object> entry = new HashMap<>();
        entry.put("type", "log");
        entry.put("level", named);
        if (domain != null && !domain.trim().isEmpty()) entry.put("domain", domain);
        entry.put("message", message);
        entry.put("timeMs", System.currentTimeMillis());
        return entry;
    }

    /** Up to {@code limit} of the oldest entries, after a note about any dropped ones. */
    synchronized List<Map<String, Object>> drain(int limit) {
        List<Map<String, Object>> batch = new ArrayList<>();
        if (dropped > 0) {
            batch.add(entry("warning", "linphone_sdk_flutter", dropped + " log entries were dropped"));
            dropped = 0;
        }
        while (!entries.isEmpty() && batch.size() < limit) batch.add(entries.removeFirst());
        signalled = !entries.isEmpty();
        return batch;
    }

    synchronized boolean isEmpty() {
        return entries.isEmpty();
    }

    synchronized void clear() {
        entries.clear();
        dropped = 0;
        signalled = false;
    }
}
