package android.os;

import java.util.ArrayList;
import java.util.List;

/** Host stand-in for the android.jar stub, which only throws. Tests run its tasks. */
public class Handler {
    private final List<Runnable> posted = new ArrayList<>();
    private final List<Runnable> delayed = new ArrayList<>();

    public Handler() {}

    public Handler(Looper looper) {}

    public final boolean post(Runnable task) {
        return posted.add(task);
    }

    public final boolean postDelayed(Runnable task, long delayMs) {
        return delayed.add(task);
    }

    public final void removeCallbacks(Runnable task) {
        posted.remove(task);
        delayed.remove(task);
    }

    /** Runs what was posted until now. */
    public final void runPosted() {
        run(posted);
    }

    /** Runs what waits for a delay, as if it had passed. Returns how many ran. */
    public final int runDelayed() {
        return run(delayed);
    }

    private static int run(List<Runnable> queue) {
        List<Runnable> due = new ArrayList<>(queue);
        queue.clear();
        due.forEach(Runnable::run);
        return due.size();
    }
}
