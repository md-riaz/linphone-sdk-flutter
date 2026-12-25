#!/usr/bin/env bash
# Run the local conference rules against a real SDK build on loopback with
# virtual audio. Needs LINPHONE_SDK_ROOT, a C++ compiler and pulseaudio.
set -euo pipefail
sdk=${LINPHONE_SDK_ROOT:?Set LINPHONE_SDK_ROOT to the build_sdk_linux.sh prefix}
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
pulse=
cleanup() {
  [[ -z $pulse ]] || kill "$pulse" 2>/dev/null || true
  rm -rf -- "$work"
}
trap cleanup EXIT
libdir=$sdk/lib
[[ -e $libdir/liblinphone.so ]] || libdir=$sdk/lib64
c++ -std=c++17 -Wall -Wextra -Werror -I"$sdk/include" "$here/verify_local_conference.cc" \
  -L"$libdir" -llinphone -lbctoolbox -Wl,-rpath,"$libdir" -Wl,-rpath-link,"$libdir" -o "$work/verify"

# A private audio server: the host microphone plays a tone, its speaker is mute.
# module-sine-source would deliver sound in one-second bursts with gaps.
mkdir -m 700 "$work/run" "$work/files"
export XDG_RUNTIME_DIR=$work/run HOME=$work PULSE_SERVER=unix:$work/run/native
pulseaudio -n --daemonize=no --exit-idle-time=-1 --use-pid-file=no \
  -L "module-native-protocol-unix socket=$work/run/native auth-anonymous=1" \
  -L "module-null-sink sink_name=speaker" \
  -L "module-null-sink sink_name=tone rate=48000 channels=1" \
  -L "module-sine sink=tone frequency=1500" \
  -L "module-remap-source source_name=microphone master=tone.monitor" \
  >"$work/pulse.log" 2>&1 &
pulse=$!
for _ in $(seq 50); do [[ -S $work/run/native ]] && break; sleep 0.1; done
[[ -S $work/run/native ]] || { cat "$work/pulse.log" >&2; exit 1; }
timeout 170 "$work/verify" "$work/files"
