import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/src/session_mode.dart';

void main() {
  test('an active managed SDK blocks advanced mode until shutdown', () {
    final gate = NativeSdkModeGate()..claimManaged();
    expect(gate.claimAdvanced, throwsStateError);
    gate.managedShutdownCompleted(gate.beginManagedShutdown());
    expect(gate.claimAdvanced, returnsNormally);
  });

  test('a stale shutdown completion never releases a newer registration', () {
    final gate = NativeSdkModeGate()..claimManaged();
    final oldShutdown = gate.beginManagedShutdown();
    gate.claimManaged();
    gate.managedShutdownCompleted(oldShutdown);
    expect(gate.claimAdvanced, throwsStateError);
  });

  test('advanced mode prevents subsequent managed activation', () {
    final gate = NativeSdkModeGate()..claimAdvanced();
    expect(gate.claimAdvanced, returnsNormally);
    expect(gate.claimManaged, throwsStateError);
    expect(gate.requireManagedAvailable, throwsStateError);
  });
}
