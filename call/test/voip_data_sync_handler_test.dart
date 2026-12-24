import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/bridge/voip/voip_data_sync_handler.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late VoIPDataSyncHandler handler;
  late String activeCallId;
  late CallParticipantStatus status;
  late bool incoming;
  late bool acceptSucceeds;
  // 暂停旧系统请求，模拟本机离场后仍收到失败回执。
  Completer<bool>? delayed;
  late List<String> actions;

  setUp(() {
    activeCallId = '';
    status = CallParticipantStatus.none;
    incoming = true;
    acceptSucceeds = true;
    delayed = null;
    actions = [];
    handler = VoIPDataSyncHandler(
      readCall: () => (id: activeCallId, status: status, incoming: incoming),
      accept: () async {
        actions.add('accept:$activeCallId');
        if (delayed != null) return delayed!.future;
        return acceptSucceeds;
      },
      reject: () async {
        actions.add('reject:$activeCallId');
        return true;
      },
      hangup: () async {
        actions.add('hangup:$activeCallId');
        return true;
      },
      silenceIncomingRing: (callId) => actions.add('silence:$callId'),
    );
  });
  tearDown(() => handler.clear());

  test('系统先拒绝时静音当前邀请，旧通话结束后仍等待对应来电', () async {
    activeCallId = 'old';
    status = CallParticipantStatus.waiting;
    handler.handleVoipHangup('new');
    handler.handleCallEnded('old');
    expect(actions, ['silence:new']);

    activeCallId = 'new';
    handler.handleCallStateChanged();
    handler.handleCallStateChanged();
    await Future<void>.delayed(Duration.zero);
    expect(actions, ['silence:new', 'reject:new']);
  });

  test('系统接听等待相同邀请就绪，接通后的结束动作使用挂断', () async {
    handler.handleVoipAccept('incoming');
    expect(actions, ['silence:incoming']);
    expect(GlobalState.instance.systemConnectingCallId.value, 'incoming');

    activeCallId = 'incoming';
    status = CallParticipantStatus.waiting;
    handler.handleCallStateChanged();
    await Future<void>.delayed(Duration.zero);
    status = CallParticipantStatus.accept;
    handler.handleVoipHangup('incoming');
    expect(GlobalState.instance.systemConnectingCallId.value, isNull);
    expect(actions, [
      'silence:incoming',
      'accept:incoming',
      'silence:incoming',
      'hangup:incoming',
    ]);
  });

  test('未执行的接听可被系统结束覆盖，登出清理剩余操作', () async {
    handler.handleVoipAccept('incoming');
    handler.handleVoipHangup('incoming');
    activeCallId = 'incoming';
    status = CallParticipantStatus.waiting;
    handler.handleCallStateChanged();
    await Future<void>.delayed(Duration.zero);
    expect(actions, [
      'silence:incoming',
      'silence:incoming',
      'reject:incoming',
    ]);

    handler.handleVoipAccept('after-logout');
    activeCallId = 'after-logout';
    handler.handleCallStateChanged();
    handler.clear();
    await Future<void>.delayed(Duration.zero);
    expect(actions, [
      'silence:incoming',
      'silence:incoming',
      'reject:incoming',
      'silence:after-logout',
    ]);
  });

  test('系统接听等对应场次及被叫身份就绪，重复状态更新只执行一次', () async {
    incoming = false;
    handler.handleVoipAccept('incoming');
    activeCallId = 'unrelated';
    status = CallParticipantStatus.waiting;
    handler.handleCallStateChanged();
    await Future<void>.delayed(Duration.zero);
    activeCallId = 'incoming';
    handler.handleCallStateChanged();
    await Future<void>.delayed(Duration.zero);
    expect(actions, ['silence:incoming']);

    incoming = true;
    handler.handleCallStateChanged();
    handler.handleCallStateChanged();
    expect(actions, ['silence:incoming']);
    await Future<void>.delayed(Duration.zero);
    expect(actions, ['silence:incoming', 'accept:incoming']);
  });

  test('同场再次受邀后旧系统接听失败不能撤掉本轮接听状态', () async {
    activeCallId = 'reused';
    status = CallParticipantStatus.waiting;
    final first = delayed = Completer<bool>();
    handler.handleVoipAccept(activeCallId);
    handler.handleCallEnded(activeCallId);
    delayed = null;
    handler.handleVoipAccept(activeCallId);
    first.complete(false);
    await Future<void>.delayed(Duration.zero);
    expect(actions.where((value) => value == 'accept:reused'), hasLength(2));
    expect(GlobalState.instance.systemConnectingCallId.value, activeCallId);
  });

  test('接听失败后清除正在接通状态，允许重试', () async {
    activeCallId = 'incoming';
    status = CallParticipantStatus.waiting;
    acceptSucceeds = false;
    handler.handleVoipAccept('incoming');
    expect(GlobalState.instance.systemConnectingCallId.value, 'incoming');
    await Future<void>.delayed(Duration.zero);
    expect(GlobalState.instance.systemConnectingCallId.value, isNull);
  });

  test('SDK 结束事件把已结束的通话 ID 转交给 iOS 原生', () async {
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add(call);
      return null;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      handler.handleCallEnded('ended-call');
      handler.handleCallEnded('');
      await Future<void>.delayed(Duration.zero);
      expect(requests.single.method, 'finishVoIPCall');
      expect(requests.single.arguments, 'ended-call');
    } finally {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test('仅安卓向任务移除服务同步接通和离场，旧插件缺少接口时不阻塞', () async {
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <(String, Object?)>[];
    final previousPlatform = debugDefaultTargetPlatformOverride;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousPlatform;
      messenger.setMockMethodCallHandler(channel, null);
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add((call.method, call.arguments));
      throw MissingPluginException();
    });
    final platform = TUICallKitPlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    platform.observeTaskRemovalDuring('video');
    platform.observeTaskRemovalDuring(null);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    platform.observeTaskRemovalDuring('ignored');
    await Future<void>.delayed(Duration.zero);
    expect(requests, [
      ('observeTaskRemovalDuring', 'video'),
      ('observeTaskRemovalDuring', null),
    ]);
  });

  test('iOS 通话状态可主动注册和撤销原生系统电话监听', () async {
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <(String, Object?)>[];
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add((call.method, call.arguments));
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = previousPlatform;
      messenger.setMockMethodCallHandler(channel, null);
    });

    final platform = TUICallKitPlatform.instance;
    platform.observeSystemPhoneDuring('connected-call');
    platform.observeSystemPhoneDuring(null);
    await Future<void>.delayed(Duration.zero);

    expect(requests, [
      ('observeSystemPhoneDuring', 'connected-call'),
      ('observeSystemPhoneDuring', null),
    ]);
  });
}
