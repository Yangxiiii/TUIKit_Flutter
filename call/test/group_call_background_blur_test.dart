import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart'
    show TUIActionCallback, TUIError;
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart'
    show GlobalState;
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_member.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_scene.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

import 'support/call_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final success = TUIActionCallback(code: TUIError.success, message: '成功');
  final failure = TUIActionCallback(code: TUIError.errFailed, message: '未授权');
  late FakeCallStore store;
  late CallManager manager;
  late String account;
  late List<int> levels;
  late Future<TUIActionCallback> Function() reply;

  setUp(() async {
    await AppServiceLocator.registerOrReplace(ActionGuard());
    GlobalState.instance.clearGroupCall();
    account = 'self';
    levels = [];
    reply = () async => success;
    store = FakeCallStore();
    store.state.activeCall.value = FakeCallInfo(
      callId: 'group',
      mediaType: CallMediaType.video,
      chatGroupId: 'team',
    );
    store.state.selfInfo.value = FakeParticipant(
      account,
      status: CallParticipantStatus.accept,
      isCameraOpened: true,
    );
    manager = CallManager.testing(
      store: store,
      accountId: () => account,
      switchCamera: (_) {},
      setBlurBackground: (level) {
        levels.add(level);
        return reply();
      },
    );
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test('$platform 没有成功回执时立即选中并允许再次点击关闭', () async {
      debugDefaultTargetPlatformOverride = platform;
      final pending = Completer<TUIActionCallback>();
      reply = () => pending.future;
      final first = manager.toggleBackgroundBlur('group');
      expect(manager.backgroundBlur.value, isTrue);
      expect(levels, [2]);
      await manager.flipCamera();
      expect(manager.backgroundBlur.value, isTrue);
      final second = manager.toggleBackgroundBlur('group');
      expect(levels, [2, 0]);
      expect(manager.backgroundBlur.value, isFalse);
      pending.complete(success);
      await Future.wait([first, second]);
      expect(manager.backgroundBlur.value, isFalse);
    });
  }

  test('开启和关闭明确失败时恢复上次选择，允许立即重试', () async {
    reply = () async => failure;
    await manager.toggleBackgroundBlur('group');
    expect(manager.backgroundBlur.value, isFalse);
    reply = () async => success;
    await manager.toggleBackgroundBlur('group');
    expect(manager.backgroundBlur.value, isTrue);
    reply = () async => failure;
    await manager.toggleBackgroundBlur('group');
    expect(manager.backgroundBlur.value, isTrue);
    reply = () async => success;
    await manager.toggleBackgroundBlur('group');
    expect(manager.backgroundBlur.value, isFalse);
    reply = () => throw StateError('引擎不可用');
    await manager.toggleBackgroundBlur('group');
    expect(manager.backgroundBlur.value, isFalse);
    expect(levels, [2, 2, 0, 0, 2]);
  });

  test('快速开关再开启，最早的失败不能撤销最后一次选择', () async {
    final old = Completer<TUIActionCallback>();
    reply = () => old.future;
    final first = manager.toggleBackgroundBlur('group');
    reply = () async => success;
    await manager.toggleBackgroundBlur('group');
    await manager.toggleBackgroundBlur('group');
    expect(levels, [2, 0, 2]);
    old.complete(failure);
    await first;
    expect(manager.backgroundBlur.value, isTrue);
  });

  test('挂断立即清理一次，旧场次和清理回执不阻塞或撤销重呼', () async {
    final old = Completer<TUIActionCallback>();
    reply = () => old.future;
    final pending = manager.toggleBackgroundBlur('group');
    manager.invalidateDevicePreparation();
    manager.invalidateDevicePreparation();
    expect(manager.backgroundBlur.value, isFalse);
    expect(levels, [2, 0]);
    store.state.activeCall.value = FakeCallInfo(
      callId: 'new',
      mediaType: CallMediaType.video,
      inviteeIds: ['a', 'b'],
    );
    reply = () async => success;
    await manager.toggleBackgroundBlur('new');
    expect(levels, [2, 0, 2]);
    old.complete(failure);
    await pending;
    expect(manager.backgroundBlur.value, isTrue);
    manager.invalidateDevicePreparation();
    expect(manager.backgroundBlur.value, isFalse);
    expect(levels, [2, 0, 2, 0]);
  });

  testWidgets('原生回调窗口结束后保留选中状态，再点仍然关闭', (tester) async {
    reply = () => Completer<TUIActionCallback>().future.timeout(
      const Duration(seconds: 10),
    );
    final first = manager.toggleBackgroundBlur('group');
    await tester.pump(const Duration(seconds: 11));
    await first;
    expect(manager.backgroundBlur.value, isTrue);
    final second = manager.toggleBackgroundBlur('group');
    expect(levels, [2, 0]);
    await tester.pump(const Duration(seconds: 11));
    await second;
    expect(manager.backgroundBlur.value, isFalse);
  });

  test('临时多人主叫在等待期使用空场次标识，分配标识后保留选中状态', () async {
    store.state.activeCall.value = FakeCallInfo(
      mediaType: CallMediaType.video,
      inviteeIds: ['a', 'b'],
    );
    store.state.selfInfo.value = FakeParticipant('self', isCameraOpened: true);
    await manager.toggleBackgroundBlur('');
    expect(manager.backgroundBlur.value, isTrue);
    store.state.activeCall.value = FakeCallInfo(
      callId: 'assigned',
      mediaType: CallMediaType.video,
      inviteeIds: ['a', 'b'],
    );
    await manager.toggleBackgroundBlur('assigned');
    expect(levels, [2, 0]);
  });

  test('临时多人语音主叫等待时开摄像头，接通后仍能取消虚化', () async {
    store.state.activeCall.value = FakeCallInfo(
      callId: 'audio',
      mediaType: CallMediaType.audio,
      inviteeIds: ['a', 'b'],
    );
    store.state.selfInfo.value = FakeParticipant('self', isCameraOpened: true);
    await manager.toggleBackgroundBlur('audio');
    expect(manager.backgroundBlur.value, isTrue);

    // 主叫接通后沿用原语音邀请，虚化仍由同一场次管理。
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
      isCameraOpened: true,
    );
    await manager.toggleBackgroundBlur('audio');
    expect(levels, [2, 0]);
    expect(manager.backgroundBlur.value, isFalse);
    expect(store.state.activeCall.value.mediaType, CallMediaType.audio);
  });

  test('错误场次、换号、鸿蒙、单聊和被叫等待期间不调用虚化', () async {
    await manager.toggleBackgroundBlur('other');
    account = 'another';
    await manager.toggleBackgroundBlur('group');
    account = 'self';
    debugDefaultTargetPlatformOverride = TargetPlatform.ohos;
    expect(manager.supportsBackgroundBlur, isFalse);
    await manager.toggleBackgroundBlur('group');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    store.state.activeCall.value = FakeCallInfo(
      callId: 'one',
      mediaType: CallMediaType.video,
      inviteeIds: ['peer'],
    );
    await manager.toggleBackgroundBlur('one');
    store.state.activeCall.value = FakeCallInfo(
      callId: 'audio',
      mediaType: CallMediaType.audio,
      inviteeIds: ['peer'],
    );
    await manager.toggleBackgroundBlur('audio');
    store.state.activeCall.value = FakeCallInfo(
      callId: 'incoming',
      mediaType: CallMediaType.video,
      inviterId: 'peer',
      chatGroupId: 'team',
    );
    store.state.selfInfo.value = FakeParticipant('self');
    await manager.toggleBackgroundBlur('incoming');
    expect(levels, isEmpty);
  });

  Future<void> verifyScene(WidgetTester tester, CallMediaType mediaType) async {
    store.state.activeCall.value = FakeCallInfo(
      callId: 'group',
      mediaType: mediaType,
      chatGroupId: 'team',
      inviterId: 'peer',
    );
    // 模拟原生已经执行但不返回成功回执，同时核对可见底色和无障碍状态。
    reply = () => Completer<TUIActionCallback>().future;
    final button = find.bySemanticsIdentifier('call.group.backgroundBlur');
    Color? buttonColor() {
      final container = tester.widget<Container>(
        find.descendant(of: button, matching: find.byType(Container)),
      );
      return (container.decoration! as BoxDecoration).color;
    }

    final self = find.bySemanticsIdentifier('call.group.member.self');
    final peer = find.bySemanticsIdentifier('call.group.member.peer');
    Future<void> show({
      bool camera = true,
      bool ended = false,
      bool supported = true,
    }) => tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: manager.backgroundBlur,
            builder: (context, selected, _) => GroupCallScene(
              title: '群通话',
              status: const SizedBox.shrink(),
              members: [
                for (final id in ['peer', 'self', 'other'])
                  GroupCallMember(
                    id: id,
                    name: id,
                    status: GroupCallMemberStatus.joined,
                    cameraOn: id != 'self' || camera,
                  ),
              ],
              inviterId: 'peer',
              selfId: 'self',
              incoming: false,
              ended: ended,
              video: mediaType == CallMediaType.video,
              controls: const SizedBox.shrink(),
              videoBuilder: (_) => const SizedBox.shrink(),
              backgroundBlur: supported
                  ? (
                      selected: selected,
                      onTap: () => manager.toggleBackgroundBlur('group'),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
    // 即便其他成员已开摄像头，只有本人开启采集后才出现开关。
    await show(camera: false);
    expect(button, findsNothing);
    await show();
    expect(button, findsOneWidget);
    expect(tester.getSize(button), const Size.square(32));
    expect(
      tester.getTopLeft(button) - tester.getTopLeft(self),
      const Offset(4, 4),
    );
    expect(find.byIcon(AppIcons.blur), findsOneWidget);
    final initialColor = buttonColor();
    expect(initialColor, isNot(Colors.white));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(levels, [2]);
    expect(peer, findsOneWidget);
    expect(buttonColor(), Colors.white);
    expect(tester.widget<Semantics>(button).properties.toggled, isTrue);

    // 摄像头重开或最小化后重建整个通话页，状态仍归同一场次所有。
    await show(camera: false);
    expect(button, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await show();
    expect(tester.widget<Semantics>(button).properties.toggled, isTrue);
    expect(levels, [2]);

    // 放大本人时只保留大画面的虚化按钮，切到他人后本人的缩略卡不显示按钮。
    await tester.tap(self);
    await tester.pumpAndSettle();
    final selfThumbnail = find.bySemanticsIdentifier(
      'call.group.thumbnail.self',
    );
    final peerThumbnail = find.bySemanticsIdentifier(
      'call.group.thumbnail.peer',
    );
    expect(selfThumbnail, findsNothing);
    expect(button, findsOneWidget);
    expect(peer, findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(levels, [2, 0]);
    expect(tester.widget<Semantics>(button).properties.toggled, isFalse);
    expect(buttonColor(), initialColor);
    expect(peer, findsNothing);
    await tester.tap(peerThumbnail);
    await tester.pumpAndSettle();
    expect(selfThumbnail, findsOneWidget);
    expect(peerThumbnail, findsNothing);
    expect(button, findsNothing);
    await tester.tap(peer);
    await tester.pumpAndSettle();
    await show(camera: false);
    expect(button, findsNothing);
    await show();
    expect(button, findsOneWidget);
    expect(store.state.activeCall.value.mediaType, mediaType);
    await show(ended: true);
    expect(button, findsNothing);
    await show(supported: false);
    expect(button, findsNothing);
  }

  for (final mediaType in [CallMediaType.audio, CallMediaType.video]) {
    testWidgets(
      '$mediaType 本人开摄像头显示虚化，可在宫格和大画面切换，关摄像头时隐藏',
      (tester) => verifyScene(tester, mediaType),
    );
  }
}
