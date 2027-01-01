import 'dart:async';
import 'dart:convert';

import 'package:app_core/app_core.dart';
import 'package:atomic_x_core/atomicxcore.dart' show CallMediaType;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_calls_uikit/src/common/platform/harmony_call_bridge.dart';
import 'package:tencent_calls_uikit/src/manager/call_message_device_tracker.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_participation_store.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show DirectCallHandoff;
import 'package:tencent_cloud_chat_sdk/enum/V2TimAdvancedMsgListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimSignalingListener.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_message_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_signaling_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_custom_elem.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

/// 桥接回放不依赖宿主日志初始化。
final class _Logger extends Fake implements AppLogger {}

/// 模拟腾讯实时消息管理器，保留注销前的回调以回放跨登录迟到事件。
final class _Messages extends V2TIMMessageManager {
  /// 当前登录的独立订阅，不允许重复注册或全量移除其他业务监听。
  V2TimAdvancedMsgListener? listener;

  @override
  Future<void> addAdvancedMsgListener({
    required V2TimAdvancedMsgListener listener,
  }) async {
    expect(this.listener, isNull);
    this.listener = listener;
  }

  @override
  Future<void> removeAdvancedMsgListener({
    V2TimAdvancedMsgListener? listener,
  }) async {
    expect(this.listener, same(listener));
    this.listener = null;
  }
}

/// 回放安卓收到的九秒视频挂断，保留空格受邀者和双层 JSON，使用 SDK 真实消息解码。
V2TimMessage _endMessage(
  String id, {
  String sender = 'peer',
  String conversation = 'peer',
  String inviter = 'peer',
  List<Object?> users = const [' '],
  int action = 1,
  Object? data,
}) => V2TimMessage.fromJson({
  'message_conv_type': 1,
  'message_conv_id': conversation,
  'message_sender': sender,
  'message_is_from_self': sender == 'me',
  'message_risk_type_identified': 0,
  'message_status': 2,
  'message_elem_array': [
    V2TimCustomElem(
      data: jsonEncode({
        'businessID': 1,
        'data':
            data ??
            jsonEncode({
              'businessID': 'rtc_call',
              'call_type': 2,
              'data': {'cmd': 'hangup', 'inviter': inviter},
              'call_end': 9,
            }),
        'actionType': action,
        'inviter': inviter,
        'inviteeList': users,
        'inviteID': id,
        'timeout': 0,
      }),
    ).toJson(),
  ],
});

/// 保留真实回调签名，用于模拟同账号重登和迟到的腾讯结束信令。
final class _Signals extends V2TIMSignalingManager {
  /// 只允许当前会话有一个监听，解除注册时核对原对象。
  V2TimSignalingListener? listener;

  @override
  Future<void> addSignalingListener({
    required V2TimSignalingListener listener,
  }) async {
    expect(this.listener, isNull);
    this.listener = listener;
  }

  @override
  Future<void> removeSignalingListener({
    V2TimSignalingListener? listener,
  }) async {
    expect(this.listener, same(listener));
    this.listener = null;
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('漏收挂断后仅明确空闲可解除本轮占用，保留历史接听', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.invited('A', 'attempt', account: 'me');
    tracker.handledElsewhere('A', DirectCallHandoff.accepted);
    tracker.ended('A');
    final remote = tracker.value.remoteAcceptance;
    bool? idle;
    final unbind = tracker.bindRemoteIdleCheck((account) async {
      expect(account, 'me');
      return idle;
    });
    final check = tracker.value.recheckRemoteIdle!;
    expect(await check(), isNull);
    idle = false;
    expect(await check(), isFalse);
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    idle = true;
    expect(await check(), isTrue);
    expect(tracker.value.recheckRemoteIdle, isNull);
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
    expect(tracker.value.remoteAcceptance, remote);
    expect(tracker.value.acceptedElsewhereAttempts, contains('attempt'));
    unbind();
  });

  test('旧空闲查询晚到，不解除新接听或同账号重新登录后的占用', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.handledElsewhere('A', DirectCallHandoff.accepted, account: 'me');
    final gate = Completer<bool?>();
    final unbind = tracker.bindRemoteIdleCheck((_) => gate.future);
    final oldCheck = tracker.value.recheckRemoteIdle!;
    final old = oldCheck();
    tracker.handledElsewhere('C', DirectCallHandoff.accepted, account: 'me');
    final previous = tracker.value.recheckRemoteIdle!();
    tracker.bindRemoteIdleCheck((_) async => false);
    unbind();
    gate.complete(true);
    expect(await old, isNull);
    expect(await previous, isNull);
    expect(await oldCheck(), isNull);
    expect(await tracker.value.recheckRemoteIdle!(), isFalse);
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
  });

  test('接管复核空闲只解除原场占用，重复结果不能解除后来接听的场次', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.handledElsewhere('A', DirectCallHandoff.accepted, account: 'me');
    final approved = tracker.value.remoteAcceptance!;
    expect(tracker.confirmRemoteIdle(approved), isTrue);
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
    tracker.handledElsewhere('C', DirectCallHandoff.accepted, account: 'me');
    expect(tracker.confirmRemoteIdle(approved), isFalse);
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
  });

  testWidgets('通话登录绑定实时监听，PC 挂断消息到达后立即允许提交另一场加入', (tester) async {
    const channel = MethodChannel('remote_end_join');
    final messenger = tester.binding.defaultBinaryMessenger;
    final joins = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyJoin') {
        joins.add(call.arguments['callId'] as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final im = TencentImSDKPlugin.v2TIMManager;
    final previous = im.v2TIMMessageManager;
    final messages = _Messages();
    im.v2TIMMessageManager = messages;
    addTearDown(() => im.v2TIMMessageManager = previous);
    final kit = TUICallKitImpl(
      harmonyBridge: HarmonyCallBridge(
        _Logger(),
        guard: ActionGuard(),
        channel: channel,
      ),
    );
    await kit.loginCallOnly(1, 'me', 'fixture');
    for (final status in ['invited', 'acceptedElsewhere', 'ended']) {
      kit.handleHarmonyCallMessageState(
        account: 'me',
        callId: 'A',
        status: status,
        userData: '',
      );
    }
    await expectLater(
      kit.join('B', mediaType: CallMediaType.audio),
      throwsA(isA<PlatformException>().having((e) => e.code, '忙线码', '-1203')),
    );
    expect(joins, isEmpty);
    messages.listener!.onRecvNewMessage(_endMessage('A'));
    await kit.join('B', mediaType: CallMediaType.audio);
    expect(joins, ['B']);
    await kit.logoutCallOnly();
    expect(messages.listener, isNull);
  });

  test('仅收到实时消息也能解除忙线，重复信令和上一场迟到消息不影响下一场', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    final messages = _Messages();
    final signals = _Signals();
    await tracker.restoreGroupCalls(
      GroupCallParticipationStore(1, 'me'),
      messages: messages,
      signals: signals,
    );
    final receive = messages.listener!.onRecvNewMessage;
    void accept(String id) {
      tracker.ringDirect(
        callId: id,
        accountId: 'me',
        peerId: 'peer',
        isCaller: false,
        isVideo: true,
      );
      tracker.handledElsewhere(id, DirectCallHandoff.accepted);
      tracker.ended(id);
      expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    }

    accept('A');
    final end = _endMessage('A');
    messages.listener!.onRecvMessageModified(end);
    for (final message in [
      _endMessage('other'),
      _endMessage('A', action: 3),
      _endMessage('A', sender: 'stranger', conversation: 'stranger'),
      _endMessage('A', conversation: 'other'),
      _endMessage('A', users: [' ', 'other']),
      _endMessage('A', users: [false]),
      _endMessage('A', data: '{'),
      _endMessage('A', data: {'businessID': 'other', 'call_end': 9}),
      _endMessage(
        'A',
        data: {'businessID': 'rtc_call', 'call_end': 9, 'call_id': 'wrong'},
      ),
      _endMessage('A')..customElem!.data = 'not-json',
    ]) {
      receive(message);
      expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    }
    var updates = 0;
    tracker.addListener(() => updates++);
    receive(end);
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
    expect(
      tracker.value.directResults['A']?.handoff,
      DirectCallHandoff.accepted,
    );
    receive(end);
    const raw = '{"businessID":"rtc_call","call_end":9}';
    final signal = signals.listener!.onReceiveNewInvitation;
    signal('A', 'peer', '', [' '], raw);
    expect(updates, 1);

    accept('C');
    receive(end);
    signal('A', 'peer', '', [' '], raw);
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    receive(
      _endMessage(
        'C',
        sender: 'me',
        users: ['peer'],
        data: {'businessID': 'av_call', 'call_end': 0},
      ),
    );
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
    tracker.clear();
    expect(messages.listener, isNull);
    expect(signals.listener, isNull);
  });

  test('同账号重登后旧消息监听失效，缺少振铃快照仍按本轮场次解除', () async {
    final tracker = CallMessageDeviceTracker();
    final messages = _Messages();
    Future<void> login() => tracker.restoreGroupCalls(
      GroupCallParticipationStore(1, 'me'),
      messages: messages,
    );
    await login();
    final previous = messages.listener!;
    await login();
    tracker.handledElsewhere('A', DirectCallHandoff.accepted, account: 'me');
    previous.onRecvNewMessage(_endMessage('A'));
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    messages.listener!.onRecvNewMessage(_endMessage('A'));
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
    tracker.dispose();
    expect(messages.listener, isNull);
  });

  test('安卓视频挂断信令受邀者只有空格时，匹配原场和对端后解除占用', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    final signals = _Signals();
    await tracker.restoreGroupCalls(
      GroupCallParticipationStore(1, 'me'),
      signals: signals,
    );
    tracker.ringDirect(
      callId: 'A',
      accountId: 'me',
      peerId: 'peer',
      isCaller: false,
      isVideo: true,
    );
    tracker.handledElsewhere('A', DirectCallHandoff.accepted);
    tracker.ended('A');
    final receive = signals.listener!.onReceiveNewInvitation;
    const raw =
        '{"businessID":"rtc_call","call_type":2,"call_end":9,"data":{"cmd":"hangup"}}';
    receive('A', 'peer', '', [' ', 'other'], raw);
    receive('A', 'other', '', [' '], raw);
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    receive('A', 'peer', '', [' '], raw);
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
  });

  test('PC 接听视频后手机撤铃，收到原场 IM 挂断才允许加入另一群', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    final signals = _Signals();
    await tracker.restoreGroupCalls(
      GroupCallParticipationStore(1, 'me'),
      signals: signals,
    );
    final receive = signals.listener!.onReceiveNewInvitation;
    tracker.invited('A', null, account: 'me');
    tracker.ringDirect(
      callId: 'A',
      accountId: 'me',
      peerId: 'peer',
      isCaller: false,
      isVideo: true,
    );
    tracker.handledElsewhere('A', DirectCallHandoff.accepted, account: 'me');
    tracker.ended('A');
    expect(tracker.value.connectedCallId, isNull);
    expect(tracker.value.joinedGroupCalls, isEmpty);
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    expect(tracker.value.blocksOtherCall('me', 'A'), isFalse);
    expect(tracker.value.blocksOtherCall('other', 'B'), isFalse);

    const end =
        '{"businessID":"rtc_call","call_type":2,"call_end":11,"data":{"cmd":"hangup"}}';
    receive('B', 'peer', '', ['me'], end);
    receive('A', 'stranger', '', ['me'], end);
    receive('A', 'peer', '', ['other'], end);
    receive('A', '', '', ['me'], end);
    for (final raw in [
      '{',
      '{"businessID":"other","call_end":11}',
      '{"businessID":"rtc_call","data":"hangup"}',
      '{"businessID":"rtc_call","data":{"cmd":"switchToAudio"},"call_end":0}',
      '{"businessID":"rtc_call","call_end":-1}',
      '{"businessID":"rtc_call","call_id":"B","call_end":11}',
    ]) {
      receive('A', 'peer', '', ['me'], raw);
    }
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    receive('A', 'peer', '', ['me'], end);
    tracker.handledElsewhere('A', DirectCallHandoff.accepted, account: 'me');
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
    expect(
      tracker.value.directResults['A']?.handoff,
      DirectCallHandoff.accepted,
    );
    tracker.clear();
    expect(signals.listener, isNull);
  });

  test('无来电资料也拦截，旧登录回调无效，旧版同场零秒挂断可解除', () async {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    final signals = _Signals();
    Future<void> login() => tracker.restoreGroupCalls(
      GroupCallParticipationStore(1, 'me'),
      signals: signals,
    );
    await login();
    final old = signals.listener!;
    await login();
    tracker.handledElsewhere('A', DirectCallHandoff.accepted, account: 'me');
    tracker.ended('A');
    const raw = '{"businessID":"av_call","call_end":0,"data":{"callId":"A"}}';
    old.onReceiveNewInvitation('signal', 'me', '', ['peer'], raw);
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    signals.listener!.onReceiveNewInvitation('signal', 'me', '', ['peer'], raw);
    expect(tracker.value.blocksOtherCall('me', 'B'), isFalse);
    tracker.handledElsewhere('C', DirectCallHandoff.accepted, account: 'me');
    expect(tracker.value.blocksOtherCall('me', 'B'), isTrue);
    await tracker.restoreGroupCalls(
      GroupCallParticipationStore(1, 'other'),
      signals: signals,
    );
    tracker.handledElsewhere('C', DirectCallHandoff.accepted, account: 'me');
    expect(tracker.value.remoteBusy, isNull);
  });

  test('先撤铃再收到群接听也能查原群，不写入手机参会历史', () {
    final tracker = CallMessageDeviceTracker();
    addTearDown(tracker.dispose);
    tracker.setLocalGroupBanner((
      groupId: 'previous',
      callId: 'A',
      accountId: 'me',
      callerId: 'peer',
      mediaType: CallMediaType.audio,
      joined: false,
    ));
    tracker.setLocalGroupBanner(null);
    tracker.handledElsewhere('A', DirectCallHandoff.accepted, account: 'me');
    tracker.ended('A');
    expect(tracker.value.remoteGroupId, 'previous');
    expect(tracker.value.joinedGroupCalls, isEmpty);
    tracker.invited('A', 'new', account: 'me');
    expect(tracker.value.remoteBusy, isNull);
    tracker.handledElsewhere('A', DirectCallHandoff.rejected, account: 'me');
    expect(tracker.value.remoteBusy, isNull);
  });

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
