import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/bridge/voip/fcm_data_sync_handler.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _RecordingPlatform();
  final originalPlatform = TUICallKitPlatform.instance;
  const first = (callId: 'call-1', userId: 'callee');
  const second = (callId: 'call-2', userId: 'callee');
  late AndroidIncomingCall? call;
  late Completer<({String name, String avatar})?> caller;
  late FcmDataSyncHandler handler;
  late List<String> actions;
  late Future<bool> Function(AndroidIncomingCall) acceptLocked;
  late Future<bool> Function() hangup;

  setUp(() {
    TUICallKitPlatform.instance = platform;
    platform.events.clear();
    platform.displays.clear();
    call = _incoming(first);
    caller = Completer<({String name, String avatar})?>();
    actions = [];
    acceptLocked = (incoming) async {
      actions.add('locked accept ${incoming.identity.callId}');
      call = _incoming(incoming.identity, waiting: false);
      handler.sync(foreground: false);
      return true;
    };
    hangup = () async {
      actions.add('hangup');
      return true;
    };
    handler = FcmDataSyncHandler(
      readCall: () => call,
      loadCaller: (_) => caller.future,
      openCallPage: (id) => actions.add('open $id'),
      accept: () async {
        actions.add('accept');
        return true;
      },
      reject: () async {
        actions.add('reject');
        return true;
      },
      acceptLocked: (incoming) => acceptLocked(incoming),
      hangup: () => hangup(),
      changeDevice: (incoming, device) async {
        actions.add('${device.name} ${incoming.identity.callId}');
        return true;
      },
      bindVideo: (incoming, video) =>
          actions.add('video ${incoming.identity.callId} ${video.remote}'),
      silenceIncomingRing: (id) => actions.add('silence $id'),
    );
  });

  tearDown(() => TUICallKitPlatform.instance = originalPlatform);

  test('联系人迟到前已显示通知，取消后迟到资料不能恢复旧通知', () async {
    handler.sync(foreground: false);
    expect(platform.events, ['show call-1 ']);
    handler.endCall(first);
    // 真机先撤窗，SDK 暂时仍处于待接听。切前后台与迟到资料都不能再发布。
    expect(handler.hasEnded(first), isTrue);
    handler.sync(foreground: true);
    handler.sync(foreground: false);
    caller.complete((name: '联系人', avatar: ''));
    await Future<void>.delayed(Duration.zero);
    expect(platform.events, ['show call-1 ', 'close call-1']);
  });

  test('前台结束保留结束记录，拒绝重复邀请并放行不同请求标识的同场新邀请', () {
    expect(handler.recordInvitation(first, 'old-attempt'), isTrue);
    handler.sync(foreground: true);
    handler.endCall(first);
    expect(handler.recordInvitation(first, 'old-attempt'), isFalse);
    handler.sync(foreground: false);
    expect(platform.events, isEmpty);

    expect(handler.recordInvitation(first, 'new-attempt'), isTrue);
    expect(handler.hasEnded(first), isFalse);
    handler.sync(foreground: false);
    expect(platform.events, ['show call-1 ']);
  });

  test('离场后群内再次邀请可复用原标识，空闲或迟到的等待状态不能单独恢复通知', () async {
    call = _incoming(first, kind: AndroidCallKind.group);
    bool invite() => handler.recordInvitation(
      first,
      'same-attempt',
      isGroupInvitation: true,
    );
    expect(invite(), isTrue);
    handler.sync(foreground: false);
    handler.endCall(first);
    expect(invite(), isFalse);
    handler.observeIdle();
    handler.sync(foreground: false);
    expect(platform.events, ['show call-1 ', 'close call-1']);

    // 仅新邀请恢复后台通知和锁屏接听，接听后再次结束仍能正常收起。
    expect(invite(), isTrue);
    expect(handler.hasEnded(first), isFalse);
    handler.sync(foreground: false);
    expect(platform.events.last, 'show call-1 ');
    expect(await handler.handleLockedAction('accept', first, null), isTrue);
    expect(actions, contains('locked accept call-1'));
    handler.endCall(first);
    expect(handler.hasLockedCall, isFalse);
    expect(handler.hasEnded(first), isTrue);
  });

  test('漏收结束后同场新批次撤销旧通知的待接听，重复投递不影响新锁屏按钮', () async {
    call = _incoming(first, kind: AndroidCallKind.group);
    bool invite(String batch) => handler.recordInvitation(
      first, 'same', isGroupInvitation: true, inviteAttempt: batch,
    );
    expect(invite('before'), isTrue);
    handler.sync(foreground: false);
    handler.handleAction('accept', first, foreground: false);
    expect(invite('after'), isTrue);
    handler.sync(foreground: true);
    expect(actions, isNot(contains('accept')));
    handler.sync(foreground: false);
    expect(invite('after'), isFalse);
    expect(platform.events, ['show call-1 ', 'close call-1', 'show call-1 ']);
    expect(await handler.handleLockedAction('accept', first, null), isTrue);
    expect(actions.last, 'locked accept call-1');
    handler.clear();
  });

  test('PC 临时多人连续再邀只恢复新一轮通知，拒接和超时后旧轮次保持静默', () async {
    const attempt = '0123456789abcdef0123456789abcdef';
    bool invite(String id) =>
        handler.recordInvitation(first, attempt, inviteAttempt: id);
    handler.recordInvitation(first, attempt);
    handler.endCall(first);
    expect(invite('round-1'), isFalse);
    handler.observeIdle();

    // 重放现场三次再邀，前两次未接。每次都要重新发布，重复信令不能恢复旧通知。
    for (var n = 1; n <= 3; n++) {
      expect(invite('round-$n'), isTrue);
      handler.sync(foreground: false);
      expect(invite('round-$n'), isFalse);
      expect(platform.events.last, 'show call-1 ');
      if (n == 3) break;
      handler.endCall(first);
      handler.observeIdle();
      expect(invite('round-1'), isFalse);
      expect(handler.recordInvitation(first, attempt), isFalse);
      handler.sync(foreground: false);
      expect(platform.events.last, 'close call-1');
    }
    expect(platform.events.where((event) => event == 'show call-1 '), hasLength(3));
    expect(await handler.handleLockedAction('accept', first, null), isTrue);
    expect(actions, ['locked accept call-1']);
  });

  test('PC 邀请轮次按账号和通话隔离，登出清空', () {
    bool invite(AndroidCallIdentity identity) =>
        handler.recordInvitation(identity, 'same', inviteAttempt: 'round');
    expect(invite(first), isTrue);
    expect(invite(first), isFalse);
    expect(invite(second), isTrue);
    expect(invite((callId: first.callId, userId: 'other')), isTrue);
    handler.clear();
    expect(invite(first), isTrue);
  });

  test('邀请轮次兼容桌面端字符和长度，整场标识仍用于通话记录', () {
    const id = 'ABCDEF00-0000-4000-8000-000000000001';
    const attempt = '0123456789abcdef0123456789abcdef';
    const data = '{"oaCallAttemptId":"$attempt","oaGroupInviteAttempt":"$id"}';
    expect(GroupCallMetadata.attemptId(data), attempt);
    expect(GroupCallMetadata.groupInviteAttempt(data), id);
    for (final tag in ['A', 'x' * 64, 'Ab_c-19', attempt, 'invalid']) {
      final raw = jsonEncode({'oaGroupInviteAttempt': tag});
      expect(GroupCallMetadata.groupInviteAttempt(raw), tag);
    }
    for (final invalid in [
      'invalid',
      '{}',
      '{"oaGroupInviteAttempt":null}',
      '{"oaGroupInviteAttempt":1}',
      for (final tag in ['', 'x' * 65, '$id ', ' x', 'a.b', 'a\n', '中文'])
        jsonEncode({'oaGroupInviteAttempt': tag}),
    ]) {
      expect(GroupCallMetadata.groupInviteAttempt(invalid), isNull);
    }
  });

  test('同场轮次区分大小写，完全相同的轮次只放行一次', () {
    bool invite(String tag) => handler.recordInvitation(
      first,
      'same',
      inviteAttempt: GroupCallMetadata.groupInviteAttempt(
        jsonEncode({'oaGroupInviteAttempt': tag}),
      ),
    );
    expect(invite('Call_A'), isTrue);
    handler.endCall(first);
    handler.observeIdle();
    expect(invite('Call_A'), isFalse);
    expect(invite('call_A'), isTrue);
    expect(invite('call_A'), isFalse);
  });

  test('群通话重入要求先离场且账号和场次一致，单聊重复邀请仍被拦截', () {
    handler.recordInvitation(first, 'same-attempt');
    handler.endCall(first);
    expect(handler.resumeGroupCall(first), isFalse);
    handler.observeIdle();
    expect(handler.recordInvitation(first, 'same-attempt'), isFalse);
    expect(handler.resumeGroupCall(second), isFalse);
    expect(
      handler.resumeGroupCall((callId: first.callId, userId: 'other')),
      isFalse,
    );
    expect(handler.hasEnded(first), isTrue);
    expect(handler.resumeGroupCall(first), isTrue);
    expect(handler.hasEnded(first), isFalse);
    expect(handler.resumeGroupCall(first), isFalse);
  });

  test('旧端同场重新邀请需要先空闲，其他场次或账号不受旧结束影响', () {
    handler.recordInvitation(first, null);
    handler.sync(foreground: false);
    handler.endCall(first);
    expect(handler.recordInvitation(first, null), isFalse);
    handler.observeIdle();
    handler.sync(foreground: false);
    expect(platform.events, ['show call-1 ', 'close call-1']);
    expect(handler.recordInvitation(first, null), isTrue);
    handler.sync(foreground: false);
    expect(platform.events.last, 'show call-1 ');

    call = _incoming(second);
    handler.sync(foreground: false);
    handler.endCall(first);
    expect(platform.events.last, 'show call-2 ');
    call = _incoming((callId: first.callId, userId: 'next-user'));
    handler.sync(foreground: false);
    expect(platform.events.last, 'show call-1 ');
  });

  test('同场成员更新沿用来电，迟到的联系人资料不覆盖新成员', () async {
    handler.sync(foreground: false);
    call = _incoming(first, avatars: ['avatar-1', 'avatar-2']);
    handler.sync(foreground: false);
    handler.sync(foreground: false);
    expect(platform.events, ['show call-1 ', 'show call-1 ']);
    caller.complete((name: '联系人', avatar: 'caller-avatar'));
    await Future<void>.delayed(Duration.zero);
    expect(platform.events.last, 'show call-1 联系人');
    final display = platform.displays.last;
    expect(display.multi, isTrue);
    expect(display.callKind, 'temporaryMulti');
    expect(display.subtitle, '邀请你加入多人语音通话…');
    expect(display.memberAvatars, ['avatar-1', 'avatar-2']);
    expect(display.memberCount, 2);
  });

  test('群 ID 优先于邀请人数，三种来电类型分别传给 Android', () {
    for (final count in [0, 1]) {
      expect(
        AndroidCallKind.fromInvitation(
          chatGroupId: 'group-1',
          inviteeCount: count,
          hasGroupSnapshot: false,
        ),
        AndroidCallKind.group,
      );
    }
    final single = AndroidCallKind.fromInvitation(
      chatGroupId: '',
      inviteeCount: 1,
      hasGroupSnapshot: false,
    );
    final temporary = AndroidCallKind.fromInvitation(
      chatGroupId: '',
      inviteeCount: 2,
      hasGroupSnapshot: false,
    );
    expect(
      AndroidCallKind.fromInvitation(
        chatGroupId: '',
        inviteeCount: 1,
        hasGroupSnapshot: true,
      ),
      temporary,
    );
    for (final kind in [single, AndroidCallKind.group, temporary]) {
      call = _incoming(first, kind: kind);
      handler.sync(foreground: false);
    }
    expect(
      platform.displays.map((display) => (display.callKind, display.multi)),
      [('single', false), ('group', true), ('temporaryMulti', true)],
    );
    expect(platform.displays[1].memberCount, 0);
  });

  test('只向已接通的锁屏场次下发设备操作，交回 OA 后旧窗口失效', () async {
    handler.sync(foreground: false);
    expect(
      await handler.handleLockedAction('microphone', first, null),
      isFalse,
    );
    expect(await handler.handleLockedAction('accept', first, null), isTrue);
    expect(await handler.handleLockedAction('speaker', second, null), isFalse);
    expect(
      await handler.handleLockedAction('camera', (
        callId: first.callId,
        userId: 'other',
      ), null),
      isFalse,
    );
    for (final device in AndroidLockedDevice.values) {
      expect(
        await handler.handleLockedAction(device.name, first, null),
        isTrue,
      );
    }
    expect(handler.completeLockedHandoff(first), isTrue);
    expect(await handler.handleLockedAction('flip', first, null), isFalse);
    expect(actions, [
      'locked accept call-1',
      'microphone call-1',
      'speaker call-1',
      'camera call-1',
      'flip call-1',
    ]);
  });

  test('通知接听只执行一次，恢复前台才提交给 Android 通话引擎', () {
    handler.sync(foreground: false);
    handler.handleAction('accept', first, foreground: false);
    handler.handleAction('accept', first, foreground: false);
    expect(actions, ['silence call-1', 'open call-1']);
    handler.sync(foreground: true);
    handler.sync(foreground: true);
    expect(actions, ['silence call-1', 'open call-1', 'accept']);
    expect(platform.events, ['show call-1 ', 'hide call-1']);
    handler.endCall(first);
    expect(platform.events.last, 'close call-1');
  });

  test('下一场、换账号和旧通知都不能执行待处理的接听或拒接', () {
    handler.sync(foreground: false);
    handler.handleAction('accept', first, foreground: false);
    call = _incoming(second);
    handler.sync(foreground: false);
    handler.handleAction('reject', first, foreground: false);
    handler.handleAction('reject', (
      callId: 'call-2',
      userId: 'old',
    ), foreground: false);
    handler.sync(foreground: true);
    expect(actions, ['silence call-1', 'open call-1']);
    handler.handleAction('reject', second, foreground: false);
    handler.handleAction('reject', second, foreground: false);
    expect(actions, [
      'silence call-1',
      'open call-1',
      'silence call-2',
      'reject',
    ]);
  });

  test('锁屏直接接听后保留来电窗口，回 OA 时交还同场控制', () async {
    handler.sync(foreground: false);
    expect(await handler.handleLockedAction('accept', first, null), isTrue);
    expect(handler.hasLockedCall, isTrue);
    expect(platform.events, ['show call-1 ']);
    expect(
      await handler.handleLockedAction('video', first, (local: 10, remote: 20)),
      isTrue,
    );
    handler.sync(foreground: true);
    expect(handler.hasLockedCall, isTrue);
    expect(platform.events, ['show call-1 ']);
    expect(handler.completeLockedHandoff(second), isFalse);
    expect(handler.completeLockedHandoff(first), isTrue);
    expect(handler.hasLockedCall, isFalse);
    expect(platform.events.last, 'hide call-1');
    expect(await handler.handleLockedAction('hangup', first, null), isFalse);
    expect(actions, ['locked accept call-1', 'video call-1 20']);
  });

  test('锁屏等待接听时主动结束，迟到成功不能恢复锁屏通话', () async {
    final answer = Completer<bool>();
    acceptLocked = (_) => answer.future;
    handler.sync(foreground: false);
    final accepting = handler.handleLockedAction('accept', first, null);
    expect(await handler.handleLockedAction('cancelAnswer', first, null), isTrue);
    expect(actions, ['reject']);
    answer.complete(true);
    expect(await accepting, isFalse);
    expect(handler.connectedLockedCall, isNull);
  });

  test('锁屏拒绝重复接听和挂断，挂断后结束回调关闭窗口', () async {
    final answer = Completer<bool>();
    final detach = Completer<bool>();
    acceptLocked = (_) => answer.future;
    hangup = () => detach.future;
    handler.sync(foreground: false);
    final accepting = handler.handleLockedAction('accept', first, null);
    expect(await handler.handleLockedAction('accept', first, null), isFalse);
    expect(await handler.handleLockedAction('hangup', first, null), isFalse);
    handler.handleAction('reject', first, foreground: false);
    call = _incoming(first, waiting: false);
    handler.sync(foreground: false);
    answer.complete(true);
    expect(await accepting, isTrue);
    final hangingUp = handler.handleLockedAction('hangup', first, null);
    expect(await handler.handleLockedAction('hangup', first, null), isFalse);
    handler.endCall(first);
    detach.complete(true);
    expect(await hangingUp, isTrue);
    expect(handler.hasLockedCall, isFalse);
    expect(platform.events, ['show call-1 ', 'close call-1']);
    expect(actions, isEmpty);
  });

  test('锁屏接听失败后允许重试，换账号后旧接听回包作废', () async {
    acceptLocked = (_) async => false;
    handler.sync(foreground: false);
    expect(await handler.handleLockedAction('accept', first, null), isFalse);
    expect(handler.hasLockedCall, isFalse);
    final answer = Completer<bool>();
    acceptLocked = (_) => answer.future;
    final accepting = handler.handleLockedAction('accept', first, null);
    call = _incoming((callId: first.callId, userId: 'other'));
    handler.sync(foreground: false);
    answer.complete(true);
    expect(await accepting, isFalse);
    expect(handler.hasLockedCall, isFalse);
    expect(await handler.handleLockedAction('hangup', first, null), isFalse);
    expect(platform.events, ['show call-1 ', 'close call-1', 'show call-1 ']);
  });
}

AndroidIncomingCall _incoming(
  AndroidCallIdentity identity, {
  List<String> avatars = const [],
  bool waiting = true,
  AndroidCallKind? kind,
}) => (
  identity: identity,
  inviterId: 'caller',
  mediaType: CallMediaType.audio,
  waiting: waiting,
  kind:
      kind ??
      (avatars.isEmpty
          ? AndroidCallKind.single
          : AndroidCallKind.temporaryMulti),
  subtitle: avatars.isNotEmpty ? '邀请你加入多人语音通话…' : null,
  memberAvatars: avatars,
  memberCount: avatars.length,
);

/// 记录通知通道，验证业务层对同场通知的操作顺序。
class _RecordingPlatform extends TUICallKitPlatform {
  final events = <String>[];
  final displays =
      <
        ({
          bool multi,
          String? callKind,
          String? subtitle,
          List<String> memberAvatars,
          int memberCount,
        })
      >[];

  @override
  void openAndroidNotificationView(
    String name,
    String avatar,
    CallMediaType mediaType, {
    required String callId,
    required String userId,
    bool multi = false,
    String? callKind,
    String? subtitle,
    List<String> memberAvatars = const [],
    int memberCount = 0,
  }) {
    events.add('show $callId $name');
    displays.add((
      multi: multi,
      callKind: callKind,
      subtitle: subtitle,
      memberAvatars: memberAvatars,
      memberCount: memberCount,
    ));
  }

  @override
  void closeAndroidNotificationView({String? callId, bool hideOnly = false}) {
    events.add('${hideOnly ? 'hide' : 'close'} $callId');
  }
}
