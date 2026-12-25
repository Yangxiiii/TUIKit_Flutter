import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart' hide CallEndReason;
import 'package:tencent_calls_uikit/src/bridge/bootloader/bootloader.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_result_tracker.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimSDKListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/log_level_enum.dart';
import 'package:tencent_cloud_chat_sdk/enum/v2_tim_plugins.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';

import 'support/call_fakes.dart';

void main() {
  testWidgets('同场跨端接听优先提示，当前忙线不能加入其他场次', (tester) async {
    TUICallEngine.instance = _Engine();
    await AppServiceLocator.registerOrReplace(ActionGuard());
    final originalIm = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _JoinTestIm();
    final login = LoginStore.shared;
    final sdkState = CallStore.shared.state;
    final active = sdkState.activeCall as ValueNotifier<CallInfo>;
    final self = sdkState.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    addTearDown(() async {
      active.value = originalCall;
      self.value = originalSelf;
      await login.logout();
      TencentImSDKPlugin.v2TIMManager = originalIm;
    });
    await login.login(
      sdkAppID: 1,
      userID: 'join-test-account',
      userSig: 'test',
    );
    final kit = TUICallKitImpl.instance;
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => AppToast.host(child!),
        navigatorObservers: [Bootloader.instance],
        home: const Scaffold(),
      ),
    );
    const callId = 'pc-answered-call';
    const confirmed = '已在其它设备接听';
    const failed = '加入通话失败，请稍后重试';
    const busy = '当前正在通话中，无法加入其他通话';

    // PC 主动发起同一账号的通话时，手机只有群属性，没有其他设备接听回调。
    TUIEventBus.shared.publish(
      'call.startJoin',
      null,
      PublishParams(data: {
        'callId': 'pc-started-call',
        'mediaType': CallMediaType.video,
        'activeParticipantAccount': 'join-test-account',
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text(confirmed), findsOneWidget);
    expect(find.text(failed), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    active.value = FakeCallInfo(callId: callId, chatGroupId: 'group');
    self.value = FakeParticipant(
      'join-test-account',
      status: CallParticipantStatus.waiting,
    );

    // 模拟本端仍在等待，加入入口先返回占用，紧接着才收到 PC 接听回调。
    final joining = kit.join(callId);
    await tester.pump();
    expect(find.textContaining('通话'), findsNothing);
    kit.callEventListener.onCallEnded!(
      callId,
      CallMediaType.audio,
      CallEndReason.otherDeviceAccepted,
      'join-test-account',
    );
    await tester.pump(const Duration(seconds: 1));
    await joining;
    expect(find.text(confirmed), findsOneWidget);
    expect(find.text(failed), findsNothing);

    // 提示自然消失后，同场重按仍可识别；本机尚在等待，不能加入另一场。
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text(confirmed), findsNothing);
    await kit.join(callId);
    await tester.pumpAndSettle();
    expect(find.text(confirmed), findsOneWidget);
    final unrelatedJoin =
        kit.join('different-call', activeParticipantAccount: 'previous-account');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await unrelatedJoin;
    await tester.pumpAndSettle();
    expect(find.text(busy), findsOneWidget);
    expect(find.text(failed), findsNothing);
    expect(find.text(confirmed), findsNothing);

    // 旧轮次不能绕过跨端提示。本机仍在等待，正确代次也不能自动接听新邀请。
    final remote = kit.callMessageDeviceState.value.remoteAcceptance!;
    await kit.join(
      callId,
      confirmedDeparture: (
        account: remote.account,
        revision: remote.revision + 1,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(confirmed), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    TUIEventBus.shared.publish(
      'call.startJoin',
      null,
      PublishParams(
        data: {
          'callId': callId,
          'mediaType': CallMediaType.audio,
          'confirmedDeparture': (
            account: remote.account,
            revision: remote.revision,
          ),
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(failed), findsOneWidget);
    expect(find.text(confirmed), findsNothing);

    // 真机已因 PC 接听而撤铃，手机本地完全空闲，不能等 SDK 提交后再判忙。
    active.value = FakeCallInfo();
    self.value = FakeParticipant(
      'join-test-account',
      status: CallParticipantStatus.none,
    );
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text(busy), findsNothing);
    await kit.join('different-call');
    await tester.pumpAndSettle();
    expect(find.text(busy), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('没有宿主导航时，远端取消回调能完成以便 SDK 清理等待状态', (tester) async {
    TUICallEngine.instance = _Engine();
    await AppServiceLocator.registerOrReplace(ActionGuard());
    final kit = TUICallKitImpl.instance;
    expect(Bootloader.instance.navigator, isNull);

    expect(
      () => kit.callEventListener.onCallEnded!(
        'cold-start-call',
        CallMediaType.audio,
        CallEndReason.canceled,
        'caller',
      ),
      returnsNormally,
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('追加邀请超时，来电结束回调只发布本人的未接记录', (tester) async {
    TUICallEngine.instance = _Engine();
    await AppServiceLocator.registerOrReplace(ActionGuard());
    final originalIm = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _JoinTestIm();
    final login = LoginStore.shared;
    final kit = TUICallKitImpl.instance;
    final session = GlobalState.instance.groupCallSession;
    final reports = <GroupCallResultReport>[];
    addTearDown(() async {
      kit.setGroupCallResultHandler(null);
      session.clear();
      await login.logout();
      TencentImSDKPlugin.v2TIMManager = originalIm;
    });
    await login.login(sdkAppID: 1, userID: 'late', userSig: 'test');
    kit.setGroupCallResultHandler((report) async => reports.add(report));

    // 先收到无请求标识的来电，再补齐同场名单。用成员事件回放等待阶段，不启动媒体。
    for (final group in ['group', '']) {
      final id = 'late-invite-$group';
      kit.callEventListener.onCallReceived!(id, CallMediaType.audio, '');
      session.begin(
        callId: id,
        groupId: group,
        groupName: '',
        inviterId: 'caller',
        mediaType: CallMediaType.audio,
        memberIds: ['caller', 'peer', 'late'],
      );
      session.updateMember('caller', GroupCallMemberStatus.joined);
      session.updateMember('peer', GroupCallMemberStatus.joined);
      kit.callEventListener.onCallEnded!(
        id,
        CallMediaType.audio,
        CallEndReason.endByServer,
        'late',
      );
      await tester.pump();
      final report = reports.singleWhere((report) => report.callId == id);
      expect(report.outcome, GroupCallResultOutcome.unanswered);
      expect(report.durationSeconds, 0);
      expect(report.groupId, group);
    }
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));
}

/// 允许通话 Store 注册观察者和清理麦克风，测试不依赖原生媒体。
class _Engine extends Fake implements TUICallEngine {
  @override
  Future<void> addObserver(TUICallObserver observer) async {}

  @override
  Future<void> closeMicrophone() async {}
}

/// 提供真实登录 Store 需要的成功结果，避免测试依赖 IM 网络。
class _JoinTestIm extends V2TIMManager {
  @override
  Future<V2TimValueCallback<Object>> callExperimentalAPI({
    required String api,
    Object? param,
  }) async => V2TimValueCallback<Object>(code: 0, desc: '');

  @override
  Future<V2TimValueCallback<bool>> initSDK({
    required int sdkAppID,
    LogLevelEnum loglevel = LogLevelEnum.V2TIM_LOG_DEBUG,
    V2TimSDKListener? listener,
    bool? showImLog = true,
    String? initPath,
    String? logPath,
    List<V2TimPlugins>? plugins,
  }) async => V2TimValueCallback<bool>(code: 0, desc: '', data: true);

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
