import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_message_device_tracker.dart';

void main() {
  test('同场接通和邀请乱序时仍能匹配正在响铃的气泡，旧版邀请仍可判定横幅', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.connected('g');
    tracker.invited('g', 'attempt', account: 'peer');
    expect(tracker.value.connectedAttempt, 'attempt');
    tracker.invited('legacy', null, account: 'peer');
    expect(tracker.value.connectedAttempt, 'attempt');
    expect(tracker.value.invitedAccounts['legacy'], 'peer');
    tracker.ended('g');
    expect(tracker.value.connectedAttempt, isNull);
    tracker.clear();
    expect(tracker.value.invitedAccounts, isEmpty);
  });

  test('跨端接听只命中同场邀请，本机接通和切号后作废', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.invited('call-a', 'attempt-a', account: 'peer');
    tracker.invited('call-b', 'attempt-b', account: 'peer');
    tracker.acceptedElsewhere('unknown');
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);

    tracker.acceptedElsewhere('call-a');
    tracker.ended('call-a');
    expect(tracker.value.acceptedElsewhereAttempts, {'attempt-a'});

    tracker.invited('call-a', 'retried-a', account: 'peer');
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);
    tracker.connected('call-a');
    tracker.ended('call-b');
    tracker.acceptedElsewhere('call-a');
    expect(tracker.value.connectedCallId, 'call-a');
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);

    tracker.clear();
    tracker.acceptedElsewhere('call-b');
    expect(tracker.value.connectedCallId, isNull);
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);
  });
}
