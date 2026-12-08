import 'package:atomic_x_core/atomicxcore.dart' show CallMediaType;
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/manager/call_message_device_tracker.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show DirectCallHandoff;

void main() {
  test('群通话离场保留本人实际参会的场次，等待和登出不保留资格', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    void update(String callId, {required bool joined}) =>
        tracker.setLocalGroupBanner((
          groupId: 'group',
          callId: callId,
          accountId: 'host',
          callerId: 'host',
          mediaType: CallMediaType.audio,
          joined: joined,
        ));

    update('pending', joined: false);
    update('', joined: true);
    expect(tracker.value.joinedGroupCalls, isEmpty);

    update('ongoing', joined: true);
    tracker.ended('ongoing');
    expect(tracker.value.localGroupBanner, isNull);
    expect(tracker.value.joinedGroupCalls,
        {'ongoing': (accountId: 'host', groupId: 'group')});
    expect(tracker.value.invitedAccounts, isEmpty);

    tracker.clear();
    expect(tracker.value.joinedGroupCalls, isEmpty);
  });

  test('临时多人接听事实随当前场次更新，旧场结束及重复快照不影响当前状态', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.connected('current', outgoingMulti: (
      accountId: 'caller',
      attemptId: 'attempt',
      peerIds: {'first'},
    ));
    final first = tracker.value;
    tracker.connected('current');
    tracker.ended('previous');
    expect(tracker.value, same(first));
    tracker.ended('current');
    expect(tracker.value.outgoingMultiAcceptance, isNull);
  });

  test('单聊振铃保留已补齐的场次，旧场次结束不撤下当前气泡', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    void ring(String callId) => tracker.ringDirect(
      callId: callId,
      accountId: 'caller',
      peerId: 'callee',
      isCaller: true,
      isVideo: false,
    );

    ring('');
    final startedAt = tracker.value.directRinging?.startedAtSeconds;
    ring('current');
    ring('');
    tracker.ended('previous');
    expect(tracker.value.directRinging?.callId, 'current');
    expect(tracker.value.directRinging?.startedAtSeconds, startedAt);
    tracker.ended('current');
    expect(tracker.value.directRinging, isNull);
  });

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
    tracker.handledElsewhere('unknown', DirectCallHandoff.accepted);
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);

    tracker.handledElsewhere('call-a', DirectCallHandoff.accepted);
    tracker.ended('call-a');
    expect(tracker.value.acceptedElsewhereAttempts, {'attempt-a'});

    tracker.invited('call-a', 'retried-a', account: 'peer');
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);
    tracker.connected('call-a');
    tracker.ended('call-b');
    tracker.handledElsewhere('call-a', DirectCallHandoff.accepted);
    expect(tracker.value.connectedCallId, 'call-a');
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);

    tracker.clear();
    tracker.handledElsewhere('call-b', DirectCallHandoff.accepted);
    expect(tracker.value.connectedCallId, isNull);
    expect(tracker.value.acceptedElsewhereAttempts, isEmpty);
  });

  test('单聊跨端结果保留同场来电身份，空闲后仍可更新，切号时清除', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    void ring(String id, {bool outgoing = false}) => tracker.ringDirect(
      callId: id,
      accountId: 'callee',
      peerId: 'caller',
      isCaller: outgoing,
      isVideo: false,
    );

    ring('accepted');
    tracker.invited('accepted', null, account: 'callee');
    tracker.ended('accepted');
    tracker.handledElsewhere('accepted', DirectCallHandoff.accepted);
    expect(tracker.value.directPreviewFor()?.acceptedElsewhere, isTrue);
    expect(tracker.value.directPreviewFor()?.call.callId, 'accepted');
    tracker.handledElsewhere('accepted', DirectCallHandoff.rejected);
    ring('rejected');
    tracker.handledElsewhere('rejected', DirectCallHandoff.rejected);
    tracker.ended('rejected');
    ring('outgoing', outgoing: true);
    tracker.handledElsewhere('outgoing', DirectCallHandoff.accepted);

    expect(tracker.value.directResults.keys, ['accepted', 'rejected']);
    expect(tracker.value.directResults['accepted'], (
      accountId: 'callee',
      peerId: 'caller',
      handoff: DirectCallHandoff.accepted,
    ));
    expect(
      tracker.value.directResults['rejected']?.handoff,
      DirectCallHandoff.rejected,
    );
    tracker.clear();
    expect(tracker.value.directResults, isEmpty);
    expect(tracker.value.directPreviewFor(), isNull);
  });
}
