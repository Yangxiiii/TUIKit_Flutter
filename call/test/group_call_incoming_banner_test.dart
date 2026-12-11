import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:file/memory.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart' hide CallEndReason;
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tencent_calls_uikit/src/bridge/bootloader/bootloader.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/feature/calling_bell_feature.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_result_tracker.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/controls/call_audio_route_button.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/float/call_compact_widget.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_dots.dart';
import 'package:tencent_calls_uikit/src/view/component/incoming_banner/incoming_banner_widget.dart';

import 'support/call_fakes.dart';

void main() {
  testWidgets(
    '安卓主叫首帧使用本场路由，系统确认前不播放拨号音',
    (tester) async {
      TUICallEngine.instance = _Engine();
      const channel = MethodChannel('tencent_calls_uikit');
      const outputs = MethodChannel('tencent_calls_uikit/audio_outputs');
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      final login = LoginStore.shared;
      final originalAccount = login.loginState.loginUserInfo;
      final originalIM = TencentImSDKPlugin.v2TIMManager;
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      final originalCall = active.value;
      final originalSelf = self.value;
      final bell = CallingBellFeature.instance;
      final originalFileSystem = bell.fileSystem;
      final manager = CallManager.instance;
      final operations = <String>[];
      Completer<void>? blockedRead;
      var output = 'speaker';
      TencentImSDKPlugin.v2TIMManager = _IMMetrics();
      bell.fileSystem = MemoryFileSystem()
        ..file(
          '/fixture/packages/tencent_calls_uikit/assets/audios/oa_dialing.mp3',
        ).createSync(recursive: true);
      messenger.setMockMethodCallHandler(paths, (_) async => '/fixture');
      messenger.setMockMethodCallHandler(outputs, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getCallAudioOutputs':
            final pending = blockedRead;
            blockedRead = null;
            await pending?.future;
            return {'current': output};
          case 'selectCallAudioOutput':
            output = call.arguments as String;
            operations.add(output);
          case 'playCallDialingTone':
          case 'stopCallDialingTone':
          case 'releaseCallAudioOutput':
            operations.add(call.method);
        }
        return null;
      });
      addTearDown(() async {
        bell.dispose();
        bell.fileSystem = originalFileSystem;
        manager.invalidateDevicePreparation();
        active.value = originalCall;
        self.value = originalSelf;
        await login.setSelfInfo(
          userInfo: originalAccount ?? const UserProfile(userID: ''),
        );
        TencentImSDKPlugin.v2TIMManager = originalIM;
        for (final mock in [channel, outputs, paths]) {
          messenger.setMockMethodCallHandler(mock, null);
        }
      });
      await login.setSelfInfo(userInfo: const UserProfile(userID: 'self'));
      bell.init();

      // 回读期间取消或快速接通，迟到的确认都不能开始播放旧拨号音。
      for (final status in [
        CallParticipantStatus.none,
        CallParticipantStatus.accept,
      ]) {
        output = 'earpiece';
        final interrupted = blockedRead = Completer<void>();
        active.value = FakeCallInfo(
          mediaType: CallMediaType.audio,
          inviteeIds: ['peer'],
        );
        self.value = FakeParticipant('self');
        await tester.pump();
        self.value = FakeParticipant('self', status: status);
        if (status == CallParticipantStatus.none) {
          manager.invalidateDevicePreparation();
        }
        interrupted.complete();
        await tester.pump();
        expect(operations, isEmpty);
        manager.invalidateDevicePreparation();
      }

      for (final (media, target, initial, label) in [
        (CallMediaType.audio, 'earpiece', 'speaker', '扬声器已关'),
        (CallMediaType.video, 'speaker', 'earpiece', '扬声器已开'),
      ]) {
        output = initial;
        final starting = blockedRead = Completer<void>();
        active.value = FakeCallInfo(
          mediaType: media,
          inviteeIds: media == CallMediaType.audio ? ['peer'] : ['a', 'b'],
        );
        self.value = FakeParticipant('self');
        final ready = manager.initialAndroidAudioReady;
        expect(ready, isNotNull);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CallAudioRouteButton(
                identifier: 'call.speaker',
                connected: false,
                speakerOn: initial == 'speaker',
                onSpeaker: () {},
                buildSpeaker: (on, _, {onLongPress}) =>
                    Text(on ? '扬声器已开' : '扬声器已关'),
              ),
            ),
          ),
        );
        expect(find.text(label), findsOneWidget);
        expect(operations, isEmpty);

        // SDK 补齐 ID 时仍沿用首次路由准备，同一场只启动一次拨号音。
        active.value = FakeCallInfo(callId: 'assigned', mediaType: media);
        expect(manager.prepareAndroidOutgoingAudio(), same(ready));
        starting.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(operations, [target, 'playCallDialingTone']);
        expect(find.text(label), findsOneWidget);

        self.value = FakeParticipant(
          'self',
          status: CallParticipantStatus.accept,
        );
        await tester.pump();
        expect(operations.last, 'stopCallDialingTone');
        manager.invalidateDevicePreparation();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(operations.last, 'releaseCallAudioOutput');
        operations.clear();
      }
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('主叫和两种被叫状态使用各自的 OA 音频资源', (tester) async {
    expect(CallingBellFeature.defaultRingName(incoming: false, video: true),
        'oa_dialing.mp3');
    expect(CallingBellFeature.defaultRingName(incoming: true, video: false),
        'oa_voice_incoming.mp3');
    expect(CallingBellFeature.defaultRingName(incoming: true, video: true),
        'oa_video_incoming.mp3');
    await tester.runAsync(() async {
      for (final tone in [
        'oa_dialing.mp3',
        'oa_voice_incoming.mp3',
        'oa_video_incoming.mp3',
      ]) {
        final bytes =
            await rootBundle.load('packages/tencent_calls_uikit/assets/audios/$tone');
        expect(bytes.lengthInBytes, greaterThan(0));
      }
    });
  });

  testWidgets('单聊语音和视频主叫先按受邀者取组织，通话 ID 补齐时沿用资料', (tester) async {
    TUICallEngine.instance = _Engine();
    final kit = TUICallKitImpl.instance;
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final participants = state.allParticipants as ValueNotifier<List<CallParticipantInfo>>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final originalParticipants = participants.value;
    final queried = <List<String>>[];
    kit.setGroupMemberSubtitleLoader((account, ids) async {
      expect(account, 'self');
      queried.add(ids);
      return {'invitee': '技术研发部 I 工程师'};
    });
    addTearDown(() {
      kit.pageRouter.closeAllPage();
      kit.setGroupMemberSubtitleLoader(null);
      active.value = originalCall;
      self.value = originalSelf;
      participants.value = originalParticipants;
    });
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [Bootloader.instance],
      home: const Scaffold(body: Text('首页')),
    ));
    for (final video in [false, true]) {
      kit.pageRouter.closeAllPage();
      self.value = _Participant('self', status: CallParticipantStatus.none);
      participants.value = [];
      active.value = _Call('', video: video, outgoing: true, id: '');
      self.value = _Participant('self');
      await tester.pump();
      await tester.pump();
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
      final organization = find.text('技术研发部 I 工程师');
      expect(organization, findsOneWidget);
      active.value = _Call('', video: video, outgoing: true, id: 'dial-$video');
      participants.value = [_Participant('invitee', name: '被叫姓名')];
      await tester.pump();
      final name = find.text('被叫姓名');
      expect(name, findsOneWidget);
      expect(tester.getTopLeft(organization).dy, greaterThan(tester.getBottomLeft(name).dy));
    }
    expect(queried, [['invitee'], ['invitee']]);
  });

  testWidgets('前台铃响只在展开来电页后开启设备，接听信令仍等本人点击', (tester) async {
    final engine = _Engine();
    TUICallEngine.instance = engine;
    final kit = TUICallKitImpl.instance;
    final global = GlobalState.instance;
    final originalBanner = global.enableIncomingBanner;
    final lifecycle = AppLifecycle.instance;
    final originalLifecycle = lifecycle.currentState.value;
    final im = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _IMMetrics();
    final login = LoginStore.shared;
    final originalAccount = login.loginState.loginUserInfo;
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const permissions = MethodChannel('atomic_x/permission');
    addTearDown(() async {
      kit.pageRouter.closeAllPage();
      kit.enableIncomingBanner(originalBanner);
      CallManager.instance.invalidateDevicePreparation();
      messenger.setMockMethodCallHandler(permissions, null);
      active.value = originalCall;
      self.value = originalSelf;
      await login.setSelfInfo(userInfo: originalAccount ?? const UserProfile(userID: ''));
      TencentImSDKPlugin.v2TIMManager = im;
      DeviceStore.shared.closeLocalMicrophone();
      DeviceStore.shared.closeLocalCamera();
      DeviceStore.shared.setFocus(DeviceFocusOwner.none);
      lifecycle.didChangeAppLifecycleState(originalLifecycle ?? AppLifecycleState.resumed);
    });
    messenger.setMockMethodCallHandler(permissions, (_) async => 'granted');
    await login.setSelfInfo(userInfo: const UserProfile(userID: 'self'));
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    kit.enableIncomingBanner(true);
    DeviceStore.shared.setFocus(DeviceFocusOwner.call);
    DeviceStore.shared.closeLocalMicrophone();
    DeviceStore.shared.closeLocalCamera();
    engine.operations.clear();

    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [Bootloader.instance],
      home: const Scaffold(body: Text('聊天页')),
    ));
    active.value = _Call('', id: 'visible-ringing');
    self.value = _Participant('self');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);
    expect(engine.operations, isEmpty);

    await tester.tap(find.bySemanticsIdentifier('call.banner.open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
    expect(engine.operations, ['microphone']);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('主叫满员可打开选人，超时后可连续开启新的选择',
      (tester) async {
    await AppServiceLocator.registerOrReplace(ActionGuard());
    final im = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _IMMetrics();
    final login = LoginStore.shared;
    final originalAccount = login.loginState.loginUserInfo;
    await login.setSelfInfo(userInfo: const UserProfile(userID: 'self'));
    final engine = _Engine();
    TUICallEngine.instance = engine;
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final global = GlobalState.instance;
    final originalPicker = global.groupMemberPicker;
    final navigatorKey = GlobalKey<NavigatorState>();
    final router = CallPageRouter(
      navigatorGetter: () => navigatorKey.currentState,
    );
    addTearDown(() async {
      AppToast.dismiss();
      router.closeAllPage();
      global.groupMemberPicker = originalPicker;
      global.clearGroupCall();
      active.value = originalCall;
      self.value = originalSelf;
      await login.setSelfInfo(
          userInfo: originalAccount ?? const UserProfile(userID: ''));
      TencentImSDKPlugin.v2TIMManager = im;
    });
    final invitees = List.generate(8, (i) => 'waiting-$i');
    global.groupCallSession.begin(
      callId: '',
      groupId: 'group',
      groupName: '测试群',
      inviterId: 'self',
      mediaType: CallMediaType.audio,
      memberIds: ['self', ...invitees],
    );
    var opens = 0;
    global.groupMemberPicker = (context, groupId, contacts, remaining) async {
      opens++;
      expect(groupId, 'group');
      expect(contacts.every((member) => member.locked), isTrue);
      final lockedIds = contacts.map((member) => member.id).toSet();
      if (opens == 1) {
        expect(lockedIds, {'self', ...invitees});
        expect(remaining, 0);
        return null;
      }
      expect(lockedIds, {'self', ...invitees.skip(1)});
      expect(remaining, 1);
      return opens == 2 ? ['new'] : null;
    };
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      builder: (_, child) => AppToast.host(child!),
      home: const Scaffold(body: Text('聊天页')),
    ));
    active.value = _Call('group', outgoing: true, id: '');
    self.value = _Participant('self');
    // 桌面测试不挂载通话全屏的腾讯原生纹理；小窗使用同一个通话导航器。
    router.showFloatingPage();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(CallManager.instance.canInviteInActiveCall, isTrue);
    router.showInvitePage();
    await tester.pump();
    expect(find.text('已达人员上限'), findsNothing);
    expect(opens, 1);
    expect(engine.invitations, isEmpty);

    global.groupCallSession.updateMember(
        invitees.first, GroupCallMemberStatus.noResponse);
    router.showInvitePage();
    await tester.pump();
    expect(opens, 2);
    expect(engine.invitations, [['new']]);
    router.showInvitePage();
    await tester.pump();
    expect(opens, 3);
    await tester.pump(const Duration(seconds: 4));
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));

  testWidgets('群语音和群视频浮窗共用单聊白底卡片', (tester) async {
    TUICallEngine.instance = _Engine();
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final navigatorKey = GlobalKey<NavigatorState>();
    final router = CallPageRouter(
      navigatorGetter: () => navigatorKey.currentState,
    );
    addTearDown(() {
      router.closeAllPage();
      active.value = originalCall;
      self.value = originalSelf;
    });
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Text('聊天页')),
      ),
    );

    for (final video in [false, true]) {
      active.value = _Call('group', video: video, outgoing: true);
      self.value = _Participant('self');
      router.showFloatingPage();
      await tester.pumpAndSettle();

      final surface = find.byType(CallCompactAudioSurface);
      final content = find.byType(CallCompactAudioContent);
      expect(find.ancestor(of: content, matching: surface), findsOneWidget);
      final size = tester.getSize(surface);
      expect(size.width, closeTo(80, 0.01));
      expect(size.height, closeTo(80, 0.01));
      expect(
        find.descendant(
          of: surface,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is ColoredBox &&
                widget.color == const AppNormalColorScheme().surface,
          ),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsIdentifier('call.compact.cancel'), findsOneWidget);

      self.value = _Participant('self', status: CallParticipantStatus.accept);
      await tester.pump();
      expect(find.ancestor(of: content, matching: surface), findsOneWidget);
      expect(tester.widget<CallCompactAudioContent>(content).duration, 0);

      router.closeFloatingPage();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('超时结果可缩小和恢复，新来电替换旧结果小窗', (tester) async {
    TUICallEngine.instance = _Engine();
    await AppServiceLocator.registerOrReplace(ActionGuard());
    final kit = TUICallKitImpl.instance;
    final state = GlobalState.instance;
    final sdkState = CallStore.shared.state;
    final active = sdkState.activeCall as ValueNotifier<CallInfo>;
    final self = sdkState.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    kit.enableFloatWindow(true);
    kit.enableIncomingBanner(true);
    addTearDown(() {
      kit.pageRouter.closeAllPage();
      kit.enableFloatWindow(false);
      kit.enableIncomingBanner(false);
      active.value = originalCall;
      self.value = originalSelf;
      state.clearGroupCall();
    });
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [Bootloader.instance],
      home: const Scaffold(body: Text('首页')),
    ));
    final session = state.groupCallSession;
    session.begin(
      callId: 'ended',
      groupId: 'group',
      groupName: '群通话',
      inviterId: 'self',
      mediaType: CallMediaType.video,
      memberIds: ['self', 'a', 'b'],
    );
    // 无人接听时主叫可能一直没有收到接通事件，结果页只能从快照恢复其资料。
    session.sync(
      FakeCallInfo(callId: 'ended', mediaType: CallMediaType.video),
      [
        FakeParticipant('self',
            name: '测试主叫', status: CallParticipantStatus.waiting),
      ],
    );
    // 从 SDK 已清理的结果快照恢复页面，等待动画单独由共享宫格测试覆盖。
    session.end('ended', CallEndReason.noResponse, isCaller: true);
    CallManager.instance.retainGroupCallResult('ended');
    kit.pageRouter.showCallingPage();
    await tester.pump();
    final caller = find.bySemanticsIdentifier('call.group.member.self');
    final avatar = find.descendant(
      of: caller,
      matching: find.byType(AppUserAvatar),
    );
    expect(find.text('呼叫超时，无人接听'), findsOneWidget);
    expect(
      find.descendant(of: caller, matching: find.byType(GroupCallDots)),
      findsNothing,
    );
    expect(find.descendant(of: caller, matching: find.text('未加入')), findsNothing);
    expect(find.descendant(of: avatar, matching: find.text('主叫')), findsOneWidget);
    expect(find.text('已超时'), findsNWidgets(2));
    await tester.pumpAndSettle();
    final minimize = find.bySemanticsIdentifier('call.minimize');
    final invite = find.bySemanticsIdentifier('call.group.invite');
    expect(minimize, findsOneWidget);
    expect(invite, findsOneWidget);
    expect(tester.widget<IconButton>(
      find.descendant(of: invite, matching: find.byType(IconButton)),
    ).onPressed, isNotNull);

    await tester.tap(minimize);
    await tester.pumpAndSettle();
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.floating);
    expect(find.text('呼叫超时'), findsOneWidget);
    expect(find.byType(CallCompactAudioSurface), findsOneWidget);
    expect(find.bySemanticsIdentifier('call.compact.cancel'), findsNothing);
    await tester.tap(find.bySemanticsIdentifier('call.restore'));
    await tester.pumpAndSettle();
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
    expect(find.text('呼叫超时，无人接听'), findsOneWidget);
    expect(invite, findsOneWidget);

    await tester.tap(minimize);
    await tester.pumpAndSettle();
    // SDK 先通知等待状态，再发送来电事件；旧结果小窗不能阻挡新横幅。
    active.value = _Call('new-group');
    self.value = _Participant('self');
    kit.callEventListener.onCallReceived!(
      'call-new-group',
      CallMediaType.audio,
      '',
    );
    await tester.pump();
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);
    expect(find.byType(IncomingBannerContent), findsOneWidget);
    expect(find.text('呼叫超时'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
    expect(find.byType(IncomingBannerContent), findsOneWidget);
  }, variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('群聊和临时多人全员未接十秒后关闭全屏和小窗', (tester) async {
    TUICallEngine.instance = _Engine();
    await AppServiceLocator.registerOrReplace(ActionGuard());
    final kit = TUICallKitImpl.instance;
    final im = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _IMMetrics();
    final login = LoginStore.shared;
    final originalAccount = login.loginState.loginUserInfo;
    kit.enableFloatWindow(true);
    addTearDown(() async {
      CallManager.instance.clearGroupRequest();
      kit.pageRouter.closeAllPage();
      kit.enableFloatWindow(false);
      await login.setSelfInfo(
          userInfo: originalAccount ?? const UserProfile(userID: ''));
      TencentImSDKPlugin.v2TIMManager = im;
    });
    await login.setSelfInfo(userInfo: const UserProfile(userID: 'self'));
    expect(login.loginState.loginUserInfo?.userID, 'self');
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [Bootloader.instance],
      home: const Scaffold(body: Text('原聊天页')),
    ));

    for (final (groupId, compact) in [
      ('group', false),
      ('group', true),
      ('', false),
      ('', true),
    ]) {
      final callId = 'ended-$groupId-$compact';
      final session = GlobalState.instance.groupCallSession;
      session.begin(
        callId: callId,
        groupId: groupId,
        groupName: groupId.isEmpty ? '' : '群通话',
        inviterId: 'self',
        mediaType: CallMediaType.audio,
        memberIds: ['self', 'a'],
      );
      kit.pageRouter.showCallingPage();
      session.end(callId, CallEndReason.noResponse, isCaller: true);
      CallManager.instance.retainGroupCallResult(callId);
      await tester.pump();
      expect(find.bySemanticsIdentifier('call.group.retry'), findsOneWidget);
      if (compact) {
        await tester.tap(find.bySemanticsIdentifier('call.minimize'));
        await tester.pump();
      }

      // 缩放与重复结束通知都沿用第一次进入结果态的截止时间。
      await tester.pump(const Duration(seconds: 9));
      final result = compact
          ? find.bySemanticsIdentifier('call.restore')
          : find.bySemanticsIdentifier('call.group.retry');
      expect(result, findsOneWidget);
      if (!compact) {
        session.end(callId, CallEndReason.noResponse, isCaller: true);
        CallManager.instance.retainGroupCallResult(callId);
      }
      await tester.pump(const Duration(milliseconds: 999));
      expect(result, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(result, findsNothing);
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.none);
      expect(GlobalState.instance.groupCall.value, isNull);
      expect(find.text('原聊天页'), findsOneWidget);
    }
  }, variant: const TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.android,
  }));

  testWidgets('群来电及两人临时多人均保留横幅，补充场景不会强制展开', (tester) async {
    // 来电仍由真实 Store 状态通知驱动，原生观察者、IM 指标和权限使用测试替身。
    TUICallEngine.instance = _Engine();
    final im = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _IMMetrics();
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = im);
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final participants =
        state.allParticipants as ValueNotifier<List<CallParticipantInfo>>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final originalParticipants = participants.value;
    final kit = TUICallKitImpl.instance;
    kit.enableIncomingBanner(true);
    addTearDown(() {
      kit.pageRouter.closeAllPage();
      active.value = originalCall;
      self.value = originalSelf;
      participants.value = originalParticipants;
      GlobalState.instance.clearGroupCall();
      kit.enableIncomingBanner(false);
    });
    Future<void> pumpApp(ThemeMode mode) => tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        darkTheme:
            AppThemeFactory.create(const AppDarkColorScheme(), Brightness.dark),
        themeMode: mode,
        themeAnimationDuration: Duration.zero,
        navigatorObservers: [Bootloader.instance],
        home: const Scaffold(body: Text('首页'))));
    await pumpApp(ThemeMode.light);

    const attempt = '0123456789abcdef0123456789abcdef';
    const legacyUserData = '{"oaMultiCall":true,"oaCallAttemptId":"$attempt"}';
    const permission = MethodChannel('atomic_x/permission');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(permission, (_) async => 'denied');
    addTearDown(() => messenger.setMockMethodCallHandler(permission, null));
    for (final (groupId, userData, video) in [
      ('group', '', false),
      ('', GroupCallMetadata.temporaryMultiUserData, false),
      ('', legacyUserData, false),
      ('', legacyUserData, true),
    ]) {
      kit.pageRouter.closeAllPage();
      GlobalState.instance.clearGroupCall();
      active.value = originalCall;
      self.value = _Participant('self', status: CallParticipantStatus.none);
      participants.value = [_Participant('inviter', name: '真实邀请人')];

      // 复现 SDK 的先写场次/待接听，再发送 userData 的真实事件顺序。
      final media = video ? CallMediaType.video : CallMediaType.audio;
      final callId = 'call-$groupId';
      active.value = _Call(groupId, video: video);
      self.value = _Participant('self');
      kit.callEventListener.onCallReceived!(callId, media, userData);
      await tester.pump();
      final session = GlobalState.instance.groupCallSession;
      expect(session.value?.callId, callId);
      expect(session.attemptId, GroupCallMetadata.attemptId(userData));
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);
      expect(find.byType(IncomingBannerContent), findsOneWidget);
      expect(find.text('真实邀请人'), findsOneWidget);
      expect(
        find.text(video ? '邀请你加入多人视频通话…' : '邀请你加入多人语音通话…'),
        findsOneWidget,
      );
      final acceptButton = find.bySemanticsIdentifier('call.banner.accept');
      if (video) {
        expect(
          find.descendant(
            of: acceptButton,
            matching: find.byIcon(AppIcons.cameraOnFilled),
          ),
          findsOneWidget,
        );
      } else {
        final acceptInk = tester.widget<Ink>(
          find.descendant(of: acceptButton, matching: find.byType(Ink)),
        );
        expect(
          (acceptInk.decoration as BoxDecoration).image!.image,
          const AssetImage('call_assets/dialing.png', package: 'tuikit_atomic_x'),
        );
      }

      // 来电按钮保持原有配色，底层首页仍能切换到深色。
      await pumpApp(ThemeMode.dark);
      final rejectButton = tester.widget<Material>(find.descendant(
          of: find.bySemanticsIdentifier('call.banner.reject'),
          matching: find.byType(Material)));
      expect(rejectButton.color, const AppNormalColorScheme().danger);
      expect(Theme.of(tester.element(find.text('首页'))).brightness,
          Brightness.dark);
      await pumpApp(ThemeMode.light);

      // 补齐群标题不能替换邀请人姓名，也不能触发展开。
      GlobalState.instance.setGroupCallTitle(groupId, '真实群名');
      await tester.pump();
      expect(find.text('真实邀请人'), findsOneWidget);
      expect(find.text('真实群名'), findsNothing);
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);

      if (userData == legacyUserData) {
        // 用同一个来电快照回放被叫接通和挂断，固定时钟核对个人时长。
        var now = DateTime.utc(2026);
        final reports = <GroupCallResultReport>[];
        final tracker = GroupCallResultTracker(
          session: session,
          accountId: () => 'self',
          now: () => now,
        )..setHandler((report) async => reports.add(report));
        try {
          session.updateMember('self', GroupCallMemberStatus.joined);
          now = now.add(const Duration(seconds: 3));
          session.end(callId, CallEndReason.hangup, isCaller: false);
          await tracker.onEnded(callId, CallEndReason.hangup);
          final report = reports.single;
          expect(report.attemptId, attempt);
          expect(report.reporterId, 'self');
          expect(report.mediaType, media);
          expect(report.outcome, GroupCallResultOutcome.completed);
          expect(report.durationSeconds, 3);
        } finally {
          tracker.dispose();
        }
      }
    }

    // 两种单聊来电即使已加载组织资料，横幅仍只显示姓名与通话提示。
    kit.setGroupMemberSubtitleLoader((_, ids) async => {
      if (ids.contains('inviter')) 'inviter': '技术研发部 I 工程师',
    });
    addTearDown(() => kit.setGroupMemberSubtitleLoader(null));
    for (final video in [false, true]) {
      kit.pageRouter.closeAllPage();
      GlobalState.instance.clearGroupCall();
      active.value = originalCall;
      self.value = _Participant('self', status: CallParticipantStatus.none);
      participants.value = [_Participant('inviter', name: '真实邀请人')];
      active.value = _Call('', video: video);
      self.value = _Participant('self');
      await tester.pump();
      await tester.pump();
      expect(find.text('真实邀请人'), findsOneWidget);
      expect(GlobalState.instance.callPeerOrganization.value,
          '技术研发部 I 工程师');
      expect(find.text('技术研发部 I 工程师'), findsNothing);
      expect(tester.widget<IncomingBannerContent>(
        find.byType(IncomingBannerContent),
      ).video, video);
    }
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));

  testWidgets('iOS 后台来电由系统提示，接通后展开现有通话页', (tester) async {
    TUICallEngine.instance = _Engine();
    final kit = TUICallKitImpl.instance;
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final lifecycle = AppLifecycle.instance;
    final originalLifecycle = lifecycle.currentState.value;
    final ring = CallingBellFeature.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    kit.enableIncomingBanner(true);
    ring.init();
    try {
      await tester.pumpWidget(MaterialApp(
        navigatorObservers: [Bootloader.instance],
        home: const Scaffold(body: Text('首页')),
      ));
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      active.value = _Call('', id: 'ios-voip');
      self.value = _Participant('self');
      await tester.pump();
      expect(ring.isPlaying, isFalse);

      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(ring.isPlaying, isFalse);
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);

      // 系统接听只更新 SDK 状态，横幅按钮的展开回调不会触发。
      self.value = _Participant('self', status: CallParticipantStatus.accept);
      await tester.pumpAndSettle();
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
    } finally {
      ring.dispose();
      debugDefaultTargetPlatformOverride = null;
      kit.pageRouter.closeAllPage();
      kit.enableIncomingBanner(false);
      active.value = originalCall;
      self.value = originalSelf;
      if (originalLifecycle != null) {
        lifecycle.didChangeAppLifecycleState(originalLifecycle);
      }
    }
  });

  testWidgets('iOS 后台系统来电与 SDK 邀请匹配后，首帧展示待接听页面', (tester) async {
    TUICallEngine.instance = _Engine();
    final kit = TUICallKitImpl.instance;
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final lifecycle = AppLifecycle.instance;
    final originalLifecycle = lifecycle.currentState.value;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    kit.enableIncomingBanner(true);
    try {
      await tester.pumpWidget(MaterialApp(
        navigatorObservers: [Bootloader.instance],
        home: const Scaffold(body: Text('首页')),
      ));
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      for (final pushArrivesFirst in [false, true]) {
        kit.pageRouter.closeAllPage();
        self.value = _Participant('self', status: CallParticipantStatus.none);
        final callId = 'system-incoming-$pushArrivesFirst';
        if (pushArrivesFirst) kit.prepareSystemIncomingPage(callId);

        active.value = _Call('', id: callId);
        self.value = _Participant('self');
        if (!pushArrivesFirst) {
          await tester.pump();
          expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);
          kit.prepareSystemIncomingPage('different-call');
          expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.banner);
          kit.prepareSystemIncomingPage(callId);
        }

        // 单帧内从正确的路由绘制，通话仍处于待接听状态。
        await tester.pump();
        expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
        expect(find.byType(IncomingBannerContent), findsNothing);
        expect(self.value.status, CallParticipantStatus.waiting);

        // 本端已点击系统接听时显示进度，真实 SDK 接通状态仍由回包更新。
        GlobalState.instance.systemConnectingCallId.value = callId;
        await tester.pump();
        expect(find.text('正在接通…'), findsOneWidget);
        expect(find.bySemanticsIdentifier('call.accept'), findsNothing);
        expect(find.bySemanticsIdentifier('call.end'), findsOneWidget);
        self.value = _Participant('self', status: CallParticipantStatus.accept);
        await tester.pump();
        expect(GlobalState.instance.systemConnectingCallId.value, isNull);
        expect(find.text('正在接通…'), findsNothing);
      }
    } finally {
      GlobalState.instance.systemConnectingCallId.value = null;
      debugDefaultTargetPlatformOverride = null;
      kit.pageRouter.closeAllPage();
      kit.enableIncomingBanner(false);
      active.value = originalCall;
      self.value = originalSelf;
      if (originalLifecycle != null) {
        lifecycle.didChangeAppLifecycleState(originalLifecycle);
      }
    }
  });

  for (final (scenario, group, video, hasInvitees, accept) in [
    ('接听群语音', true, false, true, true),
    ('接听群视频', true, true, true, true),
    ('接听单聊语音', false, false, true, true),
    ('接听单聊视频', false, true, true, true),
    ('名单缺失时接听单聊', false, false, false, true),
    ('名单缺失时拒接群聊', true, false, false, false),
  ]) {
    testWidgets('iOS 后台点击系统按钮后直接提交 SDK：$scenario', (tester) async {
      final engine = _Engine();
      TUICallEngine.instance = engine;
      await AppServiceLocator.registerOrReplace(ActionGuard());
      final kit = TUICallKitImpl.instance;
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      final originalCall = active.value;
      final originalSelf = self.value;
      final lifecycle = AppLifecycle.instance;
      final originalLifecycle = lifecycle.currentState.value;
      const permissions = MethodChannel('atomic_x/permission');
      const voipActions = 'tencent_calls_uikit/voip_actions';
      const callChannel = MethodChannel('tencent_calls_uikit');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final systemAudio = Completer<bool>();
      final audioRequests = <Object?>[];
      if (accept && !group) {
        messenger.setMockMethodCallHandler(callChannel, (call) async {
          if (call.method != 'waitForVoIPAudio') return null;
          audioRequests.add(call.arguments);
          return systemAudio.future;
        });
      }
      messenger.setMockMethodCallHandler(permissions, (method) async {
        // 群视频即使尚未授权摄像头，也应先按会控策略接通。
        if (group && video && method.arguments['permission'] == 'camera') {
          return 'notDetermined';
        }
        return 'granted';
      });
      final originalIM = TencentImSDKPlugin.v2TIMManager;
      TencentImSDKPlugin.v2TIMManager = _IMMetrics();
      DeviceStore.shared.setFocus(DeviceFocusOwner.call);
      addTearDown(() {
        messenger.setMockMethodCallHandler(permissions, null);
        messenger.setMockMethodCallHandler(callChannel, null);
        TencentImSDKPlugin.v2TIMManager = originalIM;
        kit.voIPDataSyncHandler.clear();
        kit.pageRouter.closeAllPage();
        active.value = originalCall;
        self.value = originalSelf;
        GlobalState.instance.clearGroupCall();
        DeviceStore.shared.setFocus(DeviceFocusOwner.none);
        lifecycle.didChangeAppLifecycleState(
          originalLifecycle ?? AppLifecycleState.resumed,
        );
      });

      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      Bootloader.instance;
      await messenger.handlePlatformMessage(
        voipActions,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('voipIncoming', 'background-call'),
        ),
        (_) {},
      );
      active.value = _Call(
        group ? 'group' : '',
        id: 'background-call',
        video: video,
        hasInvitees: hasInvitees,
      );
      self.value = _Participant('');
      await tester.pump();
      expect(engine.operations, isEmpty);

      // 系统按钮先于 IM 身份补齐到达，通过相同的原生消息通道排队。
      await messenger.handlePlatformMessage(
        voipActions,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(accept ? 'voipAccept' : 'voipHangup', 'background-call'),
        ),
        (_) {},
      );
      await tester.pump();
      expect(engine.operations, isEmpty);

      // IM 随后才补齐本人身份，SDK 来电回调没有再次触发。
      self.value = _Participant('self');
      await tester.pump();
      if (accept && !group) {
        // 信令先提交，麦克风和摄像头等待原生音频会话就绪。
        expect(engine.operations, ['accept']);
        expect(audioRequests, ['background-call']);
        systemAudio.complete(true);
        await tester.pump();
      }
      final backgroundOperations = switch ((accept, group, video)) {
        (false, _, _) => ['reject'],
        (true, true, _) => ['closeMicrophone', 'closeCamera', 'accept'],
        (true, false, true) => ['accept', 'microphone'],
        (true, false, false) => ['accept', 'microphone', 'closeCamera'],
      };
      expect(engine.operations, backgroundOperations);
      expect(lifecycle.isForeground, isFalse);

      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pump();
      expect(engine.operations, [
        ...backgroundOperations,
        if (accept && !group && video) 'camera',
      ]);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  for (final video in [false, true]) {
    testWidgets('iOS 解锁后在 App 内接听 VoIP ${video ? '视频' : '语音'}', (
      tester,
    ) async {
      final engine = _Engine();
      TUICallEngine.instance = engine;
      await AppServiceLocator.registerOrReplace(ActionGuard());
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      final originalCall = active.value;
      final originalSelf = self.value;
      final lifecycle = AppLifecycle.instance;
      final originalLifecycle = lifecycle.currentState.value;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const permissions = MethodChannel('atomic_x/permission');
      const callChannel = MethodChannel('tencent_calls_uikit');
      final systemJoin = Completer<bool>();
      final systemAudio = Completer<bool>();
      final requests = <(String, Object?)>[];
      final originalIM = TencentImSDKPlugin.v2TIMManager;
      TencentImSDKPlugin.v2TIMManager = _IMMetrics();
      DeviceStore.shared.setFocus(DeviceFocusOwner.call);
      addTearDown(() {
        active.value = originalCall;
        self.value = originalSelf;
        lifecycle.didChangeAppLifecycleState(
          originalLifecycle ?? AppLifecycleState.resumed,
        );
        messenger.setMockMethodCallHandler(callChannel, null);
        messenger.setMockMethodCallHandler(permissions, null);
        TencentImSDKPlugin.v2TIMManager = originalIM;
        DeviceStore.shared.setFocus(DeviceFocusOwner.none);
      });
      messenger.setMockMethodCallHandler(permissions, (_) async => 'granted');
      messenger.setMockMethodCallHandler(callChannel, (call) async {
        requests.add((call.method, call.arguments));
        return switch (call.method) {
          'joinIncomingVoIP' => systemJoin.future,
          'waitForVoIPAudio' => systemAudio.future,
          _ => null,
        };
      });

      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      active.value = _Call('', id: 'locked-call', video: video);
      self.value = _Participant('self');
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      final accepting = CallManager.instance.accept();
      await tester.pump();
      expect(engine.operations, isEmpty);
      expect(requests, [('joinIncomingVoIP', 'locked-call')]);
      // 系统接听与 App 操作同时到达时，共用一次 SDK 接听信令。
      final concurrent = CallManager.instance.accept(fromSystem: true);

      systemJoin.complete(true);
      await tester.pump();
      expect(engine.operations, ['accept']);
      expect(requests.last, ('waitForVoIPAudio', 'locked-call'));
      systemAudio.complete(true);
      await tester.pump();
      expect(await accepting, isTrue);
      expect(await concurrent, isTrue);
      expect(engine.operations, [
        'accept',
        'microphone',
        if (video) 'camera' else 'closeCamera',
      ]);
      expect(requests.map((request) => request.$1), [
        'joinIncomingVoIP',
        'confirmVoIPAnswer',
        'waitForVoIPAudio',
      ]);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  testWidgets('多人视频文案及接听、拒绝、展开保持独立入口', (tester) async {
    var accepts = 0;
    var rejects = 0;
    var expands = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: IncomingBannerContent(
                userId: 'caller',
                name: '真实邀请人',
                avatarUrl: '',
                video: true,
                multi: true,
                onShowCalling: () => expands++,
                onReject: () => rejects++,
                onAccept: () => accepts++))));
    expect(find.text('邀请你加入多人视频通话…'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('邀请你加入多人视频通话…')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('真实邀请人')).dy),
    );
    final accept = find.bySemanticsIdentifier('call.banner.accept');
    final reject = find.bySemanticsIdentifier('call.banner.reject');
    expect(tester.getSize(accept), const Size.square(40));
    expect(tester.getSize(reject), const Size.square(40));
    expect(
      find.descendant(of: accept, matching: find.byIcon(AppIcons.cameraOnFilled)),
      findsOneWidget,
    );
    final rejectInk = tester.widget<Ink>(
      find.descendant(of: reject, matching: find.byType(Ink)),
    );
    expect(
      (rejectInk.decoration as BoxDecoration).image!.image,
      const AssetImage('call_assets/hangup.png', package: 'tuikit_atomic_x'),
    );
    await tester.tap(accept);
    await tester.tap(reject);
    await tester.tap(find.bySemanticsIdentifier('call.banner.open'));
    expect((accepts, rejects, expands), (1, 1, 1));
  });
}

class _Call extends FakeCallInfo {
  _Call(
    String groupId, {
    bool video = false,
    bool outgoing = false,
    bool hasInvitees = true,
    String? id,
  }) : super(
            callId: id ?? 'call-$groupId',
            inviterId: outgoing ? 'self' : 'inviter',
            mediaType: video ? CallMediaType.video : CallMediaType.audio,
            chatGroupId: groupId,
            inviteeIds: [
              if (hasInvitees) outgoing ? 'invitee' : 'self',
            ]);

  @override
  String get roomId => '';

  @override
  int get duration => 0;
}

class _Participant extends FakeParticipant {
  _Participant(super.id, {super.status, super.name});

  @override
  String get remark => '';
}

/// 记录接听、拒接信令和本地媒体提交给 SDK 的顺序。
class _Engine extends Fake implements TUICallEngine {
  /// 按发生顺序记录测试关注的 SDK 调用。
  final operations = <String>[];

  /// 收集 SDK 最终收到的账号，检查选人返回后仍按原场次提交。
  final invitations = <List<String>>[];

  @override
  Future<TUIValueCallBack<List<String>>> inviteUser(
    List<String> userIdList,
    TUICallParams params,
  ) async {
    invitations.add(userIdList);
    return TUIValueCallBack(code: TUIError.success, message: null, data: []);
  }

  @override
  Future<TUIActionCallback> accept() async {
    operations.add('accept');
    return TUIActionCallback(code: TUIError.success, message: null);
  }

  @override
  Future<TUIActionCallback> reject() async {
    operations.add('reject');
    return TUIActionCallback(code: TUIError.success, message: null);
  }

  @override
  Future<TUIActionCallback> openMicrophone() async {
    operations.add('microphone');
    return TUIActionCallback(code: TUIError.success, message: null);
  }

  @override
  Future<void> callExperimentalAPI(Map<String, dynamic> jsonMap) async {
    if (jsonMap['api'] == 'openCamera') operations.add('camera');
  }

  @override
  Future<void> selectAudioPlaybackDevice(TUIAudioPlaybackDevice device) async {}

  @override
  Future<void> closeCamera() async => operations.add('closeCamera');

  @override
  Future<void> closeMicrophone() async => operations.add('closeMicrophone');

  @override
  Future<void> addObserver(TUICallObserver observer) async {}

  @override
  Future<void> removeObserver(TUICallObserver observer) async {}
}

/// 在桌面回归测试中接收通话页的 IM 指标，避免加载移动端动态库。
class _IMMetrics extends V2TIMManager {
  @override
  Future<V2TimCallback> setSelfInfo({
    required V2TimUserFullInfo userFullInfo,
  }) async => V2TimCallback(code: 0, desc: '');

  @override
  Future<V2TimValueCallback<Object>> callExperimentalAPI({
    required String api,
    Object? param,
  }) async => V2TimValueCallback<Object>(code: 0, desc: '');
}
