package android.os;

/** Host stand-in for the android.jar stub, which only throws. */
public final class Looper {
    private static final Looper MAIN = new Looper();

    public static Looper getMainLooper() {
        return MAIN;
    }
}
