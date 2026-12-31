package dev.riaz.linphone_sdk_flutter_android;

import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

import org.linphone.core.LogLevel;
import org.linphone.core.LoggingService;
import org.linphone.core.LoggingServiceListener;

/** Audio quality of one conference. Use it on the engine's looper only. */
final class ConferenceAudioSummary {
    /**
     * Audio faults that the SDK reports only as log text. The SDK also calls this
     * on its media threads. It keeps numbers, never text.
     */
    static final class Faults implements LoggingServiceListener {
        private static final String MIXER_CUT = "Too much data in channel ";
        private static final String JITTER_RESET = "Jitter buffer stays unconverged";
        private static final String TICKER_LATE = "We are late of ";

        private final AtomicInteger mixerCuts = new AtomicInteger();
        private final AtomicLong mixerCutMs = new AtomicLong();
        private final AtomicInteger jitterBufferResets = new AtomicInteger();
        private final AtomicInteger worstTickerDelayMs = new AtomicInteger();

        /** The two log levels that carry the messages below. */
        static boolean readable(LoggingService service) {
            int needed = LogLevel.Warning.toInt() | LogLevel.Error.toInt();
            return service != null && (service.getLogLevelMask() & needed) == needed;
        }

        @Override public void onLogMessageWritten(
                LoggingService service, String domain, LogLevel level, String message) {
            if (message == null) return;
            if (level == LogLevel.Warning) {
                if (message.startsWith(MIXER_CUT)) {
                    int dropped = numberAfter(message, message.indexOf(", ") + 2);
                    if (dropped < 0) return;
                    mixerCuts.incrementAndGet();
                    mixerCutMs.addAndGet(dropped);
                    return;
                }
                int late = message.indexOf(TICKER_LATE);
                if (late >= 0) {
                    worstTickerDelayMs.accumulateAndGet(
                            numberAfter(message, late + TICKER_LATE.length()), Math::max);
                }
            } else if (level == LogLevel.Error && message.startsWith(JITTER_RESET)) {
                jitterBufferResets.incrementAndGet();
            }
        }

        /** The decimal number at this position, or -1. */
        private static int numberAfter(String message, int start) {
            int value = -1;
            for (int i = start; i < message.length() && i < start + 9; ++i) {
                int digit = message.charAt(i) - '0';
                if (digit < 0 || digit > 9) break;
                value = Math.max(value, 0) * 10 + digit;
            }
            return value;
        }

        void reset() {
            mixerCuts.set(0);
            mixerCutMs.set(0);
            jitterBufferResets.set(0);
            worstTickerDelayMs.set(0);
        }

        private void copyTo(Map<String, Object> target) {
            target.put("mixerCuts", mixerCuts.get());
            target.put("mixerCutMs", mixerCutMs.get());
            target.put("jitterBufferResets", jitterBufferResets.get());
            target.put("worstTickerDelayMs", worstTickerDelayMs.get());
        }
    }

    // Statistics key of one leg, then the summary key of its highest value.
    private static final String[][] WORST = {
            {"lossPercent", "worstLossPercent"},
            {"latePercent", "worstLatePercent"},
            {"remoteLossPercent", "worstRemoteLossPercent"},
            {"roundTripMs", "worstRoundTripMs"},
            {"jitterBufferMs", "worstJitterBufferMs"},
    };

    private final String conferenceId;
    private final Faults faults;
    private final long startedAt = System.nanoTime();
    private final Set<String> legs = new HashSet<>();
    private final Map<String, Object> worst = new HashMap<>();
    private boolean faultsReadable;
    private Map<String, Object> ended;

    ConferenceAudioSummary(String conferenceId, Faults faults, boolean faultsReadable) {
        this.conferenceId = conferenceId;
        this.faults = faults;
        this.faultsReadable = faultsReadable;
    }

    void addLegs(Collection<?> callIds) {
        for (Object id : callIds) legs.add((String) id);
    }

    /** Takes one leg as in the conference statistics; unmeasured values are absent. */
    void sample(Map<String, Object> leg) {
        for (String[] keys : WORST) {
            Double value = (Double) leg.get(keys[0]);
            if (value == null) continue;
            Double highest = (Double) worst.get(keys[1]);
            if (highest == null || value > highest) worst.put(keys[1], value);
        }
    }

    /** Counts that missed messages for a while would be wrong, so they are dropped. */
    void hideFaults() {
        faultsReadable = false;
    }

    /** Freezes the summary. Later calls change nothing. */
    void end() {
        if (ended == null) ended = toMap();
    }

    Map<String, Object> toMap() {
        if (ended != null) return ended;
        Map<String, Object> summary = new HashMap<>(worst);
        summary.put("conferenceId", conferenceId);
        summary.put("durationMs", (System.nanoTime() - startedAt) / 1_000_000L);
        summary.put("legCount", legs.size());
        if (faultsReadable) faults.copyTo(summary);
        return summary;
    }
}
