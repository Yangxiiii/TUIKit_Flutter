import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_calls_uikit/src/common/platform/harmony_call_bridge.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_calls_uikit/tencent_calls_uikit.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show DirectCallHandoff;
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';

import 'support/call_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeCallGroupAttributes groupAttributes;
  setUp(() => groupAttributes = FakeCallGroupAttributes());
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final caller in ['me', 'peer']) {
    testWidgets('鸿蒙群通话冷启动恢复${caller == "me" ? "主叫" : "被叫"}实际参会记录', (tester) async {
      const channel = MethodChannel('harmony_restart_test');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      TUICallKitImpl createKit() => TUICallKitImpl(
        harmonyBridge: HarmonyCallBridge(
          _TestLogger(),
          guard: ActionGuard(),
          channel: channel,
        ),
      );
      final kit = createKit();
      await kit.loginCallOnly(123, 'me', 'fixture');
      for (final joined in [false, true]) {
        kit.handleHarmonyCallMessageState(
          account: 'me',
          callId: joined ? 'joined' : 'waiting',
          status: 'groupBanner',
          userData: '',
          details: {'group': 'group', 'caller': caller, 'video': true, 'joined': joined},
        );
      }
      // 保留存储，重建通话桥，不向新实例发送邀请、结束消息或在席状态。
      await tester.pump();
      await (await SharedPreferences.getInstance()).reload();
      final restarted = createKit();
      await restarted.loginCallOnly(123, 'me', 'fixture');
      await tester.pump();
      final restored = restarted.callMessageDeviceState.value;
      await restarted.logoutCallOnly();
      await kit.logoutCallOnly();
      expect(restored.joinedGroupCalls, {
        'joined': (groupId: 'group', accountId: 'me'),
      });
      expect(restored.localGroupBanner, isNull);
      expect(restored.invitedAccounts, isEmpty);
    });
  }

  test('鸿蒙等待状态晚于来电时仍能立即显示跨设备接听，且状态仅属于当前账号', () async {
    const channel = MethodChannel('harmony_ringing_test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
    );
    final kit = TUICallKitImpl(harmonyBridge: bridge);
    expect((await kit.loginCallOnly(123, 'me', 'fixture')).isSuccess, isTrue);

    // 尚无场次 ID 的原生群横幅只归属当前主叫，旧账号通知不能改变它。
    for (final account in ['old-account', 'me']) {
      kit.handleHarmonyCallMessageState(
        account: account,
        callId: '',
        status: 'groupBanner',
        userData: '',
        details: {'group': 'group', 'caller': account, 'video': true, 'joined': false},
      );
      expect(kit.callMessageDeviceState.value.localGroupBanner?.accountId,
          account == 'me' ? 'me' : isNull);
    }
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: '',
      status: 'groupBannerIdle',
      userData: '',
    );
    expect(kit.callMessageDeviceState.value.localGroupBanner, isNull);

    void ring(String account, String callId, bool caller) {
      kit.handleHarmonyCallMessageState(
        account: account,
        callId: callId,
        status: 'directRinging',
        userData: '',
        details: {'peerId': 'peer', 'caller': caller, 'video': !caller},
      );
    }

    ring('old-account', 'old-call', false);
    expect(kit.callMessageDeviceState.value.directRinging, isNull);
    ring('me', '', true);
    expect(kit.callMessageDeviceState.value.directRinging?.isCaller, isTrue);
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'outgoing-call',
      status: 'connected',
      userData: '',
    );
    expect(kit.callMessageDeviceState.value.directRinging, isNull);

    // 鸿蒙主叫振铃时场次可空，接通后由原生回调补全。
    expect(
      kit.callMessageDeviceState.value.directPreviewFor('peer')?.call.callId,
      'outgoing-call',
    );
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'outgoing-call',
      status: 'ended',
      userData: '',
    );
    expect(kit.callMessageDeviceState.value.directPreviewFor(), isNull);
    ring('me', 'incoming-call', false);
    expect(kit.callMessageDeviceState.value.directRinging?.isVideo, isTrue);
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'incoming-call',
      status: 'ended',
      userData: '',
    );
    expect(kit.callMessageDeviceState.value.directRinging, isNull);
    // 原生先关闭本端来电时，迟到的同场拒绝仍能更新聊天记录。
    kit.handleHarmonyCallMessageState(
      account: 'old-account',
      callId: 'incoming-call',
      status: 'rejectedElsewhere',
      userData: '',
    );
    expect(kit.callMessageDeviceState.value.directResults, isEmpty);
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'incoming-call',
      status: 'rejectedElsewhere',
      userData: '',
    );
    expect(
      kit.callMessageDeviceState.value.directResults['incoming-call']?.handoff,
      DirectCallHandoff.rejected,
    );

    // 原生可能先通知来电，等同场等待状态到达才绑定原始主叫。
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'accepted-call',
      status: 'invited',
      userData: '',
    );
    expect(kit.callMessageDeviceState.value.directPreviewFor(), isNull);
    ring('me', 'accepted-call', false);
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'accepted-call',
      status: 'acceptedElsewhere',
      userData: '',
    );
    final preview = kit.callMessageDeviceState.value.directPreviewFor('peer');
    expect(preview?.acceptedElsewhere, isTrue);
    expect(preview?.call.callId, 'accepted-call');

    await kit.logoutCallOnly();
    expect(kit.callMessageDeviceState.value.directResults, isEmpty);
  });

  test('鸿蒙来电使用当前登录者查询对端，登出后丢弃迟到资料', () async {
    const channel = MethodChannel('harmony_call_organization_login_test');
    const organization = MethodChannel('harmony_call_organization_test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
      organizationChannel: organization,
    );
    final started = Completer<void>();
    final profile = Completer<Map<String, String>>();
    bridge.setOrganizationLoader((account, users) {
      expect(account, 'self');
      expect(users, ['caller']);
      started.complete();
      return profile.future;
    });
    addTearDown(() => bridge.setOrganizationLoader(null));
    await bridge.login(
      sdkAppId: 123,
      userId: 'self',
      userSig: 'sig',
      includeChat: false,
    );

    Future<Object?> lookup(String account) async {
      final message = organization.codec.encodeMethodCall(
        MethodCall('loadPeerOrganization', {
          'accountId': account,
          'userId': 'caller',
        }),
      );
      final response = Completer<ByteData?>();
      await messenger.handlePlatformMessage(
        organization.name,
        message,
        response.complete,
      );
      return organization.codec.decodeEnvelope((await response.future)!);
    }

    expect(await lookup('old-account'), '');
    final pending = lookup('self');
    await started.future;
    await bridge.logout(includeChat: false);
    profile.complete({'caller': '研发部'});
    expect(await pending, '');
  });

  test('独立通话登录失败和退出均不改变 Flutter 聊天 Store', () async {
    const channel = MethodChannel('harmony_isolated_call_test');
    final events = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      events.add(call.method);
      if (call.method == 'harmonyLogin') {
        throw PlatformException(code: 'LOGIN_FAILED');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final kit = TUICallKitImpl(
      harmonyBridge: HarmonyCallBridge(
        _TestLogger(),
        guard: ActionGuard(),
        chatLoginStore: _ChatLoginStore(events),
        channel: channel,
      ),
    );

    expect((await kit.loginCallOnly(123, 'self', 'sig')).isSuccess, isFalse);
    await kit.logoutCallOnly();
    expect(events, ['harmonyLogin', 'harmonyLogout']);
  });

  test('CallKit 的鸿蒙入口复用聊天登录、群呼结果和真实场次', () async {
    const channel = MethodChannel('harmony_public_callkit_test');
    final events = <String>[];
    final chat = _ChatLoginStore(events);
    final requests = <MethodCall>[];
    var rejectFirstCall = true;
    final submitted = Completer<void>();
    final reply = Completer<void>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add(call);
      events.add(call.method);
      if (call.method == 'harmonyCalls' && rejectFirstCall) {
        rejectFirstCall = false;
        groupAttributes.attributes = FakeCallGroupAttributes.occupied;
        throw PlatformException(code: 'CALL_FAILED', message: '发起通话失败');
      }
      if (call.method == 'harmonyCalls') {
        submitted.complete();
        await reply.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final TUICallKit kit = TUICallKitImpl(
      harmonyBridge: HarmonyCallBridge(
        _TestLogger(),
        guard: ActionGuard(),
        chatLoginStore: chat,
        channel: channel,
      ),
    );
    final starts = <(String, String, CallMediaType, List<String>, String)>[];
    kit.setGroupCallStartedHandler((group, caller, media, ids, id) async {
      starts.add((group, caller, media, ids, id));
    });

    expect((await kit.login(123, 'self', 'sig')).isSuccess, isTrue);
    final params = CallParams(chatGroupId: 'group');
    groupAttributes.attributes = FakeCallGroupAttributes.occupied;
    final blocked = await kit.calls(['peer'], CallMediaType.video, params);
    expect(blocked.errorCode, -1203);
    expect(blocked.errorMessage, '当前正在通话中，无法发起新通话');
    expect(requests.where((call) => call.method == 'harmonyCalls'), isEmpty);
    expect(starts, isEmpty);

    groupAttributes.attributes = const {};
    final failed = await kit.calls(['peer'], CallMediaType.video, params);
    expect(failed.errorCode, -1203);
    expect(failed.errorMessage, '当前正在通话中，无法发起新通话');
    expect(starts, isEmpty);

    final nativeKit = kit as TUICallKitImpl;
    String? inviteAttempt(String callId, {String account = 'self'}) =>
        nativeKit.harmonyInviteAttempt(
          account: account,
          callId: callId,
          groupId: 'group',
          media: CallMediaType.video,
          pendingCaller: callId.isEmpty,
        );
    expect(inviteAttempt(''), isNull);
    groupAttributes.attributes = const {};
    final pending = kit.calls(['peer'], CallMediaType.video, params);
    await submitted.future;
    final outgoing = requests.last.arguments as Map<Object?, Object?>;
    expect(outgoing['chatGroupId'], 'group');
    expect(outgoing['mediaType'], 'video');
    expect(outgoing['isEphemeralCall'], isTrue);
    final attempt = GroupCallMetadata.attemptId(outgoing['userData'] as String);
    expect(attempt, isNotNull);
    expect(inviteAttempt(''), attempt);
    reply.complete();
    expect((await pending).isSuccess, isTrue);
    final (group, caller, media, ids, id) = starts.single;
    expect(
      (group, caller, media, id),
      ('group', 'self', CallMediaType.video, attempt),
    );
    expect(ids, ['peer']);
    expect(params.userData, isEmpty);

    // 经过公开宿主绑定验证普通发起气泡、横幅和个人结果共用同次邀请。
    final result = Completer<GroupCallResultReport>();
    kit.setGroupCallResultHandler((report) async => result.complete(report));
    expect(inviteAttempt(''), attempt);
    expect(inviteAttempt('', account: 'other'), isNull);
    expect(inviteAttempt('other-call'), isNull);
    void receive(String status, Map<String, Object> details) {
      nativeKit.handleHarmonyCallMessageState(
        account: 'self',
        callId: 'room',
        status: status,
        userData: outgoing['userData'] as String,
        details: details,
      );
    }

    receive('groupBegin', {
      'group': 'group',
      'caller': 'self',
      'invitees': ['peer'],
      'video': true,
    });
    receive('groupProgress', {
      'atMs': 1000,
      'connected': true,
      'joined': ['peer'],
      'waiting': [],
    });
    expect(kit.acceptedCallAttempt.value, attempt);
    expect(inviteAttempt('room'), attempt);
    expect(inviteAttempt('room', account: 'other'), isNull);
    expect(kit.callMessageDeviceState.value.connectedCallId, 'room');
    receive('groupResult', {'atMs': 4000, 'reason': 1, 'user': 'self'});
    expect((await result.future).durationSeconds, 3);
    expect(kit.acceptedCallAttempt.value, isNull);
    expect(kit.callMessageDeviceState.value.connectedCallId, isNull);
    kit.setGroupCallResultHandler(null);

    await kit.join('room', mediaType: CallMediaType.video);
    expect(requests.last.arguments, {'callId': 'room', 'mediaType': 'video'});
    await kit.join('room');
    expect(requests.last.arguments, {'callId': 'room'});
    await kit.logout();
    expect(events, [
      'chatLogin:self',
      'harmonyLogin',
      'harmonyCalls',
      'harmonyCalls',
      'harmonyJoin',
      'harmonyJoin',
      'harmonyLogout',
      'chatLogout',
    ]);
  });

  test('群加入使用原生场次与媒体，重复合并、失败可重试且登出后不可加入', () async {
    const channel = MethodChannel('harmony_join_test');
    final pending = Completer<void>();
    final requests = <Map<Object?, Object?>>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyJoin') {
        requests.add(call.arguments as Map<Object?, Object?>);
        if (requests.length == 1) await pending.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
      chatLoginStore: _ChatLoginStore(),
    );
    await expectLater(
      bridge.join('call', CallMediaType.audio),
      throwsStateError,
    );
    await bridge.login(sdkAppId: 123, userId: 'self', userSig: 'sig');
    await expectLater(
      bridge.join(' ', CallMediaType.audio),
      throwsArgumentError,
    );
    final first = bridge.join('call', CallMediaType.video);
    final repeated = bridge.join('call', CallMediaType.video);
    final failures = [
      expectLater(first, throwsA(isA<PlatformException>())),
      expectLater(repeated, throwsA(isA<PlatformException>())),
    ];
    await Future<void>.delayed(Duration.zero);
    pending.completeError(PlatformException(code: 'JOIN_FAILED'));
    await Future.wait(failures);
    expect(requests, [
      {'callId': 'call', 'mediaType': 'video'},
    ]);
    await bridge.join('call', CallMediaType.video);
    expect(requests, hasLength(2));
    await bridge.logout();
    await expectLater(
      bridge.join('call', CallMediaType.audio),
      throwsStateError,
    );
  });

  test('原生登录失败会回收聊天登录并允许重试', () async {
    const channel = MethodChannel('harmony_login_retry_test');
    final events = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var rejectLogin = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      events.add(call.method);
      if (call.method == 'harmonyLogin' && rejectLogin) {
        throw PlatformException(code: 'LOGIN_FAILED');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      chatLoginStore: _ChatLoginStore(events),
      channel: channel,
    );
    Future<CompletionHandler> login() =>
        bridge.login(sdkAppId: 123, userId: 'self', userSig: 'sig');
    await expectLater(login(), throwsA(isA<PlatformException>()));
    await expectLater(
      bridge.join('room', CallMediaType.video),
      throwsStateError,
    );
    expect(events, ['chatLogin:self', 'harmonyLogin', 'chatLogout']);
    rejectLogin = false;
    expect((await login()).isSuccess, isTrue);
    await bridge.logout();
    expect(events, [
      'chatLogin:self',
      'harmonyLogin',
      'chatLogout',
      'chatLogin:self',
      'harmonyLogin',
      'harmonyLogout',
      'chatLogout',
    ]);
  });

  test('群横幅同场离场确认只转交本账号的鸿蒙原生加入入口', () async {
    const channel = MethodChannel('harmony_rejoin_test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyJoin') requests.add(call.arguments);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
    );
    final kit = TUICallKitImpl(harmonyBridge: bridge);
    await kit.loginCallOnly(123, 'me', 'fixture');
    addTearDown(kit.logoutCallOnly);
    // 经过真实的事件映射和方法通道，确认代次没有被替换为本机计数。
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'call',
      status: 'invited',
      userData: '',
    );
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'call',
      status: 'acceptedElsewhere',
      userData: '',
      details: {'acceptanceRevision': 19},
    );
    final state = kit.callMessageDeviceState.value;
    expect(state.remoteRevision('call', 'me'), 19);
    kit.handleHarmonyCallMessageState(
      account: 'me',
      callId: 'call',
      status: 'ended',
      userData: '',
    );
    await expectLater(
      bridge.join('other', CallMediaType.audio),
      throwsA(isA<PlatformException>().having((error) => error.code, '忙线码', '-1203')),
    );
    expect(requests, isEmpty);
    TUIEventBus.shared.publish(
      'call.startJoin',
      null,
      PublishParams(
        data: {
          'callId': 'call',
          'mediaType': CallMediaType.video,
          'confirmedDeparture': (account: 'me', revision: 19),
        },
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(requests.single, {
      'callId': 'call',
      'mediaType': 'video',
      'departureAccount': 'me',
      'departureRevision': 19,
    });
  });

  testWidgets('鸿蒙横幅区分账号占用与普通加入失败，重复点击只提交一次', (tester) async {
    const channel = MethodChannel('harmony_join_busy_test');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var attempts = 0;
    PlatformException? failure;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyJoin') {
        attempts++;
        if (failure != null) throw failure;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(_TestLogger(), guard: ActionGuard(), channel: channel);
    await tester.pumpWidget(MaterialApp(
      builder: (_, child) => AppToast.host(child!),
      home: const Scaffold(),
    ));
    await bridge.login(sdkAppId: 123, userId: 'self', userSig: 'sig', includeChat: false);
    void join() => TUIEventBus.shared.publish(
      'call.startJoin',
      null,
      PublishParams(data: {'callId': 'room', 'mediaType': CallMediaType.audio}),
    );
    try {
      for (final (code, message, busy) in [
        ('101008', null, true),
        ('-1203', null, true),
        ('-1204', null, true),
        ('JOIN_FAILED', 'the call status from the IM server is not idle', true),
        ('JOIN_FAILED', 'network connection lost', false),
        (null, null, false),
      ]) {
        failure = code == null ? null : PlatformException(code: code, message: message);
        join();
        join();
        await tester.pumpAndSettle();
        expect(find.text('当前正在通话中，无法加入其他通话'), busy ? findsOneWidget : findsNothing);
        expect(find.text('加入通话失败，请稍后重试'),
            !busy && code != null ? findsOneWidget : findsNothing);
        AppToast.dismiss();
        await tester.pumpAndSettle();
      }
      expect(attempts, 6);
    } finally {
      await bridge.logout(includeChat: false);
    }
  });

  test('加入事件转原生，登出清理订阅并拒绝迟到加入成功', () async {
    const channel = MethodChannel('harmony_join_event_test');
    final pending = Completer<void>();
    final methods = <String>[];
    final arguments = <Object?>[];
    var delayJoin = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      arguments.add(call.arguments);
      if (call.method == 'harmonyJoin' && delayJoin) await pending.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
      chatLoginStore: _ChatLoginStore(),
    );
    await bridge.login(sdkAppId: 123, userId: 'self', userSig: 'sig');
    void publish() => TUIEventBus.shared.publish(
      'call.startJoin',
      null,
      PublishParams(
        data: {
          'callId': 'call',
          'mediaType': CallMediaType.audio,
          'activeParticipantAccount': 'self',
        },
      ),
    );
    publish();
    await Future<void>.delayed(Duration.zero);
    expect(methods, ['harmonyLogin', 'harmonyJoin']);
    expect(arguments.last, {
      'callId': 'call',
      'mediaType': 'audio',
      'activeParticipantAccount': 'self',
    });
    delayJoin = true;
    final joining = bridge.join('call', CallMediaType.audio);
    final lateFailure = expectLater(joining, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    await bridge.logout();
    publish();
    pending.complete();
    await lateFailure;
    await Future<void>.delayed(Duration.zero);
    expect(methods, [
      'harmonyLogin',
      'harmonyJoin',
      'harmonyJoin',
      'harmonyLogout',
    ]);
  });

  test('登出使等待中的登录失效，原生登出排在登录之后且旧订阅不恢复', () async {
    const channel = MethodChannel('harmony_stale_login_test');
    final pendingLogin = Completer<void>();
    final methods = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      if (call.method == 'harmonyLogin') await pendingLogin.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
      chatLoginStore: _ChatLoginStore(),
    );
    final login = bridge.login(sdkAppId: 123, userId: 'old', userSig: 'sig');
    final failedLogin = expectLater(login, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    final logout = bridge.logout();
    await Future<void>.delayed(Duration.zero);
    expect(methods, ['harmonyLogin']);
    pendingLogin.complete();
    await failedLogin;
    await logout;
    await expectLater(
      bridge.calls(['peer'], CallMediaType.audio),
      throwsStateError,
    );
    TUIEventBus.shared.publish(
      'call.startCall',
      null,
      PublishParams(
        data: {
          'participantIds': ['peer'],
          'mediaType': CallMediaType.audio,
        },
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(methods, ['harmonyLogin', 'harmonyLogout']);
  });

  test('后发登录保留自己的账号，旧登录完成不能覆盖新账号的调用边界', () async {
    const channel = MethodChannel('harmony_new_login_test');
    final oldLogin = Completer<void>();
    final logins = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyLogin') {
        final id =
            (call.arguments as Map<Object?, Object?>)['userId'] as String;
        logins.add(id);
        if (id == 'old') await oldLogin.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
      chatLoginStore: _ChatLoginStore(),
    );
    final first = bridge.login(sdkAppId: 123, userId: 'old', userSig: 'sig');
    final failedFirst = expectLater(first, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    final latest = bridge.login(sdkAppId: 123, userId: 'new', userSig: 'sig');
    oldLogin.complete();
    await failedFirst;
    await latest;
    expect(logins, ['old', 'new']);
    await expectLater(
      bridge.calls(['new'], CallMediaType.audio),
      throwsArgumentError,
    );
    await bridge.calls(['old'], CallMediaType.audio);
    await bridge.logout();
  });

  test('群呼叫透传群归属，并发合并且平台失败可再次发起', () async {
    const channel = MethodChannel('harmony_group_call_test');
    final result = Completer<void>();
    final requests = <Map<Object?, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'harmonyCalls') {
            requests.add(call.arguments as Map<Object?, Object?>);
            if (requests.length == 1) await result.future;
          }
          return null;
        });
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
      chatLoginStore: _ChatLoginStore(),
    );
    await bridge.login(sdkAppId: 123, userId: 'self', userSig: 'sig');
    Future<void> call() => bridge.calls(
      ['a', 'a', 'b'],
      CallMediaType.audio,
      CallParams(chatGroupId: 'group'),
    );
    final first = call();
    final second = call();
    final failures = [
      expectLater(first, throwsA(isA<PlatformException>())),
      expectLater(second, throwsA(isA<PlatformException>())),
    ];
    await Future<void>.delayed(Duration.zero);
    result.completeError(PlatformException(code: 'CALL_FAILED'));
    await Future.wait(failures);
    expect(requests, hasLength(1));
    expect(requests.single, {
      'userIds': ['a', 'b'],
      'mediaType': 'audio',
      'chatGroupId': 'group',
      'timeout': 45,
      'roomId': '',
      'userData': '',
      'isEphemeralCall': false,
      'cloudRecordPolicy': 'followConsoleConfig',
      'offlinePushTitle': '',
      'offlinePushDescription': '有人邀请你语音通话',
    });
    await call();
    expect(requests, hasLength(2));
    await bridge.retryGroupCall('group', CallMediaType.audio);
    expect(requests, hasLength(3));
    expect(requests.last, requests[1]);
    await bridge.retryGroupCall(
      'group',
      CallMediaType.audio,
      selectedUserIds: ['b', 'c'],
    );
    expect(requests.last, {
      ...requests[1],
      'userIds': ['b', 'c'],
    });
    await bridge.logout();
    await expectLater(
      bridge.retryGroupCall('group', CallMediaType.audio),
      throwsStateError,
    );
    await expectLater(call(), throwsStateError);
  });

  testWidgets('鸿蒙单聊收到账号占用回包时显示统一提示，结束后可重新拨号', (tester) async {
    const channel = MethodChannel('harmony_direct_call_busy_test');
    const busyText = '当前正在通话中，无法发起新通话';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <Map<Object?, Object?>>[];
    String? failure = 'can not start call, already in call';
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyCalls') {
        requests.add(call.arguments as Map<Object?, Object?>);
        if (failure != null) {
          throw PlatformException(code: 'CALL_FAILED', message: failure);
        }
      }
      return null;
    });
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => AppToast.host(child!),
        home: const Scaffold(),
      ),
    );
    await bridge.login(
      sdkAppId: 123,
      userId: 'self',
      userSig: 'sig',
      includeChat: false,
    );
    void dial() => TUIEventBus.shared.publish(
      'call.startCall',
      null,
      PublishParams(data: {
        'participantIds': ['peer'],
        'mediaType': CallMediaType.video,
      }),
    );

    try {
      dial();
      await tester.pumpAndSettle();
      expect(find.text(busyText), findsOneWidget);
      AppToast.dismiss();
      await tester.pumpAndSettle();

      for (final message in ['network connection lost', null]) {
        failure = message;
        dial();
        await tester.pumpAndSettle();
        expect(find.text(busyText), findsNothing);
      }
      expect(requests, hasLength(3));
      expect(requests.last['userIds'], ['peer']);
      expect(requests.last['mediaType'], 'video');
    } finally {
      await bridge.logout(includeChat: false);
    }
  });

  test('鸿蒙桥接复用登录凭证并转发聊天群视频呼叫', () async {
    const channel = MethodChannel('harmony_call_bridge_test');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
    final bridge = HarmonyCallBridge(
      _TestLogger(),
      guard: ActionGuard(),
      channel: channel,
      chatLoginStore: _ChatLoginStore()
        ..profile = const UserProfile(userID: 'alice', nickname: ' 小张 '),
    );

    await bridge.login(sdkAppId: 123, userId: 'alice', userSig: 'sig');
    TUIEventBus.shared.publish(
      'call.startCall',
      null,
      PublishParams(
        data: {
          'participantIds': ['bob'],
          'chatGroupId': 'group',
          'mediaType': CallMediaType.video,
        },
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await bridge.logout();

    expect(calls.map((call) => call.method), [
      'harmonyLogin',
      'harmonyCalls',
      'harmonyLogout',
    ]);
    expect(calls[1].arguments, {
      'userIds': ['bob'],
      'mediaType': 'video',
      'chatGroupId': 'group',
      'timeout': 45,
      'roomId': '',
      'userData': '',
      'isEphemeralCall': false,
      'cloudRecordPolicy': 'followConsoleConfig',
      'offlinePushTitle': '',
      'offlinePushDescription': '小张邀请你视频通话',
    });
  });
}

/// 记录聊天 Store 生命周期，媒体测试只走模拟的原生通道。
final class _ChatLoginStore extends LoginStore {
  _ChatLoginStore([this.events]);

  final List<String>? events;

  /// 允许资料缺失或晚于登录到达，验证发起时读取的是当前邀请人。
  UserProfile? profile;

  @override
  LoginState get loginState => LoginState(loginUserInfo: profile);

  @override
  Future<CompletionHandler> login({
    required int sdkAppID,
    required String userID,
    required String userSig,
  }) async {
    events?.add('chatLogin:$userID');
    return CompletionHandler();
  }

  @override
  Future<CompletionHandler> logout() async {
    events?.add('chatLogout');
    return CompletionHandler();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _TestLogger implements AppLogger {
  @override
  void trace(String message, {Object? error, StackTrace? stackTrace}) {}

  @override
  void debug(String message, {Object? error, StackTrace? stackTrace}) {}

  @override
  void error(String message, {Object? error, StackTrace? stackTrace}) {}

  @override
  void info(String message, {Object? error, StackTrace? stackTrace}) {}

  @override
  void warning(String message, {Object? error, StackTrace? stackTrace}) {}

  @override
  void fatal(String message, {Object? error, StackTrace? stackTrace}) {}
}
