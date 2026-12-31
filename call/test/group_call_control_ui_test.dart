import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/state/group_control_state.dart';
import 'package:tencent_calls_uikit/src/view/call_presentation_theme.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_management_flow.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_member.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_members_sheet.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_more_sheet.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_mute_all_dialog.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_presentation.dart';

import 'group_call_control_preview_session.dart';

Widget _app(Widget child) => MaterialApp(
    theme:
        AppThemeFactory.create(const AppNormalColorScheme(), Brightness.light),
    home: Scaffold(body: child));

GroupControlState _control(
        {String hostId = 'self',
        String sessionId = 'session',
        int version = 1,
        bool known = true,
        bool allowUnmute = false,
        bool allowVideo = false,
        Map<String, Set<GroupControlDevice?>> pending = const {},
        GroupControlOutcome? peerMicrophone}) =>
    GroupControlState(
        callId: 'call',
        sessionId: sessionId,
        selfId: 'self',
        hostId: hostId,
        policyKnown: known,
        version: version,
        allowSelfUnmute: allowUnmute,
        allowVideo: allowVideo,
        muteAll: true,
        cameraAllClosed: false,
        microphoneOn: true,
        cameraOn: false,
        pendingByUserId: pending,
        // 真实回执同时更新成员汇总与设备结果，面板只在对应设备上保留反馈。
        resultsByUserId: {'peer': ?peerMicrophone},
        resultsByDevice: {('peer', GroupControlDevice.microphone): ?peerMicrophone});

const _members = [
  GroupCallMember(
      id: 'self',
      name: '本人',
      status: GroupCallMemberStatus.joined,
      microphoneOn: true),
  GroupCallMember(
      id: 'peer',
      name: '对方',
      status: GroupCallMemberStatus.joined,
      microphoneOn: true),
];

void main() {
  test('确认期间换场、主持交接和策略变更均使旧操作失效', () {
    final expected = _control();
    for (final current in [
      _control(sessionId: 'new'),
      _control(hostId: 'peer'),
      _control(version: 2),
      null
    ]) {
      expect(
          isCurrentGroupControlOperation(
              expected: expected,
              current: current,
              presentationIsCurrent: true),
          isFalse);
    }
    expect(
        isCurrentGroupControlOperation(
            expected: expected,
            current: _control(),
            presentationIsCurrent: false),
        isFalse);
    expect(
        isCurrentGroupControlOperation(
            expected: expected,
            current: _control(),
            presentationIsCurrent: true),
        isTrue);
  });

  testWidgets('全员相机独立于权限草稿，等待中禁用且成功后保留管理面板', (tester) async {
    final done = Completer<bool>();
    bool? target;
    var policyCalls = 0;
    await tester.pumpWidget(_app(GroupCallMoreSheet(
        allowSelfUnmute: false,
        allowVideo: false,
        canManage: true,
        onConfirm: (_, _) async {
          policyCalls++;
          return true;
        },
        onAllCameras: (enabled) {
          target = enabled;
          return done.future;
        })));
    await tester
        .tap(find.bySemanticsIdentifier('call.group.permissions.video'));
    await tester.pump();
    await tester
        .tap(find.bySemanticsIdentifier('call.group.permissions.openCameras'));
    await tester.pump();
    expect(target, isTrue);
    expect(policyCalls, 0);
    expect(find.text('处理中…'), findsOneWidget);
    expect(
        tester
            .getSemantics(find
                .bySemanticsIdentifier('call.group.permissions.closeCameras'))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse);
    done.complete(true);
    await tester.pump();
    expect(find.byType(GroupCallMoreSheet), findsOneWidget);
  });
  testWidgets('全员静音确认每次默认禁止自行开麦，复选只改变本次草稿', (tester) async {
    bool? draft;
    await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppDarkColorScheme(), Brightness.dark),
        home: CallPresentationTheme(
            builder: (_) => Scaffold(
                body: GroupMuteAllContent(onChanged: (value) => draft = value)))));
    final checkbox = find.byType(Checkbox);
    final unchecked = tester.widget<Checkbox>(checkbox);
    expect(Theme.of(tester.element(checkbox)).brightness, Brightness.light);
    expect(unchecked.value, isFalse);
    expect((unchecked.side! as WidgetStateBorderSide).resolve({})?.color,
        const Color(0xFF5E5E5E));
    expect(draft, isNull);
    await tester.tap(find
        .bySemanticsIdentifier('call.group.muteAllConfirm.allowSelfUnmute'));
    await tester.pump();
    expect(draft, isTrue);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('更多管理取当前权限，等待结果不重复提交，失败保持面板', (tester) async {
    final completed = Completer<bool>();
    var count = 0;
    (bool, bool)? submitted;
    await tester.pumpWidget(_app(GroupCallMoreSheet(
        allowSelfUnmute: true,
        allowVideo: false,
        canManage: true,
        onConfirm: (unmute, video) {
          count++;
          submitted = (unmute, video);
          return completed.future;
        })));
    expect(
        tester
            .widgetList<Switch>(find.byType(Switch))
            .map((value) => value.value),
        [true, false]);
    await tester
        .tap(find.bySemanticsIdentifier('call.group.permissions.video'));
    await tester.pump();
    await tester
        .tap(find.bySemanticsIdentifier('call.group.permissions.confirm'));
    await tester.pump();
    expect(submitted, (true, true));
    expect(find.text('处理中…'), findsOneWidget);
    expect(
        tester
            .widgetList<Switch>(find.byType(Switch))
            .every((value) => value.onChanged == null),
        isTrue);
    expect(count, 1);
    completed.complete(false);
    await tester.pump();
    expect(find.text('确认'), findsOneWidget);
    expect(find.byType(GroupCallMoreSheet), findsOneWidget);
  });

  testWidgets('新策略重置旧草稿，非主持人仍能读取真实开关但不能修改', (tester) async {
    await tester.pumpWidget(_app(const GroupCallMoreSheet(
        allowSelfUnmute: true,
        allowVideo: true,
        policyVersion: 1,
        canManage: true)));
    await tester
        .tap(find.bySemanticsIdentifier('call.group.permissions.video'));
    await tester.pump();
    await tester.pumpWidget(_app(const GroupCallMoreSheet(
        allowSelfUnmute: false,
        allowVideo: true,
        policyVersion: 2,
        canManage: false)));
    final switches = tester.widgetList<Switch>(find.byType(Switch));
    expect(switches.map((value) => value.value), [false, true]);
    expect(switches.every((value) => value.onChanged == null), isTrue);
    expect(find.text('当前无权修改通话权限'), findsOneWidget);
  });

  testWidgets('同一设备连点只发一次，八秒无结果只提示等待设备确认超时', (tester) async {
    // 对方已在通话名单中，但没有在线会控端点，不会回复设备执行结果。
    final session = GroupControlPreviewSession([_members.first]);
    addTearDown(session.dispose);
    await AppServiceLocator.registerOrReplace(session.guard);
    addTearDown(AppServiceLocator.unregister<ActionGuard>);
    final controller = session.host;
    await controller.start();
    controller.updateMembers(['self', 'peer']);
    await tester.pumpWidget(_app(AppToast.host(const SizedBox.shrink())));
    final flow = GroupCallManagementFlow(
      context: tester.element(find.byType(Scaffold)),
      updates: controller,
      readMembers: () => _members,
      onRetry: (_) async {},
      sessionKey: controller.sessionId,
      selfId: controller.selfId,
      isCurrent: () => true,
      readState: () => controller.value,
      readController: () => controller,
      isSelfDeviceOn: (_) => false,
      closeSelfDevice: (_) async {},
    );

    // 先核对两次点击共用同一操作，避免提示浮层自身去重掩盖重复提交。
    const device = GroupControlDevice.microphone;
    final request = flow.setDevice('peer', device, false);
    expect(flow.setDevice('peer', device, false), same(request));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 7999));
    expect(controller.value.isDevicePending('peer', device), isTrue);
    expect(find.text('会控失败'), findsNothing);

    // 直发请求从点击起等待设备结果，没有额外的握手等待。
    await tester.pump(const Duration(milliseconds: 1));
    expect(controller.value.isDevicePending('peer', device), isFalse);
    await request;
    await tester.pumpAndSettle();
    final outcome = controller.value.resultsByDevice[('peer', device)]!;
    expect(outcome.status, GroupControlStatus.timeout);
    expect(outcome.error, '未收到设备确认');
    expect(find.text('会控失败'), findsNothing);
    expect(find.text('等待设备确认超时'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('会控失败'), findsNothing);
    expect(find.text('等待设备确认超时'), findsNothing);
  });

  testWidgets('成员设备等待和失败只在对应设备反馈，列表底部不显示汇总', (tester) async {
    final semantics = tester.ensureSemantics();
    (String, GroupControlDevice, bool)? command;
    Future<void> show(GroupControlState state, {bool ended = false}) async {
      await tester.pumpWidget(_app(GroupCallMembersSheet(
        members: _members,
        selfId: 'self',
        ended: ended,
        controlState: state,
        onMicrophone: () {},
        onCamera: () {},
        onRetry: (_) {},
        onMemberDevice: (id, device, enabled) => command = (id, device, enabled),
      )));
      // 每次状态变化都核对列表边界，防止只隐藏文案却仍为底栏留白。
      expect(tester.getBottomLeft(find.byType(ListView)).dy,
          tester.getBottomLeft(find.byType(GroupCallMembersSheet)).dy);
    }

    await show(_control(known: false, hostId: 'offline'));
    expect(find.text('会控权限尚未同步'), findsNothing);
    await tester.tap(find.bySemanticsIdentifier('call.group.members.camera.peer'));
    expect(command, ('peer', GroupControlDevice.camera, true));
    await tester.tap(find.bySemanticsIdentifier('call.group.members.microphone.peer'));
    expect(command, ('peer', GroupControlDevice.microphone, false));
    command = null;
    await show(_control());
    final target =
        find.bySemanticsIdentifier('call.group.members.microphone.peer');
    await tester.tap(target);
    expect(command, ('peer', GroupControlDevice.microphone, false));
    await show(_control(pending: {
      'peer': {GroupControlDevice.microphone}
    }));
    expect(
        tester
            .getSemantics(target)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse);
    final cameraTarget =
        find.bySemanticsIdentifier('call.group.members.camera.peer');
    expect(tester.getSemantics(cameraTarget).getSemanticsData()
        .hasAction(SemanticsAction.tap), isTrue);
    expect(find.text('正在等待1位成员确认'), findsNothing);
    expect(find.byTooltip('正在等待设备确认'), findsOneWidget);
    for (final (result, reason) in const [
      (GroupControlOutcome(GroupControlStatus.denied), '设备权限未允许'),
      (
        GroupControlOutcome(GroupControlStatus.denied, error: '麦克风权限已拒绝'),
        '麦克风权限已拒绝'
      ),
      (GroupControlOutcome(GroupControlStatus.timeout), '等待设备确认超时'),
      (GroupControlOutcome(GroupControlStatus.failed, error: '会控失败'), '会控失败'),
      (GroupControlOutcome(GroupControlStatus.failed), '设备执行失败'),
    ]) {
      await show(_control(peerMicrophone: result));
      expect(find.text('对方：$reason'), findsNothing);
      expect(tester.getSemantics(target).getSemanticsData().label,
          contains(reason));
    }
    expect(find.text('已设置静音'), findsNothing);
    // 结束后隐藏底部提示，原场次的设备入口仍须禁用。
    await show(_control(), ended: true);
    expect(find.text('当前通话已结束'), findsNothing);
    expect(tester.getSemantics(target).getSemanticsData()
        .hasAction(SemanticsAction.tap), isFalse);
    await show(_control(hostId: 'peer'));
    for (final id in ['muteAll', 'unmuteAll', 'more']) {
      expect(find.bySemanticsIdentifier('call.group.$id'), findsNothing);
    }
    expect(
        tester
            .getSemantics(target)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    command = null;
    await tester.tap(target);
    expect(command, ('peer', GroupControlDevice.microphone, false));
    semantics.dispose();
  });

  testWidgets('策略禁止自行开启不阻止关闭已有设备，等待时不乐观翻转状态', (tester) async {
    var microphone = 0;
    var camera = 0;
    Widget controls({bool pending = false}) => GroupCallControls(
        incoming: false,
        connected: true,
        ended: false,
        retryable: false,
        microphoneOn: true,
        cameraOn: false,
        canFlip: false,
        canOpenMicrophone: false,
        canOpenCamera: false,
        microphonePending: pending,
        onEnd: () {},
        onAccept: () {},
        onMicrophone: () => microphone++,
        onCamera: () => camera++,
        onFlip: () {},
        onRetry: () {});
    await tester.pumpWidget(_app(controls()));
    await tester.tap(find.bySemanticsIdentifier('call.group.microphone'));
    expect(microphone, 1);
    expect(
        tester
            .getSemantics(find.bySemanticsIdentifier('call.group.camera'))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse);
    await tester.pumpWidget(_app(controls(pending: true)));
    expect(find.text('麦克风已开'), findsOneWidget);
    expect(
        tester
            .getSemantics(find.bySemanticsIdentifier('call.group.microphone'))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse);
    expect(camera, 0);
  });
}
