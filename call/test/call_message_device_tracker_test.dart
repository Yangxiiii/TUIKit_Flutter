import 'package:atomic_x_core/atomicxcore.dart' show CallMediaType;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_calls_uikit/src/manager/call_message_device_tracker.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_participation_store.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show DirectCallHandoff;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('群通话同场再邀和切号撤销离场依据，重复结束不更新接听代次', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.invited('call', 'first', account: 'me');
    tracker.handledElsewhere('call', DirectCallHandoff.accepted);
    final first = tracker.value.remoteRevision('call', 'me');
    expect(first, isPositive);
    tracker.ended('call');
    tracker.handledElsewhere('call', DirectCallHandoff.accepted);
    expect(tracker.value.remoteRevision('call', 'me'), first);
    expect(tracker.value.groupAcceptedElsewhere, {'call': 'me'});
    expect(tracker.value.remoteRevision('call', 'other'), isNull);
    tracker.invited('call', 'second', account: 'me');
    expect(tracker.value.remoteRevision('call', 'me'), isNull);
    tracker.handledElsewhere('call', DirectCallHandoff.accepted);
    expect(tracker.value.remoteRevision('call', 'me'), greaterThan(first!));
    tracker.connected('call');
    expect(tracker.value.remoteAcceptance, isNull);
    tracker.clear();
    expect(tracker.value.groupAcceptedElsewhere, isEmpty);
  });

  test('群参会恢复隔离应用和账号，迟到的旧读取与接通不能串号', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    final first = GroupCallParticipationStore(1, 'me');
    await first.record('old-group', 'old');
    final other = GroupCallParticipationStore(1, 'other');
    await other.record('other-group', 'other-call');
    expect(await GroupCallParticipationStore(2, 'me').read(), isEmpty);

    // 在第一次读取返回前切换账号，旧账号不应短暂出现在新会话。
    final observed = <String>[];
    tracker.addListener(
      () => observed.addAll(tracker.value.joinedGroupCalls.keys),
    );
    final old = tracker.restoreGroupCalls(first);
    await tracker.restoreGroupCalls(other);
    await old;
    tracker.setLocalGroupBanner((
      groupId: 'late',
      callId: 'late',
      accountId: 'me',
      callerId: 'peer',
      mediaType: CallMediaType.audio,
      joined: true,
    ));
    expect(observed, ['other-call']);
    expect(tracker.value.localGroupBanner, isNull);
    await tracker.restoreGroupCalls(GroupCallParticipationStore(2, 'other'));
    expect(tracker.value.joinedGroupCalls, isEmpty);
    expect(await first.read(), {'old': 'old-group'});
  });

  test('接通先于恢复时合并同账号记录，连续写入后登出不恢复旧场次', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    final store = GroupCallParticipationStore(1, 'me');
    await store.record('group', 'old');
    final restoring = tracker.restoreGroupCalls(store);
    void connect(String call) => tracker.setLocalGroupBanner((
      accountId: 'me',
      callerId: 'peer',
      groupId: 'group',
      callId: call,
      mediaType: CallMediaType.audio,
      joined: true,
    ));
    connect('new');
    await restoring;
    expect(tracker.value.joinedGroupCalls.keys, ['old', 'new']);
    expect(tracker.value.localGroupBanner?.callId, 'new');

    // 重新绑定引擎保留已写入的事实，明确退出则清除所有待写场次。
    tracker.clear(forgetParticipation: false);
    await tracker.restoreGroupCalls(GroupCallParticipationStore(1, 'me'));
    expect(tracker.value.joinedGroupCalls.keys, ['old', 'new']);
    connect('another');
    tracker.clear();
    await tracker.restoreGroupCalls(GroupCallParticipationStore(1, 'me'));
    expect(tracker.value.joinedGroupCalls, isEmpty);
    expect(await store.read(), isEmpty);
  });

  test('被叫接听后冷启动恢复历史文案，一小时后不恢复重入资格', () async {
    var now = DateTime.utc(2026, 12, 17);
    GroupCallParticipationStore store() =>
        GroupCallParticipationStore(1, 'me', now: () => now);
    final first = CallMessageDeviceTracker();
    await first.restoreGroupCalls(store());
    first.setLocalGroupBanner((
      accountId: 'me',
      callerId: 'caller',
      groupId: 'group',
      callId: 'call',
      mediaType: CallMediaType.audio,
      joined: true,
    ));
    // 不派发挂断或退出事件，等待已提交的写入完成后用全新实例恢复。
    first.dispose();
    await Future<void>.delayed(Duration.zero);
    final restarted = CallMessageDeviceTracker();
    addTearDown(restarted.dispose);
    await restarted.restoreGroupCalls(store());
    const local = (groupId: 'group', accountId: 'me');
    expect(restarted.value.joinedGroupCalls['call'], local);
    expect(restarted.value.localGroupBanner, isNull);
    expect(restarted.value.connectedCallId, isNull);

    // 跨过重入时限再写入新场次，前一次接听仍能纠正历史消息。
    now = now.add(const Duration(hours: 1));
    await store().record('other-group', 'next');
    final later = CallMessageDeviceTracker();
    addTearDown(later.dispose);
    await later.restoreGroupCalls(store());
    expect(later.value.joinedGroupCalls.keys, ['next']);
    expect(later.value.pastGroupCalls, {'call': local});
    expect(later.value.invitedAccounts, isEmpty);
    expect(later.value.localGroupBanner, isNull);
    await later.restoreGroupCalls(GroupCallParticipationStore(1, 'other'));
    expect(later.value.pastGroupCalls, isEmpty);
    await later.restoreGroupCalls(store());
    later.clear();
    await later.restoreGroupCalls(store());
    expect(later.value.pastGroupCalls, isEmpty);
    expect(later.value.joinedGroupCalls, isEmpty);
  });

  test('群参会记录限制容量和时效，损坏的列表不授予重入资格', () async {
    var now = DateTime.utc(2026, 12, 17);
    final store = GroupCallParticipationStore(1, 'me', now: () => now);
    for (var i = 0; i <= GroupCallParticipationStore.limit; i++) {
      await store.record('group:/', 'call:$i');
    }
    expect(await store.read(), hasLength(GroupCallParticipationStore.limit));
    expect((await store.read()).containsKey('call:0'), isFalse);
    now = now.add(const Duration(minutes: 10));
    await store.record('group:/', 'call:1');
    now = now.add(const Duration(minutes: 50));
    expect(await store.read(), {'call:1': 'group:/'});

    // 不完整记录、错类型、未来时间和空标识均不可用于恢复。
    final prefs = await SharedPreferences.getInstance();
    final key = prefs.getKeys().single;
    await prefs.setString(key, 'broken');
    expect(await store.read(), isEmpty);
    await prefs.setStringList(key, ['123', 'group']);
    expect(await store.read(), isEmpty);
    final ms = now.millisecondsSinceEpoch;
    await prefs.setStringList(key, [
      'invalid',
      'group',
      'bad',
      '${ms + 1}',
      'group',
      'future',
      '$ms',
      '',
      'empty',
      '$ms',
      'group',
      ' ',
    ]);
    expect(await store.read(), isEmpty);
  });

  test('本地读写异常不丢失本次接通，也不阻止后续恢复', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    final failed = GroupCallParticipationStore(
      1,
      'me',
      preferences: () async => throw StateError('模拟本地访问失败'),
    );
    await tracker.restoreGroupCalls(failed);
    tracker.setLocalGroupBanner((
      groupId: 'group',
      callId: 'live',
      accountId: 'me',
      callerId: 'me',
      mediaType: CallMediaType.video,
      joined: true,
    ));
    final working = GroupCallParticipationStore(1, 'me');
    await working.record('group', 'previous');
    await tracker.restoreGroupCalls(working);
    expect(tracker.value.joinedGroupCalls.keys, ['previous', 'live']);
  });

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
    expect(tracker.value.joinedGroupCalls, {
      'ongoing': (accountId: 'host', groupId: 'group'),
    });
    expect(tracker.value.invitedAccounts, isEmpty);

    tracker.clear();
    expect(tracker.value.joinedGroupCalls, isEmpty);
  });

  test('临时多人接听事实随当前场次更新，旧场结束及重复快照不影响当前状态', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.connected(
      'current',
      outgoingMulti: (
        accountId: 'caller',
        attemptId: 'attempt',
        peerIds: {'first'},
      ),
    );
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

  test('主叫接听状态早于正式场次时，补齐标识不恢复振铃或修改参会状态', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    void ring(String id) => tracker.ringDirect(
      callId: id,
      accountId: 'me',
      peerId: 'peer',
      isCaller: true,
      isVideo: false,
    );

    ring('');
    tracker.acceptDirect('');
    ring('actual');
    expect(tracker.value.directConnected?.callId, 'actual');
    expect(tracker.value.directRinging, isNull);
    expect(tracker.value.connectedCallId, isNull);
    tracker.ended('actual');
    expect(tracker.value.directPreviewFor(), isNull);
  });

  for (final caller in [true, false]) {
    test('单聊接通原位更新，迟到的等待与结束不能覆盖当前场次（主叫=$caller）', () {
      final tracker = CallMessageDeviceTracker();
      addTearDown(tracker.dispose);
      void ring(String id) => tracker.ringDirect(
        callId: id,
        accountId: 'me',
        peerId: 'peer',
        isCaller: caller,
        isVideo: true,
      );

      ring(caller ? '' : 'current');
      final startedAt = tracker.value.directRinging!.startedAtSeconds;
      final seen = <String?>[];
      tracker.addListener(
        () => seen.add(tracker.value.directPreviewFor()?.call.callId),
      );
      tracker.connected('current');
      expect(seen, ['current']);
      expect(tracker.value.directRinging, isNull);
      final preview = tracker.value.directPreviewFor('peer')!;
      expect(preview.call.startedAtSeconds, startedAt);
      expect(preview.call.isCaller, caller);
      expect(preview.acceptedElsewhere, isFalse);
      expect(preview.connectedHere, isTrue);
      expect(tracker.value.directPreviewFor('other'), isNull);

      // 接通后迟到的等待、重复接通及旧场次结束不能让同一气泡回退或消失。
      ring('current');
      tracker.connected('current');
      tracker.ended('old');
      expect(tracker.value.directRinging, isNull);
      expect(tracker.value.directPreviewFor(), preview);
      tracker.ended('current');
      expect(tracker.value.directPreviewFor(), isNull);
      // 先接通后补齐单聊资料时，不要闪回等待。
      tracker.connected('next');
      ring('next');
      expect(tracker.value.directPreviewFor()?.connectedHere, isTrue);
      tracker.clear();
      expect(tracker.value.directPreviewFor(), isNull);
    });
  }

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
