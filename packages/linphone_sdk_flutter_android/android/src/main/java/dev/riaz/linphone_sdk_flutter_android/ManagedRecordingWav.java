package dev.riaz.linphone_sdk_flutter_android;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;

/** Checks the on-disk result, rather than trusting the SIP recording flag alone. */
final class ManagedRecordingWav {
    private static final int RIFF = 0x52494646;
    private static final int WAVE = 0x57415645;
    private static final int FMT = 0x666d7420;
    private static final int DATA = 0x64617461;

    private ManagedRecordingWav() {}

    static boolean isFinalized(File file) {
        try (RandomAccessFile input = new RandomAccessFile(file, "r")) {
            long size = input.length();
            if (size <= 44 || input.readInt() != RIFF) return false;
            long riffSize = readUint32(input);
            if (input.readInt() != WAVE) return false;
            // 5.5.49 writes a new file's header over its first 44 bytes of
            // audio, and the RIFF size is four bytes short. The data size is
            // then the size of the whole file.
            boolean headerOverAudio = riffSize == size + 32;
            if (!headerOverAudio && riffSize != size - 8 && riffSize != size - 12) return false;
            int blockAlignment = 0;
            while (size - input.getFilePointer() >= 8) {
                int chunk = input.readInt();
                long bytes = readUint32(input);
                long body = input.getFilePointer();
                boolean overlapped = headerOverAudio && chunk == DATA && body == 44 && bytes == size;
                if (bytes > size - body && !overlapped) return false;
                if (chunk == FMT) {
                    if (bytes < 16 || readUint16(input) != 1) return false; // PCM
                    int channels = readUint16(input);
                    long sampleRate = readUint32(input);
                    long byteRate = readUint32(input);
                    blockAlignment = readUint16(input);
                    int bitsPerSample = readUint16(input);
                    if (channels <= 0 || sampleRate == 0 || bitsPerSample != 16
                            || blockAlignment != channels * 2 || byteRate != sampleRate * blockAlignment) {
                        return false;
                    }
                } else if (chunk == DATA) {
                    return bytes > 0 && blockAlignment > 0 && bytes % blockAlignment == 0;
                }
                input.seek(body + bytes + (bytes & 1L));
            }
        } catch (IOException ignored) {
            // An absent, unfinalized or unreadable file is not a recording.
        }
        return false;
    }

    private static int readUint16(RandomAccessFile input) throws IOException {
        return Short.toUnsignedInt(Short.reverseBytes(input.readShort()));
    }

    private static long readUint32(RandomAccessFile input) throws IOException {
        return Integer.toUnsignedLong(Integer.reverseBytes(input.readInt()));
    }
}
