import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart'
    show TUICallEngine, TUICallObserver;
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/state/group_control_state.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/participant/call_video_view.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/pip/call_pip_widget.dart';

import 'support/call_fakes.dart';

/// 允许 SDK 状态仓库注册监听，测试不启动原生采集。
class _Engine extends Fake implements TUICallEngine {
  @override
  Future<void> addObserver(TUICallObserver observer) async {}
}

/// 仅切换会控上报的相机结果，保持设备仓库和成员通知不变。
GroupControlState _control(
  bool cameraOn, {
  String callId = '本场',
  String selfId = '本机',
}) => GroupControlState(
  callId: callId,
  sessionId: '本次入会',
  selfId: selfId,
  hostId: '主持人',
  policyKnown: true,
  version: 1,
  allowSelfUnmute: true,
  allowVideo: true,
  muteAll: false,
  cameraAllClosed: false,
  microphoneOn: false,
  cameraOn: cameraOn,
);

void main() {
  final video = find.byKey(const ValueKey('视频本机'));
  const pip = Directionality(
    textDirection: TextDirection.ltr,
    child: CallPipWidget(),
  );
  final global = GlobalState.instance;
  late ValueNotifier<CallInfo> active;
  late ValueNotifier<CallParticipantInfo> self;
  late ValueNotifier<DeviceStatus> camera;

  setUp(() {
    TUICallEngine.instance = _Engine();
    // 仅替代原生视频表面，保留真实小窗和视频组件的挂载、销毁流程。
    final previousBuilder = CallVideoView.debugVideoBuilder;
    CallVideoView.debugVideoBuilder = (id, view) =>
        SizedBox.expand(key: ValueKey('视频$id'));
    addTearDown(() => CallVideoView.debugVideoBuilder = previousBuilder);
    final state = CallStore.shared.state;
    active = state.activeCall as ValueNotifier<CallInfo>;
    self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    camera =
        DeviceStore.shared.state.cameraStatus as ValueNotifier<DeviceStatus>;
    final previousCall = active.value;
    final previousSelf = self.value;
    final previousCamera = camera.value;
    final previousControl = global.groupControl.value;
    addTearDown(() {
      active.value = previousCall;
      self.value = previousSelf;
      camera.value = previousCamera;
      global.setGroupControlState(previousControl);
    });
    camera.value = DeviceStatus.off;
    self.value = FakeParticipant('本机', status: CallParticipantStatus.accept);
  });

  testWidgets('群会控独立更新时切换头像和预览，重开复用本机视图', (tester) async {
    active.value = FakeCallInfo(
      callId: '本场',
      chatGroupId: '群',
      mediaType: CallMediaType.video,
    );
    global.setGroupControlState(_control(true));
    await tester.pumpWidget(pip);
    expect(video, findsOneWidget);
    final original = tester.element(video);
    global.setGroupControlState(_control(false));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(video, findsNothing);
    global.setGroupControlState(_control(true));
    await tester.pump();
    expect(tester.element(video), same(original));
  });

  testWidgets('临时多人缺少本场本人会控时回退到自己的参会状态', (tester) async {
    active.value = FakeCallInfo(
      callId: '本场',
      inviteeIds: const ['甲', '乙'],
      mediaType: CallMediaType.video,
    );
    self.value = FakeParticipant(
      '本机',
      status: CallParticipantStatus.accept,
      isCameraOpened: true,
    );
    await tester.pumpWidget(pip);
    expect(video, findsOneWidget);
    global.setGroupControlState(_control(false, callId: '上一场'));
    await tester.pump();
    expect(video, findsOneWidget);
    global.setGroupControlState(_control(false, selfId: '其他账号'));
    await tester.pump();
    expect(video, findsOneWidget);
    global.setGroupControlState(_control(false));
    await tester.pump();
    expect(video, findsNothing);
  });

  testWidgets('单聊关镜头不受滞后的成员状态和会控影响，换场释放旧预览', (tester) async {
    active.value = FakeCallInfo(callId: '本场', mediaType: CallMediaType.video);
    self.value = FakeParticipant(
      '本机',
      status: CallParticipantStatus.accept,
      isCameraOpened: true,
    );
    global.setGroupControlState(_control(true));
    camera.value = DeviceStatus.on;
    await tester.pumpWidget(pip);
    final original = tester.element(video);
    camera.value = DeviceStatus.off;
    await tester.pump();
    expect(video, findsNothing);
    expect(find.byType(Image), findsOneWidget);
    camera.value = DeviceStatus.on;
    await tester.pump();
    expect(tester.element(video), same(original));
    active.value = FakeCallInfo(callId: '下一场', mediaType: CallMediaType.video);
    await tester.pump();
    expect(tester.element(video), isNot(same(original)));
  });
}
