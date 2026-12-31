package dev.riaz.linphone_sdk_flutter_android;

import android.os.Handler;

import org.linphone.core.AudioDevice;
import org.linphone.core.Core;
import org.linphone.core.Player;
import org.linphone.core.PlayerListener;

/** Plays one local file outside of calls. Use it on the engine's looper only. */
final class ManagedPlayback {
    // The SDK seeks to a byte, which can split a sample. A multiple of 40 ms is a
    // whole number of samples at every usual rate, 11025 and 22050 Hz included.
    private static final long SEEK_STEP_MS = 40L;
    private static final long MIN_CHECK_MS = 10L;

    private final Handler worker;
    private final Runnable checkEnd = this::checkEnd;
    private Player player;
    private PlayerListener listener;
    private long endMs;

    ManagedPlayback(Handler worker) {
        this.worker = worker;
    }

    boolean isActive() {
        return player != null;
    }

    void start(Core core, String path, long startMs, Long end) {
        AudioDevice output = core.getDefaultOutputAudioDevice();
        Player next = core.createLocalPlayer(output == null ? null : output.getId(), null, null);
        if (next == null) {
            throw new LinphoneSipEngine.Failure("AUDIO_DEVICE_UNAVAILABLE", "There is no speaker for the playback.");
        }
        try {
            int duration = next.open(path) == 0 ? next.getDuration() : 0;
            if (duration <= 0) {
                throw new LinphoneSipEngine.Failure("PLAYBACK_FILE_ERROR", "The SDK cannot play this file.");
            }
            if (startMs >= duration) {
                throw new LinphoneSipEngine.Failure("INVALID_ARGUMENT", "The start is after the end of the file.");
            }
            long position = startMs - startMs % SEEK_STEP_MS;
            if (position > 0 && next.seek((int) position) != 0) {
                throw new LinphoneSipEngine.Failure("SDK_REJECTED", "The SDK could not seek in the file.");
            }
            stop();
            // The SDK must not lose the player inside its own callback.
            PlayerListener reached = source -> worker.post(() -> {
                if (player == next) stop();
            });
            next.addListener(reached);
            player = next;
            listener = reached;
            if (next.start() != 0) {
                throw new LinphoneSipEngine.Failure("SDK_REJECTED", "The SDK could not start the playback.");
            }
            if (end != null && end < duration) {
                endMs = end;
                worker.postDelayed(checkEnd, Math.max(MIN_CHECK_MS, end - position));
            }
        } catch (RuntimeException | LinkageError failure) {
            if (player == next) stop();
            else next.close();
            throw failure;
        }
    }

    // The file position follows the sound card, which can start late.
    private void checkEnd() {
        if (player == null) return;
        long left = endMs - player.getCurrentPosition();
        if (left <= 0) stop();
        else worker.postDelayed(checkEnd, Math.max(MIN_CHECK_MS, left));
    }

    void stop() {
        Player closing = player;
        if (closing == null) return;
        worker.removeCallbacks(checkEnd);
        player = null;
        try {
            closing.removeListener(listener);
        } finally {
            listener = null;
            closing.close();
        }
    }
}
