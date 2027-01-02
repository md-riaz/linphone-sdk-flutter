#!/usr/bin/env bash
# Validate exact catalog signatures and owner fencing without starting JNI or SIP.
set -euo pipefail
if [[ $# -ne 2 ]]; then
    echo "Usage: $0 <official-linphone-sdk-android-5.5.49.aar> <android-36/android.jar>" >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd)
sdk=$1
android_jar=$2
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

catalog="$root/android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json"
python3 "$root/tool/generate_android_public_sdk.py" "$sdk" --output "$work/regenerated.json"
cmp "$catalog" "$work/regenerated.json"
unzip -p "$sdk" classes.jar > "$work/linphone.jar"
python3 - "$catalog" > "$work/signatures.tsv" <<'PY'
import json
import sys
with open(sys.argv[1], encoding='utf-8') as source:
    data = json.load(source)
for group, kind in [('operations', 'operation'), ('callbacks', 'callback')]:
    for signatures in data[group].values():
        for signature in signatures:
            print(f'{kind}\t{signature}')
for owner, listener in data['listenerTypes'].items():
    print(f'listener\t{owner}\t{listener}')
PY

src="$root/android/src/main/java/dev/riaz/linphone_sdk_flutter_android"
classpath="$android_jar:$work/linphone.jar"
javac --release 17 -Werror -Xlint:all -cp "$classpath" -d "$work/classes" \
    "$src/AndroidPublicSdkCatalog.java" "$src/AndroidCoreOwnership.java" \
    "$root/tool/VerifyAndroidPublicSdk.java"
java -cp "$work/classes:$classpath" \
    dev.riaz.linphone_sdk_flutter_android.VerifyAndroidPublicSdk "$work/signatures.tsv"

# The managed fixture uses Java SDK interfaces only. No native code, live
# accounts, device installation or SIP traffic is involved.
javac --release 17 -Werror -Xlint:all -cp "$work/classes:$classpath" -d "$work/classes" \
    "$root/tool/host/android/os/Handler.java" "$root/tool/host/android/os/HandlerThread.java" \
    "$root/tool/host/android/os/Looper.java" "$root/tool/host/LinphoneCallService.java" \
    "$src/SipHost.java" "$root/tool/VerifySipHost.java" "$src/ManagedRecordingWav.java" \
    "$src/ConferenceAudioSummary.java" "$src/SipLogs.java" "$src/ManagedPlayback.java" "$src/LinphoneSipEngine.java" \
    "$src/ForegroundServicePolicy.java" "$root/tool/VerifyForegroundServicePolicy.java" \
    "$root/tool/VerifyManagedRecordingWav.java" "$root/tool/VerifyManagedSipEngine.java"
java -cp "$work/classes:$classpath" \
    dev.riaz.linphone_sdk_flutter_android.VerifyManagedRecordingWav
java -cp "$work/classes:$classpath" \
    dev.riaz.linphone_sdk_flutter_android.VerifyManagedSipEngine
java -cp "$work/classes:$classpath" \
    dev.riaz.linphone_sdk_flutter_android.VerifyForegroundServicePolicy
java -cp "$work/classes:$classpath" \
    dev.riaz.linphone_sdk_flutter_android.VerifySipHost
