package dev.riaz.linphone_sdk_flutter_android;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.nio.file.Path;

/** Offline host verification: no Android instance, SDK Core, or media required. */
public final class VerifyManagedRecordingWav {
    public static void main(String[] args) throws Exception {
        Path tmp = Files.createTempFile("linphone-wav-contract-", ".wav");
        try {
            verify(tmp, fixture(16, false, 16, 16, 1), true, "standard PCM16");
            verify(tmp, fixture(16, true, 16, 16, 2), true, "5.5.49 RIFF size");
            verify(tmp, overlapped(16, 60), true, "5.5.49 header over audio");
            verify(tmp, overlapped(16, 64), false, "header over truncated audio");
            verify(tmp, overlapped(0, 44), false, "header over audio, nothing left");
            verify(tmp, fixture(0, false, 0, 16, 1), false, "header only");
            verify(tmp, fixture(16, false, 100, 16, 1), false, "truncated data");
            verify(tmp, fixture(15, false, 15, 16, 1), false, "partial PCM frame");
            verify(tmp, fixture(16, false, 16, 8, 1), false, "not PCM16");
            verify(tmp, new byte[45], false, "not WAV");
            System.out.println("PASS: ten managed Android WAV finalization fixtures.");
        } finally {
            Files.deleteIfExists(tmp);
        }
    }

    private static byte[] fixture(int actual, boolean linphone, int declared, int bits, int channels) {
        int frame = channels * bits / 8;
        return ByteBuffer.allocate(44 + actual).order(ByteOrder.LITTLE_ENDIAN)
                .putInt(0x46464952).putInt(actual + (linphone ? 32 : 36))
                .putInt(0x45564157).putInt(0x20746D66).putInt(16)
                .putShort((short) 1).putShort((short) channels).putInt(8000).putInt(8000 * frame)
                .putShort((short) frame).putShort((short) bits)
                .putInt(0x61746164).putInt(declared).array();
    }

    // The SDK writes audio from offset 0 and puts the header on top at the end.
    private static byte[] overlapped(int actual, int written) {
        byte[] file = fixture(actual, true, written, 16, 1);
        ByteBuffer.wrap(file).order(ByteOrder.LITTLE_ENDIAN).putInt(4, written + 32);
        return file;
    }

    private static void verify(Path p, byte[] bytes, boolean expected, String label) throws Exception {
        Files.write(p, bytes);
        if (ManagedRecordingWav.isFinalized(p.toFile()) != expected) {
            throw new AssertionError("WAV fixture failed: " + label);
        }
    }

    private VerifyManagedRecordingWav() {}
}
