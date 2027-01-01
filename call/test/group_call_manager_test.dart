import 'dart:async';
import 'dart:convert';
import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart' show TUIAudioPlaybackDevice;
import 'package:rtc_room_engine_impl/rtc_room_engine_impl.dart' show CallEngineNative;
import 'package:tencent_calls_uikit/src/bridge/bootloader/bootloader.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/manager/group_control_controller.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/state/group_call_metadata.dart';
import 'package:tencent_calls_uikit/src/state/group_control_state.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit.dart' show TUICallKit;
import 'package:tuikit_atomic_x/atomicx.dart';
import 'support/call_fakes.dart';

/// 模拟服务端确认的群聊或没有群号的临时多人房间。
class _TransferRoom extends FakeCallInfo {
  _TransferRoom(String group, CallMediaType media)
      : super(callId: 'B', chatGroupId: group, mediaType: media);

  @override
  String get roomId => '42';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('群聊与临时多人换端均须同房且至少两位不同的他人已接通', () {
    final state = FakeCallState();
    FakeParticipant accepted(String id) =>
        FakeParticipant(id, status: CallParticipantStatus.accept);
    state.selfInfo.value = accepted('self');
    bool matches() => TUICallKit.matchesTransferRoom(
      state, account: 'self', callId: 'B', roomId: '42',
    );
    for (final group in ['', 'group']) {
      for (final media in [CallMediaType.audio, CallMediaType.video]) {
        state.activeCall.value = _TransferRoom(group, media);
        state.allParticipants.value = [
          accepted('self'), accepted('peer'), accepted('peer'),
          FakeParticipant('waiting'), accepted(''),
        ];
        expect(matches(), isFalse);
        state.allParticipants.value = [accepted('peer'), accepted('other')];
        expect(matches(), isTrue);
        expect(TUICallKit.matchesTransferRoom(
          state, account: 'self', callId: 'B', roomId: '99',
        ), isFalse);
        state.selfInfo.value = accepted('new');
        expect(matches(), isFalse);
        state.selfInfo.value = accepted('self');
      }
    }
  });
  late FakeCallStore store;
  late FakeCallGroupAttributes groupAttributes;
  late CallManager manager;
  late String account;
  Future<PermissionType?> Function(CallMediaType)? permission;
  Future<String?> Function(String)? groupTitle;
  setUp(() async {
    await AppServiceLocator.registerOrReplace(ActionGuard());
    GlobalState.instance.clearGroupCall();
    store = FakeCallStore();
    groupAttributes = FakeCallGroupAttributes();
    account = 'self';
    permission = null;
    groupTitle = null;
    manager = CallManager.testing(
        store: store,
        accountId: () => account,
        requestPermission: (type) =>
            permission?.call(type) ?? Future.value(null),
        queryGroupTitle: (id) => groupTitle?.call(id) ?? Future.value(null));
  });
  tearDown(() {
    GlobalState.instance.clearGroupCall();
    GlobalState.instance.groupControlController = null;
  });

  test('旧来电的拒接尚未回执，新通话仍能提交挂断', () async {
    final reply = Completer<CompletionHandler>();
    store.state.activeCall.value = FakeCallInfo(
      callId: 'old-call',
      mediaType: CallMediaType.audio,
      inviterId: 'peer',
    );
    store.state.selfInfo.value = FakeParticipant('self');
    store.operation = () => reply.future;
    final oldReject = manager.reject();
    expect(store.responses, ['reject']);

    store.state.activeCall.value = FakeCallInfo(
      callId: 'locked-call',
      mediaType: CallMediaType.audio,
      inviterId: 'peer',
    );
    store.state.selfInfo.value =
        FakeParticipant('self', status: CallParticipantStatus.accept);
    store.operation = null;
    final currentHangup = manager.hangup();
    await Future<void>.delayed(Duration.zero);
    final hangupsBeforeOldReply = store.hangups;
    reply.complete(CompletionHandler());
    expect(await oldReject, isTrue);
    expect(await currentHangup, isTrue);
    expect(hangupsBeforeOldReply, 1);
    expect(store.hangups, 1);
  });

  group('退出仍有待接听成员的真实群通话', () {
    late List<(String, String)> endRequests;
    late Future<bool> Function() endOnServer;

    setUp(() {
      endRequests = [];
      store.state.activeCall.value = FakeCallInfo(
        callId: 'old-call',
        chatGroupId: 'group',
        mediaType: CallMediaType.audio,
      );
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.accept);
      store.state.allParticipants.value = [
        store.state.selfInfo.value,
        FakeParticipant('waiting'),
      ];
      endOnServer = () async => false;
      manager.onEndGroupCallIfLastConnected = (groupId, callId) {
        endRequests.add((groupId, callId));
        return endOnServer();
      };
    });

    test('服务端结束与本机挂断并行，无需等待 SDK 清理原场次', () async {
      endOnServer = () async {
        scheduleMicrotask(() {
          store.state.activeCall.value = FakeCallInfo();
        });
        return true;
      };

      expect(await manager.hangup(), isTrue);
      expect(endRequests, [('group', 'old-call')]);
      expect(store.hangups, 1);
    });

    test('群结束请求无回包也立即挂断，个人记录仍可获取真实确认', () async {
      final server = Completer<bool>();
      endOnServer = () => server.future;
      final leaving = manager.hangup();
      expect(store.hangups, 1);
      final confirmation = manager.takeGroupEndConfirmation('old-call');
      expect(await leaving, isTrue);
      expect(manager.takeGroupEndConfirmation('old-call'), isNull);
      server.complete(false);
      expect(await confirmation, isFalse);
    });

    test('群里仍有人接通时只退出本机', () async {
      store.state.allParticipants.value = [
        ...store.state.allParticipants.value,
        FakeParticipant('connected', status: CallParticipantStatus.accept),
      ];

      expect(await manager.hangup(), isTrue);
      expect(endRequests, isEmpty);
      expect(store.hangups, 1);
    });

    test('临时多人通话与未接通阶段使用 SDK 挂断', () async {
      store.state.activeCall.value = FakeCallInfo(
        callId: 'temporary',
        mediaType: CallMediaType.video,
        inviteeIds: ['a', 'b'],
      );
      expect(await manager.hangup(), isTrue);

      store.state.activeCall.value = FakeCallInfo(
        callId: 'outgoing',
        chatGroupId: 'group',
        mediaType: CallMediaType.audio,
      );
      store.state.selfInfo.value = FakeParticipant('self');
      expect(await manager.hangup(), isTrue);
      expect(endRequests, isEmpty);
      expect(store.hangups, 2);
    });

    test('服务端拒绝结束或旧网关不可用时仍可挂断', () async {
      expect(await manager.hangup(), isTrue);
      endOnServer = () async => throw StateError('测试环境旧网关');
      expect(await manager.hangup(), isTrue);
      expect(endRequests, [('group', 'old-call'), ('group', 'old-call')]);
      expect(store.hangups, 2);
    });

    test('旧场次结束请求晚到时不挂断新场次', () async {
      endOnServer = () async {
        store.state.activeCall.value = FakeCallInfo(
          callId: 'new-call',
          chatGroupId: 'group',
          mediaType: CallMediaType.video,
        );
        return false;
      };

      expect(await manager.hangup(), isFalse);
      expect(store.state.activeCall.value.callId, 'new-call');
      expect(store.hangups, 0);
    });
  });

  group('系统接听媒体权限', () {
    const channel = MethodChannel('atomic_x/permission');
    const callChannel = MethodChannel('tencent_calls_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late AppLifecycleState? originalLifecycle;
    late List<String> requests;
    late int settingsOpened;
    late Map<String, String> statuses;
    late Map<String, String> answers;
    final lifecycle = AppLifecycle.instance;

    setUp(() {
      originalLifecycle = lifecycle.currentState.value;
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.paused);
      requests = [];
      settingsOpened = 0;
      statuses = {'microphone': 'granted', 'camera': 'granted'};
      answers = {};
      messenger.setMockMethodCallHandler(callChannel, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (method) async {
        if (method.method == 'openAppSettings') {
          settingsOpened++;
          return true;
        }
        if (method.method == 'checkPermissionStatus') {
          return statuses[method.arguments['permission']];
        }
        final permission =
            (method.arguments['permissions'] as List).single as String;
        requests.add(permission);
        return {permission: answers[permission] ?? statuses[permission]};
      });
      manager = CallManager.testing(store: store, accountId: () => account);
      store.state.activeCall.value = FakeCallInfo(
        callId: 'system-incoming',
        mediaType: CallMediaType.video,
        inviterId: 'peer',
        chatGroupId: 'group',
      );
      store.state.selfInfo.value = FakeParticipant('self');
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(callChannel, null);
      lifecycle.didChangeAppLifecycleState(
        originalLifecycle ?? AppLifecycleState.resumed,
      );
    });

    for (final answer in [true, false]) {
      test('同场再次邀请不复用上一轮未回执的${answer ? '接听' : '拒接'}', () async {
        final reply = Completer<CompletionHandler>();
        store.operation = () => reply.future;
        Future<bool> act() =>
            answer ? manager.accept(fromSystem: true) : manager.reject();
        manager.invalidateDevicePreparation(incomingCallId: 'system-incoming');
        final first = act();
        await Future<void>.delayed(Duration.zero);
        // 同轮重复投递不能拆开正在执行的请求。
        manager.invalidateDevicePreparation(incomingCallId: 'system-incoming');
        final duplicate = act();
        await Future<void>.delayed(Duration.zero);
        expect(store.responses, hasLength(1));

        // 本机已退出，另一成员又邀请本人，整场通话标识仍然相同。
        manager.invalidateDevicePreparation();
        manager.invalidateDevicePreparation(incomingCallId: 'system-incoming');
        store.operation = null;
        final next = act();
        await Future<void>.delayed(Duration.zero);
        final count = store.responses.length;
        reply.complete(CompletionHandler());
        await Future.wait([first, duplicate]);
        expect(count, 2);
        expect(await next, isTrue);
      });
    }

    testWidgets('本轮重复点击只发一次，等待拒接时不能反向接听', (tester) async {
      final reply = Completer<CompletionHandler>();
      store.operation = () => reply.future;
      final first = manager.reject();
      await tester.pump(const Duration(seconds: 1));
      final second = manager.reject();
      expect(await manager.accept(fromSystem: true), isFalse);
      reply.complete(CompletionHandler()..errorCode = -1);
      await tester.pump();
      expect(await first, isFalse);
      expect(await second, isFalse);
      store.operation = null;
      expect(await manager.reject(), isTrue);
      expect(store.responses, ['reject', 'reject']);
    });

    testWidgets('接听超时后同轮可重试，迟到结果不会关闭本次请求', (tester) async {
      final reply = Completer<CompletionHandler>();
      store.operation = () => reply.future;
      final first = manager.accept(fromSystem: true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 13));
      expect(await first, isFalse);
      store.operation = null;
      final next = manager.accept(fromSystem: true);
      reply.complete(CompletionHandler());
      await tester.pump();
      expect(await next, isTrue);
      expect(store.responses, ['accept', 'accept']);
    });

    test('只有空闲状态先到也能释放本轮，再次来电不会补挂新接听', () async {
      manager.invalidateDevicePreparation(incomingCallId: 'system-incoming');
      expect(await manager.reject(), isTrue);
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.none);
      manager.observeIncomingIdle();
      store.state.selfInfo.value = FakeParticipant('self');
      manager.invalidateDevicePreparation(incomingCallId: 'system-incoming');
      expect(await manager.accept(fromSystem: true), isTrue);
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.accept);
      await Future<void>.delayed(Duration.zero);
      expect(store.hangups, 0);
    });

    testWidgets('横幅接听收到账号占用时只提示忙线，保留当前邀请', (tester) async {
      await tester.pumpWidget(MaterialApp(
        builder: (_, child) => AppToast.host(child!),
        home: const Scaffold(),
      ));
      store.operation = () async => CompletionHandler()..errorCode = 101008;
      final accepting = manager.accept(canJoin: () => true);
      await tester.pumpAndSettle();
      expect(await accepting, isFalse);
      expect(find.text('当前正在通话中，无法加入其他通话'), findsOneWidget);
      expect(store.responses, ['accept']);
      expect(store.hangups, 0);
      AppToast.dismiss();
      await tester.pumpAndSettle();
    });

    testWidgets('回执未返回时已显示接听和拒接反馈', (tester) async {
      await tester.pumpWidget(MaterialApp(
        builder: (_, child) => AppToast.host(child!),
        home: const Scaffold(),
      ));
      final delayed = Completer<CompletionHandler>();
      store.operation = () => delayed.future;
      final accepting = manager.accept();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在接听…'), findsOneWidget);
      final rejecting = manager.reject();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在拒接…'), findsOneWidget);
      delayed.complete(CompletionHandler());
      await tester.pump();
      expect(await accepting, isFalse);
      expect(await rejecting, isTrue);
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });

    test('授权过程中拒接，授权返回也不能提交旧接听', () async {
      statuses['microphone'] = 'notDetermined';
      answers['microphone'] = 'granted';
      final accepting = manager.accept(fromSystem: true);
      await Future<void>.delayed(Duration.zero);
      expect(await manager.reject(), isTrue);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(await accepting, isFalse);
      expect(store.responses, ['reject']);
    });

    test('已提交接听时拒接，迟到接通只补挂本轮一次', () async {
      final late = Completer<CompletionHandler>();
      store.operation = () => late.future;
      final accepting = manager.accept(fromSystem: true);
      await Future<void>.delayed(Duration.zero);
      store.operation = null;
      expect(await manager.reject(), isTrue);
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.accept);
      expect(store.hangups, 0);
      late.complete(CompletionHandler());
      expect(await accepting, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(store.hangups, 1);
    });

    test('接通分发期间已换场，旧拒接不能补挂下一通', () async {
      expect(await manager.reject(), isTrue);
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.accept);
      store.state.activeCall.value = FakeCallInfo(
        callId: 'next',
        mediaType: CallMediaType.video,
      );
      await Future<void>.delayed(Duration.zero);
      expect(store.hangups, 0);
    });

    testWidgets('拒接超时可重试，过期成功不会作为本次结果', (tester) async {
      final late = Completer<CompletionHandler>();
      store.operation = () => late.future;
      final first = manager.reject();
      await tester.pump(const Duration(seconds: 13));
      store.operation = null;
      final retry = manager.reject();
      late.complete(CompletionHandler());
      await tester.pump();
      expect(await first, isFalse);
      expect(await retry, isTrue);
      expect(store.responses, ['reject', 'reject']);
    });

    test('麦克风首次授权等待前台，允许后继续接听', () async {
      statuses['microphone'] = 'notDetermined';
      answers['microphone'] = 'granted';
      final accepting = manager.accept(fromSystem: true);
      await Future<void>.delayed(Duration.zero);
      expect(requests, isEmpty);
      expect(store.responses, isEmpty);

      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(await accepting, isTrue);
      expect(requests, ['microphone']);
      expect(store.responses, ['accept']);
    });

    test('已有权限的锁屏接听无需等待 App 回到前台', () async {
      expect(await manager.accept(fromSystem: true), isTrue);
      expect(requests, isEmpty);
      expect(store.responses, ['accept']);
    });

    testWidgets('系统接听信令失败显示接听提示', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => AppToast.host(child!),
          navigatorObservers: [Bootloader.instance],
          home: const Scaffold(body: Text('来电')),
        ),
      );
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      store.operation = () async => CompletionHandler()..errorCode = -3301;

      expect(await manager.accept(fromSystem: true), isFalse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('接听失败，请重试'), findsOneWidget);
      expect(find.textContaining('发起通话失败'), findsNothing);
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });

    test('iOS 锁屏接听单聊视频时，缺少摄像头权限仍提交接听', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      statuses['camera'] = 'notDetermined';
      store.state.activeCall.value = FakeCallInfo(
        callId: 'system-incoming',
        mediaType: CallMediaType.video,
        inviterId: 'peer',
      );
      store.operation = () async {
        // 模拟接听信令提交后场次立即结束，后续媒体准备应停止。
        store.state.activeCall.value = FakeCallInfo();
        return CompletionHandler();
      };
      final accepting = manager.accept(fromSystem: true);
      await Future<void>.delayed(Duration.zero);
      expect(store.responses, ['accept']);
      expect(requests, isEmpty);
      expect(await accepting, isTrue);
    });

    test('无匹配的系统会话时保留 App 内接听和旧横幅清理顺序', () async {
      final voipRequests = <MethodCall>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      messenger.setMockMethodCallHandler(callChannel, (call) async {
        voipRequests.add(call);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(callChannel, null);
        debugDefaultTargetPlatformOverride = null;
      });

      expect(await manager.accept(fromSystem: true), isTrue);
      expect(voipRequests.single.method, 'confirmVoIPAnswer');
      expect(voipRequests.single.arguments, 'system-incoming');
      voipRequests.clear();
      statuses['microphone'] = 'permanentlyDenied';
      expect(await manager.accept(), isFalse);
      expect(voipRequests, isEmpty);

      statuses['microphone'] = 'granted';
      expect(await manager.accept(), isTrue);
      expect(voipRequests.map((call) => call.method), [
        'joinIncomingVoIP',
        'dismissIncomingVoIP',
      ]);
      expect(voipRequests.map((call) => call.arguments), [
        'system-incoming',
        'system-incoming',
      ]);
      expect(store.responses, ['accept', 'accept']);
      expect(store.hangups, 0);
    });

    test('iOS 应用内接听可在系统动作或 SDK 信令失败后重试', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final requests = <String>[];
      var systemWillJoin = false;
      messenger.setMockMethodCallHandler(callChannel, (call) async {
        expect(call.arguments, 'system-incoming');
        requests.add(call.method);
        return call.method == 'joinIncomingVoIP' ? systemWillJoin : null;
      });

      expect(await manager.accept(), isFalse);
      expect(store.responses, isEmpty);
      expect(requests, ['joinIncomingVoIP']);

      systemWillJoin = true;
      store.operation = () async => CompletionHandler()..errorCode = -3301;
      expect(await manager.accept(), isFalse);
      expect(store.responses, ['accept']);
      expect(requests, [
        'joinIncomingVoIP',
        'joinIncomingVoIP',
        'failVoIPAnswer',
      ]);

      store.operation = null;
      expect(await manager.accept(), isTrue);
      expect(store.responses, ['accept', 'accept']);
      expect(requests.sublist(3), [
        'joinIncomingVoIP',
        'confirmVoIPAnswer',
      ]);
      expect(store.hangups, 0);
    });

    test('iOS 等待系统接听期间换场时释放旧动作且不提交新场接听', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final joining = Completer<bool>();
      final started = Completer<void>();
      final requests = <MethodCall>[];
      messenger.setMockMethodCallHandler(callChannel, (call) async {
        requests.add(call);
        if (call.method != 'joinIncomingVoIP') return null;
        started.complete();
        return joining.future;
      });

      final accepting = manager.accept();
      await started.future;
      store.state.activeCall.value = FakeCallInfo(
        callId: 'new-incoming',
        mediaType: CallMediaType.video,
        inviterId: 'peer',
      );
      joining.complete(true);

      expect(await accepting, isFalse);
      expect(store.responses, isEmpty);
      expect(requests.map((call) => (call.method, call.arguments)), [
        ('joinIncomingVoIP', 'system-incoming'),
        ('failVoIPAnswer', 'system-incoming'),
      ]);
    });

    test('单聊视频缺少摄像头权限时保持原来电', () async {
      store.state.activeCall.value = FakeCallInfo(
        callId: 'system-incoming',
        mediaType: CallMediaType.video,
        inviterId: 'peer',
      );
      statuses['camera'] = 'permanentlyDenied';
      expect(await manager.accept(fromSystem: true), isFalse);
      expect(requests, isEmpty);
      expect(store.responses, isEmpty);
    });

    test('首次系统授权选择拒绝仅停止本次接听尝试', () async {
      statuses['microphone'] = 'notDetermined';
      answers['microphone'] = 'permanentlyDenied';
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(await manager.accept(fromSystem: true), isFalse);
      expect(requests, ['microphone']);
      expect(store.responses, isEmpty);
    });

    testWidgets(
      '打开系统设置保留视频邀请，返回授权后可在应用内接听',
      (tester) async {
        final navigatorKey = GlobalKey<NavigatorState>();
        manager.bindPageManager(
          CallPageRouter(navigatorGetter: () => navigatorKey.currentState),
        );
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navigatorKey,
            home: const Scaffold(body: Text('来电')),
          ),
        );
        final fromSystem =
            debugDefaultTargetPlatformOverride == TargetPlatform.iOS;
        statuses['microphone'] = 'permanentlyDenied';
        final denied = manager.accept(fromSystem: fromSystem);
        await tester.pumpAndSettle();
        expect(store.responses, isEmpty);

        await tester.tap(find.bySemanticsIdentifier('call.permission.confirm'));
        await tester.pumpAndSettle();
        expect(await denied, isFalse);
        expect(settingsOpened, 1);
        expect(store.responses, isEmpty);
        expect(store.hangups, 0);

        // 系统设置返回后由用户主动重试，应用重新读取权限才发接听信令。
        lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
        statuses['microphone'] = 'granted';
        expect(await manager.accept(), isTrue);
        expect(store.responses, ['accept']);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    test('缺少权限时仍允许用户主动拒接', () async {
      statuses['microphone'] = 'permanentlyDenied';
      expect(await manager.accept(), isFalse);
      expect(store.responses, isEmpty);
      expect(await manager.reject(), isTrue);
      expect(store.responses, ['reject']);
    });

    test('等待前台时原来电取消，不弹权限框也不结束新来电', () async {
      statuses['microphone'] = 'notDetermined';
      final accepting = manager.accept(fromSystem: true);
      await Future<void>.delayed(Duration.zero);
      store.state.activeCall.value = FakeCallInfo(
        callId: 'new-incoming',
        mediaType: CallMediaType.video,
      );
      expect(await accepting, isFalse);
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(requests, isEmpty);
      expect(store.responses, isEmpty);
    });
  });

  group('多人语音被叫默认使用听筒', () {
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final lifecycle = AppLifecycle.instance;
    late AppLifecycleState? originalLifecycle;
    late List<AudioRoute> routes;
    late Future<String?> Function() readOutput;
    late Completer<bool> voipAudio;
    late List<String> systemActions;

    void incoming({
      String groupId = 'group',
      List<String> invitees = const ['self'],
      CallMediaType media = CallMediaType.audio,
    }) {
      store.state.activeCall.value = FakeCallInfo(
        callId: 'incoming',
        chatGroupId: groupId,
        inviterId: 'peer',
        inviteeIds: invitees,
        mediaType: media,
      );
      store.state.selfInfo.value = FakeParticipant('self');
    }

    void connected() {
      store.state.selfInfo.value = FakeParticipant(
        'self',
        status: CallParticipantStatus.accept,
      );
    }

    Future<void> drainRoute() => Future<void>.delayed(Duration.zero);

    setUp(() {
      originalLifecycle = lifecycle.currentState.value;
      lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      routes = [];
      systemActions = [];
      readOutput = () async => 'speaker';
      voipAudio = Completer<bool>();
      incoming();
      store.operation = () async {
        connected();
        return CompletionHandler();
      };
      manager = CallManager.testing(
        store: store,
        accountId: () => account,
        requestPermission: (_) async => null,
        setAudioRoute: routes.add,
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getCallAudioOutputs':
            return {'current': await readOutput()};
          case 'joinIncomingVoIP':
            return true;
          case 'confirmVoIPAnswer':
            systemActions.add(call.method);
          case 'waitForVoIPAudio':
            systemActions.add(call.method);
            return voipAudio.future;
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
      lifecycle.didChangeAppLifecycleState(
        originalLifecycle ?? AppLifecycleState.resumed,
      );
    });

    test('群语音接通只设置一次听筒，手动开启后不会被接通事件覆盖', () async {
      expect(await manager.accept(), isTrue);
      await drainRoute();
      await manager.prepareConnectedCallDevices('incoming');
      expect(routes, [AudioRoute.earpiece]);

      await manager.selectBuiltInAudioRoute(AudioRoute.speakerphone);
      await manager.prepareConnectedCallDevices('incoming');
      expect(routes, [AudioRoute.earpiece, AudioRoute.speakerphone]);
    });

    for (final invitees in [
      const ['self', 'other'],
      const ['self'],
    ]) {
      test('临时多人语音接通使用听筒，受邀人数为 ${invitees.length}', () async {
        incoming(groupId: '', invitees: invitees);
        if (invitees.length == 1) {
          // 单受邀人时，来电场景标记由业务层同步为多人展示状态。
          GlobalState.instance.groupCallSession.begin(
            callId: 'incoming',
            groupId: '',
            groupName: '',
            inviterId: 'peer',
            mediaType: CallMediaType.audio,
            memberIds: ['peer', 'self'],
          );
        }
        store.operation = () async => CompletionHandler();
        expect(await manager.accept(), isTrue);
        expect(routes, isEmpty);
        connected();
        await manager.prepareConnectedCallDevices('incoming');
        expect(routes, [AudioRoute.earpiece]);
      });
    }

    test('已有蓝牙或有线设备出音时保留当前路由', () async {
      readOutput = () async => 'device_7';
      expect(await manager.accept(), isTrue);
      await drainRoute();
      expect(routes, isEmpty);
    });

    for (final fromSystem in [true, false]) {
      test('iOS 群语音从${fromSystem ? '系统' : '应用'}接听，等音频激活再关闭外放', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        expect(await manager.accept(fromSystem: fromSystem), isTrue);
        await manager.prepareConnectedCallDevices('incoming');
        expect(systemActions, ['confirmVoIPAnswer', 'waitForVoIPAudio']);
        expect(routes, isEmpty);

        voipAudio.complete(true);
        await drainRoute();
        expect(routes, [AudioRoute.earpiece]);
      });
    }

    test('回读期间手动开启扬声器，迟到的默认动作应失效', () async {
      final output = Completer<String?>();
      readOutput = () => output.future;
      expect(await manager.accept(), isTrue);
      await manager.selectBuiltInAudioRoute(AudioRoute.speakerphone);
      output.complete('speaker');
      await drainRoute();
      expect(routes, [AudioRoute.speakerphone]);
    });

    test('等系统音频期间结束并换场，旧接通结果不设置新场次路由', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await manager.accept(fromSystem: true), isTrue);
      manager.invalidateDevicePreparation();
      store.state.activeCall.value = FakeCallInfo(
        callId: 'new-call',
        mediaType: CallMediaType.audio,
      );
      voipAudio.complete(true);
      await drainRoute();
      expect(routes, isEmpty);
    });

    test('iOS 系统接听信令失败，不设置默认出音', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      store.operation = () async => CompletionHandler()..errorCode = -3301;
      expect(await manager.accept(fromSystem: true), isFalse);
      expect(systemActions, isEmpty);
      expect(routes, isEmpty);
    });

    test('接听群视频通话沿用原有出音', () async {
      incoming(media: CallMediaType.video);
      expect(await manager.accept(), isTrue);
      await drainRoute();
      expect(routes, isEmpty);
    });
  });

  test('切换内置出音先同步 SDK，避免系统听筒被旧扬声器路由覆盖', () async {
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var sdkRoute = AudioRoute.speakerphone;
    final sdkSelections = <AudioRoute>[];
    final systemSelections = <String>[];
    var current = 'speaker';
    manager = CallManager.testing(
      store: store,
      accountId: () => account,
      setAudioRoute: (route) {
        sdkRoute = route;
        sdkSelections.add(route);
      },
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'selectCallAudioOutput');
      final target = call.arguments as String;
      systemSelections.add(target);
      // 模拟通话 SDK 重新应用内置路由，外设继续由系统负责。
      current = target == 'speaker' || target == 'earpiece'
          ? (sdkRoute == AudioRoute.earpiece ? 'earpiece' : 'speaker')
          : target;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await manager.selectMobileAudioOutput('earpiece', connected: false);
    expect(current, 'earpiece');
    await manager.selectMobileAudioOutput('speaker', connected: false);
    expect(current, 'speaker');
    await manager.selectMobileAudioOutput('device_1', connected: false);
    expect(current, 'device_1');
    expect(sdkSelections, [AudioRoute.earpiece, AudioRoute.speakerphone]);
    expect(systemSelections, ['earpiece', 'speaker', 'device_1']);
  });

  group('iOS 主叫语音起始出音', () {
    const channel = MethodChannel('tencent_calls_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<Object> operations;
    late String output;
    late Future<void> Function() beforeRead;
    late Future<void> Function() beforeRelease;
    late bool canSelect;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      operations = [];
      output = 'speaker';
      beforeRead = () async {};
      beforeRelease = () async {};
      canSelect = true;
      manager = CallManager.testing(
        store: store,
        accountId: () => account,
        setAudioRoute: operations.add,
      );
      store.operation = () async {
        operations.add('发起呼叫');
        return CompletionHandler();
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getCallAudioOutputs':
            await beforeRead();
            return {
              'current': output,
              'devices': [
                {'id': 'device_1', 'label': '测试耳机'},
              ],
            };
          case 'selectCallAudioOutput':
            final id = call.arguments as String;
            operations.add(id);
            if (canSelect) output = id;
          case 'releaseCallAudioOutput':
            operations.add('归还路由');
            await beforeRelease();
          default:
            fail('意外的音频通道方法：${call.method}');
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    test('先向 SDK 选听筒再发邀请，拨号音等待系统兜底确认', () async {
      await manager.callsPrepared(['peer'], CallMediaType.audio, CallParams());
      expect(operations, [AudioRoute.earpiece, '发起呼叫']);
      expect(manager.hasIosOutgoingVoiceRoute, isTrue);
      final ready = manager.prepareIosOutgoingVoiceAudio();
      expect(manager.prepareIosOutgoingVoiceAudio(), same(ready));
      expect(await ready, isTrue);
      expect(operations, [AudioRoute.earpiece, '发起呼叫', 'earpiece']);

      final release = Completer<void>();
      beforeRelease = () => release.future;
      manager.invalidateDevicePreparation();
      expect(manager.prepareIosOutgoingVoiceAudio(), isNull);
      final video = manager.callsPrepared(['peer'], CallMediaType.video, CallParams());
      await Future<void>.delayed(Duration.zero);
      expect(operations, [AudioRoute.earpiece, '发起呼叫', 'earpiece', '归还路由']);
      release.complete();
      await video;
      expect(operations, [
        AudioRoute.earpiece, '发起呼叫', 'earpiece', '归还路由', '发起呼叫',
      ]);
      expect(manager.hasIosOutgoingVoiceRoute, isFalse);
    });

    test('保留正在出音的耳机，SDK 重配后恢复还可用的原耳机', () async {
      output = 'device_1';
      await manager.callsPrepared(['peer'], CallMediaType.audio, CallParams());
      expect(operations, ['发起呼叫']);
      output = 'speaker';
      expect(await manager.prepareIosOutgoingVoiceAudio(), isTrue);
      expect(operations, ['发起呼叫', 'device_1']);
    });

    test('系统回读未切换时保持呼叫，拨号音不能从扬声器播放', () async {
      canSelect = false;
      final started = await manager.callsPrepared(
        ['peer'], CallMediaType.audio, CallParams(),
      );
      expect(started.errorCode, 0);
      expect(await manager.prepareIosOutgoingVoiceAudio(), isFalse);
      expect(operations, [AudioRoute.earpiece, '发起呼叫', 'earpiece']);
    });

    test('回读等待期间手动选外放或离场，默认准备都不再切换系统设备', () async {
      for (final leaveCall in [false, true]) {
        await manager.callsPrepared(['peer'], CallMediaType.audio, CallParams());
        final entered = Completer<void>();
        final releaseRead = Completer<void>();
        beforeRead = () {
          entered.complete();
          return releaseRead.future;
        };
        final ready = manager.prepareIosOutgoingVoiceAudio();
        await entered.future;
        if (leaveCall) {
          manager.invalidateDevicePreparation();
        } else {
          await manager.selectMobileAudioOutput('speaker', connected: false);
        }
        releaseRead.complete();
        expect(await ready, isFalse);
        expect(operations, isNot(contains('earpiece')));
        beforeRead = () async {};
      }
    });
  });

  group('安卓接通后切换内置音频输出', () {
    const channel = MethodChannel('tencent_calls_uikit');
    const events = MethodChannel('tencent_calls_uikit/audio_outputs');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<AudioRoute> sdkSelections;
    late List<String> systemSelections;
    late String Function() readOutput;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      sdkSelections = [];
      systemSelections = [];
      readOutput = () => 'speaker';
      manager = CallManager.testing(
        store: store,
        accountId: () => account,
        setAudioRoute: sdkSelections.add,
      );
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'getCallAudioOutputs':
            return {'current': readOutput()};
          case 'selectCallAudioOutput':
            systemSelections.add(call.arguments as String);
          case 'releaseCallAudioOutput':
            break;
          default:
            fail('意外的音频通道方法：${call.method}');
        }
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(events, null);
      debugDefaultTargetPlatformOverride = null;
    });

    /// 让本机进入已接通场次，使用真实音频事件通道回放系统路由。
    void connect(CallMediaType media, {String group = ''}) {
      store.state.activeCall.value = FakeCallInfo(
        callId: 'active',
        mediaType: media,
        inviterId: 'peer',
        chatGroupId: group,
        inviteeIds: group.isEmpty ? ['self'] : ['self', 'other'],
      );
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.accept);
    }

    /// 同步更新系统回读值，回调仅携带本机当前出音设备。
    Future<void> outputChanged(String id) async {
      readOutput = () => id;
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({'current': id}),
        (_) {},
      );
    }

    for (final media in [CallMediaType.audio, CallMediaType.video]) {
      testWidgets('安卓 $media 关闭扬声器后两次迟到回切，纠正后保持听筒三十秒', (tester) async {
        connect(media);
        try {
          // 首次 SDK 未生效，系统接管后确认听筒，模拟小米两次回切的时间差。
          final selecting = manager.selectMobileAudioOutput(
            'earpiece',
            connected: true,
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          await selecting;
          expect(systemSelections, ['earpiece']);
          await outputChanged('earpiece');
          var submissions = 1;
          for (final delay in [1261, 2883]) {
            await tester.pump(Duration(milliseconds: delay));
            await outputChanged('speaker');
            await outputChanged('speaker');
            await tester.pump(const Duration(milliseconds: 200));
            submissions++;
            expect(sdkSelections, List.filled(submissions, AudioRoute.earpiece));
            await outputChanged('earpiece');
            await tester.pump(const Duration(seconds: 1));
          }
          await tester.pump(const Duration(seconds: 30));
          expect(sdkSelections, List.filled(3, AudioRoute.earpiece));
          expect(systemSelections, ['earpiece']);
        } finally {
          manager.invalidateDevicePreparation();
          await tester.pump();
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    testWidgets('安卓群通话自动纠正只响应当前账号的有效反向通知', (tester) async {
      connect(CallMediaType.audio, group: 'team');
      try {
        readOutput = () => 'speaker';
        await manager.selectMobileAudioOutput('speaker', connected: true);
        // 已自行恢复的瞬时变化无需再次选路。再次真正回切时，仅凭回读也可确认恢复。
        await outputChanged('earpiece');
        readOutput = () => 'speaker';
        await tester.pump(const Duration(milliseconds: 200));
        expect(sdkSelections, [AudioRoute.speakerphone]);
        await outputChanged('earpiece');
        await tester.pump(const Duration(milliseconds: 200));
        await outputChanged('speaker');
        await tester.pump(const Duration(seconds: 1));
        expect(sdkSelections, List.filled(2, AudioRoute.speakerphone));

        await outputChanged('earpiece');
        account = 'another';
        await tester.pump(const Duration(seconds: 1));
        expect(sdkSelections, hasLength(2));
        expect(systemSelections, isEmpty);
      } finally {
        manager.invalidateDevicePreparation();
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('安卓手动反选、耳机接管与换场均撤销旧的自动纠正', (tester) async {
      connect(CallMediaType.video);
      readOutput = () => 'earpiece';
      await manager.selectMobileAudioOutput('earpiece', connected: true);
      await outputChanged('speaker');
      await manager.selectMobileAudioOutput('speaker', connected: true);
      await tester.pump(const Duration(seconds: 1));
      expect(sdkSelections, [AudioRoute.earpiece, AudioRoute.speakerphone]);

      // 外设接管后，即使系统又回到内置设备，也不能重新开启原来的外放。
      await outputChanged('earpiece');
      await outputChanged('device_1');
      await outputChanged('earpiece');
      await tester.pump(const Duration(seconds: 1));
      expect(sdkSelections, hasLength(2));
      await manager.selectMobileAudioOutput('earpiece', connected: true);
      await outputChanged('speaker');
      manager.invalidateDevicePreparation();
      await tester.pump(const Duration(seconds: 1));
      expect(sdkSelections, hasLength(3));
      expect(systemSelections, isEmpty);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('安卓自动纠正时引擎未生效，系统兜底前重新核对外设', (tester) async {
      connect(CallMediaType.audio);
      try {
        for (final headset in [true, false]) {
          readOutput = () => 'earpiece';
          await manager.selectMobileAudioOutput('earpiece', connected: true);
          await outputChanged('speaker');
          await tester.pump(const Duration(milliseconds: 200));
          // 模拟引擎仍未生效，蓝牙设备在系统兜底前成为实际输出。
          if (headset) await outputChanged('device_2');
          await tester.pump(const Duration(seconds: 1));
          expect(systemSelections, headset ? isEmpty : ['earpiece']);
        }
        expect(sdkSelections, List.filled(4, AudioRoute.earpiece));
      } finally {
        manager.invalidateDevicePreparation();
        await tester.pump();
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // 只替换底层原生调用，保留设备管理器与安卓共享队列之间的真实等待和清理。
    void usePlaybackQueue(Future<void> Function(int) submit) {
      final engine = CallEngineNative.forTesting(
        const Stream.empty(),
        submitPlayback: submit,
      );
      manager = CallManager.testing(
        store: store,
        accountId: () => account,
        setAudioRoute: (route) {
          final device = route == AudioRoute.earpiece
              ? TUIAudioPlaybackDevice.earpiece
              : TUIAudioPlaybackDevice.speakerphone;
          unawaited(engine.selectAudioPlaybackDevice(device));
        },
      );
    }

    test('安卓关闭外放超时后向引擎补交听筒，旧请求不阻塞后续切换', () async {
      final blocked = Completer<void>();
      final attempts = <int>[];
      var engineRoute = 'speaker';
      readOutput = () => engineRoute;
      usePlaybackQueue((value) async {
        attempts.add(value);
        if (attempts.length == 1) return blocked.future;
        engineRoute = value == 1 ? 'earpiece' : 'speaker';
      });
      try {
        await manager.selectMobileAudioOutput('earpiece', connected: true);
        expect(engineRoute, 'earpiece');
        expect(attempts, [1, 1]);
        expect(systemSelections, isEmpty);

        // 首次回包仍然缺失时，主动开关和下一场的默认路由都应送到腾讯引擎。
        await manager.selectMobileAudioOutput('speaker', connected: true);
        manager.invalidateDevicePreparation();
        await manager.setAudioRoute(AudioRoute.earpiece);
        expect(attempts, [1, 1, 0, 1]);
      } finally {
        blocked.complete();
      }
    });

    test('安卓切换期间反向点按，超时后跳过旧听筒目标并放行新外放', () async {
      final blocked = Completer<void>();
      final attempts = <int>[];
      usePlaybackQueue((value) async {
        attempts.add(value);
        if (attempts.length == 1) await blocked.future;
      });
      var latest = true;
      try {
        final switching = manager.selectMobileAudioOutput(
          'earpiece',
          connected: true,
          isRequested: () => latest,
        );
        latest = false;
        await switching;
        await manager.selectMobileAudioOutput('speaker', connected: true);
        expect(attempts, [1, 0]);
        expect(systemSelections, isEmpty);
      } finally {
        blocked.complete();
      }
    });

    test('安卓连续超时只补交一次，旧回包不能提前结束下一场提交', () async {
      final old = Completer<void>();
      final next = Completer<void>();
      final attempts = <int>[];
      usePlaybackQueue((value) {
        attempts.add(value);
        return value == 1 ? old.future : next.future;
      });
      try {
        await manager.selectMobileAudioOutput('earpiece', connected: true);
        expect(attempts, [1, 1]);
        expect(systemSelections, ['earpiece']);
        expect(CallEngineNative.androidPlaybackSubmitted, isNull);

        // 重拨开启外放后才让旧通话返回，旧任务收尾不能清空新的等待对象。
        manager.invalidateDevicePreparation();
        final switching = manager.setAudioRoute(AudioRoute.speakerphone);
        await Future<void>.delayed(Duration.zero);
        final pending = CallEngineNative.androidPlaybackSubmitted;
        expect(pending, isNotNull);
        old.complete();
        await Future<void>.delayed(Duration.zero);
        expect(CallEngineNative.androidPlaybackSubmitted, same(pending));
        expect(attempts, [1, 1, 0]);
        next.complete();
        await switching;
        expect(CallEngineNative.androidPlaybackSubmitted, isNull);
      } finally {
        if (!old.isCompleted) old.complete();
        if (!next.isCompleted) next.complete();
      }
    });

    test('安卓后台提交未返回时能走系统切换，换场后仍能提交新目标', () async {
      final pending = Completer<void>();
      var blocked = true;
      manager = CallManager.testing(
        store: store,
        accountId: () => account,
        setAudioRoute: sdkSelections.add,
        androidSubmission: () => blocked ? pending.future : null,
      );
      try {
        await manager
            .selectMobileAudioOutput('earpiece', connected: true)
            .timeout(const Duration(seconds: 3));
        expect(systemSelections, ['earpiece']);

        // 旧提交仍然没有回包，下一场的系统输出不能无限等待它。
        manager.invalidateDevicePreparation();
        blocked = false;
        await manager
            .selectMobileAudioOutput('speaker', connected: true)
            .timeout(const Duration(seconds: 2));
        expect(sdkSelections, [AudioRoute.earpiece, AudioRoute.speakerphone]);
        expect(systemSelections, ['earpiece']);
      } finally {
        pending.complete();
      }
    });

    test('SDK 路由稍晚生效时，不再向系统提交同一目标', () async {
      var reads = 0;
      readOutput = () => ++reads == 1 ? 'speaker' : 'earpiece';

      await manager.selectMobileAudioOutput('earpiece', connected: true);

      expect(sdkSelections, [AudioRoute.earpiece]);
      expect(systemSelections, isEmpty);
      expect(reads, 2);
    });

    test('安卓等待超出旧探测窗口的系统回执，收到后跳过兜底', () async {
      final selecting = manager.selectMobileAudioOutput(
        'earpiece',
        connected: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(systemSelections, isEmpty);
      // 旧回读仍显示扬声器，较晚到达的系统回执已确认切到听筒。
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'current': 'earpiece',
        }),
        (_) {},
      );
      await selecting;
      expect(sdkSelections, [AudioRoute.earpiece]);
      expect(systemSelections, isEmpty);
    });

    test('安卓连点替换等待中的旧目标，旧目标不再补发系统请求', () async {
      final firstRead = Completer<void>();
      var isLatest = true;
      readOutput = () {
        if (!firstRead.isCompleted) firstRead.complete();
        return 'speaker';
      };
      final selecting = manager.selectMobileAudioOutput(
        'earpiece',
        connected: true,
        isRequested: () => isLatest,
      );
      await firstRead.future;
      isLatest = false;
      await selecting;
      expect(sdkSelections, [AudioRoute.earpiece]);
      expect(systemSelections, isEmpty);
    });

    test('SDK 路由未生效时，系统可以接管并仍能选择外设', () async {
      await manager.selectMobileAudioOutput('earpiece', connected: true);
      await manager.selectMobileAudioOutput('device_1', connected: true);

      expect(sdkSelections, [AudioRoute.earpiece]);
      expect(systemSelections, ['earpiece', 'device_1']);
    });

    test('等待路由时通话已结束，弃用延迟的系统切换', () async {
      readOutput = () {
        manager.invalidateDevicePreparation();
        return 'speaker';
      };

      await manager.selectMobileAudioOutput('earpiece', connected: true);

      expect(sdkSelections, [AudioRoute.earpiece]);
      expect(systemSelections, isEmpty);
    });

    test('安卓等待接听时仍提交系统路由供拨号音使用', () async {
      readOutput = () => fail('等待接听时不等待系统回读');

      await manager.selectMobileAudioOutput('earpiece', connected: false);

      expect(sdkSelections, [AudioRoute.earpiece]);
      expect(systemSelections, ['earpiece']);
    });

    test('安卓主叫先确认 SDK 路由，去重系统提交并保留实际出音的耳机', () async {
      store.state.selfInfo.value = FakeParticipant('self');
      for (final (output, sdkRoute) in [
        ('speaker', AudioRoute.earpiece),
        ('device_1', null),
        ('device_2', null),
      ]) {
        store.state.activeCall.value = FakeCallInfo(
          mediaType: CallMediaType.audio,
          inviteeIds: ['peer'],
        );
        var reads = 0;
        readOutput = () => ++reads > 1 ? 'earpiece' : output;
        final preparation = manager.prepareAndroidOutgoingAudio();
        expect(manager.prepareAndroidOutgoingAudio(), same(preparation));
        expect(await preparation, isTrue);
        expect(sdkSelections, [?sdkRoute]);
        expect(systemSelections, isEmpty);
        manager.invalidateDevicePreparation();
        sdkSelections.clear();
      }
    });

    test('安卓主叫系统选择已返回，听筒或外设回执晚到时仍能开始拨号', () async {
      store.state.selfInfo.value = FakeParticipant('self');
      for (final output in ['earpiece', 'device_1']) {
        store.state.activeCall.value = FakeCallInfo(
          mediaType: CallMediaType.audio,
          inviteeIds: ['peer', 'other'],
        );
        final ready = manager.prepareAndroidOutgoingAudio();
        // 回读始终停留在扬声器，仅系统事件能确认本次切换。
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(systemSelections, ['earpiece']);
        await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({'current': output}),
          (_) {},
        );
        expect(await ready, isTrue);
        manager.invalidateDevicePreparation();
        systemSelections.clear();
      }
    });

    test('安卓语音主叫始终未切离扬声器时不放行拨号音', () async {
      store.state.selfInfo.value = FakeParticipant('self');
      store.state.activeCall.value = FakeCallInfo(
        mediaType: CallMediaType.audio,
        inviteeIds: ['peer'],
      );
      expect(await manager.prepareAndroidOutgoingAudio(), isFalse);
      expect(systemSelections, ['earpiece']);
    });

    test('安卓主叫准备期间手动选路或换场，不写回默认路由', () async {
      store.state.activeCall.value = FakeCallInfo(
        mediaType: CallMediaType.audio,
        inviteeIds: ['peer'],
      );
      store.state.selfInfo.value = FakeParticipant('self');
      final first = manager.prepareAndroidOutgoingAudio();
      manager.preserveAudioRouteSelection();
      expect(await first, isTrue);
      expect(sdkSelections, isEmpty);

      manager.invalidateDevicePreparation();
      final next = manager.prepareAndroidOutgoingAudio();
      manager.invalidateDevicePreparation();
      expect(await next, isFalse);
      expect(sdkSelections, isEmpty);
      expect(systemSelections, isEmpty);
    });

    test('iOS 接通后仍由原生会话处理内置输出', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      readOutput = () => fail('iOS 原生提交前不等待系统回读');

      await manager.selectMobileAudioOutput('earpiece', connected: true);

      expect(sdkSelections, [AudioRoute.earpiece]);
      expect(systemSelections, ['earpiece']);
    });
  });

  test('镜头翻转沿用本场方向，发起或加入新视频通话时恢复前置', () async {
    final switched = <bool>[];
    manager = CallManager.testing(
      store: store,
      accountId: () => account,
      requestPermission: (_) async => null,
      switchCamera: switched.add,
    );

    expect(manager.isFrontCamera, isTrue);
    await manager.flipCamera();
    expect(manager.isFrontCamera, isFalse);
    await manager.flipCamera();
    await manager.flipCamera();
    expect(switched, [false, true, false]);

    expect((await manager.calls(['peer'], CallMediaType.video)).errorCode, 0);
    expect(manager.isFrontCamera, isTrue);
    await manager.flipCamera();
    expect(manager.isFrontCamera, isFalse);
    expect((await manager.join('room')).errorCode, 0);
    expect(manager.isFrontCamera, isTrue);
  });

  test('关闭媒体等待期间场次失效或关闭失败均不能继续 SDK join', () async {
    final suspended = Completer<void>();
    manager = CallManager.testing(
        store: store,
        accountId: () => account,
        requestPermission: (_) async => null,
        suspendGroupDevices: () => suspended.future);
    final joining = manager.join('room');
    await Future<void>.delayed(Duration.zero);
    manager.invalidateDevicePreparation();
    suspended.complete();
    expect((await joining).errorCode, isNot(0));
    expect(store.joins, isEmpty);
    manager = CallManager.testing(
        store: store,
        accountId: () => account,
        requestPermission: (_) async => null,
        suspendGroupDevices: () async => throw StateError('close failed'));
    expect((await manager.join('room')).errorCode, -3301);
    expect(store.joins, isEmpty);
  });

  test('视频加入先停止旧采集，接通后补查权限时不重复关闭摄像头', () async {
    var suspensions = 0;
    final permissionChecks = <CallMediaType>[];
    manager = CallManager.testing(
        store: store,
        accountId: () => account,
        requestPermission: (type) async {
          permissionChecks.add(type);
          return null;
        },
        suspendGroupDevices: () async => suspensions++);
    expect((await manager.join('room')).errorCode, 0);
    store.state.activeCall.value = FakeCallInfo(
        callId: 'room', mediaType: CallMediaType.video, chatGroupId: 'group');
    store.state.selfInfo.value =
        FakeParticipant('self', status: CallParticipantStatus.accept);
    await manager.prepareJoinedCallDevices('room');
    await manager.prepareJoinedCallDevices('room');
    expect(permissionChecks, [CallMediaType.audio, CallMediaType.video]);
    expect(suspensions, 1);
  });

  for (final groupId in ['group', '']) {
    testWidgets('${groupId.isEmpty ? '临时多人' : '群通话'}交接与 SDK 均无回包时本机立即挂断',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        builder: (_, child) => AppToast.host(child!),
        home: const Scaffold(),
      ));
      store.state.activeCall.value = FakeCallInfo(
          callId: 'old',
          mediaType: CallMediaType.audio,
          chatGroupId: groupId,
          inviteeIds: ['peer', 'other']);
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.accept);
      final control = _LeaveControl();
      GlobalState.instance.groupControlController = control;
      final signal = Completer<CompletionHandler>();
      store.operation = () => signal.future;

      final leaving = manager.hangup();
      final duplicate = manager.hangup();
      expect(control.transfers, 1);
      expect(store.hangups, 1);
      await tester.pump();
      expect(await leaving, isTrue);
      expect(await duplicate, isTrue);
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在挂断…'), findsNothing);
      expect(find.textContaining('主持'), findsNothing);

      // 新场次开始后，旧挂断失败也不能恢复旧页面或提示用户重试。
      store.state.activeCall.value = FakeCallInfo(callId: 'new');
      manager.invalidateDevicePreparation();
      signal.completeError(StateError('网络断开'));
      await tester.pump(const Duration(seconds: 15));
      expect(find.textContaining('挂断失败'), findsNothing);
      expect(store.state.activeCall.value.callId, 'new');
      expect(await manager.hangup(), isTrue);
      expect(store.hangups, 2);
      expect(control.transfers, 1);
    });
  }

  for (final throws in [true, false]) {
    test('交接和设备异常时仍完成本机挂断，SDK 同步抛错：$throws', () async {
      final control = _LeaveControl(fail: true);
      GlobalState.instance.groupControlController = control;
      store.state.activeCall.value = FakeCallInfo(callId: 'old');
      var closes = 0;
      manager = CallManager.testing(
        store: store,
        accountId: () => account,
        suspendGroupDevices: () {
          closes++;
          throw StateError('设备关闭异常');
        },
      );
      store.operation = () {
        if (throws) throw StateError('信令异常');
        return Future.value(CompletionHandler()..errorCode = -1);
      };
      expect(await manager.hangup(), isTrue);
      expect(control.transfers, 1);
      expect(closes, 1);
      expect(store.hangups, 1);
    });
  }

  test('到期结束不发主持交接，保留原有 SDK 结果', () async {
    final control = _LeaveControl();
    GlobalState.instance.groupControlController = control;
    store.state.activeCall.value = FakeCallInfo(callId: 'old');
    store.operation = () async {
      manager.invalidateDevicePreparation();
      return CompletionHandler();
    };
    expect(await manager.hangup(transferHost: false), isTrue);
    expect(store.hangups, 1);
    expect(control.transfers, 0);
  });

  for (final inviter in ['self', '']) {
    test('发起人挂断与停录并行，迟到的结束事件不会重复保存（重入缺失发起人：${inviter.isEmpty}）', () async {
      final recording = GlobalState.instance.groupCallRecording;
      final hangup = Completer<CompletionHandler>();
      final stop = Completer<String>();
      final requests = <(String, String?)>[];
      recording.setHandler((callId, seconds, recordId, _) async {
        requests.add((callId, recordId));
        if (recordId == null) return 'record';
        return stop.future;
      });
      addTearDown(() => recording.setHandler(null));
      recording.rememberInitiator('call', 'self', 'self');
      await recording.toggle(
        callId: 'call',
        roomId: 'room',
        connectedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      store.state.activeCall.value = FakeCallInfo(
        callId: 'call',
        inviterId: inviter,
      );
      store.operation = () => hangup.future;

      final leaving = manager.hangup();
      await Future<void>.delayed(Duration.zero);
      expect(store.hangups, 1);
      expect(requests, [('call', null), ('call', 'record')]);

      hangup.complete(CompletionHandler());
      expect(await leaving, isTrue);
      manager.finishGroupRecording('call');
      stop.complete('record');
      await Future<void>.delayed(Duration.zero);
      expect(requests, [('call', null), ('call', 'record')]);
      expect(recording.isRecording('call'), isFalse);
    });
  }

  for (final (platform, media, hangups) in [
    (TargetPlatform.iOS, CallMediaType.audio, 1),
    (TargetPlatform.iOS, CallMediaType.video, 1),
    (TargetPlatform.android, CallMediaType.audio, 1),
    (TargetPlatform.android, CallMediaType.video, 0),
  ]) {
    test('系统电话被接听时按平台处理原场通话（$platform / $media）', () async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = previousPlatform);
      store.state.activeCall.value =
          FakeCallInfo(callId: 'current', mediaType: media);
      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.waiting);
      await manager.endForSystemPhone('current');
      expect(store.hangups, 0);

      store.state.selfInfo.value =
          FakeParticipant('self', status: CallParticipantStatus.accept);
      // 旧电话接通事件晚到时，当前的通话必须继续。
      await manager.endForSystemPhone('previous');
      expect(store.hangups, 0);

      await manager.endForSystemPhone('current');
      expect(store.hangups, hangups);
    });
  }

  testWidgets('已接通单聊只在唯一对端离场且未收到结束回调时补挂', (tester) async {
    final state = store.state;
    const wait = Duration(seconds: 1);
    final direct = FakeCallInfo(
      callId: 'old',
      mediaType: CallMediaType.audio,
      inviteeIds: ['peer'],
    );
    state.activeCall.value = direct;
    state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
    );
    expect(await manager.endIfPeerLeft('other'), isFalse);

    // 正常结束回调、换场、对端重入都应取消补挂。
    final ended = manager.endIfPeerLeft('peer');
    manager.invalidateDevicePreparation();
    await tester.pump(wait);
    expect(await ended, isFalse);
    final changed = manager.endIfPeerLeft('peer');
    state.activeCall.value = FakeCallInfo(callId: 'new');
    await tester.pump(wait);
    expect(await changed, isFalse);
    state.activeCall.value = direct;
    final rejoined = manager.endIfPeerLeft('peer');
    state.allParticipants.value = [FakeParticipant('peer')];
    await tester.pump(wait);
    expect(await rejoined, isFalse);
    expect(store.hangups, 0);

    // SDK 只移除成员时，挂断成功才能作为本场关页的依据。
    state.allParticipants.value = [];
    final left = manager.endIfPeerLeft('peer');
    expect(store.hangups, 0);
    await tester.pump(wait);
    expect(await left, isTrue);
    expect(store.hangups, 1);
  });

  test('群中仅剩两人或单聊仍在振铃时，离场通知不应挂断', () async {
    store.state.activeCall.value = FakeCallInfo(
      callId: 'group',
      mediaType: CallMediaType.audio,
      chatGroupId: 'team',
      inviteeIds: ['peer'],
    );
    store.state.selfInfo.value = FakeParticipant(
      'self',
      status: CallParticipantStatus.accept,
    );
    expect(await manager.endIfPeerLeft('peer'), isFalse);
    store.state.activeCall.value = FakeCallInfo(
      callId: 'waiting',
      mediaType: CallMediaType.audio,
      inviteeIds: ['peer'],
    );
    store.state.selfInfo.value = FakeParticipant('self');
    expect(await manager.endIfPeerLeft('peer'), isFalse);
    expect(store.hangups, 0);
  });

  test('空名单、空白 ID、本人及超过九人不会请求 SDK，重复 ID 只占一个名额', () async {
    for (final ids in <List<String>>[
      [],
      [''],
      [' a'],
      ['self'],
      List.generate(9, (i) => '$i')
    ]) {
      expect(
          (await manager.calls(ids, CallMediaType.audio)).errorCode, isNot(0));
    }
    expect(store.starts, isEmpty);
    final params = CallParams(
        timeout: 12,
        chatGroupId: 'g',
        isEphemeralCall: true,
        cloudRecordPolicy: CloudRecordPolicy.enable,
        offlinePushTitle: '来电');
    expect(
        (await manager.calls(['a', 'a', ...List.generate(7, (i) => '$i')],
                CallMediaType.video, params))
            .errorCode,
        0);
    expect(store.starts.single.length, 8);
    expect(store.lastParams!.timeout, 45);
    expect(params.timeout, 12);
    expect(store.lastParams!.cloudRecordPolicy, CloudRecordPolicy.enable);
    expect(store.lastParams!.offlinePushTitle, '来电');
    expect(store.lastParams!.offlinePushDescription, '有人邀请你视频通话');
    expect(params.offlinePushDescription, isEmpty);
  });

  test('单聊普通呼叫补齐离线正文，保留已有的自定义正文', () async {
    await manager.calls(['peer'], CallMediaType.audio);
    expect(store.lastParams!.offlinePushDescription, '有人邀请你语音通话');
    await manager.calls(['peer'], CallMediaType.video,
        CallParams(offlinePushDescription: '自定义邀请'));
    expect(store.lastParams!.offlinePushDescription, '自定义邀请');
  });

  test('临时多人只选一人仍保留多人场景，无标识的两人通话继续单聊', () async {
    await manager.calls(['a'], CallMediaType.audio,
        CallParams(userData: GroupCallMetadata.temporaryMultiUserData));
    expect(
        GlobalState.instance.groupCall.value!.members
            .map((member) => member.id),
        ['self', 'a']);
    expect(GlobalState.instance.groupCall.value!.groupId, isEmpty);
    expect(
        store.lastParams!.userData, GroupCallMetadata.temporaryMultiUserData);
    await manager.calls(['a'], CallMediaType.audio);
    expect(GlobalState.instance.groupCall.value, isNull);
    expect(
        GroupCallMetadata.isTemporaryMulti(
            '{"zdoaCallScene":"multi","version":2}'),
        isFalse);
    expect(GroupCallMetadata.isTemporaryMulti('invalid'), isFalse);
    expect(groupAttributes.queries, isEmpty);
  });

  test('临时多人旧标记只接受 JSON 布尔值 true', () {
    expect(GroupCallMetadata.isTemporaryMulti('{"oaMultiCall":true}'), isTrue);
    for (final data in [
      '{}',
      '{"oaMultiCall":false}',
      '{"oaMultiCall":"true"}',
      '{"oaMultiCall":1}',
      '{"oaMultiCall":null}',
    ]) {
      expect(GroupCallMetadata.isTemporaryMulti(data), isFalse, reason: data);
    }
  });

  test('同群已有其他成员通话时拒绝发起，属性清空后允许重试', () async {
    final attempts = <String>[];
    manager.onGroupCallStarted = (_, _, _, _, attempt) async {
      attempts.add(attempt);
    };
    groupAttributes.attributes = FakeCallGroupAttributes.occupied;
    final params = CallParams(chatGroupId: 'g');

    final blocked = await manager.calls(['c'], CallMediaType.video, params);
    expect(blocked.errorCode, -1203);
    expect(store.starts, isEmpty);
    expect(attempts, isEmpty);
    expect(GlobalState.instance.groupCall.value, isNull);
    expect(groupAttributes.queries.single.$1, 'g');
    expect(groupAttributes.queries.single.$2, ['inner_attr_kit_info']);

    groupAttributes.attributes = const {};
    groupAttributes.code = 7008;
    expect((await manager.calls(['c'], CallMediaType.video, params)).errorCode,
        isNot(0));
    expect(store.starts, isEmpty);
    expect(attempts, isEmpty);

    groupAttributes.code = 0;
    expect((await manager.calls(['c'], CallMediaType.video, params)).errorCode,
        0);
    expect(store.starts, [['c']]);
    expect(attempts, hasLength(1));
  });

  test('单聊发起仅将 SDK 明确的账号通话占用转换为忙线，空闲后可重试', () async {
    for (final (code, message, expected) in [
      (101008, 'can not start call, already in call', -1203),
      (101008, null, -1203),
      (-1406, 'the call status from the IM server is not idle', -1203),
      (-1, ' Already in calling state ', -1203),
      (-1406, 'network connection lost', -1406),
      (-1, 'all invitees busy', -1),
      (-1, null, -1),
      (0, null, 0),
    ]) {
      store.operation = () async => CompletionHandler()
        ..errorCode = code
        ..errorMessage = message;
      final result = await manager.calls(['peer'], CallMediaType.audio);
      expect(result.errorCode, expected, reason: message);
      if (expected == code) expect(result.errorMessage, message);
      expect(GlobalState.instance.groupCall.value, isNull);
    }
    expect(store.starts, List.filled(8, ['peer']));
  });

  test('群属性迟于提交更新时，SDK 通用失败按已确认的原场次返回占用', () async {
    final attempts = <String>[];
    manager.onGroupCallStarted = (_, _, _, _, attempt) async {
      attempts.add(attempt);
    };
    final params = CallParams(chatGroupId: 'g');
    store.operation = () async => CompletionHandler()..errorCode = -1406;
    expect((await manager.calls(['c'], CallMediaType.audio, params)).errorCode,
        -1406);

    store.operation = () async {
      groupAttributes.attributes = FakeCallGroupAttributes.occupied;
      return CompletionHandler()..errorCode = -1406;
    };
    expect((await manager.calls(['c'], CallMediaType.audio, params)).errorCode,
        -1203);
    groupAttributes.attributes = const {};
    store.operation = () async => CompletionHandler()..errorCode = -1204;
    expect((await manager.calls(['c'], CallMediaType.audio, params)).errorCode,
        -1203);
    expect(attempts, isEmpty);
    expect(GlobalState.instance.groupCall.value, isNull);
    expect(store.starts, hasLength(3));
  });

  test('权限等待期间换账号、收到新来电或代次失效均不发起旧请求', () async {
    for (final mutate in <void Function()>[
      () => account = 'other',
      () => store.state.activeCall.value =
          FakeCallInfo(callId: 'incoming', mediaType: CallMediaType.audio),
      manager.invalidateDevicePreparation,
    ]) {
      account = 'self';
      store.state.activeCall.value = FakeCallInfo();
      final pending = Completer<PermissionType?>();
      permission = (_) => pending.future;
      final result = manager.calls(['a', 'b'], CallMediaType.audio);
      mutate();
      pending.complete(null);
      expect((await result).errorCode, isNot(0));
    }
    expect(store.starts, isEmpty);
  });

  test('横幅加入在权限前、授权返回和媒体暂停后复核跨端接听，空闲后可重试', () async {
    var allowed = false;
    var permissions = 0;
    var suspensions = 0;
    manager = CallManager.testing(
      store: store,
      accountId: () => account,
      requestPermission: (_) async {
        if (++permissions == 1) allowed = false;
        return null;
      },
      suspendGroupDevices: () async {
        if (++suspensions == 1) allowed = false;
      },
    );
    Future<CompletionHandler> join() => manager.join('room', canJoin: () => allowed);
    expect((await join()).errorCode, -1203);
    expect(permissions, 0);
    allowed = true;
    expect((await join()).errorCode, -1203);
    expect(suspensions, 0);
    allowed = true;
    expect((await join()).errorCode, -1203);
    expect(store.joins, isEmpty);
    expect(store.hangups, 0);
    allowed = true;
    expect((await join()).errorCode, 0);
    expect(store.joins, ['room']);
  });

  test('发起和加入共享准入守卫，未登录、忙线及拒绝权限不会加入', () async {
    account = '';
    expect((await manager.join('call')).errorCode, -1201);
    account = 'self';
    store.state.activeCall.value =
        FakeCallInfo(callId: 'active', mediaType: CallMediaType.audio);
    expect((await manager.join('call')).errorCode, -1203);
    store.state.activeCall.value = FakeCallInfo();
    permission = (_) async => PermissionType.microphone;
    expect((await manager.join('call')).errorCode, -1101);
    final pending = Completer<PermissionType?>();
    permission = (_) => pending.future;
    final starting = manager.calls(['a', 'b'], CallMediaType.audio);
    final joining = manager.join('different-call');
    pending.complete(null);
    expect((await joining).errorCode, -1203);
    expect((await starting).errorCode, 0);
    expect(store.starts.length, 1);
    expect(store.joins, isEmpty);
  });

  test('SDK 抛错返回失败并清除重呼参数，重复点击合并一次 SDK 操作', () async {
    store.operation = () async => throw StateError('native failure');
    expect((await manager.calls(['a', 'b'], CallMediaType.audio)).errorCode,
        -3301);
    expect(GlobalState.instance.groupCall.value, isNull);
    final pending = Completer<CompletionHandler>();
    store.operation = () => pending.future;
    final first = manager.calls(['a', 'b'], CallMediaType.audio);
    final repeated = manager.calls(['a', 'b'], CallMediaType.audio);
    await Future<void>.delayed(Duration.zero);
    expect(store.starts.length, 2);
    pending.complete(CompletionHandler());
    await Future.wait([first, repeated]);
  });

  test('追加邀请重新核对场次、去重排除已占成员，并把等待成员计入九人容量', () async {
    store.state.activeCall.value =
        FakeCallInfo(callId: 'active', mediaType: CallMediaType.audio);
    store.state.selfInfo.value =
        FakeParticipant('self', status: CallParticipantStatus.accept);
    store.state.allParticipants.value = [
      FakeParticipant('self', status: CallParticipantStatus.accept),
      ...List.generate(7, (i) => FakeParticipant('$i'))
    ];
    expect((await manager.invite(['a'], expectedCallId: 'old')).errorCode,
        isNot(0));
    expect(
        (await manager.invite(['a', 'b'], expectedCallId: 'active')).errorCode,
        101010);
    expect(
        (await manager
                .invite(['self', '0', 'a', 'a'], expectedCallId: 'active'))
            .errorCode,
        0);
    expect(store.invitations.single, ['a']);
    expect(store.lastInviteParams!.offlinePushDescription, '有人邀请你语音通话');
  });

  test('多人追加邀请同批共用新轮次，换场无整场标识时不沿用旧值', () async {
    const attempt = '0123456789abcdef0123456789abcdef';
    GlobalState.instance.groupCallSession.begin(
      callId: 'active',
      groupId: 'group',
      groupName: '',
      inviterId: 'peer',
      mediaType: CallMediaType.audio,
      memberIds: ['self', 'peer'],
      attemptId: attempt,
    );
    store.state.selfInfo.value =
        FakeParticipant('self', status: CallParticipantStatus.accept);
    for (final id in ['active', 'active', 'other']) {
      store.state.activeCall.value = FakeCallInfo(
        callId: id, mediaType: CallMediaType.audio, chatGroupId: 'group',
      );
      expect((await manager.invite(['a', 'b'], expectedCallId: id)).errorCode, 0);
    }
    expect(store.invitations, List.filled(3, ['a', 'b']));
    final data = store.inviteUserData;
    expect(data.map(GroupCallMetadata.attemptId), [attempt, attempt, null]);
    expect((jsonDecode(data.last) as Map).keys, ['oaGroupInviteAttempt']);
    final tags = data.map(GroupCallMetadata.groupInviteAttempt).toSet();
    expect(tags, hasLength(3));
    expect(tags, everyElement(matches(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    )));
  });

  test('追加邀请等待 SDK 返回时切换场次，旧结果不能报告成功', () async {
    store.state.activeCall.value =
        FakeCallInfo(callId: 'active', mediaType: CallMediaType.audio);
    store.state.selfInfo.value =
        FakeParticipant('self', status: CallParticipantStatus.accept);
    final pending = Completer<CompletionHandler>();
    store.operation = () => pending.future;
    final result = manager.invite(['a'], expectedCallId: 'active');
    manager.invalidateDevicePreparation();
    pending.complete(CompletionHandler());
    expect((await result).errorCode, -1203);
  });

  test('连续保存两批追加邀请，第二批等待第一批回包后独立提交', () async {
    store.state.activeCall.value =
        FakeCallInfo(callId: 'active', mediaType: CallMediaType.audio);
    store.state.selfInfo.value =
        FakeParticipant('self', status: CallParticipantStatus.accept);
    final pending = Completer<CompletionHandler>();
    store.operation = () => pending.future;
    final first = manager.invite(['a'], expectedCallId: 'active');
    final second = manager.invite(['b'], expectedCallId: 'active');
    await Future<void>.delayed(Duration.zero);
    expect(store.invitations, [['a']]);
    store.operation = null;
    pending.complete(CompletionHandler());
    expect((await first).errorCode, 0);
    expect((await second).errorCode, 0);
    expect(store.invitations, [['a'], ['b']]);
  });

  test('群主叫等候时也能邀请，八人等待占满，超时回调立即释放名额', () async {
    store.state.activeCall.value = FakeCallInfo(
      mediaType: CallMediaType.audio,
      chatGroupId: 'group',
      inviterId: 'self',
    );
    store.state.selfInfo.value = FakeParticipant('self');
    final invitees = List.generate(8, (i) => 'waiting-$i');
    final session = GlobalState.instance.groupCallSession;
    session.begin(
      callId: '',
      groupId: 'group',
      groupName: '',
      inviterId: 'self',
      mediaType: CallMediaType.audio,
      memberIds: ['self', ...invitees],
      attemptId: '0123456789abcdef0123456789abcdef',
    );
    store.state.allParticipants.value = [
      for (final id in invitees) FakeParticipant(id),
    ];

    expect((await manager.invite(['new'], expectedCallId: '')).errorCode, 101010);
    // 超时可先于 Store 从列表中删除该成员，提交需要立即释放占位。
    session.updateMember(invitees.first, GroupCallMemberStatus.noResponse);
    expect(manager.occupiedUserIds, {'self', ...invitees.skip(1)});
    store.operation = () async => throw StateError('SDK 邀请失败');
    expect((await manager.invite(['new'], expectedCallId: '')).errorCode, -3301);
    expect(manager.occupiedUserIds, {'self', ...invitees.skip(1)});
    store.operation = null;
    expect((await manager.invite(['new'], expectedCallId: '')).errorCode, 0);
    session.end('ended', CallEndReason.noResponse, isCaller: true);
    expect((await manager.invite(['other'], expectedCallId: '')).errorCode, 101002);
    expect(store.invitations, [['new'], ['new']]);
    expect(store.inviteUserData.map(GroupCallMetadata.attemptId),
        List.filled(2, '0123456789abcdef0123456789abcdef'));
    expect(store.inviteUserData.map(GroupCallMetadata.groupInviteAttempt).toSet(),
        hasLength(2));
  });

  test('群名仅在原账号和场次补齐，迟到查询结果不污染新通话', () async {
    store.state.activeCall.value = FakeCallInfo(
        callId: 'active', chatGroupId: 'g', mediaType: CallMediaType.audio);
    GlobalState.instance.groupCallSession.begin(
        callId: 'active',
        groupId: 'g',
        groupName: '',
        inviterId: 'other',
        mediaType: CallMediaType.audio,
        memberIds: ['self', 'other']);
    groupTitle = (_) async => '真实群名';
    await manager.refreshGroupCallTitle();
    expect(GlobalState.instance.groupCall.value!.groupName, '真实群名');
    GlobalState.instance.clearGroupCall();
    final pending = Completer<String?>();
    groupTitle = (_) => pending.future;
    final loading = manager.refreshGroupCallTitle();
    store.state.activeCall.value = FakeCallInfo(
        callId: 'next', chatGroupId: 'g', mediaType: CallMediaType.audio);
    pending.complete('旧资料');
    await loading;
    expect(GlobalState.instance.groupCallTitle('g'), isEmpty);
  });

  test('重呼 SDK 失败保留已结束的展示结果，后续可以再次重新发起', () async {
    await manager.calls(['a', 'b'], CallMediaType.audio);
    GlobalState.instance.groupCallSession
        .end('ended', CallEndReason.noResponse, isCaller: true);
    final ended = GlobalState.instance.groupCall.value;
    store.operation = () async => throw StateError('network failure');
    expect((await manager.retryGroupCall()).errorCode, -3301);
    expect(GlobalState.instance.groupCall.value, same(ended));
    expect(GlobalState.instance.groupCall.value!.canRetry, isTrue);
    store.operation = null;
    expect((await manager.retryGroupCall()).errorCode, 0);
    expect(store.lastParams!.offlinePushDescription, '有人邀请你语音通话');
    expect(GlobalState.instance.groupCall.value!.ended, isFalse);
  });

  for (final (groupId, code) in [('g', 0), ('g', -1203), ('', 0), ('', -1203)]) {
    final scene = groupId.isEmpty ? '临时多人' : '群聊';
    testWidgets('$scene重呼跨过旧结果截止后按 SDK 回包收尾（$code）', (tester) async {
      final params = groupId.isEmpty
          ? CallParams(userData: GroupCallMetadata.temporaryMultiUserData)
          : CallParams(chatGroupId: groupId);
      await manager.calls(['a'], CallMediaType.audio, params);
      final session = GlobalState.instance.groupCallSession;
      session.end('ended', CallEndReason.noResponse, isCaller: true);
      manager.retainGroupCallResult('ended');
      addTearDown(manager.clearGroupRequest);

      await tester.pump(const Duration(seconds: 5));
      store.operation = () async => CompletionHandler()..errorCode = -1203;
      expect((await manager.retryGroupCall()).errorCode, -1203);
      expect(session.value?.canRetry, isTrue);

      // 本次提交在截止前开始，SDK 成功仍进入新场次，迟到失败不能恢复旧结果。
      await tester.pump(const Duration(seconds: 4));
      final submitted = Completer<CompletionHandler>();
      store.operation = () => submitted.future;
      final retry = manager.retryGroupCall();
      await tester.pump();
      expect(store.starts, hasLength(3));
      await tester.pump(const Duration(seconds: 1));
      expect(session.value?.ended, isFalse);
      submitted.complete(CompletionHandler()..errorCode = code);
      expect((await retry).errorCode, code);
      if (code == 0) {
        expect(session.value?.ended, isFalse);
      } else {
        expect(session.value, isNull);
        expect((await manager.retryGroupCall()).errorCode, 101002);
      }
    });
  }

  test('超时选人暂存到重呼名单，确认新呼叫后才提交 SDK', () async {
    await manager.calls(['a', 'b'], CallMediaType.audio);
    final history = GlobalState.instance.groupCallSession;
    history.end('ended-call', CallEndReason.noResponse, isCaller: true);
    expect(manager.groupRetryParticipantIds('ended-call'), {'self', 'a', 'b'});
    expect(manager.saveGroupRetryInvitees('different-call', ['c']), isFalse);
    expect(manager.saveGroupRetryInvitees('ended-call', ['a']), isFalse);
    expect(
      manager.saveGroupRetryInvitees('ended-call', [
        'a',
        'b',
        'c',
        'd',
        'e',
        'f',
        'g',
        'h',
        'i',
      ]),
      isFalse,
    );
    expect(manager.saveGroupRetryInvitees('ended-call', ['a', 'c']), isTrue);
    expect(manager.groupRetryParticipantIds('ended-call'), {
      'self',
      'a',
      'c',
    });
    expect(history.value!.members.map((member) => member.id), [
      'self',
      'a',
      'b',
    ]);
    expect(store.starts, hasLength(1));
    expect(store.invitations, isEmpty);

    expect((await manager.retryGroupCall()).errorCode, 0);
    expect(store.starts.last, ['a', 'c']);
    expect(store.invitations, isEmpty);
    expect(manager.saveGroupRetryInvitees('ended-call', ['d']), isFalse);
  });

  test('全员未接重呼创建新请求，既不沿用 roomId 也不邀请已结束场次', () async {
    final starts = <List<Object>>[];
    final attempts = <String>[];
    manager.onGroupCallStarted = (group, caller, media, invitees, attemptId) async {
      starts.add([group, caller, media, invitees]);
      attempts.add(attemptId);
    };
    final expected = ['g', 'self', CallMediaType.video, ['a', 'b']];
    await manager.calls(['a', 'b'], CallMediaType.video,
        CallParams(chatGroupId: 'g', roomId: 'old-room'));
    expect(store.lastParams!.isEphemeralCall, isTrue);
    expect(starts, [expected]);
    GlobalState.instance.groupCallSession
        .end('ended-call', CallEndReason.noResponse, isCaller: true);
    expect((await manager.retryGroupCall()).errorCode, 0);
    expect(store.starts.length, 2);
    expect(store.lastParams!.roomId, isEmpty);
    expect(store.lastParams!.chatGroupId, 'g');
    expect(store.invitations, isEmpty);
    expect(starts, [expected, expected]);
    expect(attempts.toSet(), hasLength(2));
    expect(store.lastParams!.userData, contains(attempts.last));
    manager.clearGroupRequest();
    expect((await manager.retryGroupCall()).errorCode, isNot(0));
    expect(starts, [expected, expected]);
  });
}

/// 只记录交接投递，模拟没有确认或投递失败的主持人。
class _LeaveControl extends Fake implements GroupControlController {
  _LeaveControl({this.fail = false});

  /// 模拟本地投递直接抛错。
  final bool fail;

  /// 同场连点也只能提交一次交接。
  int transfers = 0;

  @override
  GroupControlState get value => GroupControlState(
      callId: 'old',
      sessionId: 'session',
      selfId: 'self',
      hostId: 'self',
      policyKnown: true,
      version: 0,
      allowSelfUnmute: true,
      allowVideo: true,
      muteAll: false,
      cameraAllClosed: false,
      microphoneOn: false,
      cameraOn: false);
  @override
  void prepareImmediateLeave() {
    transfers++;
    if (fail) throw StateError('会控投递失败');
  }
}
