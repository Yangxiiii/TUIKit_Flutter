import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart' show LoginStore, UserProfile;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/float/call_scene.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/float/call_compact_widget.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_controls.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_dots.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_members_sheet.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_scene.dart';
import 'package:tencent_calls_uikit/src/view/component/incoming_banner/incoming_banner_widget.dart';
import 'package:tencent_calls_uikit/src/view/harmony_call_overlay.dart';

class _TestTimManager extends V2TIMManager {
  @override
  Future<V2TimCallback> setSelfInfo({
    required V2TimUserFullInfo userFullInfo,
  }) async => V2TimCallback(code: 0, desc: '');
}

/// 在宿主 Router 实际挂载后处理返回，记录通话让出的系统事件。
class _HarmonyTestRouter extends RouterDelegate<Object> with ChangeNotifier {
  _HarmonyTestRouter(this.page);

  /// 保留底层聊天及滚动状态，避免返回测试重建页面。
  final Widget page;

  /// 只有通话和公共弹窗都未处理时才增加。
  int backs = 0;

  @override
  Widget build(BuildContext context) => Navigator(
    pages: [MaterialPage<void>(child: page)],
    onDidRemovePage: (_) {},
  );

  @override
  Future<bool> popRoute() async {
    backs++;
    return true;
  }

  @override
  Future<void> setNewRoutePath(Object configuration) async {}
}

void main() {
  testWidgets('鸿蒙宿主只在全屏通话处理返回并保留底层滚动位置', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final scroll = ScrollController(initialScrollOffset: 180);
    addTearDown(scroll.dispose);
    Map<String, Object?>? snapshot;
    messenger.setMockMethodCallHandler(channel, (_) async => snapshot);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final router = _HarmonyTestRouter(
      Scaffold(
        body: ListView(
          controller: scroll,
          children: const [SizedBox(height: 1200, child: Text('原聊天页'))],
        ),
      ),
    );
    addTearDown(router.dispose);
    final wrapDialog = AppDialog.init();
    await tester.pumpWidget(
      MaterialApp.router(
        routerDelegate: router,
        backButtonDispatcher: RootBackButtonDispatcher(),
        builder: (context, child) =>
            wrapDialog(context, HarmonyCallOverlay(child: child!)),
      ),
    );
    await tester.pump();
    final originalOffset = scroll.offset;
    snapshot = {
      'id': 'same-call',
      'callId': 'pip-current',
      'accepted': true,
      'duration': 27,
      'self': {'id': 'self', 'name': '本人', 'avatar': ''},
      'peer': {'id': 'peer', 'name': '对端', 'avatar': ''},
    };
    Future<void> nativeChanged(bool active) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('harmonyPresentationChanged', active),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    await nativeChanged(true);
    final minimize = find.bySemanticsIdentifier('call.minimize');
    final restore = find.bySemanticsIdentifier('call.restore');
    expect(minimize, findsOneWidget);
    unawaited(AppDialog.showAlert(
      title: '公共弹窗优先返回',
      cancelText: '取消',
      confirmText: '确定',
    ));
    await tester.pumpAndSettle();
    expect(find.text('公共弹窗优先返回').hitTestable(), findsOneWidget);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('公共弹窗优先返回'), findsNothing);
    expect(minimize, findsOneWidget);

    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(restore, findsOneWidget);
    expect(scroll.offset, originalOffset);
    expect(find.text('00:27'), findsOneWidget);
    expect(router.backs, 0);
    expect(await tester.binding.handlePopRoute(), isTrue);
    expect(router.backs, 1);

    // 旧场次恢复回调不能改变新通话，当前场次恢复后仍能手动缩小和展开。
    Future<void> restorePip(String id) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('harmonyPipRestore', id),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    await restorePip('pip-previous');
    expect(restore, findsOneWidget);
    await restorePip('pip-current');
    expect(minimize, findsOneWidget);
    expect(scroll.offset, originalOffset);
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(restore, findsOneWidget);
    await tester.tap(find.text('00:27'));
    await tester.pumpAndSettle();
    expect(minimize, findsOneWidget);
    expect(find.text('00:27'), findsOneWidget);
    snapshot = null;
    await nativeChanged(false);
    expect(restore, findsNothing);
    expect(minimize, findsNothing);
    expect(await tester.binding.handlePopRoute(), isTrue);
    expect(router.backs, 2);
    expect(scroll.offset, originalOffset);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('鸿蒙群通话复用选人和管理路由，接听前隐藏被叫入口', (tester) async {
    await AppServiceLocator.registerOrReplace(ActionGuard());
    final sdk = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _TestTimManager();
    await LoginStore.shared.setSelfInfo(
      userInfo: const UserProfile(
        userID: 'self',
        customInfo: {'RealName': '张三'},
        nickname: '小张',
      ),
    );
    addTearDown(() async {
      await LoginStore.shared.setSelfInfo(
        userInfo: const UserProfile(userID: '', customInfo: {}, nickname: ''),
      );
      TencentImSDKPlugin.v2TIMManager = sdk;
    });

    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final self = {'id': 'self', 'name': '本人', 'avatar': '', 'joined': true};
    final peer = {'id': 'peer', 'name': '远端成员', 'avatar': '', 'joined': false};
    final waiting = List.generate(7, (i) => {...peer, 'id': 'waiting-$i'});
    var snapshot = <String, Object?>{
      'id': 'group-view',
      'callId': '',
      'groupId': 'chat-group',
      'chatGroup': true,
      'accepted': false,
      'inviterId': 'self',
      'duration': 1,
      'self': self,
      'peer': peer,
      'members': [self, peer, ...waiting],
    };
    final invites = <Object?>[];
    final firstInvite = Completer<int>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyPresentationInvite') {
        invites.add(call.arguments);
        return invites.length == 1 ? firstInvite.future : 0;
      }
      return snapshot;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final state = GlobalState.instance;
    final previousPicker = state.groupMemberPicker;
    addTearDown(() => state.groupMemberPicker = previousPicker);
    var pickerOpens = 0;
    state.groupMemberPicker = (context, groupId, contacts, remaining) {
      pickerOpens++;
      expect(groupId, 'chat-group');
      expect(contacts.every((member) => member.locked), isTrue);
      final locked = contacts.map((member) => member.id).toSet();
      if (pickerOpens == 1) {
        expect(locked.length, 9);
        expect(remaining, 0);
        return Future.value(null);
      }
      expect(locked, {'self', 'peer'});
      expect(remaining, 7);
      final invitee = pickerOpens == 2 ? 'new-peer' : 'new-peer-2';
      return Navigator.of(context).push<List<String>>(
        MaterialPageRoute(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.pop(context, [invitee]),
              child: const Text('确认选人'),
            ),
          ),
        ),
      );
    };

    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => HarmonyCallOverlay(child: child!),
        home: const Scaffold(body: Text('聊天页')),
      ),
    );
    await tester.pump();
    final invite = find.bySemanticsIdentifier('call.group.invite');
    final manage = find.bySemanticsIdentifier('call.group.manageMembers');
    // 管理和邀请在同一行，分别核对图标，防止替换时混用两个入口。
    expect(
        find.descendant(of: manage, matching: find.byIcon(AppIcons.memberManage)),
        findsOneWidget);
    expect(
        find.descendant(of: invite, matching: find.byIcon(AppIcons.userRoundPlus)),
        findsOneWidget);
    expect(tester.getCenter(find.byIcon(AppIcons.memberManage)).dy,
        tester.getCenter(find.byIcon(AppIcons.userRoundPlus)).dy);
    await tester.tap(invite);
    await tester.pump();
    expect(find.text('已达人员上限'), findsNothing);
    expect(pickerOpens, 1);
    expect(invites, isEmpty);

    snapshot['members'] = [self, peer];
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(invite);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    await tester.tap(find.text('确认选人'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    expect(invites, [
      {
        'id': 'group-view',
        'callId': '',
        'accountId': 'self',
        'userIds': ['new-peer'],
        'offlinePushDescription': '张三邀请你语音通话',
        'userData': isA<String>(),
      },
    ]);
    expect(pickerOpens, 2);

    // 第一批信令未完成时，点击仍可打开新选人页，第二批有自己的提交结果。
    await tester.tap(invite);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    expect(pickerOpens, 3);
    await tester.tap(find.text('确认选人'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    expect(invites, hasLength(1));
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(find.text('等待邀请结果超时，请重试'), findsOneWidget);
    expect(invites.last, {
      'id': 'group-view',
      'callId': '',
      'accountId': 'self',
      'userIds': ['new-peer-2'],
      'offlinePushDescription': '张三邀请你语音通话',
      'userData': isA<String>(),
    });
    final rounds = invites.map((request) {
      final data = (request as Map)['userData'] as String;
      expect(GroupCallMetadata.attemptId(data), isNull);
      return GroupCallMetadata.groupInviteAttempt(data);
    }).toSet();
    expect(rounds, hasLength(2));
    expect(rounds, isNot(contains(null)));
    // 第一批迟到的错误回包不能覆盖超时状态或阻塞第二批。
    firstInvite.complete(101010);
    await tester.pump();
    expect(find.text('已达人员上限'), findsNothing);

    snapshot['accepted'] = true;
    snapshot['callId'] = 'group-call';
    await tester.pump(const Duration(milliseconds: 250));
    expect(manage.hitTestable(), findsOneWidget);
    await tester.tap(manage);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final management = find.byType(GroupCallMembersSheet);
    expect(management, findsOneWidget);
    final initialMembers = tester
        .widget<GroupCallMembersSheet>(management)
        .members;
    expect(initialMembers.where((member) => member.joined), hasLength(1));
    expect(initialMembers.where((member) => !member.joined), hasLength(1));
    snapshot = {
      ...snapshot,
      'members': [self, {...peer, 'joined': true}],
    };
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    final updatedMembers = tester
        .widget<GroupCallMembersSheet>(management)
        .members;
    expect(updatedMembers.where((member) => member.joined), hasLength(2));

    // 换成待接听的被叫场次时，旧管理表自动收起。
    snapshot = {
      ...snapshot,
      'id': 'incoming-view',
      'callId': 'incoming-call',
      'inviterId': 'peer',
      'video': true,
      'accepted': false,
      'incoming': true,
    };
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(management, findsNothing);
    expect(invite, findsNothing);
    expect(manage, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final chatGroup in [true, false]) {
    testWidgets('鸿蒙${chatGroup ? '群通话' : '临时多人'}支持预约录制及原发起人重入录制', (
      tester,
    ) async {
      const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
      final messenger = tester.binding.defaultBinaryMessenger;
      final members = [
        {'id': 'self', 'name': '本人', 'avatar': '', 'joined': true},
        {'id': 'peer', 'name': '其他成员', 'avatar': '', 'joined': false},
      ];
      Map<String, Object?>? snapshot = {
        'id': 'group-presentation',
        'callId': '',
        'roomId': '',
        'connectedAtMs': 0,
        'chatGroup': chatGroup,
        'inviterId': 'self',
        'duration': 0,
        'self': members.first,
        'peer': members.last,
        'members': members,
      };
      final recording = GlobalState.instance.groupCallRecording;
      final firstStop = Completer<String>();
      final requests = <(String, String?, String?)>[];
      final startOffsets = <int>[];
      recording.setHandler((callId, seconds, recordId, roomId) async {
        requests.add((callId, recordId, roomId));
        if (recordId == null) startOffsets.add(seconds);
        if (requests.length == 2) return firstStop.future;
        return recordId ?? 'record';
      });
      addTearDown(() => recording.setHandler(null));
      messenger.setMockMethodCallHandler(channel, (_) async => snapshot);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => HarmonyCallOverlay(child: child!),
          home: const Scaffold(),
        ),
      );
      await tester.pump();
      final record = find.bySemanticsIdentifier('call.group.record');
      expect(record, findsOneWidget);
      await tester.tap(record);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('取消录制'), findsOneWidget);
      expect(find.text('00:00'), findsOneWidget);
      expect(requests, isEmpty);

      // 原生先补齐通话 ID 时预约仍保留，直到收到房间号和远端已加入状态。
      snapshot = {
        ...snapshot,
        'callId': 'group-call',
        'accepted': true,
        'duration': 5,
      };
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(requests, isEmpty);
      expect(find.text('取消录制'), findsOneWidget);
      expect(find.text('00:00'), findsOneWidget);

      snapshot = {
        ...snapshot,
        'connectedAtMs': DateTime.now()
            .subtract(const Duration(seconds: 30))
            .millisecondsSinceEpoch,
        'roomId': 'harmony-room',
        'duration': 1,
        'members': [
          members.first,
          {...members.last, 'joined': true},
        ],
      };
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      final staleAction = tester
          .widget<GroupCallControls>(find.byType(GroupCallControls))
          .onRecord;
      expect(staleAction, isNotNull);
      expect(find.text('结束录制'), findsOneWidget);
      expect(find.text('00:01'), findsOneWidget);
      expect(requests, [('group-call', null, 'harmony-room')]);

      // 原生撤下场次后收尾，结束只使用服务端确认的片段 ID。
      final next = {...snapshot, 'id': 'next-view', 'callId': 'next-call'};
      snapshot = null;
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(requests, [
        ('group-call', null, 'harmony-room'),
        ('group-call', 'record', null),
      ]);
      snapshot = {
        ...next,
        'id': 'rejoined-view',
        'callId': 'group-call',
        'inviterId': '',
        'connectedAtMs': DateTime.now().millisecondsSinceEpoch,
      };
      Future<void> showSnapshot() async {
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('harmonyPresentationChanged', true),
          ),
          (_) {},
        );
        await tester.pump();
      }

      // 重新加入同一 SDK 场次后，原发起人可以开始新的录制片段。
      await showSnapshot();
      expect(record, findsOneWidget);
      expect(
        tester
            .widget<GroupCallControls>(find.byType(GroupCallControls))
            .onRecord,
        isNull,
      );
      staleAction!.call();
      await tester.pump();
      expect(requests, hasLength(2));
      firstStop.complete('record');
      await tester.pump();
      expect(find.text('录制通话'), findsOneWidget);
      await tester.tap(record);
      await tester.pump();
      expect(find.text('结束录制'), findsOneWidget);
      expect(requests.last, ('group-call', null, 'harmony-room'));
      expect(startOffsets, [0, greaterThanOrEqualTo(30)]);

      snapshot = {...next, 'inviterId': 'peer', 'video': true};
      await showSnapshot();
      expect(record, findsNothing);
      expect(requests, hasLength(4));
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('鸿蒙原生提示与应用提示共用同一底部浮层', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    Map<String, Object?>? snapshot;
    messenger.setMockMethodCallHandler(channel, (_) async => snapshot);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        builder: AppDialog.init(),
        home: const HarmonyCallOverlay(
          child: Scaffold(
            body: Text('聊天页'),
            bottomNavigationBar: AppToastBottomBar(child: SizedBox(height: 90)),
          ),
        ),
      ),
    );
    AppToast.show('应用提示');
    await tester.pumpAndSettle();
    final height = tester.getSize(find.byType(Scaffold)).height;
    expect(tester.getBottomLeft(find.text('应用提示')).dy, height - 124);
    snapshot = {
      'id': 'native-toast',
      'duration': 0,
      'self': {'id': 'self', 'name': '本人', 'avatar': ''},
      'peer': {'id': 'peer', 'name': '对端', 'avatar': ''},
    };
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('harmonyPresentationChanged', true),
      ),
      (_) {},
    );
    await tester.pump();
    expect(find.byType(CallScene), findsOneWidget);
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('harmonyToast', {'message': '通话已结束', 'durationMs': 2000}),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('应用提示'), findsNothing);
    expect(find.text('通话已结束'), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('通话已结束')).dy,
      height - 90,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('鸿蒙群通话和多人通话仅在放大的成员画面展示组织岗位', (tester) async {
    // 明确使用手机窗口，避免测试环境默认的平板尺寸触发宽屏分栏。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final members = [
      {'id': 'self', 'name': '本人', 'avatar': '', 'organization': '本人部门'},
      {'id': 'a', 'name': '受邀者甲', 'avatar': '', 'organization': '研发部 I 工程师'},
      {'id': 'b', 'name': '受邀者乙', 'organization': '产品部 I 产品经理'},
      {'id': 'c', 'name': '受邀者丙'},
    ];
    final snapshot = <String, Object?>{
      'id': 'outgoing-group',
      'inviterId': 'self',
      'duration': 0,
      'self': members.first,
      'peer': members[1],
      'members': members,
    };
    messenger.setMockMethodCallHandler(channel, (_) async => snapshot);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        // 宿主把通话层挂在路由之外，不能借用聊天导航器内部的 Overlay。
        builder: (_, child) => HarmonyCallOverlay(child: child!),
        home: const Scaffold(body: Text('聊天页')),
      ),
    );
    const cases = [
      (chatGroup: true, video: false, accepted: false),
      (chatGroup: true, video: true, accepted: true),
      (chatGroup: false, video: true, accepted: false),
      (chatGroup: false, video: false, accepted: true),
    ];
    final firstSubtitle = find.text('研发部 I 工程师');
    final secondSubtitle = find.text('产品部 I 产品经理');
    final selfSubtitle = find.text('本人部门');
    for (final scenario in cases) {
      snapshot['chatGroup'] = scenario.chatGroup;
      snapshot['video'] = scenario.video;
      snapshot['accepted'] = scenario.accepted;
      snapshot['members'] = [
        for (final member in members) {...member, 'joined': scenario.accepted},
      ];
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.bySemanticsIdentifier('call.group.microphone'),
        findsOneWidget,
      );
      final scene = tester.widget<GroupCallScene>(find.byType(GroupCallScene));
      expect(scene.title, scenario.chatGroup ? '群通话' : '多人通话');
      expect(scene.video, scenario.video);
      expect(firstSubtitle, findsNothing);
      expect(secondSubtitle, findsNothing);
      expect(selfSubtitle, findsNothing);

      if (!scenario.accepted) {
        final local = find.bySemanticsIdentifier('call.group.member.self');
        final invitee = find.bySemanticsIdentifier('call.group.member.a');
        expect(local, findsOneWidget);
        expect(find.descendant(of: invitee, matching: find.byType(GroupCallDots)),
            findsOneWidget);
        expect(tester.getSize(invitee).height, tester.getSize(invitee).width);
        continue;
      }

      await tester.tap(find.bySemanticsIdentifier('call.group.member.a'));
      await tester.pump();
      expect(firstSubtitle, findsOneWidget);
      expect(secondSubtitle, findsNothing);

      await tester.tap(find.bySemanticsIdentifier('call.group.thumbnail.b'));
      await tester.pump();
      expect(firstSubtitle, findsNothing);
      expect(secondSubtitle, findsOneWidget);

      // 无资料成员和本人的大画面都没有任职行。
      await tester.tap(find.bySemanticsIdentifier('call.group.thumbnail.c'));
      await tester.pump();
      expect(secondSubtitle, findsNothing);
      expect(find.bySemanticsIdentifier('call.group.member.c'), findsOneWidget);
      await tester.tap(find.bySemanticsIdentifier('call.group.thumbnail.self'));
      await tester.pump();
      expect(selfSubtitle, findsNothing);

      await tester.tap(find.bySemanticsIdentifier('call.group.member.self'));
      await tester.pump();
      expect(
        find.bySemanticsIdentifier('call.group.thumbnail.self'),
        findsNothing,
      );
      expect(firstSubtitle, findsNothing);
      expect(secondSubtitle, findsNothing);
    }
  });

  testWidgets('鸿蒙无人接听保留主叫头像、支持缩小恢复和关闭', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final self = {'id': 'self', 'name': '测试主叫', 'avatar': ''};
    final peer = {'id': 'peer', 'name': '受邀人', 'avatar': ''};
    Map<String, Object?>? snapshot = {
      'id': 'outgoing-harmony',
      'callId': 'harmony-call',
      'chatGroup': true,
      'inviterId': 'self',
      'duration': 0,
      'self': self,
      'peer': peer,
      'members': [self, peer],
    };
    Future<void> notify(bool active) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('harmonyPresentationChanged', active),
        ),
        (_) {},
      );
      await tester.pump();
    }

    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyPresentationAction') {
        expect(call.arguments['action'], 'end');
        snapshot = null;
        return null;
      }
      return snapshot;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => HarmonyCallOverlay(child: child!),
        home: const Scaffold(body: Text('聊天页')),
      ),
    );
    await tester.pump();
    expect(
      find.bySemanticsIdentifier('call.group.member.self'),
      findsOneWidget,
    );
    final pending = find.bySemanticsIdentifier('call.group.member.peer');
    expect(find.descendant(of: pending, matching: find.byType(GroupCallDots)),
        findsOneWidget);

    // 原生 SDK 已释放通话，平台快照只保留同一场次的只读结果。
    snapshot = {...snapshot!, 'unanswered': true};
    await notify(true);
    await tester.pumpAndSettle();
    final caller = find.bySemanticsIdentifier('call.group.member.self');
    final callerAvatar = find.descendant(
      of: caller,
      matching: find.byType(AppUserAvatar),
    );
    expect(find.byType(GroupCallDots), findsNothing);
    expect(find.descendant(of: callerAvatar, matching: find.text('主叫')), findsOneWidget);
    expect(find.text('呼叫超时，无人接听'), findsOneWidget);
    expect(find.text('已超时'), findsOneWidget);
    expect(find.bySemanticsIdentifier('call.group.retry'), findsOneWidget);

    await tester.tap(find.byIcon(AppIcons.collapseModal));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('call.restore'), findsOneWidget);
    final timeoutLabel = find.text('呼叫超时');
    expect(timeoutLabel, findsOneWidget);
    final rendered = tester.widget<RichText>(
      find.descendant(of: timeoutLabel, matching: find.byType(RichText)),
    );
    // 小窗挂在根路由外，检查最终合并后的文字样式。
    expect(rendered.text.style?.decoration, anyOf(isNull, TextDecoration.none));
    await tester.tap(timeoutLabel);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('呼叫超时，无人接听'), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('call.group.end'));
    await tester.pumpAndSettle();
    expect(find.text('聊天页'), findsOneWidget);
  });

  for (final (scene, group, video) in [
    ('单聊语音', false, false),
    ('单聊视频', false, true),
    ('群聊语音', true, false),
    ('群聊视频', true, true),
  ]) {
    testWidgets('鸿蒙$scene 支持短按扬声器和长按输出源菜单', (tester) async {
      const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
      final messenger = tester.binding.defaultBinaryMessenger;
      final self = {'id': 'self', 'name': '本人', 'avatar': ''};
      final peer = {'id': 'peer', 'name': '对端', 'avatar': ''};
      final snapshot = <String, Object?>{
        'id': 'audio-output',
        'callId': 'call',
        'chatGroup': group,
        'inviterId': 'self',
        'duration': 0,
        'video': video,
        'speaker': true,
        'self': self,
        'peer': peer,
        if (group) 'members': [self, peer],
      };
      final actions = <Object?>[];
      final devices = Completer<Map<String, Object?>>();
      final speakerSelection = Completer<void>();
      final earpieceSelection = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'harmonyPresentationAudioOutputs') return devices.future;
        if (call.method == 'harmonyPresentationAction') {
          final action = call.arguments['action'];
          actions.add(action);
          if (action == 'selectSpeaker') await speakerSelection.future;
          if (action == 'selectEarpiece' && speakerSelection.isCompleted) {
            await earpieceSelection.future;
          }
          snapshot['speaker'] = action == 'selectSpeaker';
          return null;
        }
        return snapshot;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(MaterialApp(
        builder: (_, child) => HarmonyCallOverlay(child: child!),
        home: const Scaffold(body: Text('聊天页')),
      ));
      await tester.pump();
      final speaker = find.bySemanticsIdentifier(
        group ? 'call.group.speaker' : 'call.speaker',
      );
      final earpiece = find.bySemanticsIdentifier('call.audio.output.earpiece');
      expect(find.text('扬声器已开'), findsOneWidget);
      await tester.longPress(speaker);
      await tester.pump();
      // 原生设备查询尚未返回时菜单也已经可用，并位于原按钮的上方。
      expect(earpiece, findsOneWidget);
      expect(tester.getBottomLeft(earpiece).dy, lessThan(tester.getTopLeft(speaker).dy));
      expect(find.bySemanticsIdentifier('call.audio.output.external'), findsNothing);
      expect(actions, isEmpty);

      devices.complete({'external': true, 'current': 'speaker'});
      await tester.pump();
      await tester.pump();
      expect(find.bySemanticsIdentifier('call.audio.output.external'), findsOneWidget);
      await tester.tap(earpiece);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(actions, ['selectEarpiece']);
      expect(earpiece, findsNothing);
      expect(find.text('扬声器已关'), findsOneWidget);
      await tester.tap(speaker);
      await tester.pump();
      expect(find.text('扬声器已关'), findsOneWidget);
      expect(snapshot['speaker'], isFalse);
      expect(actions, ['selectEarpiece', 'selectSpeaker']);
      // 旧回包仍在等待时可以改回听筒，图标只随原生快照变化。
      await tester.tap(speaker);
      await tester.pump();
      expect(find.text('扬声器已关'), findsOneWidget);
      expect(actions, ['selectEarpiece', 'selectSpeaker']);
      speakerSelection.complete();
      // 呼叫页的等待圆点持续刷新，以原生快照轮询窗口推进测试。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(actions, ['selectEarpiece', 'selectSpeaker', 'selectEarpiece']);
      expect(find.text('扬声器已开'), findsOneWidget);
      earpieceSelection.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('扬声器已关'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final chatGroup in [true, false]) {
    testWidgets('鸿蒙${chatGroup ? '群语音' : '多人语音'}可手动开关摄像头并按实际状态显示画面', (
      tester,
    ) async {
      const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
      const capabilities = MethodChannel('tencent_calls_uikit');
      final messenger = tester.binding.defaultBinaryMessenger;
      Map<String, Object?> member(String id) => {
        'id': id,
        'name': id,
        'avatar': '',
        'joined': true,
        'camera': false,
      };
      final self = member('self');
      final peer = member('peer');
      final inviter = chatGroup ? self : peer;
      final selfRow = {...self, 'joined': false};
      final snapshot = <String, Object?>{
        'id': 'audio-view',
        'callId': 'audio-call',
        'chatGroup': chatGroup,
        'inviterId': inviter['id'],
        'incoming': !chatGroup,
        'accepted': false,
        'video': false,
        'duration': 0,
        'self': self,
        'peer': peer,
        'members': [selfRow, peer, if (!chatGroup) member('other')],
      };
      final actions = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'harmonyPresentationAction') return snapshot;
        final action = call.arguments as Map<Object?, Object?>;
        expect(action['id'], 'audio-view');
        actions.add(action['action']);
        if (action['action'] == 'camera') {
          self['camera'] = self['camera'] != true;
          if (snapshot['accepted'] == true) selfRow['camera'] = self['camera'];
        }
        return null;
      });
      messenger.setMockMethodCallHandler(capabilities, (_) async => 2);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') return 1;
        if (call.method == 'resize') {
          final size = call.arguments as Map<Object?, Object?>;
          return {'width': size['width'], 'height': size['height']};
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(capabilities, null);
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      });
      await tester.pumpWidget(
        const MaterialApp(home: HarmonyCallOverlay(child: Scaffold())),
      );
      await tester.pump();
      final button = find.bySemanticsIdentifier('call.group.camera');
      Finder video(String id) => find.byWidgetPredicate(
        (widget) => widget is AndroidView && widget.creationParams == id,
      );
      final waitingActions = chatGroup ? ['camera', 'camera'] : <String>[];
      if (chatGroup) {
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(actions, ['camera']);
        expect(video('self'), findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();
      } else {
        expect(button, findsNothing);
        expect(find.bySemanticsIdentifier('call.group.microphone'), findsNothing);
        expect(find.bySemanticsIdentifier('call.group.accept'), findsOneWidget);
        expect(find.bySemanticsIdentifier('call.group.reject'), findsOneWidget);
      }
      expect(actions, waitingActions);
      expect(video('self'), findsNothing);

      // 接通与媒体来源分别来自快照，打开相机不会把场次改为视频邀请。
      snapshot['accepted'] = true;
      snapshot['incoming'] = false;
      selfRow['joined'] = true;
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(actions, [...waitingActions, 'camera']);
      expect(find.text('摄像头已开'), findsOneWidget);
      expect(video('self'), findsOneWidget);
      // 成员投影可能晚一帧，本机画面与开关仍读同一设备快照。
      selfRow['camera'] = false;
      await tester.pump(const Duration(milliseconds: 600));
      expect(video('self'), findsOneWidget);
      expect(
        tester.widget<GroupCallScene>(find.byType(GroupCallScene)).video,
        isFalse,
      );
      await tester.tap(find.bySemanticsIdentifier('call.group.flip'));
      await tester.pumpAndSettle();
      expect(actions, [...waitingActions, 'camera', 'flip']);
      peer['camera'] = true;
      await tester.pump(const Duration(milliseconds: 600));
      expect(video('peer'), findsOneWidget);

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(actions, [...waitingActions, 'camera', 'flip', 'camera']);
      expect(video('self'), findsNothing);
      expect(video('peer'), findsOneWidget);
    });
  }

  testWidgets('鸿蒙多人来电、宫格和小窗复用共享界面，动作仍发送给原生场次', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    Map<String, Object?> member(String id, {bool joined = true}) => {
      'id': id,
      'name': id,
      'avatar': '',
      'joined': joined,
      'camera': joined,
      'microphone': joined,
    };

    final self = member('self', joined: false);
    final inviter = member('inviter');
    final snapshot = <String, Object?>{
      'id': 'native-group',
      'chatGroup': true,
      'inviterId': 'inviter',
      'banner': true,
      'incoming': true,
      'accepted': false,
      'video': true,
      'duration': 0,
      'self': self,
      'peer': inviter,
      'members': [
        inviter,
        self,
        member('joined'),
        member('waiting', joined: false),
      ],
    };
    final actions = <String>[];
    var creating = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'harmonyPresentationAction') return snapshot;
      final data = call.arguments as Map<Object?, Object?>;
      expect(data['id'], 'native-group');
      actions.add(data['action'] as String);
      if (actions.last == 'accept') {
        snapshot.addAll({'accepted': true, 'banner': false, 'incoming': false});
        self.addAll({'joined': true, 'camera': true});
      }
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') return ++creating;
      if (call.method == 'resize') {
        final size = call.arguments as Map<Object?, Object?>;
        return {'width': size['width'], 'height': size['height']};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: HarmonyCallOverlay(child: Scaffold(body: Text('聊天页'))),
      ),
    );
    await tester.pumpAndSettle();
    final incoming = tester.widget<IncomingBannerContent>(
      find.byType(IncomingBannerContent),
    );
    expect(incoming.multi, isTrue);
    expect(incoming.userId, 'inviter');

    // 推进一轮通话快照读取。
    Future<void> renderGroupFrame() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tester.tap(find.bySemanticsIdentifier('call.banner.accept'));
    await renderGroupFrame();
    expect(
      find.descendant(
        of: find.bySemanticsIdentifier('call.minimize'),
        matching: find.byIcon(AppIcons.collapseModal),
      ),
      findsOneWidget,
    );
    expect(find.byType(GroupCallScene), findsOneWidget);
    expect(find.byType(CallScene), findsNothing);
    expect(find.text('群通话'), findsOneWidget);
    final waiting = find.bySemanticsIdentifier('call.group.member.waiting');
    final joined = find.bySemanticsIdentifier('call.group.member.joined');
    final gridSize = tester.getSize(joined);
    // 等待成员保留头像和圆点，只有三位已加入成员创建视频纹理。
    expect(waiting, findsOneWidget);
    expect(find.descendant(of: waiting, matching: find.byType(GroupCallDots)),
        findsOneWidget);
    expect(creating, 3);

    // 放大已加入成员时继续使用同一个鸿蒙纹理。
    await tester.tap(joined);
    await renderGroupFrame();
    expect(tester.getSize(joined).width, greaterThan(gridSize.width));
    expect(creating, 3);
    expect(actions, ['accept']);

    // 原生名单移除被放大的成员后回到方形宫格。
    snapshot['members'] = [inviter, self, member('waiting', joined: false)];
    await renderGroupFrame();
    expect(joined, findsNothing);
    expect(waiting, findsOneWidget);
    expect(
      find.bySemanticsIdentifier(RegExp(r'^call.group.thumbnail\.')),
      findsNothing,
    );
    expect(
      find.bySemanticsIdentifier(RegExp(r'^call.group.member\.')),
      findsNWidgets(3),
    );
    final localSize = tester.getSize(
      find.bySemanticsIdentifier('call.group.member.self'),
    );
    expect(localSize.height, localSize.width);
    // 原生场次不变，展开后卡片随窗口变宽，现有视频纹理继续使用。
    final beforeResize = creating;
    tester.view.physicalSize = const Size(750, 827);
    await renderGroupFrame();
    final expanded = tester.getSize(
      find.bySemanticsIdentifier('call.group.member.self'),
    );
    expect(expanded.width, greaterThan(350));
    expect(expanded.width, greaterThan(expanded.height));
    expect(creating, beforeResize);
    await tester.tap(find.bySemanticsIdentifier('call.group.microphone'));
    await renderGroupFrame();
    expect(actions, ['accept', 'microphone']);

    await tester.tap(find.bySemanticsIdentifier('call.minimize'));
    await renderGroupFrame();
    expect(find.byType(CallCompactAudioContent), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('call.restore'));
    await renderGroupFrame();
    expect(find.byType(GroupCallScene), findsOneWidget);
  });

  testWidgets('鸿蒙来电、全屏、小窗与结束使用共享 Flutter 通话组件', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 45.76);
    tester.view.viewPadding = const FakeViewPadding(top: 45.76);
    addTearDown(tester.view.reset);
    final channel = const MethodChannel(
      'tencent_calls_uikit/harmony_presentation',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    const codec = StandardMethodCodec();
    final snapshot = <String, Object?>{
      'id': 'call-1',
      'banner': true,
      'incoming': true,
      'video': false,
      'accepted': false,
      'duration': 0,
      'self': {'id': 'self', 'name': '本人', 'avatar': '', 'camera': false},
      'peer': {
        'id': 'peer',
        'name': '对端',
        'avatar': '',
        'camera': false,
        'organization': '平台研发部',
      },
    };
    final actions = <Map<Object?, Object?>>[];
    var allowAccept = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyPresentationAction') {
        final data = call.arguments as Map<Object?, Object?>;
        actions.add(data);
        if (data['action'] == 'expand') snapshot['banner'] = false;
        if (data['action'] == 'accept' && allowAccept) {
          snapshot['accepted'] = true;
        }
        return null;
      }
      return snapshot;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var chatTaps = 0;
    Future<void> pumpApp(ThemeMode mode) => tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        darkTheme: AppThemeFactory.create(
          const AppDarkColorScheme(),
          Brightness.dark,
        ),
        themeMode: mode,
        themeAnimationDuration: Duration.zero,
        home: HarmonyCallOverlay(
          child: Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => chatTaps++,
                child: const Text('聊天页'),
              ),
            ),
          ),
        ),
      ),
    );
    await pumpApp(ThemeMode.dark);
    await tester.pumpAndSettle();
    final banner = find.byType(IncomingBannerContent);
    expect(find.text('平台研发部'), findsNothing);
    expect(
      tester.element(banner).appColors.danger,
      const AppNormalColorScheme().danger,
    );
    expect(
      Theme.of(tester.element(find.text('聊天页'))).brightness,
      Brightness.dark,
    );
    expect(tester.getRect(banner), const Rect.fromLTWH(12, 50, 366, 74));
    expect(
      tester.getRect(find.bySemanticsIdentifier('call.banner.reject')),
      const Rect.fromLTWH(266, 67, 40, 40),
    );
    expect(
      tester.getRect(find.bySemanticsIdentifier('call.banner.accept')),
      const Rect.fromLTWH(322, 67, 40, 40),
    );
    await tester.tap(find.text('聊天页'));
    expect(chatTaps, 1);

    await tester.tap(find.bySemanticsIdentifier('call.banner.open'));
    await tester.pumpAndSettle();
    expect(actions.single, {'id': 'call-1', 'action': 'expand'});
    final scene = find.byType(CallScene);
    expect(find.text('平台研发部'), findsOneWidget);
    expect(
      tester.element(scene).appColors.danger,
      const AppNormalColorScheme().danger,
    );
    await pumpApp(ThemeMode.light);
    expect(
      tester.element(scene).appColors.danger,
      const AppNormalColorScheme().danger,
    );

    await tester.tap(find.bySemanticsIdentifier('call.minimize'));
    await tester.pumpAndSettle();
    expect(find.byType(CallScene), findsNothing);
    final card = find.byType(CallCompactAudioContent);
    await pumpApp(ThemeMode.dark);
    expect(
      tester.element(card).appColors.surface,
      const AppNormalColorScheme().surface,
    );
    expect(tester.getRect(card), const Rect.fromLTWH(302, 118, 80, 80));
    expect(
      find.ancestor(of: card, matching: find.byType(CallCompactAudioSurface)),
      findsOneWidget,
    );
    expect(find.text('待接听'), findsOneWidget);
    final avatar = find.descendant(
      of: card,
      matching: find.byType(AppUserAvatar),
    );
    expect(tester.getRect(avatar), const Rect.fromLTWH(324, 128, 36, 36));

    // 接听未成功时保留浮窗，确认接通后再恢复同一通话。
    final accept = find.bySemanticsIdentifier('call.compact.accept');
    await tester.tap(accept);
    await tester.pumpAndSettle();
    expect(actions.last, {'id': 'call-1', 'action': 'accept'});
    expect(card, findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('call.restore'));
    await tester.pumpAndSettle();
    expect(find.byType(CallScene), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('call.minimize'));
    await tester.pumpAndSettle();
    allowAccept = true;
    await tester.tap(accept);
    await tester.pumpAndSettle();
    expect(tester.widget<CallScene>(find.byType(CallScene)).accepted, isTrue);

    // 原生结束事件立即清空页面，旧通话的动作与轮询不应再恢复浮层。
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('harmonyPresentationChanged', false),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.byType(CallScene), findsNothing);
    expect(find.text('聊天页'), findsOneWidget);
  });

  testWidgets('语音主叫可在浮窗取消，接通后同一浮窗更新通话时长', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final snapshot = <String, Object?>{
      'id': 'voice-outgoing',
      'video': false,
      'accepted': false,
      'incoming': false,
      'duration': 0,
      'self': {'id': 'self', 'name': '本人', 'avatar': '', 'camera': false},
      'peer': {'id': 'peer', 'name': '对端', 'avatar': '', 'camera': false},
    };
    final actions = <Object?>[];
    var active = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'harmonyPresentationAction') {
        actions.add(call.arguments);
        active = false;
        return null;
      }
      return active ? snapshot : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      const MaterialApp(
        home: HarmonyCallOverlay(child: Scaffold(body: Text('聊天页'))),
      ),
    );
    await tester.pumpAndSettle();

    // 点击头像恢复同一通话，点击取消则发送原通话的结束动作。
    final minimize = find.bySemanticsIdentifier('call.minimize');
    final card = find.byType(CallCompactAudioContent);
    final cancel = find.bySemanticsIdentifier('call.compact.cancel');
    await tester.tap(minimize);
    await tester.pumpAndSettle();
    expect(find.text('取消'), findsOneWidget);
    final avatar = find.descendant(
      of: card,
      matching: find.byType(AppUserAvatar),
    );
    await tester.tapAt(tester.getCenter(avatar));
    await tester.pumpAndSettle();
    expect(find.byType(CallScene), findsOneWidget);
    expect(actions, isEmpty);
    await tester.tap(minimize);
    await tester.pumpAndSettle();
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(actions, [
      {'id': 'voice-outgoing', 'action': 'end'},
    ]);
    expect(card, findsNothing);

    // 下一次主叫在浮窗等待时收到接通事件，位置保持且取消切换为时长。
    active = true;
    snapshot['id'] = 'voice-next';
    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('harmonyPresentationChanged', true),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    await tester.tap(minimize);
    await tester.pumpAndSettle();
    final rect = tester.getRect(card);
    snapshot['accepted'] = true;
    snapshot['duration'] = 125;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(tester.getRect(card), rect);
    expect(find.text('02:05'), findsOneWidget);
    expect(cancel, findsNothing);
  });

  testWidgets('鸿蒙满一小时挂断，原生成功后只提示一次', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final snapshot = <String, Object?>{
      'id': 'duration-call',
      'video': false,
      'accepted': false,
      'incoming': false,
      'duration': 3600,
      'self': {'id': 'self', 'name': '本人', 'avatar': '', 'camera': false},
      'peer': {'id': 'peer', 'name': '对端', 'avatar': '', 'camera': false},
    };
    final actions = <Object?>[];
    final hungUp = Completer<void>();
    var active = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'harmonyPresentationAction') {
        return active ? snapshot : null;
      }
      actions.add(call.arguments);
      if (actions.length == 1) {
        throw PlatformException(code: 'CALL_ACTION_FAILED');
      }
      await hungUp.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        builder: AppDialog.init(),
        home: const HarmonyCallOverlay(child: Scaffold(body: Text('聊天页'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
    final toast = find.text('已达通话最长时长，通话结束');

    snapshot.addAll({'accepted': true, 'duration': 3599});
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(actions, isEmpty);

    snapshot['duration'] = 3600;
    await tester.pump(const Duration(milliseconds: 250));
    expect(actions, hasLength(1));
    expect(toast, findsNothing);
    await tester.pump(const Duration(milliseconds: 250));
    expect(actions, hasLength(2));
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      actions,
      List.filled(2, {'id': 'duration-call', 'action': 'endAtDurationLimit'}),
    );
    expect(toast, findsNothing);

    // 原生可能先发送通话结束事件，再回报挂断请求成功。
    active = false;
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('harmonyPresentationChanged', false),
      ),
      (_) {},
    );
    await tester.pump();
    expect(find.byType(CallScene), findsNothing);
    hungUp.complete();
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);
    expect(tester.getSemantics(toast).identifier, 'call.duration-limit');
    await tester.pump(const Duration(seconds: 2));
    expect(toast, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(toast, findsNothing);
    expect(actions, hasLength(2));
  });

  testWidgets('鸿蒙本机挂断不等回包，旧快照和迟到错误不能覆盖同场新邀请', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final ended = Completer<void>();
    final snapshot = <String, Object?>{
      'id': 'first',
      'callId': 'same',
      'accepted': true,
      'duration': 12,
      'self': {'id': 'self', 'name': '本人', 'avatar': ''},
      'peer': {'id': 'peer', 'name': '对端', 'avatar': ''},
    };
    final actions = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'harmonyPresentationAction') return snapshot;
      actions.add(call.arguments);
      await ended.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      const MaterialApp(
        home: HarmonyCallOverlay(child: Scaffold(body: Text('聊天页'))),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> nativeChanged() async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('harmonyPresentationChanged', true),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    await tester.tap(find.bySemanticsIdentifier('call.end'));
    await tester.pump();
    expect(find.byType(CallScene), findsNothing);
    expect(find.text('正在挂断…'), findsNothing);
    expect(find.text('聊天页'), findsOneWidget);
    expect(actions, [
      {'id': 'first', 'action': 'end'},
    ]);
    await nativeChanged();
    expect(find.byType(CallScene), findsNothing);

    snapshot['id'] = 'second';
    snapshot['accepted'] = false;
    snapshot['incoming'] = true;
    snapshot['banner'] = true;
    await nativeChanged();
    expect(find.byType(IncomingBannerContent), findsOneWidget);
    ended.completeError(PlatformException(code: 'HANGUP_FAILED'));
    await tester.pumpAndSettle();
    expect(find.byType(IncomingBannerContent), findsOneWidget);
    expect(find.text('挂断失败，请重试'), findsNothing);
    expect(actions, hasLength(1));
  });

  testWidgets('鸿蒙语音设备和结束按钮发送原通话操作，空快照清除残留页面', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final snapshot = <String, Object?>{
      'id': 'call-1',
      'banner': false,
      'incoming': false,
      'video': false,
      'accepted': false,
      'duration': 0,
      'microphone': true,
      'speaker': false,
      'self': {'id': 'self', 'name': '本人', 'avatar': '', 'camera': false},
      'peer': {'id': 'peer', 'name': '对端', 'avatar': '', 'camera': false},
    };
    var active = true;
    final actions = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'harmonyPresentationAction') {
        return active ? snapshot : null;
      }
      final data = call.arguments as Map<Object?, Object?>;
      expect(data['id'], 'call-1');
      final action = data['action'] as String;
      actions.add(action);
      if (action == 'microphone') snapshot['microphone'] = false;
      if (action == 'selectSpeaker') snapshot['speaker'] = true;
      if (action == 'end') active = false;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      const MaterialApp(
        home: HarmonyCallOverlay(child: Scaffold(body: Text('聊天页'))),
      ),
    );
    await tester.pumpAndSettle();
    final camera = find.bySemanticsIdentifier('call.camera');
    expect(camera, findsNothing);
    expect(find.bySemanticsIdentifier('call.microphone'), findsOneWidget);
    expect(find.bySemanticsIdentifier('call.speaker'), findsOneWidget);
    expect(find.bySemanticsIdentifier('call.end'), findsOneWidget);

    // 接通仍使用语音布局，原生媒体状态不能改变按钮或画面类型。
    snapshot['accepted'] = true;
    snapshot['duration'] = 8;
    (snapshot['self'] as Map<String, Object?>)['camera'] = true;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(camera, findsNothing);
    expect(find.bySemanticsIdentifier('call.flip'), findsNothing);
    expect(find.bySemanticsIdentifier('call.swap'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text && widget.data == '对端' && widget.style?.fontSize == 20,
      ),
      findsOneWidget,
    );

    for (final (control, action) in [
      ('microphone', 'microphone'),
      ('speaker', 'selectSpeaker'),
      ('end', 'end'),
    ]) {
      await tester.tap(find.bySemanticsIdentifier('call.$control'));
      await tester.pumpAndSettle();
      expect(actions.last, action);
    }
    // 即使没有收到原生结束事件，空快照也要释放旧通话界面。
    expect(find.byType(CallScene), findsNothing);
    expect(find.text('聊天页'), findsOneWidget);
  });

  testWidgets('接通时保留本机预览，远端关开摄像头不改变画面和小窗坐标', (tester) async {
    const channel = MethodChannel('tencent_calls_uikit/harmony_presentation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final local = {'id': 'self', 'name': '本人', 'avatar': '', 'camera': true};
    final peer = {'id': 'peer', 'name': '对端', 'avatar': '', 'camera': true};
    final snapshot = <String, Object?>{
      'id': 'video-1',
      'video': true,
      'accepted': false,
      'duration': 8,
      'self': local,
      'peer': peer,
    };
    messenger.setMockMethodCallHandler(channel, (_) async => snapshot);
    var creations = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        creations++;
        return 7;
      }
      if (call.method == 'resize') {
        final size = call.arguments as Map<Object?, Object?>;
        return {'width': size['width'], 'height': size['height']};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: HarmonyCallOverlay(child: Scaffold(body: Text('聊天页'))),
      ),
    );
    await tester.pumpAndSettle();
    Finder video(String id, {bool skipOffstage = true}) =>
        find.byWidgetPredicate(
          (widget) => widget is AndroidView && widget.creationParams == id,
          skipOffstage: skipOffstage,
        );
    // 等待时只绑定本机，接通后本机从全屏移到小窗并沿用同一个平台视图。
    final localRenderer = tester.state(video('self'));
    expect(video('peer'), findsNothing);
    expect(creations, 1);
    snapshot['accepted'] = true;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(tester.state(video('self')), same(localRenderer));
    final peerRenderer = tester.state(video('peer'));
    expect(creations, 2);

    // 先把本端换到主画面，再拖动对端小画面。
    final swap = find.bySemanticsIdentifier('call.swap');
    await tester.tap(swap);
    await tester.pumpAndSettle();
    final beforeDrag = tester.getCenter(swap);
    await tester.drag(swap, const Offset(-90, 60));
    await tester.pumpAndSettle();
    final smallRect = tester.getRect(swap);
    final mainRect = tester.getRect(video('self'));
    expect(smallRect.center.dx, lessThan(beforeDrag.dx));
    final peerRect = tester.getRect(video('peer'));
    // 小窗居中裁剪，原生视图与画面都保留竖屏比例。
    expect(peerRect.center, smallRect.center);
    expect(peerRect.height, closeTo(smallRect.height, 0.001));
    expect(peerRect.width / peerRect.height, closeTo(9 / 16, 0.001));
    expect(peerRect.width, greaterThan(smallRect.width));
    final nativeSize = const Size(720, 1280) / tester.view.devicePixelRatio;
    expect(tester.getSize(video('peer')), nativeSize);
    expect(tester.getSize(video('self')), nativeSize);

    // 远端关闭时小画面显示同源头像，本端和原生视图身份保持不变。
    peer['camera'] = false;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(video('peer'), findsNothing);
    expect(
      tester.state(video('peer', skipOffstage: false)),
      same(peerRenderer),
    );
    expect(tester.getRect(swap), smallRect);
    expect(tester.getRect(video('self')), mainRect);
    expect(
      find.descendant(
        of: swap,
        matching: find.byWidgetPredicate(
          (widget) => widget is AppUserAvatar && widget.userId == 'peer',
        ),
      ),
      findsWidgets,
    );

    peer['camera'] = true;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(tester.state(video('peer')), same(peerRenderer));
    expect(tester.getRect(video('peer')), peerRect);
    expect(tester.getRect(video('self')), mainRect);

    // 悬浮窗内关闭再开启同样保留位置，点击画面仍可恢复。
    await tester.tap(find.bySemanticsIdentifier('call.minimize'));
    await tester.pumpAndSettle();
    final compact = find.byType(CallCompactVideoContent);
    final compactMain = tester.getRect(video('self'));
    final compactSmall = tester.getRect(video('peer'));
    expect(compact, findsOneWidget);
    peer['camera'] = false;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(tester.getRect(video('self')), compactMain);
    peer['camera'] = true;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(tester.getRect(video('peer')), compactSmall);
    await tester.tapAt(tester.getCenter(compact));
    await tester.pumpAndSettle();
    expect(find.byType(CallScene), findsOneWidget);
    expect(tester.state(video('self')), same(localRenderer));
    expect(tester.state(video('peer')), same(peerRenderer));
    expect(creations, 2);
  });
}
