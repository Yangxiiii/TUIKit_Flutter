import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart';
import 'package:tencent_calls_uikit/src/bridge/bootloader/bootloader.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_calls_uikit/src/view/callview/call_view.dart';
import 'package:tencent_calls_uikit/src/view/component/incoming_banner/incoming_banner_widget.dart';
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

  testWidgets('单聊主叫和被叫从 SDK 等待状态发布振铃，接通和切号后清除', (tester) async {
    final (kit, _, _) = await _startCallee(
      CallMediaType.video,
      status: CallParticipantStatus.waiting,
    );
    await tester.pump();
    final ringing = kit.callMessageDeviceState.value.directRinging;
    expect(ringing?.peerId, 'caller');
    expect(ringing?.accountId, 'callee');
    expect(ringing?.isCaller, isFalse);
    expect(ringing?.isVideo, isTrue);

    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    self.value = _Callee(CallParticipantStatus.accept);
    expect(kit.callMessageDeviceState.value.directRinging, isNull);
    active.value = _IncomingCall(CallMediaType.audio, outgoing: true);
    self.value = _Callee(CallParticipantStatus.waiting);
    await tester.pump();
    expect(kit.callMessageDeviceState.value.directRinging?.isCaller, isTrue);
    expect(kit.callMessageDeviceState.value.directRinging?.callId, isEmpty);

    await kit.logoutCallOnly();
    expect(kit.callMessageDeviceState.value.directRinging, isNull);
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));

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

  testWidgets('群聊横幅使用本机等待状态，点击接听同场 SDK 邀请', (tester) async {
    await AppServiceLocator.registerOrReplace(ActionGuard());
    const permissions = MethodChannel('atomic_x/permission');
    const platform = MethodChannel('tencent_calls_uikit');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var microphonePermission = 'denied';
    messenger.setMockMethodCallHandler(permissions, (method) async {
      if (method.method == 'checkPermissionStatus') return microphonePermission;
      return {'microphone': microphonePermission};
    });
    messenger.setMockMethodCallHandler(platform, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(permissions, null));
    addTearDown(() => messenger.setMockMethodCallHandler(platform, null));
    final (kit, engine, _) = await _startCallee(
      CallMediaType.audio,
      status: CallParticipantStatus.waiting,
    );
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    kit.setGroupCallTitle('group', '测试群');
    active.value = _IncomingCall(CallMediaType.audio, group: 'group', outgoing: true);
    final dialing = kit.callMessageDeviceState.value.localGroupBanner;
    expect((dialing?.callId, dialing?.callerId), ('', 'callee'));
    active.value = _IncomingCall(CallMediaType.audio, group: 'group');
    final ringing = kit.callMessageDeviceState.value.localGroupBanner;
    expect((ringing?.callId, ringing?.joined), ('incoming-call', false));
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [Bootloader.instance],
      home: const Scaffold(body: Text('群聊')),
    ));
    kit.pageRouter.showIncomingBanner();
    await tester.pump();
    expect(find.byType(IncomingBannerContent), findsOneWidget);

    // 拒绝媒体权限时不提交信令，来电保留可重试。
    final denied = kit.join('incoming-call');
    await tester.pump();
    await denied;
    expect(engine.operations, isNot(contains('accept')));
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);
    microphonePermission = 'granted';

    // SDK 接听成功回包可以早于本人状态更新，横幅在同一次操作内应已被全屏替换。
    final answering = kit.join('incoming-call');
    await tester.pump();
    await answering;
    expect(engine.operations.where((action) => action == 'accept'), hasLength(1));
    final routeAfterAnswer = kit.pageRouter.getCurrentPageRoute();
    await tester.pump();
    final bannerAfterAnswer = find.byType(IncomingBannerContent).evaluate().length;
    self.value = _Callee(CallParticipantStatus.accept);
    expect(kit.callMessageDeviceState.value.localGroupBanner?.joined, isTrue);
    await kit.logoutCallOnly();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(routeAfterAnswer, CallPageType.calling);
    expect(bannerAfterAnswer, 0);
    expect(kit.callMessageDeviceState.value.localGroupBanner, isNull);
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));

  for (final group in ['', 'group']) {
    testWidgets(
      '${group.isEmpty ? '临时多人' : '群通话'}重入缺少发起人和邀请名单时仍可录制',
      (tester) async {
        final (kit, _, _) = await _startCallee(CallMediaType.audio);
        final global = GlobalState.instance;
        final session = global.groupCallSession;
        final state = CallStore.shared.state;
        final active = state.activeCall as ValueNotifier<CallInfo>;
        final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
        addTearDown(() => global.groupCallRecording.setHandler(null));
        final requests = <(String, int, String?)>[];
        kit.setGroupCallRecordingHandler((callId, seconds, _, roomId) async {
          requests.add((callId, seconds, roomId));
          return 'record';
        });
        kit.setGroupCallTitle('group', '测试群');

        // 原 SDK 场次接通后，本机挂断和重入会清空原 Store 与展示会话。
        const id = 'rejoin-recording';
        final firstStart = DateTime.now().subtract(const Duration(seconds: 30));
        session.clear();
        active.value = _OutgoingGroupCall(id, group, [
          'first',
          'second',
        ], startTime: firstStart.millisecondsSinceEpoch);
        self.value = _Callee(CallParticipantStatus.none);
        active.value = _OutgoingGroupCall(
          '',
          '',
          [],
          inviter: '',
          startTime: 0,
          mediaType: null,
        );
        session.clear();
        active.value = _OutgoingGroupCall(
          id,
          group,
          [],
          inviter: '',
          startTime: DateTime.now().millisecondsSinceEpoch,
        );
        await tester.pumpWidget(const MaterialApp(home: CallView()));
        final record = find.bySemanticsIdentifier('call.group.record');
        expect(record, findsOneWidget);
        // SDK 接通后，按钮读取最新状态；桌面回放在下一帧的原生视频挂载前提交录制。
        self.value = _Callee(CallParticipantStatus.accept);
        await tester.tap(record);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(requests.single.$1, id);
        expect(requests.single.$2, greaterThanOrEqualTo(30));
        expect(requests.single.$3, 'test-room');
        expect(global.groupCallRecording.isRecording(id), isTrue);
        await kit.logoutCallOnly();
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    testWidgets(
      '${group.isEmpty ? '临时多人' : '群通话'}的主叫从 SDK 状态确认首位被叫接听',
      (tester) async {
        final (kit, engine, _) = await _startCallee(
          CallMediaType.audio,
          status: CallParticipantStatus.waiting,
        );
        const attempt = '0123456789abcdef0123456789abcdef';
        const id = 'outgoing-group';
        const invitees = ['first', 'second'];
        final state = CallStore.shared.state;
        final active = state.activeCall as ValueNotifier<CallInfo>;
        final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
        final participants =
            state.allParticipants as ValueNotifier<List<CallParticipantInfo>>;
        kit.setGroupCallTitle('group', '测试群');
        // 复用发起流程在 SDK 分配场次前保存的请求标识。
        GlobalState.instance.groupCallSession.begin(
          attemptId: attempt,
          callId: '',
          groupId: group,
          groupName: '',
          inviterId: 'callee',
          mediaType: CallMediaType.audio,
          memberIds: ['callee', ...invitees],
        );
        active.value = _OutgoingGroupCall(id, group, invitees);
        // 主叫可先入房，只有首位被叫接通才刷新原气泡。
        self.value = _Callee(CallParticipantStatus.accept);
        participants.value = [_Callee(CallParticipantStatus.accept)];
        expect(kit.acceptedCallAttempt.value, isNull);
        // 群通话验证引擎成员事件先于列表更新，临时多人验证仅有列表更新。
        if (group.isNotEmpty) {
          final observer = engine.lastObserver!;
          observer.onCallBegin!(
            id,
            TUICallMediaType.audio,
            CallObserverExtraInfo(),
          );
          expect(kit.acceptedCallAttempt.value, isNull);
          observer.onUserJoin!('first');
        } else {
          participants.value = [
            _Callee(CallParticipantStatus.accept),
            FakeParticipant('first', status: CallParticipantStatus.accept),
            FakeParticipant('second'),
          ];
          final first = kit.callMessageDeviceState.value.outgoingMultiAcceptance;
          expect((first?.accountId, first?.attemptId), ('callee', attempt));
          expect(first?.peerIds, {'first'});
          // 第二人的引擎事件可先于名单刷新，同场结束前保留各人的接听事实。
          engine.lastObserver!.onUserJoin!('second');
          expect(
            kit.callMessageDeviceState.value.outgoingMultiAcceptance?.peerIds,
            {'first', 'second'},
          );
        }
        final accepted = kit.acceptedCallAttempt.value;
        final connected = kit.callMessageDeviceState.value.connectedCallId;
        await kit.logoutCallOnly();
        expect(accepted, attempt);
        expect(connected, id);
        expect(kit.acceptedCallAttempt.value, isNull);
        expect(kit.callMessageDeviceState.value.outgoingMultiAcceptance, isNull);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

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
  _IncomingCall(CallMediaType media, {String group = '', bool outgoing = false})
    : super(
        callId: outgoing ? '' : 'incoming-call',
        chatGroupId: group,
        mediaType: media,
        inviterId: outgoing ? 'callee' : 'caller',
        inviteeIds: outgoing ? const ['caller'] : const ['callee'],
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

final class _OutgoingGroupCall extends FakeCallInfo {
  _OutgoingGroupCall(
    String id,
    String group,
    List<String> invitees, {
    String inviter = 'callee',
    super.startTime = 1,
    super.mediaType = CallMediaType.audio,
  }) : super(
         callId: id,
         chatGroupId: group,
         inviterId: inviter,
         inviteeIds: invitees,
       );

  @override
  int get duration => 0;

  @override
  String get roomId => 'test-room';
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

  /// 保留 UIKit 注册的观察者，模拟独立于 Store 快照的引擎回调。
  TUICallObserver? lastObserver;

  @override
  Future<TUIActionCallback> init(int sdkAppID, String userId, String userSig) {
    operations.add('init');
    return initialization.future;
  }

  @override
  Future<void> addObserver(TUICallObserver observer) async {
    lastObserver = observer;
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
  Future<TUIActionCallback> accept() async {
    operations.add('accept');
    return TUIActionCallback(code: TUIError.success, message: null);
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
  Future<V2TimValueCallback<Object>> callExperimentalAPI({
    required String api,
    Object? param,
  }) async => V2TimValueCallback(code: 0, desc: '');

  @override
  Future<V2TimCallback> logout() async => V2TimCallback(code: 0, desc: '');
}

final class _FailedLogoutManager extends V2TIMManager {
  @override
  Future<V2TimCallback> logout() async =>
      V2TimCallback(code: 1001, desc: 'SDK logout failed');
}
