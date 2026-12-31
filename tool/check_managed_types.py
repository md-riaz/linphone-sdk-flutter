#!/usr/bin/env python3
"""Compile the public facade's positive and negative type contracts."""
from pathlib import Path
import argparse
import subprocess
import tempfile

PACKAGE = Path(__file__).resolve().parents[1] / "packages/linphone_sdk_flutter"
ARGS = """
import 'package:linphone_sdk_flutter/linphone_sdk_flutter.dart';
const sip = LinphoneSdk();
const call = SipCallId('c1');
const conference = SipConferenceId('m1');
const device = SipAudioDeviceId('d1');
const account = SipAccountId('a1');
final path = SipRecordingPath('/tmp/lab.wav');
"""

POSITIVE = ARGS + """
Future<void> valid() async {
  final SipCallId id = await sip.dialCall(Uri.parse('sip:100@example.test'), recordFilePath: path);
  await sip.sendDtmf(id, SipDtmfTone.digit5);
  await sip.startRecording(id, path);
  await sip.addConferenceCall(conference, call);
  await sip.setAudioDevices(outputId: device);
  await sip.removeAccount(account);
}
"""

NEGATIVE = ARGS + """
Future<void> invalid() async {
  await sip.holdCall(conference);
  await sip.endConference(call);
  await sip.sendDtmf(call, '5');
  await sip.startRecording(call, '/tmp/lab.wav');
  await sip.setAudioDevices(outputId: call);
  await sip.dialCall('sip:100@example.test');
  await sip.removeAccount(call);
}
"""


def analyze(dart, file):
    return subprocess.run(
        [dart, "analyze", str(file)], cwd=PACKAGE, text=True, capture_output=True,
    )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--dart", default="dart")
    args = p.parse_args()
    with tempfile.TemporaryDirectory(dir=PACKAGE, prefix=".managed-type-fixture-") as tmp:
        check = Path(tmp) / "check.dart"
        check.write_text(POSITIVE)
        valid = analyze(args.dart, check)
        if valid.returncode:
            raise SystemExit(valid.stdout + valid.stderr)
        check.write_text(NEGATIVE)
        invalid = analyze(args.dart, check)
        details = invalid.stdout + invalid.stderr
        if not invalid.returncode or details.count("argument_type_not_assignable") != 7:
            raise SystemExit(details)
    print("PASS facade type contract: 7 ID/input mismatches rejected at analysis time.")


if __name__ == "__main__":
    main()
