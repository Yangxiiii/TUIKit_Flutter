import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:file/memory.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart' hide CallEndReason;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tencent_calls_uikit/src/bridge/bootloader/bootloader.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/feature/calling_bell_feature.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_result_tracker.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/controls/call_audio_route_button.dart';
import 'package:tencent_calls_uikit/src/view/call_presentation_theme.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/float/call_compact_widget.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_dots.dart';
import 'package:tencent_calls_uikit/src/view/component/incoming_banner/incoming_banner_widget.dart';
import 'package:tuikit_atomic_x/permission/permission.dart';

import 'support/call_fakes.dart';

void main() {
  testWidgets('主叫准备与真实呼叫复用同一浮层且不改变聊天路由', (tester) async {
    _mockOutgoingMetrics();
    final (router, host, chat) = await _mountBackHost(tester);
    final preparation = TUICallKitImpl.instance.outgoingPreparation;
    final check = Completer<void>();
    final submitted = Completer<void>();
    final result = preparation.start(
      target: (selfId: 'self', invitees: ['invitee'], groupId: '', video: false),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => check.future,
      submit: () => submitted.future,
      onFailure: (_) => fail('已接管的呼叫不能被迟到的提交失败覆盖'),
    );
    await tester.pump();
    await tester.pump();
    final overlay = tester.element(find.byType(CallPresentationTheme));
    expect(chat.isCurrent, isTrue);
    expect(router.getCurrentPageRoute(), CallPageType.none);
    expect(find.bySemanticsIdentifier('tim.call.preparing.cancel').hitTestable(),
        findsOneWidget);

    // 模拟本人等待回调先于提交回包到达，直接切换为正式挂断操作。
    check.complete();
    await tester.pump();
    final state = CallStore.shared.state;
    (state.activeCall as ValueNotifier<CallInfo>).value =
        _Call('', outgoing: true, id: 'first-outgoing');
    (state.selfInfo as ValueNotifier<CallParticipantInfo>).value =
        _Participant('self');
    await tester.pump();
    submitted.completeError(StateError('迟到的失败'));
    await result;
    await tester.pump();
    expect(router.getCurrentPageRoute(), CallPageType.calling);
    expect(tester.element(find.byType(CallPresentationTheme)), same(overlay));
    expect(find.bySemanticsIdentifier('call.end').hitTestable(), findsOneWidget);
    expect(preparation.preview, isNull);
    expect(chat.isCurrent && host.canPop(), isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('来电状态先于邀请事件时终止主叫校验并保留横幅', (tester) async {
    _mockOutgoingMetrics();
    final (router, _, _) = await _mountBackHost(tester);
    final kit = TUICallKitImpl.instance;
    final previous = GlobalState.instance.enableIncomingBanner;
    kit.enableIncomingBanner(true);
    addTearDown(() => kit.enableIncomingBanner(previous));
    final check = Completer<void>();
    final result = kit.outgoingPreparation.start(
      target: (selfId: 'self', invitees: ['invitee'], groupId: '', video: false),
      isCurrent: () => true,
      authorize: () async => true,
      validate: () => check.future,
      submit: () async => fail('被来电打断后不能继续提交'),
      onFailure: (_) => fail('已被打断的主叫不能再提示'),
    );
    await tester.pump();
    await tester.pump();
    // 只更新状态，不补发邀请事件，确认旧校验结束不会收起新来电。
    final state = CallStore.shared.state;
    (state.activeCall as ValueNotifier<CallInfo>).value =
        _Call('', id: 'incoming-before-event');
    (state.selfInfo as ValueNotifier<CallParticipantInfo>).value =
        _Participant('self');
    check.complete();
    await tester.pumpAndSettle();
    await result;
    expect(router.getCurrentPageRoute(), CallPageType.banner);
    expect(find.bySemanticsIdentifier('tim.call.preparing.cancel'), findsNothing);
    expect(find.bySemanticsIdentifier('call.banner.open'), findsOneWidget);
  });

  testWidgets('解锁交接在 OA 全屏路由的首帧确认', (tester) async {
    final (router, _, _) = await _mountBackHost(tester);
    final results = <bool>[];
    expect(router.restoreLockedCallPage(results.add), isTrue);
    expect(results, isEmpty);
    await tester.pump();
    expect(results, [true]);
    expect(router.getCurrentPageRoute(), CallPageType.calling);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('解锁交接到 OA 单聊语音页后，点击红色按钮提交挂断', (tester) async {
    final (router, _, _) = await _mountBackHost(tester);
    final engine = TUICallEngine.instance as _Engine;
    final im = TencentImSDKPlugin.v2TIMManager;
    TencentImSDKPlugin.v2TIMManager = _IMMetrics();
    addTearDown(() => TencentImSDKPlugin.v2TIMManager = im);
    final state = CallStore.shared.state;
    final lifecycle = AppLifecycle.instance;
    final originalLifecycle = lifecycle.currentState.value;
    if (originalLifecycle != null) {
      addTearDown(() => lifecycle.didChangeAppLifecycleState(originalLifecycle));
    }
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.detached);
    (state.activeCall as ValueNotifier<CallInfo>).value =
        _Call('', id: 'locked-voice');
    (state.selfInfo as ValueNotifier<CallParticipantInfo>).value =
        _Participant('self', status: CallParticipantStatus.accept);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    final presented = <bool>[];
    expect(router.restoreLockedCallPage(presented.add), isTrue);
    await tester.pump();
    expect(presented, [true]);

    final end = find.bySemanticsIdentifier('call.end');
    expect(end.hitTestable(), findsOneWidget);
    await tester.tap(end);
    await tester.pump();
    expect(engine.operations.where((operation) => operation == 'hangup'), [
      'hangup',
    ]);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('前台来电准备期间息屏只停本次铃声，亮屏刷新仍可接听', (tester) async {
    TUICallEngine.instance = _Engine();
    SharedPreferences.setMockInitialValues({});
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final lifecycle = AppLifecycle.instance;
    final previous = lifecycle.currentState.value;
    final bell = CallingBellFeature.instance;
    final files = bell.fileSystem;
    const channel = MethodChannel('tencent_calls_uikit');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    final events = <MethodCall>[];
    final directory = Completer<String>();
    messenger.setMockMethodCallHandler(paths, (_) => directory.future);
    messenger.setMockMethodCallHandler(channel, (call) async {
      events.add(call);
      return null;
    });
    addTearDown(() {
      bell.dispose();
      bell.fileSystem = files;
      active.value = originalCall;
      self.value = originalSelf;
      if (previous != null) lifecycle.didChangeAppLifecycleState(previous);
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(channel, null);
    });

    // 先建立真实平台回调，在铃声文件仍未就绪时模拟后台通知先于息屏到达。
    expect(TUICallKitPlatform.instance, isNotNull);
    bell.fileSystem = MemoryFileSystem()
      ..file('/fixture/packages/tencent_calls_uikit/assets/audios/oa_voice_incoming.mp3')
          .createSync(recursive: true);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    active.value = _Call('', id: 'voice');
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    if (!ios) self.value = _Participant('self');
    bell.init();
    if (ios) self.value = _Participant('self');
    await tester.pump();
    final watch = events.singleWhere((e) => e.method == 'observeIncomingScreenOff');
    expect(watch.arguments, isA<int>());
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(
        ios ? 'iosIncomingScreenOff' : 'androidIncomingScreenOff',
        watch.arguments,
      )),
      (_) {},
    );
    directory.complete('/fixture');
    await tester.pump();

    // 恢复同一邀请只能保留原有振动，接听后必须同时撤销监听和振动。
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    if (!ios) bell.refreshAndroidIncomingCall();
    await tester.pump();
    expect(self.value.status, CallParticipantStatus.waiting);
    expect(events.where((e) => e.method == 'startVibration'), hasLength(1));
    expect(bell.isVibrating, isTrue);
    self.value = _Participant('self', status: CallParticipantStatus.accept);
    await tester.pump();
    expect(bell.isVibrating, isFalse);
    expect(events.lastWhere((e) => e.method == 'observeIncomingScreenOff').arguments, isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets(
    '等待超过七遍仍续播，接听、息屏、取消和重拨后旧回调失效',
    (tester) async {
      TUICallEngine.instance = _Engine();
      SharedPreferences.setMockInitialValues({});
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      final originalCall = active.value;
      final originalSelf = self.value;
      final lifecycle = AppLifecycle.instance;
      final previous = lifecycle.currentState.value;
      final bell = CallingBellFeature.instance;
      final load = bell.loadAudioEffects;
      final files = bell.fileSystem;
      final effects = FakeIncomingEffects();
      const channel = MethodChannel('tencent_calls_uikit');
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      final events = <MethodCall>[];
      messenger.setMockMethodCallHandler(paths, (_) async => '/fixture');
      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add(call);
        return null;
      });
      addTearDown(() {
        bell.dispose();
        bell.loadAudioEffects = load;
        bell.fileSystem = files;
        active.value = originalCall;
        self.value = originalSelf;
        if (previous != null) lifecycle.didChangeAppLifecycleState(previous);
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(paths, null);
      });

      // 走真实铃声选择和等待状态监听，音频播放与完成事件由测试驱动。
      bell.loadAudioEffects = () async => effects;
      bell.fileSystem = MemoryFileSystem();
      for (final name in [
        'oa_voice_incoming',
        'oa_video_incoming',
        'oa_dialing',
      ]) {
        bell.fileSystem
            .file(
              '/fixture/packages/tencent_calls_uikit/assets/audios/$name.mp3',
            )
            .createSync(recursive: true);
      }
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      self.value = _Participant('self', status: CallParticipantStatus.none);
      bell.init();
      Future<void> start(_Call call) async {
        active.value = call;
        self.value = _Participant('self');
        await tester.pump();
      }

      await start(_Call('group', video: true));
      final first = effects.observers.entries.single;
      // 视频铃声约 4.56 秒，连续播完九次仍应在 45 秒等待窗口内播放。
      for (var i = 0; i < 9; i++) {
        await tester.pump(const Duration(milliseconds: 4560));
        first.value.onComplete(first.key, 0);
      }
      expect(effects.tracks, hasLength(10));
      expect(
        effects.tracks.every(
          (track) =>
              track.id == first.key &&
              !track.publish &&
              track.path.endsWith('oa_video_incoming.mp3'),
        ),
        isTrue,
      );
      expect(
        events.where((event) => event.method == 'startVibration'),
        hasLength(1),
      );
      self.value = _Participant('self', status: CallParticipantStatus.accept);
      await tester.pump();
      expect(effects.observers, isEmpty);
      first.value.onComplete(first.key, 0);
      expect(effects.actions.last, '停止');

      // 新来电与旧回调必须按轮次隔离，静音后不恢复声音，也不提前停止振动。
      await start(_Call('', id: 'redial'));
      final next = effects.observers.entries.single;
      expect(next.key, isNot(first.key));
      first.value.onComplete(first.key, 0);
      expect(effects.tracks, hasLength(11));
      next.value.onComplete(next.key, 0);
      expect(effects.tracks, hasLength(12));
      expect(effects.tracks.last.path, endsWith('oa_voice_incoming.mp3'));
      final watch = events.lastWhere(
        (e) => e.method == 'observeIncomingScreenOff',
      );
      bell.silenceIncomingRing(watch.arguments as int);
      next.value.onComplete(next.key, 0);
      expect(effects.actions.last, '停止');
      expect(effects.observers, isEmpty);
      expect(bell.isVibrating, isTrue);
      self.value = _Participant('self', status: CallParticipantStatus.none);
      await tester.pump();
      expect(bell.isVibrating, isFalse);

      // iOS 主叫也使用音效接口，安卓主叫原生播放另测。解码错误不能触发重试。
      final ios = defaultTargetPlatform == TargetPlatform.iOS;
      await start(_Call('', id: 'retry', outgoing: ios));
      final last = effects.observers.entries.single;
      last.value.onComplete(last.key, 0);
      expect(
        effects.tracks.last.path,
        endsWith(ios ? 'oa_dialing.mp3' : 'oa_voice_incoming.mp3'),
      );
      final count = effects.tracks.length;
      last.value.onComplete(last.key, -4002);
      expect(effects.observers, isEmpty);
      expect(effects.tracks, hasLength(count));
      self.value = _Participant('self', status: CallParticipantStatus.none);
      await tester.pump();
      await start(_Call('', id: 'cancel'));
      final cancelled = effects.observers.entries.single;
      self.value = _Participant('self', status: CallParticipantStatus.none);
      await tester.pump();
      cancelled.value.onComplete(cancelled.key, 0);
      expect(effects.actions.last, '停止');
      expect(effects.observers, isEmpty);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('iOS 前台来电锁屏保留振动，重邀不受旧通知影响，退后台兜底停铃', (tester) async {
    // 单独运行时也要在首次访问通话 Store 前安装引擎替身。
    TUICallEngine.instance = _Engine();
    SharedPreferences.setMockInitialValues({'key_ring_path': '/fixture/incoming.mp3'});
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final lifecycle = AppLifecycle.instance;
    final previous = lifecycle.currentState.value;
    final bell = CallingBellFeature.instance;
    final load = bell.loadAudioEffects;
    final effects = FakeIncomingEffects();
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger = tester.binding.defaultBinaryMessenger;
    final events = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      events.add(call);
      return null;
    });
    addTearDown(() {
      bell.dispose();
      bell.loadAudioEffects = load;
      active.value = originalCall;
      self.value = originalSelf;
      if (previous != null) lifecycle.didChangeAppLifecycleState(previous);
      messenger.setMockMethodCallHandler(channel, null);
      SharedPreferences.setMockInitialValues({});
    });

    // 从真实平台通道提交本次和迟到的锁屏事件。
    Future<void> lock(Object? generation) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('iosIncomingScreenOff', generation)),
        (_) {},
      );
      await tester.pump();
    }

    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    bell.loadAudioEffects = () async => effects;
    bell.init();
    active.value = _Call('group', video: true);
    self.value = _Participant('self');
    await tester.pump();
    final first = events.singleWhere((e) => e.method == 'observeIncomingScreenOff');
    expect(first.arguments, isA<int>());
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.inactive);
    await lock(null);
    expect(effects.actions, ['播放']);
    await lock(first.arguments);
    await lock(first.arguments);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    self.value = _Participant('self');
    await tester.pump();
    expect(effects.actions, ['播放', '停止']);
    expect(bell.isVibrating, isTrue);
    expect(events.where((e) => e.method == 'stopVibration'), isEmpty);

    // 取消后下一通正常响铃，系统未提供锁定通知时仍能停止声音。
    self.value = _Participant('self', status: CallParticipantStatus.none);
    await tester.pump();
    expect(bell.isVibrating, isFalse);
    active.value = _Call('', id: 'next');
    self.value = _Participant('self');
    await lock(first.arguments);
    expect(effects.actions, ['播放', '停止', '播放']);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.pump();
    expect(effects.actions, ['播放', '停止', '播放', '停止']);
    expect(bell.isVibrating, isTrue);
    self.value = _Participant('self', status: CallParticipantStatus.accept);
    await tester.pump();
    expect(bell.isVibrating, isFalse);
    expect(events.where((e) => e.method == 'stopVibration'), hasLength(2));
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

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
      Object? dialingArguments;
      final load = bell.loadAudioEffects;
      final fallback = FakeIncomingEffects();
      var rejectLoop = false;
      bell.loadAudioEffects = () async => fallback;
      Completer<void>? blockedRead;
      Completer<void>? blockedSelection;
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
            await blockedSelection?.future;
            output = call.arguments as String;
            operations.add(output);
          case 'playCallDialingTone':
            dialingArguments = call.arguments;
            operations.add(call.method);
            if (rejectLoop) {
              throw PlatformException(code: 'CALL_DIALING_TONE_FAILED');
            }
          case 'stopCallDialingTone':
          case 'releaseCallAudioOutput':
            operations.add(call.method);
        }
        return null;
      });
      addTearDown(() async {
        bell.dispose();
        bell.fileSystem = originalFileSystem;
        bell.loadAudioEffects = load;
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
        // 小米真机在旧的 100 毫秒提交超时后又过了 181 毫秒才切到听筒。
        if (media == CallMediaType.audio) blockedSelection = Completer<void>();
        starting.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        if (blockedSelection != null) {
          await tester.pump(const Duration(milliseconds: 281));
          expect(operations, isEmpty);
          blockedSelection.complete();
          blockedSelection = null;
        }
        await tester.pumpAndSettle();
        expect(operations, [target, 'playCallDialingTone']);
        expect(dialingArguments, {
          'path': '/fixture/packages/tencent_calls_uikit/assets/audios/oa_dialing.mp3',
          'loop': true,
        });
        expect(fallback.tracks, isEmpty);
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

      // 旧宿主拒绝新循环参数时，仍由音效接口续播，取消后不再响应完成事件。
      rejectLoop = true;
      output = 'earpiece';
      active.value = FakeCallInfo(
        callId: 'fallback',
        mediaType: CallMediaType.audio,
        inviteeIds: ['peer'],
      );
      self.value = FakeParticipant('self');
      await tester.pumpAndSettle();
      expect(operations, contains('playCallDialingTone'));
      final track = fallback.observers.entries.single;
      track.value.onComplete(track.key, 0);
      expect(fallback.tracks, hasLength(2));
      self.value = FakeParticipant('self', status: CallParticipantStatus.none);
      await tester.pump();
      track.value.onComplete(track.key, 0);
      expect(fallback.actions, ['播放', '播放', '停止']);
      expect(fallback.observers, isEmpty);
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
    // 模拟发起单聊时清空多人快照，避免前一用例的群视频接管无标识等待页。
    GlobalState.instance.clearGroupCall();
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

  testWidgets('单聊视频主叫等待时点左上角缩小，标识补齐后可恢复同一场通话', (tester) async {
    final (router, _, chat) = await _mountBackHost(tester);
    final state = CallStore.shared.state;
    await _showBackTestCall(tester, router, '', CallMediaType.video);
    final minimize = find.bySemanticsIdentifier('call.minimize');
    final restore = find.bySemanticsIdentifier('call.restore');
    expect(minimize.hitTestable(), findsOneWidget);
    await tester.tap(minimize);
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.floating);
    expect(restore.hitTestable(), findsOneWidget);
    expect(chat.isCurrent, isTrue);

    // 恢复后用平台返回再次缩小，两种入口都不依赖尚未下发的通话标识。
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.calling);
    expect(state.activeCall.value.callId, isEmpty);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await tester.dragFrom(const Offset(5, 250), const Offset(650, 0));
    } else {
      expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
      await _sendPredictiveBack(tester, 'commitBackGesture');
    }
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.floating);

    // 只推进场次标识，原生视频视图由移动设备验证。
    (state.activeCall as ValueNotifier<CallInfo>).value =
        _Call('', video: true, outgoing: true, id: 'same-video');
    await tester.pumpAndSettle();
    expect(restore.hitTestable(), findsOneWidget);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.calling);
    expect(minimize.hitTestable(), findsOneWidget);
    await tester.tap(minimize);
    await tester.pumpAndSettle();
    expect(restore.hitTestable(), findsOneWidget);
    expect(state.activeCall.value.callId, 'same-video');
    expect(chat.isCurrent, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('安卓单聊视频等待授权时只缩小补齐标识的原通话', (tester) async {
    final (router, _, chat) = await _mountBackHost(tester);
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    await _showBackTestCall(tester, router, '', CallMediaType.video);
    final waiting = active.value;
    final minimize = find.bySemanticsIdentifier('call.minimize');
    const permissions = MethodChannel('atomic_x/permission');
    final requests = <Completer<Map<String, String>>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      permissions,
      (method) async {
        if (method.method == 'checkPermissionStatus') {
          return (method.arguments as Map)['permission'] == 'systemAlertWindow'
              ? 'denied'
              : 'granted';
        }
        final requested = (method.arguments as Map)['permissions'] as List;
        if (!requested.contains('systemAlertWindow')) {
          return {for (final item in requested) item: 'granted'};
        }
        final request = Completer<Map<String, String>>();
        requests.add(request);
        return request.future;
      },
    );

    // 连点只发一次申请。对端已变化时，即使还没有新的场次标识也不能缩小。
    await tester.tap(minimize);
    await tester.tap(minimize);
    await tester.pump();
    expect(requests, hasLength(1));
    active.value = FakeCallInfo(
      mediaType: CallMediaType.video,
      inviteeIds: ['another-peer'],
    );
    requests.last.complete({'systemAlertWindow': 'granted'});
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.calling);

    // 同一对端重拨时，旧的授权也不能操作新一轮呼叫。
    active.value = waiting;
    await tester.pumpAndSettle();
    await tester.tap(minimize);
    await tester.pump();
    expect(requests, hasLength(2));
    CallManager.instance.invalidateDevicePreparation();
    requests.last.complete({'systemAlertWindow': 'granted'});
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.calling);

    // 授权期间收到原通话的标识，允许继续本次缩小。
    await tester.tap(minimize);
    await tester.pump();
    expect(requests, hasLength(3));
    active.value = _Call('', video: true, outgoing: true, id: 'same-video');
    requests.last.complete({'systemAlertWindow': 'granted'});
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.floating);
    expect(find.bySemanticsIdentifier('call.restore').hitTestable(), findsOneWidget);
    expect(chat.isCurrent, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('安卓视频尚不可缩小时，预测性返回只关闭音频菜单', (tester) async {
    final (router, host, hostPage) = await _mountBackHost(tester);
    await _showBackTestCall(tester, router, '', CallMediaType.video,
        hasInvitees: false);
    final minimize = find.bySemanticsIdentifier('call.minimize');
    final calling = ModalRoute.of(tester.element(minimize))!;
    expect(hostPage.popDisposition, RoutePopDisposition.pop);

    // 受邀者尚未下发时无法确认对端，音频菜单仍须先于底层页面处理返回。
    await tester.longPress(find.bySemanticsIdentifier('call.speaker'));
    await tester.pumpAndSettle();
    expect(calling.willHandlePopInternally, isTrue);
    expect(hostPage.popDisposition, RoutePopDisposition.doNotPop);

    expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
    await _sendPredictiveBack(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(calling.willHandlePopInternally, isTrue);

    expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
    await _sendPredictiveBack(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(calling.willHandlePopInternally, isFalse);
    expect(router.getCurrentPageRoute(), CallPageType.calling);
    expect(host.canPop(), isTrue);
    expect(find.text('原聊天页'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('安卓旧场次弹窗上的预测性返回不会缩小新通话', (tester) async {
    final (router, _, _) = await _mountBackHost(tester);
    await _showBackTestCall(tester, router, 'old-audio', CallMediaType.audio);
    final navigator = router.callNavigator!;
    unawaited(navigator.push(DialogRoute<void>(
      context: navigator.context,
      builder: (_) => const AlertDialog(content: Text('旧通话确认')),
    )));
    await tester.pumpAndSettle();
    expect(find.text('旧通话确认'), findsOneWidget);

    // 通话结束后才收到旧手势的提交，系统回调必须继续归属旧弹窗。
    expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
    router.closeAllPage();
    await _showBackTestCall(tester, router, 'new-audio', CallMediaType.audio);
    await _sendPredictiveBack(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.calling);
    expect(find.bySemanticsIdentifier('call.minimize'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('被通话遮住的宿主弹窗不抢走全屏返回', (tester) async {
    final (router, host, _) = await _mountBackHost(tester);
    const dialogAction = Key('hostDialogAction');
    final hiddenDialog = DialogRoute<void>(
      context: host.context,
      builder: (_) => AlertDialog(
        actions: [
          TextButton(
            key: dialogAction,
            onPressed: () {},
            child: const Text('底层弹窗'),
          ),
        ],
      ),
    );
    unawaited(host.push(hiddenDialog));
    await tester.pumpAndSettle();
    expect(find.byKey(dialogAction).hitTestable(), findsOneWidget);

    // 通话全屏盖住已经打开的宿主弹窗，返回让它随原业务页重新露出。
    await _showBackTestCall(tester, router, 'cover-dialog', CallMediaType.audio);
    expect(find.byKey(dialogAction).hitTestable(), findsNothing);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await tester.dragFrom(const Offset(5, 250), const Offset(650, 0));
    } else {
      expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
      await _sendPredictiveBack(tester, 'commitBackGesture');
    }
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.floating);
    expect(hiddenDialog.isActive, isTrue);
    expect(find.byKey(dialogAction).hitTestable(), findsOneWidget);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('媒体权限提示先于来电横幅处理点击和返回', (tester) async {
    final (router, _, chat) = await _mountBackHost(tester);
    await _receiveCallOverPermission(tester, router);
    final prompt = find.bySemanticsIdentifier('call.permission.cancel');
    // 权限提示会屏蔽下层读屏节点，直接从组件树取得三个按钮的真实位置。
    final actions = ['open', 'accept', 'reject'].map(
      (action) => find.byWidgetPredicate(
        (widget) => widget is Semantics &&
            widget.properties.identifier == 'call.banner.$action',
      ),
    );

    // 横幅仍显示，但遮罩下方的三个入口都不能接收点击。
    expect(find.byType(IncomingBannerContent), findsOneWidget);
    expect(prompt.hitTestable(), findsOneWidget);
    for (final action in actions) {
      expect(action.hitTestable(), findsNothing);
      await tester.tapAt(tester.getCenter(action));
      await tester.pumpAndSettle();
      expect(router.getCurrentPageRoute(), CallPageType.banner);
      expect(prompt.hitTestable(), findsOneWidget);
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
      await _sendPredictiveBack(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(prompt.hitTestable(), findsOneWidget);
      expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
      await _sendPredictiveBack(tester, 'commitBackGesture');
    } else {
      expect(await tester.binding.handlePopRoute(), isTrue);
    }
    await tester.pumpAndSettle();

    // 只关闭权限提示，保留同一个来电和原聊天路由。
    expect(prompt, findsNothing);
    expect(chat.isCurrent, isTrue);
    expect(router.getCurrentPageRoute(), CallPageType.banner);
    for (final action in actions) {
      expect(action.hitTestable(), findsOneWidget);
    }
    await tester.tap(actions.first);
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.calling);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('来电横幅出现后原权限提示仍可打开设置', (tester) async {
    final (router, _, chat) = await _mountBackHost(tester);
    var opens = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('atomic_x/permission'),
      (method) async {
        if (method.method != 'openAppSettings') return 'granted';
        opens++;
        return true;
      },
    );
    await _receiveCallOverPermission(tester, router);
    await tester.tap(find.bySemanticsIdentifier('call.permission.confirm'));
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(find.bySemanticsIdentifier('call.permission.confirm'), findsNothing);
    expect(
      find.bySemanticsIdentifier('call.banner.open').hitTestable(),
      findsOneWidget,
    );
    expect(chat.isCurrent, isTrue);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('来电结束只移除横幅，原媒体权限提示仍可取消', (tester) async {
    final (router, _, chat) = await _mountBackHost(tester);
    await _receiveCallOverPermission(tester, router);
    router.closeAllPage();
    await tester.pumpAndSettle();
    expect(find.byType(IncomingBannerContent), findsNothing);
    final cancel = find.bySemanticsIdentifier('call.permission.cancel');
    expect(cancel.hitTestable(), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(cancel, findsNothing);
    expect(chat.isCurrent, isTrue);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('iOS 系统接听不受应用内权限提示遮挡', (tester) async {
    final (router, _, chat) = await _mountBackHost(tester);
    await _receiveCallOverPermission(tester, router);

    // 系统接听直接更新 SDK 状态，不经过被遮挡的横幅按钮。
    final self =
        CallStore.shared.state.selfInfo as ValueNotifier<CallParticipantInfo>;
    self.value = _Participant('self', status: CallParticipantStatus.accept);
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.calling);
    final minimize = find.bySemanticsIdentifier('call.minimize');
    expect(minimize.hitTestable(), findsOneWidget);
    final cancel = find.bySemanticsIdentifier('call.permission.cancel');
    expect(cancel.hitTestable(), findsNothing);
    await tester.tap(minimize);
    await tester.pumpAndSettle();
    expect(cancel.hitTestable(), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.floating);
    expect(chat.isCurrent, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('被全屏盖住的媒体权限提示保留在原业务页', (tester) async {
    final (router, _, _) = await _mountBackHost(tester);
    var dismissed = false;
    unawaited(
      router.showMediaPermissionAlert(PermissionType.camera).then((_) {
        dismissed = true;
      }),
    );
    await tester.pumpAndSettle();
    final permission = find.bySemanticsIdentifier('call.permission.cancel');
    expect(permission.hitTestable(), findsOneWidget);
    await _showBackTestCall(tester, router, 'call-over-permission', CallMediaType.audio);
    expect(permission.hitTestable(), findsNothing);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await tester.dragFrom(const Offset(5, 250), const Offset(650, 0));
    } else {
      expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
      await _sendPredictiveBack(tester, 'commitBackGesture');
    }
    await tester.pumpAndSettle();
    expect(router.getCurrentPageRoute(), CallPageType.floating);
    expect(dismissed, isFalse);

    // 缩小后宿主权限提示重新露出，下一次返回只关闭该提示并保留小窗。
    expect(permission.hitTestable(), findsOneWidget);
    if (defaultTargetPlatform == TargetPlatform.android) {
      expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
      await _sendPredictiveBack(tester, 'commitBackGesture');
    } else {
      expect(await tester.binding.handlePopRoute(), isTrue);
    }
    await tester.pumpAndSettle();
    expect(dismissed, isTrue);
    expect(router.getCurrentPageRoute(), CallPageType.floating);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  for (final useAppDialog in [true, false]) {
    testWidgets(
      '安卓选人页上方的${useAppDialog ? '公共弹窗' : '媒体权限提示'}单独返回',
      (tester) async {
        final (router, _, _) = await _mountBackHost(tester, dialogs: useAppDialog);
        await _showBackTestCall(tester, router, 'call-with-picker', CallMediaType.audio);
        final picker = MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('通话选人页')),
        );
        unawaited(router.callNavigator!.push(picker));
        await tester.pumpAndSettle();
        final Finder prompt;
        if (useAppDialog) {
          unawaited(AppDialog.showAlert(
            title: '选人上方的公共弹窗',
            cancelText: '取消',
            confirmText: '确定',
          ));
          prompt = find.text('选人上方的公共弹窗');
        } else {
          unawaited(router.showMediaPermissionAlert(PermissionType.camera));
          prompt = find.bySemanticsIdentifier('call.permission.cancel');
        }
        await tester.pumpAndSettle();
        expect(prompt.hitTestable(), findsOneWidget);

        expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
        await _sendPredictiveBack(tester, 'cancelBackGesture');
        await tester.pumpAndSettle();
        expect(prompt.hitTestable(), findsOneWidget);
        expect(picker.isActive, isTrue);

        expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
        await _sendPredictiveBack(tester, 'commitBackGesture');
        await tester.pumpAndSettle();
        expect(prompt, findsNothing);
        expect(picker.isCurrent, isTrue);

        // 单独返回选人页时才露出全屏通话，底层聊天无需退出。
        expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
        await _sendPredictiveBack(tester, 'commitBackGesture');
        await tester.pumpAndSettle();
        expect(picker.isActive, isFalse);
        expect(router.getCurrentPageRoute(), CallPageType.calling);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets('安卓公共弹窗消失后的旧手势不缩小通话或关闭新弹窗', (tester) async {
    final (router, _, _) = await _mountBackHost(tester, dialogs: true);
    await _showBackTestCall(tester, router, 'call-during-global-dialog', CallMediaType.audio);
    for (final replaceDialog in [false, true]) {
      unawaited(AppDialog.showAlert(
        title: '手势起始弹窗',
        cancelText: '取消',
        confirmText: '确定',
      ));
      await tester.pumpAndSettle();
      expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
      unawaited(AppDialog.dismiss());
      await tester.pumpAndSettle();
      if (replaceDialog) {
        unawaited(AppDialog.showAlert(
          title: '后来打开的弹窗',
          cancelText: '取消',
          confirmText: '确定',
        ));
        await tester.pumpAndSettle();
      }
      await _sendPredictiveBack(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(router.getCurrentPageRoute(), CallPageType.calling);
      if (replaceDialog) {
        expect(find.text('后来打开的弹窗').hitTestable(), findsOneWidget);
        unawaited(AppDialog.dismiss());
        await tester.pumpAndSettle();
      }
    }

    // 视频尚未获得场次和受邀者时，底层聊天也不得与公共弹窗同时返回。
    router.closeAllPage();
    await _showBackTestCall(tester, router, '', CallMediaType.video,
        hasInvitees: false);
    unawaited(AppDialog.showAlert(
      title: '暂不可缩小时的公共弹窗',
      cancelText: '取消',
      confirmText: '确定',
    ));
    await tester.pumpAndSettle();
    expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
    await _sendPredictiveBack(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('暂不可缩小时的公共弹窗'), findsNothing);
    expect(find.text('原聊天页', skipOffstage: false), findsOneWidget);
    expect(router.getCurrentPageRoute(), CallPageType.calling);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('安卓音频菜单重开后保留新菜单', (tester) async {
    final (router, _, _) = await _mountBackHost(tester);
    await _showBackTestCall(tester, router, 'call-with-reopened-menu', CallMediaType.audio);
    final speaker = find.bySemanticsIdentifier('call.speaker');
    final menu = find.bySemanticsIdentifier('call.audio.output.speaker');
    await tester.longPress(speaker);
    await tester.pumpAndSettle();
    expect(menu.hitTestable(), findsOneWidget);
    expect(await _sendPredictiveBack(tester, 'startBackGesture'), isTrue);
    await tester.tapAt(const Offset(300, 150));
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    await tester.longPress(speaker);
    await tester.pumpAndSettle();
    await _sendPredictiveBack(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(menu.hitTestable(), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('安卓拒绝悬浮权限保留全屏，换场后忽略旧授权结果', (tester) async {
    TUICallEngine.instance = _Engine();
    await AppServiceLocator.registerOrReplace(ActionGuard());
    // 前面的来电用例可能留下群快照，这里使用单聊状态验证权限。
    GlobalState.instance.clearGroupCall();
    final kit = TUICallKitImpl.instance;
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final originalCall = active.value;
    final originalSelf = self.value;
    final messenger = tester.binding.defaultBinaryMessenger;
    const permissions = MethodChannel('atomic_x/permission');
    Completer<Map<String, String>>? pendingRequest;
    var requests = 0;
    var overlayGranted = false;
    var deniedStatus = 'denied';
    messenger.setMockMethodCallHandler(permissions, (method) async {
      if (method.method == 'checkPermissionStatus') {
        final permission = (method.arguments as Map)['permission'];
        return permission != 'systemAlertWindow' || overlayGranted
            ? 'granted'
            : 'denied';
      }
      final requested = (method.arguments as Map)['permissions'] as List;
      if (requested.contains('systemAlertWindow')) {
        requests++;
        return pendingRequest?.future ?? {'systemAlertWindow': deniedStatus};
      }
      return {for (final item in requested) item: 'granted'};
    });
    await kit.enableFloatWindow(true);
    addTearDown(() {
      kit.pageRouter.closeAllPage();
      kit.enableFloatWindow(false);
      active.value = originalCall;
      self.value = originalSelf;
      messenger.setMockMethodCallHandler(permissions, null);
    });
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [Bootloader.instance],
      home: const Scaffold(body: Text('原聊天页')),
    ));

    // SDK 在旧权限回执之前结束原通话，并马上展示新通话。
    Future<void> show(String id) async {
      active.value = FakeCallInfo(
        callId: id,
        mediaType: CallMediaType.audio,
        inviteeIds: ['peer'],
      );
      self.value = FakeParticipant('self');
      kit.pageRouter.showCallingPage();
      await tester.pumpAndSettle();
    }

    await show('call-before-permission');
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
    expect(find.bySemanticsIdentifier('call.restore'), findsNothing);

    pendingRequest = Completer<Map<String, String>>();
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pump();
    expect(requests, 2);
    kit.pageRouter.closeAllPage();
    await show('call-after-permission');
    pendingRequest.complete({'systemAlertWindow': 'granted'});
    await tester.pumpAndSettle();
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
    expect(find.bySemanticsIdentifier('call.restore'), findsNothing);

    overlayGranted = true;
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(find.bySemanticsIdentifier('call.restore'), findsOneWidget);
    expect(find.text('原聊天页'), findsOneWidget);
    expect(active.value.callId, 'call-after-permission');

    // 系统要求手动开启时，指引在通话上方并能单独返回。
    await tester.tap(find.bySemanticsIdentifier('call.restore'));
    await tester.pumpAndSettle();
    overlayGranted = false;
    pendingRequest = null;
    deniedStatus = 'permanentlyDenied';
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    final permissionPrompt = find.bySemanticsIdentifier('app.permission.cancel');
    expect(permissionPrompt.hitTestable(), findsOneWidget);
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(permissionPrompt, findsNothing);
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);

    // 系统指引等待操作时换场，销毁旧导航栈后新场仍能独立缩小。
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(permissionPrompt.hitTestable(), findsOneWidget);
    kit.pageRouter.closeAllPage();
    overlayGranted = true;
    await show('call-after-permission-prompt');
    expect(permissionPrompt, findsNothing);
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.bySemanticsIdentifier('call.restore'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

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
    final host = Bootloader.instance.navigator!;
    final hostPage = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('原聊天页')),
    );
    unawaited(host.push(hostPage));
    await tester.pumpAndSettle();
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

    // 当前通话的弹窗先返回，全屏仍沿用同一个结果场次。
    final navigator = kit.pageRouter.callNavigator!;
    unawaited(showDialog<void>(
      context: navigator.context,
      useRootNavigator: false,
      builder: (_) => const AlertDialog(content: Text('通话弹窗')),
    ));
    await tester.pumpAndSettle();
    expect(await AppLifecycle.instance.didPopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('通话弹窗'), findsNothing);
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);

    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await tester.dragFrom(const Offset(5, 250), const Offset(650, 0));
    } else {
      // 系统预测性返回取消时保留全屏，再提交时只缩小通话。
      final back = PredictiveBackEvent.fromMap({
        'touchOffset': [5.0, 250.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      final lifecycle = AppLifecycle.instance;
      expect(host.canPop(), isTrue);
      expect(hostPage.popDisposition, RoutePopDisposition.doNotPop);
      expect(lifecycle.handleStartBackGesture(back), isTrue);
      lifecycle.handleCancelBackGesture();
      await tester.pump();
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
      expect(lifecycle.handleStartBackGesture(back), isTrue);
      lifecycle.handleCommitBackGesture();
    }
    await tester.pumpAndSettle();
    expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.floating);
    expect(find.text('原聊天页'), findsOneWidget);
    expect(find.text('首页'), findsNothing);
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

      // 挂断底色来自完整图片，主题切换时没有额外的圆底覆盖原素材。
      await pumpApp(ThemeMode.dark);
      final rejectButton = tester.widget<Material>(find.descendant(
          of: find.bySemanticsIdentifier('call.banner.reject'),
          matching: find.byType(Material)));
      expect(rejectButton.color, Colors.transparent);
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
        expect(find.text('正在接入...'), findsOneWidget);
        expect(find.bySemanticsIdentifier('call.accept'), findsNothing);
        expect(find.bySemanticsIdentifier('call.end'), findsOneWidget);
        self.value = _Participant('self', status: CallParticipantStatus.accept);
        await tester.pump();
        expect(GlobalState.instance.systemConnectingCallId.value, isNull);
        expect(find.text('正在接入...'), findsNothing);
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
      // 单聊采集和群语音出音都要等同场系统音频激活，群视频及拒接无需等待。
      final waitsForAudio = accept && (!group || !video);
      messenger.setMockMethodCallHandler(callChannel, (call) async {
        if (call.method != 'waitForVoIPAudio') return null;
        audioRequests.add(call.arguments);
        return systemAudio.future;
      });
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
        CallManager.instance.invalidateDevicePreparation();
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
      expect(audioRequests, [if (waitsForAudio) 'background-call']);
      if (waitsForAudio) {
        // 激活前已提交接听信令，群语音仍遵守入会时关闭采集的会控策略。
        expect(engine.operations, [
          if (group) ...['closeMicrophone', 'closeCamera'],
          'accept',
        ]);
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

/// 呼叫与横幅展示会触发统计，隔离桌面测试环境没有的原生聊天动态库。
void _mockOutgoingMetrics() {
  final original = TencentImSDKPlugin.v2TIMManager;
  TencentImSDKPlugin.v2TIMManager = _IMMetrics();
  addTearDown(() => TencentImSDKPlugin.v2TIMManager = original);
}

/// 搭建可返回的宿主聊天页，复用真实通话路由及测试 SDK。
Future<(CallPageRouter, NavigatorState, MaterialPageRoute<void>)> _mountBackHost(
  WidgetTester tester, {
  bool dialogs = false,
}) async {
  TUICallEngine.instance = _Engine();
  await AppServiceLocator.registerOrReplace(ActionGuard());
  GlobalState.instance.clearGroupCall();
  final kit = TUICallKitImpl.instance;
  final state = CallStore.shared.state;
  final active = state.activeCall as ValueNotifier<CallInfo>;
  final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
  final originalCall = active.value;
  final originalSelf = self.value;
  final messenger = tester.binding.defaultBinaryMessenger;
  const permissions = MethodChannel('atomic_x/permission');
  messenger.setMockMethodCallHandler(permissions, (_) async => 'granted');
  await kit.enableFloatWindow(true);
  addTearDown(() {
    kit.pageRouter.closeAllPage();
    kit.enableFloatWindow(false);
    active.value = originalCall;
    self.value = originalSelf;
    messenger.setMockMethodCallHandler(permissions, null);
  });
  await tester.pumpWidget(MaterialApp(
    navigatorObservers: [Bootloader.instance, if (dialogs) AppDialog.observer],
    builder: dialogs ? AppDialog.init() : null,
    home: const Scaffold(body: Text('首页')),
  ));
  final host = Bootloader.instance.navigator!;
  final chat = MaterialPageRoute<void>(
    builder: (_) => const Scaffold(body: Text('原聊天页')),
  );
  unawaited(host.push(chat));
  await tester.pumpAndSettle();
  return (kit.pageRouter, host, chat);
}

/// 先在聊天页展示摄像头权限提示，再通过真实来电回调展示语音横幅。
Future<void> _receiveCallOverPermission(
  WidgetTester tester,
  CallPageRouter router,
) async {
  final im = TencentImSDKPlugin.v2TIMManager;
  TencentImSDKPlugin.v2TIMManager = _IMMetrics();
  addTearDown(() => TencentImSDKPlugin.v2TIMManager = im);
  unawaited(router.showMediaPermissionAlert(PermissionType.camera));
  await tester.pumpAndSettle();
  final kit = TUICallKitImpl.instance;
  kit.enableIncomingBanner(true);
  addTearDown(() => kit.enableIncomingBanner(false));
  final state = CallStore.shared.state;
  const id = 'incoming-over-permission';
  (state.activeCall as ValueNotifier<CallInfo>).value = _Call('', id: id);
  (state.selfInfo as ValueNotifier<CallParticipantInfo>).value = _Participant('self');
  kit.callEventListener.onCallReceived!(id, CallMediaType.audio, '');
  await tester.pumpAndSettle();
  expect(router.getCurrentPageRoute(), CallPageType.banner);
}

/// 通过 SDK 状态展示指定单聊，允许视频等待页尚未取得场次标识。
Future<void> _showBackTestCall(
  WidgetTester tester,
  CallPageRouter router,
  String id,
  CallMediaType media, {
  bool hasInvitees = true,
}) async {
  final state = CallStore.shared.state;
  (state.activeCall as ValueNotifier<CallInfo>).value = _Call(
    '',
    id: id,
    video: media == CallMediaType.video,
    outgoing: true,
    hasInvitees: hasInvitees,
  );
  (state.selfInfo as ValueNotifier<CallParticipantInfo>).value =
      FakeParticipant('self');
  router.showCallingPage();
  await tester.pumpAndSettle();
}

/// 发送 Android 系统消息，覆盖 Flutter 对宿主和通话观察器的实际分发。
Future<Object?> _sendPredictiveBack(WidgetTester tester, String method) async {
  final channel = SystemChannels.backGesture;
  final reply = Completer<ByteData?>();
  final event = method == 'startBackGesture'
      ? {'touchOffset': [5.0, 250.0], 'swipeEdge': 0, 'progress': 0.0}
      : null;
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(MethodCall(method, event)),
    reply.complete,
  );
  final data = await reply.future;
  return data == null ? null : channel.codec.decodeEnvelope(data);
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
  Future<TUIActionCallback> hangup() async {
    operations.add('hangup');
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
