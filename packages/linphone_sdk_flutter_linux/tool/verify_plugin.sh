#!/usr/bin/env bash
# Run the compiled Linux plugin against a real SDK build on loopback with
# virtual audio, without a Flutter app or a display. Needs LINPHONE_SDK_ROOT,
# FLUTTER_ENGINE_ROOT (.../artifacts/engine/linux-x64 in a Flutter SDK), GTK 3
# headers, a C++ compiler and pulseaudio.
set -euo pipefail
sdk=${LINPHONE_SDK_ROOT:?Set LINPHONE_SDK_ROOT to the build_sdk_linux.sh prefix}
engine=${FLUTTER_ENGINE_ROOT:?Set FLUTTER_ENGINE_ROOT to the engine artifacts directory}
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
started=()
cleanup() {
  [[ ${#started[@]} -eq 0 ]] || kill "${started[@]}" 2>/dev/null || true
  rm -rf -- "$work"
}
trap cleanup EXIT
libdir=$sdk/lib
[[ -e $libdir/liblinphone.so ]] || libdir=$sdk/lib64
read -ra gtk <<<"$(pkg-config --cflags --libs gtk+-3.0)"
c++ -std=c++17 -Wall -Wextra -Werror -I"$sdk/include" -I"$engine" -I"$here/../linux/include" \
  "$here/verify_plugin.cc" "$here/../linux/linphone_sdk_flutter_linux_plugin.cc" "${gtk[@]}" \
  -L"$engine" -lflutter_linux_gtk -L"$libdir" -llinphone -lmediastreamer2 -lortp -lbctoolbox -ldl -pthread \
  -Wl,-rpath,"$engine" -Wl,-rpath,"$libdir" -Wl,-rpath-link,"$libdir" -o "$work/verify"

# A private audio server with two outputs. Both are captured, so that the test
# can tell what the host plays and where.
mkdir -m 700 "$work/run" "$work/files"
export XDG_RUNTIME_DIR=$work/run HOME=$work PULSE_SERVER=unix:$work/run/native
pulseaudio -n --daemonize=no --exit-idle-time=-1 --use-pid-file=no \
  -L "module-native-protocol-unix socket=$work/run/native auth-anonymous=1" \
  -L "module-null-sink sink_name=speaker rate=16000 channels=1" \
  -L "module-null-sink sink_name=bell rate=16000 channels=1" \
  -L "module-null-sink sink_name=tone rate=48000 channels=1" \
  -L "module-sine sink=tone frequency=1500" \
  -L "module-remap-source source_name=microphone master=tone.monitor" \
  >"$work/pulse.log" 2>&1 &
started+=($!)
for _ in $(seq 50); do [[ -S $work/run/native ]] && break; sleep 0.1; done
[[ -S $work/run/native ]] || { cat "$work/pulse.log" >&2; exit 1; }
for sink in speaker bell; do
  parec --device="$sink.monitor" --format=s16le --rate=16000 --channels=1 --latency-msec=20 --raw \
    >"$work/files/$sink.raw" 2>/dev/null &
  started+=($!)
done
timeout 170 "$work/verify" "$work/files"
