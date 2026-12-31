import 'dart:async';
import 'dart:convert';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart';
import 'package:rtc_room_engine_impl/bindings/tui_call_engine_native.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_calls_uikit/src/bridge/bootloader/bootloader.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/feature/calling_bell_feature.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/manager/group_call_result_tracker.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_calls_uikit/src/view/callview/call_view.dart';
import 'package:tencent_calls_uikit/src/view/component/incoming_banner/incoming_banner_widget.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimSDKListener.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimGroupListener.dart';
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
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('主叫尚无通话标识时取消，信令报错也立即空闲且不重复提交', (tester) async {
    await AppServiceLocator.registerOrReplace(ActionGuard());
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger = tester.binding.defaultBinaryMessenger;
    final muted = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setRemoteCallMuted') muted.add(call.arguments as bool);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final (kit, engine, _) = await _startCallee(
      CallMediaType.audio,
      status: CallParticipantStatus.waiting,
    );
    final state = CallStore.shared.state;
    final active = state.activeCall as ValueNotifier<CallInfo>;
    active.value = _IncomingCall(CallMediaType.audio, outgoing: true);
    final messages = StreamController<String>(sync: true);
    final native = CallEngineNative.forTesting(messages.stream);
    final observer = _MultiDeviceCallEngine.storeObserver!;
    await native.addObserver(observer);
    addTearDown(() async {
      await native.removeObserver(observer);
      await messages.close();
    });
    engine.hangupReply = Future.value(
      TUIActionCallback(code: TUIError.errFailed, message: null),
    );
    // 旧的加入结果晚于本人离场时应直接释放本次请求，不能保留忙线提示的等待期。
    var released = false;
    final joining = kit.join('other-call').then((_) => released = true);
    final leaving = CallManager.instance.hangup();
    expect(muted, [true]);
    expect(active.value.mediaType, isNull);
    expect(state.selfInfo.value.status, CallParticipantStatus.none);
    expect(await leaving, isTrue);
    await tester.idle();
    expect(released, isTrue);
    await joining;
    await tester.pump(const Duration(seconds: 15));
    expect(await CallManager.instance.hangup(), isTrue);
    expect(engine.operations.where((op) => op == 'hangup'), hasLength(1));
    await kit.logoutCallOnly();
  });

  for (final media in CallMediaType.values) {
    testWidgets('挂断无回包即撤页并释放通话状态，迟到成功不影响下一通（$media）',
        (tester) async {
      await AppServiceLocator.registerOrReplace(ActionGuard());
      const channel = MethodChannel('tencent_calls_uikit');
      final messenger = tester.binding.defaultBinaryMessenger;
      final muted = <bool>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setRemoteCallMuted') muted.add(call.arguments as bool);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final restored = <String>[];
      // 真实的前台生命周期与铃声流程，只替换桌面测试无法调用的播放器和端口注册。
      final lifecycle = AppLifecycle.instance;
      final previous = lifecycle.currentState.value;
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      final bell = CallingBellFeature.instance;
      final load = bell.loadAudioEffects;
      final effects = FakeIncomingEffects();
      SharedPreferences.setMockInitialValues({'key_ring_path': '/fixture/incoming.mp3'});
      bell.loadAudioEffects = () async => effects;
      addTearDown(() {
        bell.loadAudioEffects = load;
        if (previous != null) lifecycle.didChangeAppLifecycleState(previous);
      });
      final (kit, engine, _) = await _startCallee(media, onRestore: restored.add);
      addTearDown(kit.logoutCallOnly);
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      final reply = Completer<TUIActionCallback>();
      engine.hangupReply = reply.future;

      // 测试进程没有原生房间和通话计时器，跳过离房步骤，复用 Store 相同的通知和重置逻辑。
      final messages = StreamController<String>(sync: true);
      final native = CallEngineNative.forTesting(messages.stream);
      final store = _MultiDeviceCallEngine.storeObserver!;
      final observer = TUICallObserver(
        onCallReceived: (id, _, _, _, info) {
          // 按照通话 Store 的顺序先写入邀请与等待状态，再通知页面。
          active.value = _IncomingCall(media, id: id);
          self.value = _Callee(CallParticipantStatus.waiting);
          kit.callEventListener.onCallReceived!(id, media, info.userData);
        },
        onCallNotConnected: store.onCallNotConnected,
        onCallEnd: (id, type, reason, user, seconds, info) =>
            store.onCallNotConnected!(id, type, reason, user, info),
      );
      await native.addObserver(observer);
      addTearDown(() async {
        await native.removeObserver(observer);
        await messages.close();
      });
      await tester.pumpWidget(MaterialApp(
        navigatorObservers: [Bootloader.instance],
        home: const Scaffold(body: Text('聊天')),
      ));
      kit.pageRouter.showCallingPage();
      expect(kit.pageRouter.getCurrentPageRoute(), isNot(CallPageType.none));
      await tester.idle();
      restored.clear();
      muted.clear();
      final leaving = CallManager.instance.hangup();
      expect(active.value.mediaType, isNull);
      expect(self.value.status, CallParticipantStatus.none);
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.none);
      expect(engine.operations, containsAll(['hangup', 'closeMicrophone', 'closeCamera']));
      expect(await leaving, isTrue);
      expect(await CallManager.instance.hangup(), isTrue);
      expect(engine.operations.where((op) => op == 'hangup'), hasLength(1));
      expect(muted, [true]);
      await tester.pump();
      // 不切换前后台，也不等待挂断信令，原生停播回执即触发恢复。
      expect(restored, ['callee']);
      expect(find.byType(CallView), findsNothing);

      // 原生端口恢复要求挂断后登录和通话 Store 仍属于同一用户。
      final login = LoginStore.shared.loginState;
      expect(login.loginStatus, LoginStatus.logined);
      expect(login.loginUserInfo?.userID, restored.single);
      expect(self.value.id, restored.single);
      final banner = GlobalState.instance.enableIncomingBanner;
      kit.enableIncomingBanner(true);
      addTearDown(() => kit.enableIncomingBanner(banner));
      final type = media == CallMediaType.audio ? 1 : 2;
      // 同一主叫连续回拨，上一通被取消后新邀请仍应独立展示。
      for (final id in ['redial-1', 'redial-2']) {
        messages.add(jsonEncode({
          'callback': 'onCallReceived',
          'data': ['caller', ['callee'], '', type, '', 0, 'room', id, 2],
        }));
        await tester.pump();
        expect(active.value.callId, id);
        expect(bell.isVibrating, isTrue);
        expect(find.byType(IncomingBannerContent), findsOneWidget);
        messages.add(jsonEncode({
          'callback': 'onCallNotConnected',
          'data': ['caller', id, 0, 'room', type, 2, 2, ''],
        }));
        await tester.pump();
        expect(find.byType(IncomingBannerContent), findsNothing);
        expect(bell.isVibrating, isFalse);
      }
      expect(effects.actions, ['播放', '停止', '播放', '停止']);

      // 引擎复用时恢复声音，旧信令的成功不能清掉更新后的场次。
      active.value = _OutgoingGroupCall('next', '', ['peer'], mediaType: media);
      self.value = _Callee(CallParticipantStatus.accept);
      expect(muted, [true, false]);
      reply.complete(TUIActionCallback(code: TUIError.success, message: null));
      // 清空回包微任务即可验证状态，桌面测试进程无法挂载移动端视频纹理。
      await tester.idle();
      expect(active.value.callId, 'next');
      expect(self.value.status, CallParticipantStatus.accept);
      expect(restored, ['callee', 'callee']);
    }, variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }));
  }

  testWidgets('登录完成和前后台切换时仅为当前账号恢复端口，注销后不再恢复', (tester) async {
    final lifecycle = AppLifecycle.instance;
    final previous = lifecycle.currentState.value;
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    addTearDown(() {
      if (previous != null) lifecycle.didChangeAppLifecycleState(previous);
    });
    final restored = <String>[];
    final (kit, engine, _) = await _startCallee(
      CallMediaType.audio,
      status: CallParticipantStatus.none,
      onRestore: restored.add,
    );
    expect(restored, ['callee']);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(restored, ['callee', 'callee', 'callee']);

    // IM 与通话账号短暂不一致时，生命周期事件和播放回执都不能重提端口。
    final self = CallStore.shared.state.selfInfo as ValueNotifier<CallParticipantInfo>;
    final original = self.value;
    try {
      self.value = FakeParticipant('other', status: CallParticipantStatus.none);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      TUICallKitPlatform.instance.onRemotePlaybackChanged!();
      expect(restored, hasLength(3));
      expect(engine.operations, isNot(contains('addObserver')));
    } finally {
      // 还原同一账号后再退出，确保后续断言验证的是解绑，而非账号不符。
      self.value = original;
      await kit.logoutCallOnly();
    }
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(restored, hasLength(3));
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  }));

  for (final account in ['callee', 'other']) {
    testWidgets(
      '重新登录（$account）后丢弃旧会话的停播回执',
      (tester) async {
        const channel = MethodChannel('tencent_calls_uikit');
        final messenger = tester.binding.defaultBinaryMessenger;
        final pending = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'setRemoteCallMuted' && call.arguments == true) {
            await pending.future;
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final restored = <String>[];
        final (kit, _, _) = await _startCallee(
          CallMediaType.audio,
          status: CallParticipantStatus.waiting,
          onRestore: restored.add,
        );
        TUICallKitPlatform.instance.setRemoteCallMuted(true);
        await kit.logoutCallOnly();
        expect(
          TUICallKitPlatform.instance.onRemotePlaybackChanged,
          isNull,
        );
        if (account != 'callee') {
          await LoginStore.shared.logout();
          await LoginStore.shared.login(
            sdkAppID: 1,
            userID: account,
            userSig: 'fixture-signature',
          );
        }
        await kit.loginCallOnly(1, account, 'fixture-signature');
        restored.clear();
        pending.complete();
        await tester.idle();
        expect(restored, isEmpty);

        TUICallKitPlatform.instance.setRemoteCallMuted(false);
        await tester.idle();
        expect(restored, [account]);
        await kit.logoutCallOnly();
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  for (final media in CallMediaType.values) {
    testWidgets(
      '安卓群通话离场后迟到进房不恢复头像，真实重入恢复一次（$media）',
      (tester) async {
        final (kit, engine, im) = await _startCallee(media);
        final attributes = FakeCallGroupAttributes()..code = 1;
        final state = CallStore.shared.state;
        final active = state.activeCall as ValueNotifier<CallInfo>;
        final people =
            state.allParticipants as ValueNotifier<List<CallParticipantInfo>>;
        active.value = _OutgoingGroupCall(
          'call',
          'group',
          ['callee', 'other', 'ringing'],
          inviter: 'caller',
          mediaType: media,
        );
        final observer = engine.lastObserver!;
        final session = GlobalState.instance.groupCallSession;
        GroupCallMember member(String id) =>
            session.value!.members.singleWhere((m) => m.id == id);
        Map<String, String> snapshot(
          int time,
          List<String> ids, {
          String call = 'call',
          String group = 'group',
        }) => {
          'inner_attr_kit_info': jsonEncode({
            'business_type': 'callkit',
            'group_id': group,
            'call_id': call,
            'time': time,
            'user_list': ids.map((id) => {'userid': id}).toList(),
          }),
        };
        void roster(
          int time,
          List<String> ids, {
          String call = 'call',
          String group = 'group',
        }) {
          im.groupListener?.onGroupAttributeChanged(
            group,
            snapshot(time, ids, call: call, group: group),
          );
        }

        // 真机先确认三人在场，主叫离开后名单减至两人，随后又迟到一个媒体进房。
        const three = ['callee', 'other', 'caller'];
        const two = ['callee', 'other'];
        observer.onUserJoin!('caller');
        observer.onUserJoin!('other');
        roster(1, three);
        observer.onUserLeave!('caller');
        roster(2, two);
        observer.onUserJoin!('caller');
        people.value = [
          for (final id in three)
            FakeParticipant(id, status: CallParticipantStatus.accept),
        ];
        await tester.pump();
        final afterLateJoin = member('caller').status;
        final afterLateIds = session.joinedIdsFromSdkEvents('call');
        final controlIds = session.controlMemberIds('call', three);
        final waiting = member('ringing').status;

        // 上一轮名单、其他群或场次、缺少本人和损坏的属性都不能恢复离场成员。
        roster(1, three);
        roster(3, three, group: 'another');
        roster(3, three, call: 'next');
        roster(3, ['other', 'caller']);
        im.groupListener?.onGroupAttributeChanged('group', {
          'inner_attr_kit_info': '{',
        });
        final afterStale = member('caller').status;

        // 真实重入可先收到媒体事件，再收到同场名单。重复的加入不改变顺序。
        roster(4, three);
        final restored = member('caller');
        observer.onUserJoin!('caller');
        final order = member('caller').joinOrder;
        // 缺少引擎离场通知时，名单减少也必须收回旧头像。
        roster(5, two);
        final removed = member('caller').status;
        observer.onUserInviting!('caller');
        final reinvited = member('caller').status;
        roster(6, three);
        final beforeJoin = member('caller').status;
        observer.onUserJoin!('caller');
        final rejoined = member('caller').status;

        // 同秒连续退入且未收到新的推送时，可通过回查恢复。迟到的回查不能覆盖新推送。
        attributes
          ..code = 0
          ..attributes = snapshot(6, three);
        roster(6, two);
        observer.onUserJoin!('caller');
        await tester.pump();
        final recovered = member('caller').status;
        roster(6, two);
        observer.onUserJoin!('caller');
        roster(6, two);
        await tester.pump();
        final afterLateQuery = member('caller').status;
        people.value = [];
        await kit.logoutCallOnly();

        expect(afterLateJoin, GroupCallMemberStatus.left);
        expect(attributes.queries, hasLength(3));
        expect(attributes.queries.first.$2, ['inner_attr_kit_info']);
        expect(afterLateIds, isNot(contains('caller')));
        expect(controlIds, two.toSet());
        expect(waiting, GroupCallMemberStatus.waiting);
        expect(afterStale, GroupCallMemberStatus.left);
        expect(restored.status, GroupCallMemberStatus.joined);
        expect(order, restored.joinOrder);
        expect(removed, GroupCallMemberStatus.left);
        expect(reinvited, GroupCallMemberStatus.waiting);
        expect(beforeJoin, GroupCallMemberStatus.waiting);
        expect(rejoined, GroupCallMemberStatus.joined);
        expect(recovered, GroupCallMemberStatus.joined);
        expect(afterLateQuery, GroupCallMemberStatus.left);
        expect(session.hasPendingRejoin, isFalse);
        expect(im.groupListener, isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  for (final outgoing in [true, false]) {
    testWidgets('群通话冷启动恢复${outgoing ? "主叫" : "被叫"}实际参会记录', (tester) async {
      final (kit, _, _) = await _startCallee(
        CallMediaType.audio,
        status: CallParticipantStatus.waiting,
      );
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      active.value = _OutgoingGroupCall('pending', 'group', ['peer']);
      active.value = outgoing
          ? _OutgoingGroupCall('joined', 'group', ['peer'])
          : _IncomingCall(CallMediaType.video, group: 'group');
      self.value = _Callee(CallParticipantStatus.accept);
      await tester.pump();

      // 不发结束回调，清空引擎快照并从存储重新加载，模拟进程重建后没有聊天历史。
      self.value = _Callee(CallParticipantStatus.none);
      await (await SharedPreferences.getInstance()).reload();
      final restarted = TUICallKitImpl();
      await restarted.loginCallOnly(1, 'callee', 'fixture-signature');
      await tester.pump();
      final restored = restarted.callMessageDeviceState.value;
      await restarted.logoutCallOnly();
      await kit.logoutCallOnly();
      await tester.pump(const Duration(milliseconds: 100));
      expect(restored.joinedGroupCalls, {
        (outgoing ? 'joined' : 'incoming-call'): (groupId: 'group', accountId: 'callee'),
      });
      expect(restored.localGroupBanner, isNull);
      expect(restored.connectedCallId, isNull);
      expect(restored.invitedAccounts, isEmpty);
    }, variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }));
  }

  for (final media in CallMediaType.values) {
    testWidgets('通话常亮跟随前台场次，接通不重复申请，退后台和结束后恢复（$media）', (tester) async {
      final lifecycle = AppLifecycle.instance;
      final previous = lifecycle.currentState.value;
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('tencent_calls_uikit');
      final requests = <bool>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setCallScreenOn') {
          requests.add(call.arguments as bool);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        if (previous != null) lifecycle.didChangeAppLifecycleState(previous);
      });

      // 后台来电不点亮宿主窗口，前台等待和接听共用一次申请。
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      final (kit, _, _) = await _startCallee(
        media,
        status: CallParticipantStatus.waiting,
      );
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      expect(requests, isEmpty);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(requests, [true]);
      self.value = _Callee(CallParticipantStatus.accept);
      await tester.pump();
      expect(requests, [true]);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await CallStore.shared.hangup();
      self.value = _Callee(CallParticipantStatus.none);
      expect(requests, [true, false, true, false]);

      // 重拨时还没有场次标识，补齐多人资料不应重复申请，退出账号立即释放。
      active.value = _IncomingCall(media, outgoing: true);
      self.value = _Callee(CallParticipantStatus.waiting);
      expect(requests.last, isTrue);
      active.value =
          _OutgoingGroupCall('next', 'group', ['a', 'b'], mediaType: media);
      self.value = _Callee(CallParticipantStatus.accept);
      await tester.pump();
      expect(requests, [true, false, true, false, true]);
      await kit.logoutCallOnly();
      expect(requests, [true, false, true, false, true, false]);
      // 让 Android 主叫的音频路由探测收到退出状态，迟到的设备回调不能再申请常亮。
      await tester.pump(const Duration(milliseconds: 100));
      expect(requests.last, isFalse);
    }, variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }));
  }

  testWidgets('单聊主叫和被叫从 SDK 等待状态发布振铃，接通保留气泡，切号清除', (tester) async {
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
    expect(
      kit.callMessageDeviceState.value.directPreviewFor('caller')?.call,
      ringing,
    );
    active.value = _IncomingCall(CallMediaType.audio, outgoing: true);
    self.value = _Callee(CallParticipantStatus.waiting);
    await tester.pump();
    expect(kit.callMessageDeviceState.value.directRinging?.isCaller, isTrue);
    expect(kit.callMessageDeviceState.value.directRinging?.callId, isEmpty);
    // 主叫本人状态先于场次标识，接听后仍需保留原来的媒体和方向。
    self.value = _Callee(CallParticipantStatus.accept);
    final outgoing = kit.callMessageDeviceState.value.directPreviewFor('caller');
    expect(outgoing?.connectedHere, isTrue);
    expect(outgoing?.call.isCaller, isTrue);
    expect(outgoing?.call.isVideo, isFalse);

    await kit.logoutCallOnly();
    expect(kit.callMessageDeviceState.value.directRinging, isNull);
    expect(kit.callMessageDeviceState.value.directPreviewFor(), isNull);
    // 等本次主叫的音频路由探测超时，确认退出后迟到的回读不会恢复振铃。
    await tester.pump(const Duration(milliseconds: 100));
    expect(CallingBellFeature.instance.isPlaying, isFalse);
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

  for (final (media, order) in [
    for (final type in CallMediaType.values)
      for (final timing in ['仅本机接通', '异端接听先到', '异端接听后到']) (type, timing),
  ]) {
    testWidgets(
      '前台群来电接通后立即展开并保留本机气泡（$media，$order）',
      (tester) async {
        final lifecycle = AppLifecycle.instance;
        final previous = lifecycle.currentState.value;
        lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
        final (kit, engine, _) =
            await _startCallee(media, status: CallParticipantStatus.waiting);
        final mediaCode = media == CallMediaType.audio ? 1 : 2;
        const id = 'incoming-call';
        const attempt = '0123456789abcdef0123456789abcdef';
        final state = CallStore.shared.state;
        final active = state.activeCall as ValueNotifier<CallInfo>;
        final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
        final banner = GlobalState.instance.enableIncomingBanner;
        kit.enableIncomingBanner(true);
        kit.setGroupCallTitle('group', '测试群');
        active.value = _IncomingCall(media, group: 'group');
        await tester.pumpWidget(MaterialApp(
          navigatorObservers: [Bootloader.instance],
          home: const Scaffold(body: Text('群聊')),
        ));

        // 桌面测试不创建原生房间。接通写入本人状态，结束沿用真实 Store 的通知和清场。
        final messages = StreamController<String>(sync: true);
        late String request;
        final native = CallEngineNative.forTesting(
          messages.stream,
          submitSignal: (action, token) => request = token,
        );
        final page = engine.lastObserver!;
        final store = _MultiDeviceCallEngine.storeObserver!;
        final observer = TUICallObserver(
          onCallReceived: (callId, _, _, _, info) => kit.callEventListener
              .onCallReceived!(callId, media, info.userData),
          onCallBegin: (_, _, _) => self.value = _Callee(CallParticipantStatus.accept),
          onCallNotConnected: store.onCallNotConnected,
          onCallEnd: (callId, type, reason, user, _, info) =>
              store.onCallNotConnected!(callId, type, reason, user, info),
        );
        await native.addObserver(observer);
        await native.addObserver(page);
        addTearDown(() async {
          await native.removeObserver(observer);
          await native.removeObserver(page);
          await messages.close();
          kit.enableIncomingBanner(banner);
          if (previous != null) lifecycle.didChangeAppLifecycleState(previous);
        });
        void send(String name, List<Object> data) =>
            messages.add(jsonEncode({'callback': name, 'data': data}));
        void otherDevice() => send('onCallNotConnected', [
          'callee', id, 0, 'test-room', mediaCode, 2, 7, 'group',
        ]);

        // 同账号桌面在线，手机已提交接听。原生动作回执晚于接通，页面必须先交给本机。
        send('onCallReceived', [
          'caller', ['callee'], 'group', mediaCode, '{"oaCallAttemptId":"$attempt"}',
          0, 'test-room', id, 2,
        ]);
        await tester.pump();
        expect(find.byType(IncomingBannerContent), findsOneWidget);
        final answer = native.accept();
        if (order == '异端接听先到') otherDevice();
        send('onCallBegin', [0, 'test-room', mediaCode, 2, id, 'group']);
        if (order == '异端接听后到') otherDevice();
        // 群语音也会预挂原生视频纹理，桌面测试在下一帧前核对真实路由与气泡状态。
        final route = kit.pageRouter.getCurrentPageRoute();
        final device = kit.callMessageDeviceState.value;
        final accepted = kit.acceptedCallAttempt.value;
        messages.add(jsonEncode({
          'callback': 'action_callback', 'user_data': request, 'code': 0, 'message': '',
        }));
        await tester.idle();
        final result = await answer;
        expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
        expect(kit.callMessageDeviceState.value.remoteAcceptance, isNull);

        // 真实挂断仍须释放页面和本机接听状态，再检查回执到达前采集的快照。
        send('onCallEnd', [0, 'test-room', mediaCode, 2, id, 5, 1, 'caller', 'group']);
        expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.none);
        expect(kit.callMessageDeviceState.value.connectedCallId, isNull);
        await kit.logoutCallOnly();
        await tester.pumpWidget(const SizedBox.shrink());
        // 等待 iOS 横幅切换全屏的原有动画结束。
        await tester.pump(const Duration(milliseconds: 300));
        expect(route, CallPageType.calling);
        expect(device.connectedCallId, id);
        expect(device.localGroupBanner?.joined, isTrue);
        expect(device.remoteAcceptance, isNull);
        expect(device.acceptedElsewhereAttempts, isEmpty);
        expect(device.connectedAttempt, attempt);
        expect(accepted, attempt);
        expect(result.code, TUIError.success);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}),
    );
  }

  for (final scenario in ['失效后重邀', '名单恢复', '旧查询遇到新轮次', '接听先到', '拒接失败后复核']) {
    testWidgets('安卓群来电漏收结束通知：$scenario', (tester) async {
      await AppServiceLocator.registerOrReplace(ActionGuard());
      final lifecycle = AppLifecycle.instance;
      final oldState = lifecycle.currentState.value;
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      const media = CallMediaType.audio;
      const id = 'incoming-call';
      const attempt = '0123456789abcdef0123456789abcdef';
      final (kit, engine, im) =
          await _startCallee(media, status: CallParticipantStatus.waiting);
      final banner = GlobalState.instance.enableIncomingBanner;
      kit.enableIncomingBanner(true);
      kit.setGroupCallTitle('group', '测试群');
      final reports = <GroupCallResultReport>[];
      kit.setGroupCallResultHandler((report) async => reports.add(report));
      final state = CallStore.shared.state;
      final active = state.activeCall as ValueNotifier<CallInfo>;
      final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
      final attributes = FakeCallGroupAttributes();
      Map<String, String> roster(List<String> ids, {String call = id}) => {
        'inner_attr_kit_info': jsonEncode({
          'business_type': 'callkit',
          'group_id': 'group',
          'call_id': call,
          'user_list': [for (final user in ids) {'userid': user}],
        }),
      };
      attributes.attributes = roster(['caller']);

      // 从引擎回调入口送入真实群邀请，结束复用共享 Store 的重置与监听分发。
      final messages = StreamController<String>(sync: true);
      final native = CallEngineNative.forTesting(messages.stream);
      final observer = TUICallObserver(
        onCallReceived: (callId, _, _, _, info) {
          active.value = _IncomingCall(media, group: 'group');
          self.value = _Callee(CallParticipantStatus.waiting);
          kit.callEventListener.onCallReceived!(callId, media, info.userData);
        },
        onCallBegin: (_, _, _) => self.value = _Callee(CallParticipantStatus.accept),
        onCallNotConnected: _MultiDeviceCallEngine.storeObserver!.onCallNotConnected,
      );
      await native.addObserver(observer);
      addTearDown(() async {
        await native.removeObserver(observer);
        await messages.close();
        kit.setGroupCallResultHandler(null);
        await kit.logoutCallOnly();
        kit.enableIncomingBanner(banner);
        if (oldState != null) lifecycle.didChangeAppLifecycleState(oldState);
      });
      await tester.pumpWidget(MaterialApp(
        navigatorObservers: [Bootloader.instance],
        home: const Scaffold(body: Text('群聊')),
      ));
      void send(String name, List<Object> data) =>
          messages.add(jsonEncode({'callback': name, 'data': data}));
      void invite([String? batch]) => send('onCallReceived', [
        'caller', ['callee'], 'group', 1,
        jsonEncode({'oaCallAttemptId': attempt, 'oaGroupInviteAttempt': ?batch}),
        0, 'room', id, 2,
      ]);
      invite();
      await tester.pump();
      expect(find.byType(IncomingBannerContent), findsOneWidget);
      await tester.pump(const Duration(seconds: 44));
      expect(attributes.queries, isEmpty);
      if (scenario == '拒接失败后复核') attributes.code = 1;
      await tester.pump(const Duration(seconds: 1));
      expect(self.value.status, CallParticipantStatus.waiting);
      switch (scenario) {
        case '名单恢复':
          attributes.attributes = roster(['caller', 'callee']);
          im.groupListener!.onGroupAttributeChanged('group', attributes.attributes);
        case '旧查询遇到新轮次':
          invite('new-batch');
        case '接听先到':
          send('onCallBegin', [0, 'room', 1, 2, id, 'group']);
          // 桌面回放保留真实 Store 接通过程，但不创建移动端视频纹理。
          kit.pageRouter.closeAllPage();
        case '拒接失败后复核':
          attributes.code = 0;
          engine.hangupReply = Future.value(
            TUIActionCallback(code: TUIError.errFailed, message: null),
          );
          expect(await CallManager.instance.reject(), isFalse);
      }
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));
      if (scenario == '接听先到') {
        expect(self.value.status, CallParticipantStatus.accept);
        expect(reports, isEmpty);
        return;
      }
      if (scenario == '名单恢复' || scenario == '旧查询遇到新轮次') {
        expect(self.value.status, CallParticipantStatus.waiting);
        expect(reports, isEmpty);
        expect(find.byType(IncomingBannerContent), findsOneWidget);
        // 保留邀请后让真实取消事件收尾，确认不会留下延迟查询。
        send('onCallNotConnected', ['caller', id, 0, 'room', 1, 2, 6, 'group']);
        expect(reports.single.outcome, GroupCallResultOutcome.cancelled);
        return;
      }
      expect(self.value.status, CallParticipantStatus.none);
      expect(active.value.mediaType, isNull);
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.none);
      expect(engine.operations, isNot(contains('hangup')));
      expect(reports.single.outcome, GroupCallResultOutcome.unanswered);
      expect(reports.single.attemptId, attempt);
      expect(reports.single.reporterId, 'callee');
      // 迟到终态不能重复发布，旧客户端可用相同场次和请求标识再次邀请。
      send('onCallNotConnected', ['callee', id, 0, 'room', 1, 2, 3, 'group']);
      invite();
      await tester.pump();
      expect(reports, hasLength(1));
      expect(self.value.status, CallParticipantStatus.waiting);
      expect(find.byType(IncomingBannerContent), findsOneWidget);
      send('onCallBegin', [0, 'room', 1, 2, id, 'group']);
      expect(self.value.status, CallParticipantStatus.accept);
      expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.calling);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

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

  for (final (status, media, group) in [
    (CallParticipantStatus.accept, CallMediaType.video, 'group'),
    (CallParticipantStatus.waiting, CallMediaType.video, 'group'),
    (CallParticipantStatus.waiting, CallMediaType.audio, ''),
    (CallParticipantStatus.waiting, CallMediaType.video, ''),
  ]) {
    final scene = group.isEmpty ? 'PC 临时多人' : '群聊';
    testWidgets(
      '安卓 $scene 二次邀请恢复横幅和铃声，旧等待快照保持静默（$media 离场前 $status）',
      (tester) async {
        final (kit, _, _) = await _startCallee(media, status: status);
        const identity = (callId: 'incoming-call', userId: 'callee');
        const attempt = '0123456789abcdef0123456789abcdef';
        final state = CallStore.shared.state;
        final active = state.activeCall as ValueNotifier<CallInfo>;
        final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
        final previous = GlobalState.instance.enableIncomingBanner;
        kit.enableIncomingBanner(true);
        addTearDown(() => kit.enableIncomingBanner(previous));
        if (group.isNotEmpty) kit.setGroupCallTitle(group, '测试群');
        active.value = _IncomingCall(media, group: group);
        kit.fcmDataSyncHandler.recordInvitation(identity, attempt);
        // 挂断、拒接和超时的结束回调都先登记离场，再由 SDK 清空本机状态。
        kit.fcmDataSyncHandler.endCall(identity);
        await CallStore.shared.hangup();
        self.value = _Callee(CallParticipantStatus.none);
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [Bootloader.instance],
            home: const Scaffold(body: Text('群聊')),
          ),
        );

        // PC 临时多人再邀只有一名被叫，群标识为空。单独回放等待状态不能恢复来电。
        active.value = _IncomingCall(media, group: group);
        self.value = _Callee(CallParticipantStatus.waiting);
        if (group.isEmpty) {
          // 重复的单聊邀请仍须保持静默，异常轮次也不能解除本次结束记录。
          for (final data in [
            '{"oaCallAttemptId":"$attempt"}',
            '{"oaCallAttemptId":"$attempt","oaGroupInviteAttempt":"bad tag"}',
          ]) {
            kit.callEventListener.onCallReceived!(identity.callId, media, data);
            expect(kit.fcmDataSyncHandler.hasEnded(identity), isTrue);
          }
        }
        expect(kit.pageRouter.getCurrentPageRoute(), CallPageType.none);
        expect(CallingBellFeature.instance.isPlaying, isFalse);
        kit.callEventListener.onCallReceived!(
          identity.callId,
          media,
          jsonEncode({
            'oaCallAttemptId': attempt,
            if (group.isEmpty || status == CallParticipantStatus.accept)
              'oaGroupInviteAttempt': 'Reinvite_01-A',
          }),
        );
        final route = kit.pageRouter.getCurrentPageRoute();
        final ringing = CallingBellFeature.instance.isPlaying;
        if (group.isNotEmpty && status == CallParticipantStatus.accept) {
          // 真实群场次同样需要登记轮次，否则离场后迟到的相同邀请会再次响铃。
          expect(
            kit.fcmDataSyncHandler.recordInvitation(
              identity,
              attempt,
              isGroupInvitation: true,
              inviteAttempt: 'Reinvite_01-A',
            ),
            isFalse,
          );
        }
        await kit.logoutCallOnly();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(route, CallPageType.banner);
        expect(ringing, isTrue);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  for (final (media, engineFirst) in [
    for (final type in CallMediaType.values)
      for (final first in [true, false]) (type, first),
  ]) {
    testWidgets(
      '安卓群通话挂断后主动重入恢复全屏，引擎先于本人状态=$engineFirst（$media）',
      (tester) async {
        final (kit, engine, _) = await _startCallee(media);
        const identity = (callId: 'incoming-call', userId: 'callee');
        final state = CallStore.shared.state;
        final active = state.activeCall as ValueNotifier<CallInfo>;
        final self = state.selfInfo as ValueNotifier<CallParticipantInfo>;
        kit.setGroupCallTitle('group', '测试群');
        active.value = _IncomingCall(media, group: 'group');
        // 本机挂断，其他成员仍在原场次。主动加入不会收到新的来电事件。
        kit.fcmDataSyncHandler.endCall(identity);
        await CallStore.shared.hangup();
        self.value = _Callee(CallParticipantStatus.none);
        GlobalState.instance.groupCallSession.clear();
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [Bootloader.instance],
            home: const Scaffold(body: Text('群聊')),
          ),
        );

        // 回放原生消息。本人接通时同步注册会控，仍须把同一事件送达页面观察者。
        final messages = StreamController<String>(sync: true);
        final native = CallEngineNative.forTesting(messages.stream);
        final page = engine.lastObserver!;
        final control = TUICallObserver();
        final store = TUICallObserver(
          onCallBegin: (_, _, _) {
            active.value = _IncomingCall(media, group: 'group');
            self.value = _Callee(CallParticipantStatus.accept);
            unawaited(native.addObserver(control));
          },
        );
        // 两种注册顺序下，单独收到第一个回调都不能恢复旧通话。
        CallPageType? before;
        final probe = TUICallObserver(
          onCallBegin: (_, _, _) =>
              before = kit.pageRouter.getCurrentPageRoute(),
        );
        addTearDown(() async {
          await messages.close();
          await native.removeObserver(store);
          await native.removeObserver(page);
          await native.removeObserver(control);
          await native.removeObserver(probe);
        });
        await native.addObserver(engineFirst ? page : store);
        await native.addObserver(probe);
        await native.addObserver(engineFirst ? store : page);
        messages.add(
          jsonEncode({
            'callback': 'onCallBegin',
            'data': [
              0,
              'test-room',
              media == CallMediaType.video ? 2 : 1,
              2,
              identity.callId,
              engineFirst ? '' : 'group',
            ],
          }),
        );
        final route = kit.pageRouter.getCurrentPageRoute();
        final ended = kit.fcmDataSyncHandler.hasEnded(identity);
        await kit.logoutCallOnly();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(ended, isFalse);
        expect(before, CallPageType.none);
        expect(route, CallPageType.calling);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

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
  void Function(String)? onRestore,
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
  // 先安装通话 Store 的登录监听，单独运行用例也能获取本人的初始账号。
  final kit = onRestore == null
      ? TUICallKitImpl()
      : TUICallKitImpl(
          registerCallbackPort: () =>
              onRestore(LoginStore.shared.loginState.loginUserInfo!.userID),
        );
  await LoginStore.shared.login(
    sdkAppID: 1,
    userID: 'callee',
    userSig: 'fixture-signature',
  );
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
  _IncomingCall(
    CallMediaType media, {
    String id = 'incoming-call',
    String group = '',
    bool outgoing = false,
  }) : super(
        callId: outgoing ? '' : id,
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

  /// 共享 Store 在进程内仅注册一次，测试每次重新连接到独立的消息流。
  static TUICallObserver? storeObserver;

  /// 保留 UIKit 注册的观察者，模拟独立于 Store 快照的引擎回调。
  TUICallObserver? lastObserver;

  @override
  Future<TUIActionCallback> init(int sdkAppID, String userId, String userSig) {
    operations.add('init');
    return initialization.future;
  }

  @override
  Future<void> addObserver(TUICallObserver observer) async {
    if (observer.onCallEnd != null && observer.onCallNotConnected != null) {
      storeObserver ??= observer;
    }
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
  /// 只接收通话组件注册的群属性通知，登出后不能继续修改场次。
  V2TimGroupListener? groupListener;

  @override
  Future<void> addGroupListener({required V2TimGroupListener listener}) async {
    groupListener = listener;
  }

  @override
  Future<void> removeGroupListener({V2TimGroupListener? listener}) async {
    if (identical(listener, groupListener)) groupListener = null;
  }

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
