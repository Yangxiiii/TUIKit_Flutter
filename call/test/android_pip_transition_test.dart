import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart'
    show TUIActionCallback, TUICallEngine, TUICallObserver, TUIError, VideoView;
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/call_grid_widget.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/participant/call_video_view.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/pip/call_pip_widget.dart';

import 'support/call_fakes.dart';

void main() {
  for (final floating in [false, true]) {
    for (final resizeFirst in [false, true]) {
      final source = floating ? '应用内浮窗' : '全屏';
      final first = resizeFirst ? '窗口先缩小' : '进入事件先到';
      testWidgets(
        '安卓群通话从$source进入画中画，$first时首帧安全且还原同场',
        (tester) async {
          const full = Size(390, 844);
          const small = Size(144, 256);

          // 在可返回的聊天路由上挂载真实通话浮层，记住原页面以检测错误的出栈或重建。
          final engine = _Engine();
          final (router, chat) = await _mountCall(tester, engine);
          final originalChat = tester.element(find.text('原聊天页'));
          final grid = find.byType(CallGridWidget);
          final restore = find.bySemanticsIdentifier('call.restore');
          final local = find.byKey(const ValueKey('视频self'));
          final pip = find.byType(CallPipWidget);
          if (floating) {
            router.showFloatingPage();
          } else {
            router.showCallingPage();
          }
          await tester.pumpAndSettle();
          expect(floating ? restore : grid, findsOneWidget);
          // 群通话应用内卡片仅展示头像，第一次进入系统小窗才绑定本机视频。
          final originalVideo = floating ? null : tester.element(local);
          if (!floating) engine.localView.onViewCreated!(37);

          // Android 窗口与模式通知可能跨帧。先收到尺寸时，旧布局也必须安全。
          if (resizeFirst) {
            tester.view.physicalSize = small;
            await tester.pump();
            expect(tester.takeException(), isNull);
            if (!floating) {
              // 过渡帧仍要覆盖整个窗口，防止等比缩放时露出原聊天内容。
              expect(
                tester.getTopLeft(grid),
                offsetMoreOrLessEquals(Offset.zero),
              );
              expect(
                tester.getBottomRight(grid),
                offsetMoreOrLessEquals(const Offset(144, 256)),
              );
            }
            expect(
              router.getCurrentPageRoute(),
              floating ? CallPageType.floating : CallPageType.calling,
            );
          }
          router.showPipPage();
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(pip, findsOneWidget);
          expect(find.byType(CallPipCanvas), findsOneWidget);
          final preview = tester.element(local);
          if (floating) {
            engine.localView.onViewCreated!(37);
          } else {
            expect(preview, same(originalVideo));
          }
          expect(GlobalState.instance.groupLocalVideoView.value?.viewId, 37);
          expect(
            tester.getRect(pip),
            Offset.zero & (resizeFirst ? small : full),
          );
          expect(grid, findsNothing);
          expect(restore, findsNothing);

          // 后到的尺寸通知要铺满当前窗口，不能沿用之前的全屏或卡片尺寸。
          if (!resizeFirst) tester.view.physicalSize = small;
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(tester.getRect(pip), Offset.zero & small);
          expect(router.getCurrentPageRoute(), CallPageType.pip);

          // 退出事件也可能早于窗口放大，在尺寸恢复前单独检查该帧。
          if (!resizeFirst) {
            tester.view.physicalSize = full;
            await tester.pump();
            expect(tester.takeException(), isNull);
            expect(tester.getRect(pip), Offset.zero & full);
          }
          router.showCallingPage();
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(pip, findsNothing);
          if (resizeFirst) tester.view.physicalSize = full;
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(tester.getSize(grid), full);
          expect(tester.element(local), same(preview));
          expect(engine.bindings, [37]);
          expect(restore, findsNothing);
          expect(router.getCurrentPageRoute(), CallPageType.calling);

          // 仅关闭通话浮层，原聊天页和仍在进行的 SDK 场次均应保留。
          final disposed = engine.localView;
          router.closeAllPage();
          await tester.pumpAndSettle();
          disposed.onViewDisposed!(37);
          disposed.onViewCreated!(38);
          expect(GlobalState.instance.groupLocalVideoView.value, isNull);
          expect(engine.bindings, [37]);
          expect(grid, findsNothing);
          expect(chat.isCurrent, isTrue);
          expect(tester.element(find.text('原聊天页')), same(originalChat));
          final state = CallStore.shared.state;
          expect(state.activeCall.value.callId, 'pip-group');
          expect(state.selfInfo.value.status, CallParticipantStatus.accept);
          expect(engine.hangups, 0);
        },
        variant: const TargetPlatformVariant({TargetPlatform.android}),
      );
    }
  }

  testWidgets(
    '群视频经过矮宽窗口仍保留本机画面，缩放期间不会提前切到系统画中画',
    (tester) async {
      final (router, _) = await _mountCall(tester, _Engine());
      router.showCallingPage();
      await tester.pumpAndSettle();
      final local = find.byKey(const ValueKey('视频self'));
      final preview = tester.element(local);
      for (final size in const [Size(640, 320), Size(180, 320)]) {
        tester.view.physicalSize = size;
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(tester.element(local), same(preview));
        expect(router.getCurrentPageRoute(), CallPageType.calling);
      }
      router.showPipPage();
      await tester.pump();
      expect(tester.element(local), same(preview));
      router.closeAllPage();
      await tester.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    '系统画中画打断应用内浮窗还原动画时首帧即铺满窗口',
    (tester) async {
      final (router, _) = await _mountCall(tester, _Engine(), group: false);
      router.showFloatingPage();
      await tester.pumpAndSettle();
      router.showCallingPage();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      router.showPipPage();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byType(CallPipCanvas)),
        const Rect.fromLTWH(0, 0, 390, 844),
      );
      router.closeAllPage();
      await tester.pump(const Duration(milliseconds: 250));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    '单聊从视频浮窗进入系统小窗，原有本机预览随同一通话还原，换场拒绝旧回调',
    (tester) async {
      final engine = _Engine();
      final (router, _) = await _mountCall(tester, engine, group: false);
      final local = find.byKey(const ValueKey('视频self'));
      router.showCallingPage();
      await tester.pumpAndSettle();
      router.showFloatingPage();
      await tester.pumpAndSettle();
      final preview = tester.element(local);
      engine.localView.onViewCreated!(51);
      router.showPipPage();
      tester.view.physicalSize = const Size(180, 320);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tester.element(local), same(preview));
      expect(tester.getRect(local), const Rect.fromLTWH(117, 16, 60, 320 / 3));
      router.showCallingPage();
      await tester.pump();
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.element(local), same(preview));

      // 即使账号相同，上一场异步返回的句柄也不能交给新通话。
      final active =
          CallStore.shared.state.activeCall as ValueNotifier<CallInfo>;
      final previous = engine.localView;
      active.value = _ConnectedCall(group: false, callId: '新场次');
      previous.onViewCreated!(52);
      await tester.pumpAndSettle();
      expect(tester.element(local), isNot(same(preview)));
      engine.localView.onViewCreated!(53);
      expect(engine.bindings, [51, 53]);
      expect(engine.hangups, 0);
      router.closeAllPage();
      await tester.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}

/// 使用与宿主相同的导航浮层，并在用例结束时恢复原通话状态。
Future<(CallPageRouter, MaterialPageRoute<void>)> _mountCall(
  WidgetTester tester,
  _Engine engine, {
  bool group = true,
}) async {
  // 用逻辑像素直接控制窗口大小，分别模拟系统尺寸和模式事件。
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  // SDK 读取默认引擎时会加载移动端动态库，每个用例都在读取状态前注入独立替身。
  TUICallEngine.instance = engine;
  final state = CallStore.shared.state;
  final active = state.activeCall as ValueNotifier<CallInfo>;
  final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
  final participants =
      state.allParticipants as ValueNotifier<List<CallParticipantInfo>>;
  final camera =
      DeviceStore.shared.state.cameraStatus as ValueNotifier<DeviceStatus>;
  final oldBuilder = CallVideoView.debugVideoBuilder;
  final oldParticipants = participants.value;
  final oldCamera = camera.value;
  final oldView = GlobalState.instance.groupLocalVideoView.value;
  final originalCall = active.value;
  final originalSelf = self.value;
  final key = GlobalKey<NavigatorState>();
  final router = CallPageRouter(navigatorGetter: () => key.currentState);
  addTearDown(() {
    router.dispose();
    active.value = originalCall;
    self.value = originalSelf;
    participants.value = oldParticipants;
    camera.value = oldCamera;
    CallVideoView.debugVideoBuilder = oldBuilder;
    GlobalState.instance.groupLocalVideoView.value = oldView;
  });

  // 只替代移动端原生表面，用真实视图的键和创建回调检查节点复用与绑定参数。
  CallVideoView.debugVideoBuilder = (id, view) {
    if (id == 'self') engine.localView = view;
    return KeyedSubtree(
      key: view.key,
      child: SizedBox.expand(key: ValueKey('视频$id')),
    );
  };
  active.value = _ConnectedCall(group: group);
  self.value = FakeParticipant(
    'self',
    status: CallParticipantStatus.accept,
    isCameraOpened: true,
  );
  camera.value = DeviceStatus.on;
  participants.value = [
    FakeParticipant(
      'peer',
      status: CallParticipantStatus.accept,
      isCameraOpened: true,
    ),
  ];
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: key,
      home: const Scaffold(body: Text('首页')),
    ),
  );
  final chat = MaterialPageRoute<void>(
    builder: (_) => const Scaffold(body: Text('原聊天页')),
  );
  unawaited(key.currentState!.push(chat));
  await tester.pumpAndSettle();
  return (router, chat);
}

/// 含对端画面及已接通时长的单聊或群视频测试场次。
final class _ConnectedCall extends FakeCallInfo {
  _ConnectedCall({required bool group, super.callId = 'pip-group'})
    : super(
        inviteeIds: const ['peer'],
        chatGroupId: group ? 'group' : '',
        mediaType: CallMediaType.video,
      );

  @override
  int get duration => 10;

  @override
  String get roomId => '';
}

/// 记录展示形态变化期间的原生预览绑定和挂断信令。
final class _Engine extends Fake implements TUICallEngine {
  /// 最近构建的本机视图，用于模拟原生视图异步创建。
  late VideoView localView;

  /// 按调用顺序记录引擎接收到的本机视图句柄。
  final bindings = <int>[];

  @override
  Future<void> callExperimentalAPI(Map<String, dynamic> jsonMap) async {
    if (jsonMap['api'] == 'setLocalView') {
      bindings.add(jsonMap['params']['videoView'] as int);
    }
  }

  /// 通话浮层的展示和销毁均不能主动挂断通话。
  int hangups = 0;

  @override
  Future<void> addObserver(TUICallObserver observer) async {}

  @override
  Future<TUIActionCallback> hangup() async {
    hangups++;
    return TUIActionCallback(code: TUIError.success, message: null);
  }
}
