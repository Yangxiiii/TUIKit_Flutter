import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimSDKListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/log_level_enum.dart';
import 'package:tencent_cloud_chat_sdk/enum/v2_tim_plugins.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

import 'support/call_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('通话登录成功后开启多端接听，能力不可用时仍完成登录', () async {
    final engine = _MultiDeviceCallEngine();
    TUICallEngine.instance = engine;
    final kit = TUICallKitImpl();
    engine.operations.clear();

    // 初始化未完成时不能启用多端能力，监听必须先于 SDK 开关就绪。
    final login = kit.loginCallOnly(1, 'fixture-user', 'fixture-signature');
    expect(engine.operations, ['init']);
    engine.initialization.complete(
      TUIActionCallback(code: TUIError.success, message: null),
    );
    expect((await login).errorCode, TUIError.success.rawValue);
    expect(engine.operations, [
      'init',
      'removeObserver',
      'addObserver',
      'enable',
    ]);
    await kit.logoutCallOnly();
  });

  testWidgets('通话引擎未回调时仍能完成退出', (tester) async {
    final engine = _EngineWithoutShutdownCallback();
    TUICallEngine.instance = engine;
    final kit = TUICallKitImpl();
    var completed = false;
    unawaited(kit.logoutCallOnly().then((_) => completed = true));

    await tester.pump();
    expect(engine.shutdownRequested, isTrue);
    expect(completed, isTrue);
  });

  for (final (media, kicked) in [
    (CallMediaType.audio, true),
    (CallMediaType.video, false),
  ]) {
    testWidgets('${media.name} 被叫失效后即使 SDK 先清空状态也只挂断一次', (tester) async {
      final (kit, engine, im) = await _startCallee(media);
      if (kicked) {
        im.listener.onKickedOffline();
      } else {
        im.listener.onUserSigExpired();
      }
      expect(CallStore.shared.state.activeCall.value.callId, isEmpty);
      await tester.pump();
      expect(engine.operations, ['hangup', 'closeMicrophone', 'closeCamera']);

      await kit.logoutCallOnly();
      expect(engine.operations.last, 'unInit');
      expect(
        engine.operations.where((action) => action == 'hangup'),
        hasLength(1),
      );
    });
  }

  testWidgets('群快照先于邀请，iOS 本机接听后仍匹配原发起气泡', (tester) async {
    final (kit, _, _) = await _startCallee(
      CallMediaType.audio,
      status: CallParticipantStatus.waiting,
    );
    const attempt = '0123456789abcdef0123456789abcdef';
    const id = 'incoming-call';
    kit.setGroupCallTitle('group', '测试群');
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    active.value = _IncomingCall(CallMediaType.audio, group: 'group');
    // 模拟群快照已建立、邀请才补齐请求标识，接通快照不再携带原始透传。
    kit.callEventListener.onCallReceived!(
      id,
      CallMediaType.audio,
      '{"oaCallAttemptId":"$attempt"}',
    );
    expect(kit.acceptedCallAttempt.value, isNull);
    self.value = _Callee(CallParticipantStatus.accept);
    expect(kit.callMessageDeviceState.value.connectedCallId, id);
    expect(kit.acceptedCallAttempt.value, attempt);
    await kit.logoutCallOnly();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('会话退出先挂断，SDK 无回包时三秒后仍注销', (tester) async {
    final (kit, engine, _) = await _startCallee(CallMediaType.video);
    final reply = Completer<TUIActionCallback>();
    engine.hangupReply = reply.future;

    final logout = kit.logoutCallOnly();
    await tester.pump();
    expect(engine.operations, ['hangup', 'closeMicrophone', 'closeCamera']);
    await tester.pump(const Duration(seconds: 3));
    await logout;
    expect(engine.operations.last, 'unInit');

    reply.complete(TUIActionCallback(code: TUIError.success, message: null));
    await tester.pump();
    expect(
      engine.operations.where((action) => action == 'hangup'),
      hasLength(1),
    );
  });

  testWidgets('未接听来电失效时发送拒接，失败后仍注销', (tester) async {
    final (kit, engine, _) = await _startCallee(
      CallMediaType.audio,
      status: CallParticipantStatus.waiting,
    );
    engine.hangupReply = Future.value(
      TUIActionCallback(code: TUIError.errRequirePayment, message: null),
    );

    await kit.logoutCallOnly();

    expect(engine.operations, [
      'reject',
      'closeMicrophone',
      'closeCamera',
      'removeObserver',
      'unInit',
    ]);
  });

  test('登出失败会传递给调用方', () async {
    final previousManager = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _FailedLogoutManager();
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = previousManager);

    await expectLater(
      TUICallKitImpl.logoutIm(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('1001 SDK logout failed'),
        ),
      ),
    );
  });
}

/// 通过真实登录 Store 及 SDK 状态通知模拟已经接通或仍待接听的被叫。
Future<(TUICallKitImpl, _MultiDeviceCallEngine, _SessionImManager)>
_startCallee(
  CallMediaType media, {
  CallParticipantStatus status = CallParticipantStatus.accept,
}) async {
  final engine = _MultiDeviceCallEngine();
  TUICallEngine.instance = engine;
  final previous = TencentImSDKPlugin.v2TIMManager;
  final im = _SessionImManager();
  TencentImSDKPlugin.v2TIMManager = im;
  addTearDown(() async {
    await LoginStore.shared.logout();
    TencentImSDKPlugin.v2TIMManager = previous;
  });
  await LoginStore.shared.login(
    sdkAppID: 1,
    userID: 'callee',
    userSig: 'fixture-signature',
  );
  final kit = TUICallKitImpl();
  engine.initialization.complete(
    TUIActionCallback(code: TUIError.success, message: null),
  );
  await kit.loginCallOnly(1, 'callee', 'fixture-signature');
  final state = CallStore.shared.state;
  final active = state.activeCall as ValueNotifier<CallInfo>;
  final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
  active.value = _IncomingCall(media);
  self.value = _Callee(status);
  engine.operations.clear();
  return (kit, engine, im);
}

final class _IncomingCall extends FakeCallInfo {
  _IncomingCall(CallMediaType media, {String group = ''})
    : super(
        callId: 'incoming-call',
        chatGroupId: group,
        mediaType: media,
        inviterId: 'caller',
        inviteeIds: const ['callee'],
      );

  @override
  int get duration => 5;

  @override
  String get roomId => 'test-room';
}

final class _Callee extends FakeParticipant {
  _Callee(CallParticipantStatus status) : super('callee', status: status);

  @override
  String get remark => '';
}

final class _EngineWithoutShutdownCallback extends Fake
    implements TUICallEngine {
  bool shutdownRequested = false;

  @override
  Future<void> addObserver(TUICallObserver observer) async {}

  @override
  Future<void> removeObserver(TUICallObserver observer) async {}

  @override
  Future<TUIActionCallback> unInit() {
    shutdownRequested = true;
    return Completer<TUIActionCallback>().future;
  }
}

/// 记录通话引擎的登录与退出顺序，允许测试控制初始化和结束信令的回包。
final class _MultiDeviceCallEngine extends Fake implements TUICallEngine {
  /// 未完成时，多端能力开关不得先于初始化发出。
  final initialization = Completer<TUIActionCallback>();

  /// 按提交顺序记录 SDK 动作，区分结束信令、设备关闭和引擎注销。
  final operations = <String>[];

  /// 可模拟挂断或拒接超时，也可返回任意 SDK 错误码。
  Future<TUIActionCallback>? hangupReply;

  @override
  Future<TUIActionCallback> init(int sdkAppID, String userId, String userSig) {
    operations.add('init');
    return initialization.future;
  }

  @override
  Future<void> addObserver(TUICallObserver observer) async {
    operations.add('addObserver');
  }

  @override
  Future<void> removeObserver(TUICallObserver observer) async {
    operations.add('removeObserver');
  }

  @override
  Future<TUIActionCallback> enableMultiDeviceAbility(bool enable) async {
    expect(enable, isTrue);
    operations.add('enable');
    return TUIActionCallback(code: TUIError.errRequirePayment, message: null);
  }

  @override
  Future<TUIActionCallback> hangup() {
    operations.add('hangup');
    return hangupReply ??
        Future.value(TUIActionCallback(code: TUIError.success, message: null));
  }

  @override
  Future<TUIActionCallback> reject() {
    operations.add('reject');
    return hangupReply ??
        Future.value(TUIActionCallback(code: TUIError.success, message: null));
  }

  @override
  Future<void> closeMicrophone() async {
    operations.add('closeMicrophone');
  }

  @override
  Future<void> closeCamera() async {
    operations.add('closeCamera');
  }

  @override
  Future<TUIActionCallback> unInit() async {
    operations.add('unInit');
    return TUIActionCallback(code: TUIError.success, message: null);
  }
}

/// 将测试失效事件送入真实的 IM 登录 Store，包括它同步清除通话快照的行为。
final class _SessionImManager extends V2TIMManager {
  /// 保存注册的 SDK 监听，以便测试注入互踢与凭证失效。
  late V2TimSDKListener listener;

  @override
  Future<V2TimValueCallback<bool>> initSDK({
    required int sdkAppID,
    LogLevelEnum loglevel = LogLevelEnum.V2TIM_LOG_DEBUG,
    V2TimSDKListener? listener,
    bool? showImLog = true,
    String? initPath,
    String? logPath,
    List<V2TimPlugins>? plugins,
  }) async {
    this.listener = listener!;
    return V2TimValueCallback<bool>(code: 0, desc: '', data: true);
  }

  @override
  Future<V2TimCallback> login({
    required String userID,
    required String userSig,
  }) async => V2TimCallback(code: 0, desc: '');

  @override
  Future<V2TimValueCallback<List<V2TimUserFullInfo>>> getUsersInfo({
    required List<String> userIDList,
  }) async => V2TimValueCallback<List<V2TimUserFullInfo>>(
    code: 0,
    desc: '',
    data: [V2TimUserFullInfo(userID: userIDList.single)],
  );

  @override
  Future<V2TimCallback> logout() async => V2TimCallback(code: 0, desc: '');
}

final class _FailedLogoutManager extends V2TIMManager {
  @override
  Future<V2TimCallback> logout() async =>
      V2TimCallback(code: 1001, desc: 'SDK logout failed');
}
