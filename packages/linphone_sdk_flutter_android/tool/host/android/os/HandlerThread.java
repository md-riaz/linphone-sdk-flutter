package android.os;

/** Host stand-in: the stand-in Handler runs no tasks on a thread. */
public class HandlerThread extends Thread {
    public HandlerThread(String name) {
        super(name);
    }

    public Looper getLooper() {
        return Looper.getMainLooper();
    }

    public boolean quitSafely() {
        return true;
    }
}
