import 'dart:async';
import 'dart:convert';

import 'package:app_core/app_core.dart' show ActionGuard;
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/call_ui_extension.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/calling_message_data_provider.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/join_in_group_call_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_actions_scope.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_group_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';

Map<String, Object?> _call({String media = 'audio'}) => {
      'business_type': 'callkit',
      'call_id': 'call-1',
      'call_media_type': media,
      'user_list': [
        {'userid': 'a'},
        {'userid': 'b'}
      ],
    };
Map<String, String> _attributes(Object? value) =>
    {'inner_attr_kit_info': jsonEncode(value)};

void main() {
  test('占用识别容许旧房间号和缺失媒体，加入横幅仍要求完整场次', () {
    final call = _call()..remove('call_media_type');
    expect(CallUIExtension.hasActiveGroupCall('group', _attributes(call)), isTrue);
    expect(CallUIExtension.parseGroupCallData(_attributes(call)), isNull);

    call.remove('call_id');
    call['group_id'] = 'group';
    for (final roomId in [42, '42', 'legacy-room']) {
      final legacy = _attributes({...call, 'room_id': roomId});
      expect(CallUIExtension.hasActiveGroupCall('group', legacy), isTrue);
      expect(CallUIExtension.hasActiveGroupCall('other', legacy), isFalse);
      expect(CallUIExtension.parseGroupCallData(legacy), isNull);
    }
    for (final roomId in [null, 0, '0', ' ']) {
      expect(
          CallUIExtension.hasActiveGroupCall(
              'group', _attributes({...call, 'room_id': roomId})),
          isFalse);
    }
  });

  test('仅接受有真实场次和已知媒体的腾讯通话群属性', () {
    for (final media in ['audio', 'video']) {
      final parsed =
          CallUIExtension.parseGroupCallData(_attributes(_call(media: media)))!;
      expect(parsed.callId, 'call-1');
      expect(parsed.userIds, ['a', 'b']);
      expect(parsed.mediaType,
          media == 'audio' ? CallMediaType.audio : CallMediaType.video);
    }
    for (final invalid in [
      null,
      [],
      'text',
      {..._call(), 'business_type': 'room'},
      {..._call(), 'call_id': null},
      {..._call(), 'call_id': ''},
      {..._call(), 'call_id': ' call-1'},
      {..._call(), 'call_id': 12},
      {..._call(), 'call_media_type': 'other'},
      {..._call(), 'call_media_type': null},
      {..._call(), 'user_list': null},
      {..._call(), 'user_list': []},
      {
        ..._call(),
        'user_list': [
          {'userid': 'a'}
        ]
      },
      {
        ..._call(),
        'user_list': [
          {'userid': 'a'},
          {'userid': 'a'}
        ]
      },
      {
        ..._call(),
        'user_list': [
          {'userid': 'a'},
          {'userid': 12}
        ]
      },
      {
        ..._call(),
        'user_list': [
          {'userid': 'a'},
          {'userid': ' b'}
        ]
      },
      {
        ..._call(),
        'user_list': [
          {'userid': 'a'},
          'b'
        ]
      },
    ]) {
      expect(CallUIExtension.parseGroupCallData(_attributes(invalid)), isNull);
    }
    expect(CallUIExtension.parseGroupCallData(null), isNull);
    expect(
        CallUIExtension.parseGroupCallData({'inner_attr_kit_info': '{broken'}),
        isNull);
  });

  test('去重不增加横幅人数，结束清空属性后不保留加入入口', () {
    final data = CallUIExtension.parseGroupCallData(_attributes({
      ..._call(),
      'user_list': [
        {'userid': 'a'},
        {'userid': 'b'},
        {'userid': 'b'}
      ],
    }))!;
    expect(data.userIds, ['a', 'b']);
    expect(() => data.userIds.add('c'), throwsUnsupportedError);
    expect(CallUIExtension.getJoinInGroupCallWidget('group', const {}),
        isA<SizedBox>());
    expect(CallUIExtension.getJoinInGroupCallWidget('', _attributes(_call())),
        isA<SizedBox>());
  });

  testWidgets('主叫或其他已入会成员离场后仍可加入原场次', (tester) async {
    final store = _CallStore();
    final login = _LoginStore('former');
    final device = ValueNotifier(const CallMessageDeviceState());
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    Widget banner({String groupId = 'group', String callId = 'call-1'}) =>
        _host(JoinInGroupCallWidget(
          userIDs: const ['remaining-a', 'remaining-b'],
          mediaType: CallMediaType.video,
          groupId: groupId,
          callId: callId,
          callStore: defaultTargetPlatform == TargetPlatform.ohos ? null : store,
          loginStore: login,
          deviceState: device,
          memberNameLoader: (_, __) async => '在席成员',
        ));
    try {
      await tester.pumpWidget(banner());
      await tester.pumpAndSettle();
      expect(find.text('立即加入'), findsNothing);

      // 超过重入时限的本机参会记录只能修正旧气泡，不能重新开放加入入口。
      device.value = const CallMessageDeviceState(
        pastGroupCalls: {'call-1': (groupId: 'group', accountId: 'former')},
      );
      await tester.pump();
      expect(find.text('立即加入'), findsNothing);
      expect(find.text('已加入'), findsNothing);

      device.value = const CallMessageDeviceState(
        joinedGroupCalls: {'call-1': (groupId: 'group', accountId: 'former')},
      );
      await tester.pump();
      expect(find.text('立即加入'), findsOneWidget);
      await tester.tap(find.bySemanticsIdentifier('tim.groupCallBanner.action'));
      expect(observer.calls, ['call-1']);
      expect(observer.mediaTypes, [CallMediaType.video]);
      expect(observer.activeParticipantAccounts, [null]);

      final priorAction =
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
      login.account = 'never-joined';
      priorAction();
      await tester.pump();
      expect(find.text('立即加入'), findsNothing);
      expect(observer.calls, ['call-1']);
      login.account = 'former';
      await tester.pumpWidget(banner(callId: 'another-call'));
      expect(find.text('立即加入'), findsNothing);
      await tester.pumpWidget(banner(groupId: 'another-group'));
      expect(find.text('立即加入'), findsNothing);
    } finally {
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
      device.dispose();
      store.dispose();
      login.dispose();
    }
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.ohos,
  }));

  testWidgets('单行横幅在跨端和本机接通后均显示只读已加入', (tester) async {
    final store = _CallStore();
    final login = _LoginStore('a');
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    try {
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.audio,
        groupId: 'group',
        callId: 'call-1',
        callStore: store,
        loginStore: login,
        memberNameLoader: (_, __) async => '杨洋阳（一只羊）',
      )));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(JoinInGroupCallWidget)),
          const Size(374, 60));
      expect(find.text('杨洋阳（一只羊）等2人正在语音通话'), findsOneWidget);
      expect(find.text('已加入'), findsOneWidget);
      expect(find.byType(TextButton), findsNothing);
      expect(find.text('立即加入'), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.byIcon(AppIcons.close), findsNothing);

      // 其他场次正在接通不能把当前横幅显示为已加入。
      store.state.selfInfo.value = _Participant(CallParticipantStatus.accept);
      store.state.activeCall.value = _CallInfo('other-call');
      await tester.pump();
      expect(find.text('已加入'), findsOneWidget);
      store.state.activeCall.value = _CallInfo('call-1');
      await tester.pump();
      expect(find.text('已加入'), findsOneWidget);
      await tester.tap(find.text('已加入'));
      expect(observer.calls, isEmpty);

      // SDK 结束后可保留 activeCall，必须同时核对本端成员状态。
      store.state.selfInfo.value = _Participant(CallParticipantStatus.none);
      await tester.pump();
      expect(find.text('已加入'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
      login.dispose();
    }
  });

  testWidgets('切换群场次后丢弃迟到姓名，查询失败保留真实成员标识', (tester) async {
    final store = _CallStore();
    final login = _LoginStore('a');
    final oldName = Completer<String?>();
    Future<String?> load(String group, String user) async {
      if (user == 'a') return oldName.future;
      throw StateError('无资料');
    }

    Widget banner(String callId, List<String> ids) =>
        _host(JoinInGroupCallWidget(
          userIDs: ids,
          mediaType: CallMediaType.video,
          groupId: 'group',
          callId: callId,
          callStore: store,
          loginStore: login,
          memberNameLoader: load,
        ));
    await tester.pumpWidget(banner('old', ['a', 'b']));
    login.account = 'c';
    await tester.pumpWidget(banner('new', ['c', 'd']));
    await tester.pumpAndSettle();
    oldName.complete('旧场成员');
    await tester.pumpAndSettle();
    expect(find.text('c等2人正在视频通话'), findsOneWidget);
    expect(find.textContaining('旧场成员'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
    login.dispose();
  });

  testWidgets('群名单已含被叫但本机仍振铃时可以接听同场邀请', (tester) async {
    final login = _LoginStore('b');
    final store = _CallStore();
    final device = ValueNotifier(const CallMessageDeviceState(
      localGroupBanner: (
        groupId: 'group',
        callId: 'call-1',
        accountId: 'b',
        callerId: 'a',
        mediaType: CallMediaType.audio,
        joined: false,
      ),
      groupAcceptedElsewhere: {'old-call': 'b', 'call-1': 'other-account'},
    ));
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    try {
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.audio,
        groupId: 'group',
        callId: 'call-1',
        callStore: defaultTargetPlatform == TargetPlatform.ohos ? null : store,
        loginStore: login,
        deviceState: device,
        memberNameLoader: (_, __) async => '甲',
      )));
      await tester.pumpAndSettle();
      final join = find.text('立即加入');
      expect(join, findsOneWidget);
      expect(find.text('已加入'), findsNothing);
      await tester.tap(join);
      expect(observer.calls, ['call-1']);
      if (defaultTargetPlatform != TargetPlatform.ohos) {
        // Flutter 引擎的等待状态可能先于本地横幅快照。
        store.state.activeCall.value = _CallInfo('call-1', inviterId: 'a');
        store.state.selfInfo.value =
            _Participant(CallParticipantStatus.waiting, id: 'b');
        final previous = device.value;
        device.value = const CallMessageDeviceState();
        await tester.pump();
        expect(join, findsOneWidget);
        device.value = previous;
      }
      // 同账号、同场的跨端接听回调到达后，即使旧快照仍显示振铃也撤下按钮。
      device.value = CallMessageDeviceState(
        localGroupBanner: device.value.localGroupBanner,
        groupAcceptedElsewhere: const {'call-1': 'b'},
      );
      await tester.pump();
      expect(join, findsNothing);
      expect(find.text('已加入'), findsOneWidget);
    } finally {
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
      device.dispose();
      store.dispose();
      login.dispose();
    }
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.ohos,
  }));

  testWidgets('鸿蒙未受邀成员看不到横幅，同账号收到本场邀请后才可加入', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.ohos;
    final login = _LoginStore('guest');
    final device = ValueNotifier(const CallMessageDeviceState());
    addTearDown(device.dispose);
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    try {
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.audio,
        groupId: 'group',
        callId: 'call-1',
        loginStore: login,
        deviceState: device,
        memberNameLoader: (_, __) async => '甲',
      )));
      await tester.pumpAndSettle();
      expect(find.text('甲等2人正在语音通话'), findsNothing);
      expect(find.text('立即加入'), findsNothing);
      device.value =
          const CallMessageDeviceState(invitedAccounts: {'call-1': 'guest'});
      await tester.pump();
      expect(find.text('甲等2人正在语音通话'), findsOneWidget);
      await tester.tap(find.text('立即加入'));
      expect(observer.calls, ['call-1']);
      expect(observer.mediaTypes, [CallMediaType.audio]);
      // 已确认跨设备接听时，旧的群名单还没有该成员也应立刻禁用。
      device.value = const CallMessageDeviceState(
        invitedAccounts: {'call-1': 'guest'},
        groupAcceptedElsewhere: {'call-1': 'guest'},
      );
      await tester.pump();
      expect(find.text('已加入'), findsOneWidget);
      expect(find.text('立即加入'), findsNothing);
      // 仅当前账号、当前代次且不在名单时，允许把同场离场信息交给加入入口。
      device.value = const CallMessageDeviceState(
        groupAcceptedElsewhere: {'call-1': 'guest'},
        remoteAcceptance: (account: 'guest', callId: 'call-1', revision: 3),
      );
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.audio,
        groupId: 'group',
        callId: 'call-1',
        loginStore: login,
        deviceState: device,
        confirmedDeparture: (account: 'guest', revision: 3),
        memberNameLoader: (_, __) async => '甲',
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即加入'));
      expect(observer.departure, (account: 'guest', revision: 3));
      device.value = const CallMessageDeviceState(
        groupAcceptedElsewhere: {'call-1': 'guest'},
        remoteAcceptance: (account: 'guest', callId: 'call-1', revision: 4),
      );
      await tester.pump();
      expect(find.text('已加入'), findsOneWidget);
      login.account = 'a';
      await tester.pumpAndSettle();
      expect(find.text('已加入'), findsOneWidget);
      device.value = const CallMessageDeviceState(connectedCallId: 'call-1');
      await tester.pump();
      expect(find.text('已加入'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
    } finally {
      debugDefaultTargetPlatformOverride = null;
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      login.dispose();
    }
  });

  testWidgets('已知异端接听群时核对实时名单，查询失败可重试，离场才放行', (tester) async {
    final im = TencentImSDKPlugin.v2TIMManager;
    final original = im.v2TIMGroupManager;
    final groups = _RosterQueries();
    im.v2TIMGroupManager = groups;
    addTearDown(() => im.v2TIMGroupManager = original);
    final login = _LoginStore('guest');
    final store = _CallStore();
    final device = ValueNotifier(const CallMessageDeviceState(
      remoteAcceptance: (account: 'guest', callId: 'pc', revision: 5),
      joinedGroupCalls: {'pc': (groupId: 'previous', accountId: 'guest')},
    ));
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    var now = DateTime(2026);
    try {
      await tester.pumpWidget(_host(MessageActionsScope(
        config: null,
        showActions: (_, __, ___, ____, _____) {},
        onMessagesChanged: (_) {},
        actionGuard: ActionGuard(now: () => now),
        child: JoinInGroupCallWidget(
          userIDs: const ['a', 'b'],
          mediaType: CallMediaType.video,
          groupId: 'group',
          callId: 'target',
          previousParticipantId: 'guest',
          callStore: store,
          loginStore: login,
          memberNameLoader: (_, __) async => '甲',
          deviceState: device,
        ),
      )));
      await tester.pumpAndSettle();
      final button = find.text('立即加入');
      final occupied = _attributes({
        ..._call(),
        'call_id': 'pc',
        'user_list': [{'userid': 'guest'}, {'userid': 'b'}],
      });
      await tester.tap(button);
      await tester.tap(button);
      expect(groups.requests, hasLength(1));
      groups.requests.single.complete(occupied);
      await tester.pumpAndSettle();
      expect(find.text('当前正在通话中，无法加入其他通话'), findsOneWidget);
      expect(observer.calls, isEmpty);

      // 新请求先报告异常，旧的空闲回包不能越过新一轮校验。
      now = now.add(const Duration(milliseconds: 500));
      await tester.tap(button);
      now = now.add(const Duration(milliseconds: 500));
      await tester.tap(button);
      expect(groups.requests, hasLength(3));
      groups.requests[2].complete({'inner_attr_kit_info': '{'});
      groups.requests[1].complete({});
      await tester.pumpAndSettle();
      expect(find.text('无法确认通话状态，请稍后重试'), findsOneWidget);
      expect(observer.calls, isEmpty);

      // 手机没有参加过原群，只有本轮 PC 接听前的群来电资料。
      var elapsed = Duration.zero;
      device.value = CallMessageDeviceState(
        remoteAcceptance: (account: 'guest', callId: 'pc', revision: 6),
        remoteBusy: (groupId: 'previous', elapsed: () => elapsed),
      );
      await tester.tap(button);
      groups.requests.last.complete({});
      await tester.pumpAndSettle();
      expect(observer.calls, isEmpty);
      elapsed = const Duration(seconds: 5);
      now = now.add(const Duration(milliseconds: 500));
      await tester.tap(button);
      groups.requests.last.complete(occupied);
      await tester.pumpAndSettle();
      expect(observer.calls, isEmpty);

      // PC 挂断后原群仍有两人通话，允许手机加入目标群。
      now = now.add(const Duration(milliseconds: 500));
      await tester.tap(button);
      groups.requests.last.complete(_attributes({..._call(), 'call_id': 'pc'}));
      await tester.pumpAndSettle();
      expect(observer.calls, ['target']);
    } finally {
      AppToast.dismiss();
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      device.dispose();
      store.dispose();
      login.dispose();
    }
  });

  testWidgets('PC 接听单聊后手机空闲，点击另一群不发布加入事件，挂断后放行', (tester) async {
    final store = _CallStore();
    final login = _LoginStore('guest');
    const remote = (account: 'guest', callId: 'A', revision: 1);
    var elapsed = const Duration(seconds: 5);
    final device = ValueNotifier(CallMessageDeviceState(
      remoteAcceptance: remote,
      remoteBusy: (groupId: null, elapsed: () => elapsed),
    ));
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    try {
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.audio,
        groupId: 'group',
        callId: 'B',
        previousParticipantId: 'guest',
        callStore: store,
        loginStore: login,
        memberNameLoader: (_, __) async => '甲',
        deviceState: device,
      )));
      await tester.pumpAndSettle();
      final button = find.text('立即加入');
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('当前正在通话中，无法加入其他通话'), findsOneWidget);
      elapsed = const Duration(minutes: 59);
      await tester.tap(button);
      expect(observer.calls, isEmpty);
      elapsed = const Duration(hours: 1);
      expect(device.value.blocksOtherCall('guest', 'B'), isFalse);
      elapsed = const Duration(seconds: 11);
      device.value = const CallMessageDeviceState(remoteAcceptance: remote);
      await tester.tap(button);
      expect(observer.calls, ['B']);
    } finally {
      AppToast.dismiss();
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      device.dispose();
      store.dispose();
      login.dispose();
    }
  });

  testWidgets('挂断漏推先查本人，刚接听、断网、占用和迟到结果不放行，明确空闲仅加入一次', (tester) async {
    final store = _CallStore();
    final login = _LoginStore('guest');
    const remote = (account: 'guest', callId: 'A', revision: 1);
    final device = ValueNotifier(const CallMessageDeviceState());
    final observer = _JoinObserver();
    var elapsed = const Duration(seconds: 1);
    var checks = 0;
    var gate = Completer<bool?>();
    final snapshot = CallMessageDeviceState(
      remoteAcceptance: remote,
      remoteBusy: (groupId: null, elapsed: () => elapsed),
      recheckRemoteIdle: () async {
        checks++;
        final idle = await gate.future;
        if (idle == true && device.value.remoteAcceptance == remote) {
          device.value = const CallMessageDeviceState(remoteAcceptance: remote);
        }
        return idle;
      },
    );
    device.value = snapshot;
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    try {
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.video,
        groupId: 'group',
        callId: 'B',
        previousParticipantId: 'guest',
        callStore: store,
        loginStore: login,
        memberNameLoader: (_, __) async => '甲',
        deviceState: device,
      )));
      await tester.pumpAndSettle();
      final button = find.text('立即加入');
      await tester.tap(button);
      expect(checks, 0);
      elapsed = const Duration(seconds: 8);
      for (final result in <bool?>[null, false, true, true]) {
        gate = Completer<bool?>();
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(button);
        await tester.tap(button);
        expect(observer.calls, isEmpty);
        if (checks == 3) {
          device.value = const CallMessageDeviceState(
            remoteAcceptance: (account: 'guest', callId: 'C', revision: 2),
          );
        }
        gate.complete(result);
        await tester.pumpAndSettle();
        if (checks == 3) device.value = snapshot;
      }
      expect(checks, 4);
      expect(observer.calls, ['B']);
    } finally {
      AppToast.dismiss();
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      device.dispose();
      store.dispose();
      login.dispose();
    }
  });

  testWidgets('点击时复查异场接通，结束后保留的历史接听记录不影响加入', (tester) async {
    final store = _CallStore();
    final login = _LoginStore('guest');
    final device = ValueNotifier(const CallMessageDeviceState());
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    try {
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.audio,
        groupId: 'group',
        callId: 'target',
        previousParticipantId: 'guest',
        callStore: store,
        loginStore: login,
        memberNameLoader: (_, __) async => '甲',
        deviceState: device,
      )));
      await tester.pumpAndSettle();
      // 模拟按下与抬起之间另一场接通，尚未收到重建帧。
      final tap = tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
      device.value = const CallMessageDeviceState(connectedCallId: 'other');
      tap();
      await tester.pumpAndSettle();
      expect(find.text('当前正在通话中，无法加入其他通话'), findsOneWidget);
      expect(observer.calls, isEmpty);
      device.value = const CallMessageDeviceState(
        remoteAcceptance: (account: 'guest', callId: 'past', revision: 1),
      );
      store.state.activeCall.value = _CallInfo('other');
      store.state.selfInfo.value = _Participant(CallParticipantStatus.accept, id: 'guest');
      tap();
      expect(observer.calls, isEmpty);
      store.state.selfInfo.value = _Participant(CallParticipantStatus.none, id: 'guest');
      tap();
      expect(observer.calls, ['target']);
    } finally {
      AppToast.dismiss();
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      device.dispose();
      store.dispose();
      login.dispose();
    }
  });

  testWidgets('未参会成员可加入，已接通后只读，退出登录后隐藏', (tester) async {
    final store = _CallStore();
    final login = _LoginStore('guest');
    final device = ValueNotifier(
        const CallMessageDeviceState(invitedAccounts: {'old-call': 'guest'}));
    addTearDown(device.dispose);
    final semantics = tester.ensureSemantics();
    final summary = find.text('甲等2人正在视频通话');
    final action = find.bySemanticsIdentifier('tim.groupCallBanner.action');
    final observer = _JoinObserver();
    TUIEventBus.shared.subscribe('call.startJoin', null, observer);
    try {
      await tester.pumpWidget(_host(JoinInGroupCallWidget(
        userIDs: const ['a', 'b'],
        mediaType: CallMediaType.video,
        groupId: 'group',
        callId: 'call-1',
        callStore: store,
        loginStore: login,
        memberNameLoader: (_, __) async => '甲',
        deviceState: device,
      )));
      await tester.pumpAndSettle();
      expect(summary, findsNothing);
      expect(action, findsNothing);
      device.value =
          const CallMessageDeviceState(invitedAccounts: {'call-1': 'guest'});
      await tester.pump();
      expect(summary, findsOneWidget);
      expect(action, findsOneWidget);
      final staleAction =
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
      await tester.tap(find.text('立即加入'));
      expect(observer.calls, ['call-1']);
      expect(observer.mediaTypes, [CallMediaType.video]);
      expect(observer.activeParticipantAccounts, [null]);
      store.state.activeCall.value = _CallInfo('call-1');
      store.state.selfInfo.value =
          _Participant(CallParticipantStatus.accept, id: 'guest');
      await tester.pump();
      expect(find.text('已加入'), findsOneWidget);
      final joined = find.bySemanticsIdentifier('tim.groupCallBanner.status');
      expect(joined, findsOneWidget);
      expect(tester.getSemantics(joined).getSemanticsData().hasAction(
          SemanticsAction.tap), isFalse);
      await tester.tap(find.text('已加入'));
      staleAction();
      expect(observer.calls, ['call-1']);

      // 切换账号后，旧按钮不能用新账号发起请求。
      login.account = 'other-account';
      staleAction();
      await tester.pump();
      expect(observer.calls, ['call-1']);
      expect(summary, findsNothing);
      expect(find.text('立即加入'), findsNothing);
      login.account = 'guest';
      store.state.selfInfo.value =
          _Participant(CallParticipantStatus.none, id: 'guest');
      await tester.pump();
      expect(summary, findsOneWidget);
      expect(find.text('立即加入'), findsOneWidget);

      // 即使登出后的第一帧尚未渲染，旧按钮也不能提交加入请求。
      final lastAction =
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;
      login.account = null;
      lastAction();
      await tester.pump();
      expect(observer.calls, ['call-1']);
      expect(summary, findsNothing);
      expect(action, findsNothing);
    } finally {
      semantics.dispose();
      TUIEventBus.shared.unsubscribe('call.startJoin', null, observer);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
      login.dispose();
    }
  }, variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));
}

Widget _host(Widget child) => MaterialApp(
      builder: (_, child) => AppToast.host(child!),
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(body: Center(child: SizedBox(width: 374, child: child))),
    );

/// 控制原群名单返回顺序，确认只查询已知的异端接听群。
final class _RosterQueries extends V2TIMGroupManager {
  /// 每次请求独立完成，便于回放旧名单晚于重试到达。
  final requests = <Completer<Map<String, String>>>[];

  @override
  Future<V2TimValueCallback<Map<String, String>>> getGroupAttributes({
    required String groupID,
    List<String>? keys,
  }) async {
    expect(groupID, 'previous');
    expect(keys, ['inner_attr_kit_info']);
    final pending = Completer<Map<String, String>>();
    requests.add(pending);
    return V2TimValueCallback(code: 0, desc: '', data: await pending.future);
  }
}

final class _CallInfo extends Fake implements CallInfo {
  _CallInfo(this.callId, {this.inviterId = 'a'});
  @override
  final String callId;

  @override
  final String inviterId;
}

final class _Participant extends Fake implements CallParticipantInfo {
  _Participant(this.status, {this.id = 'a'});
  @override
  final CallParticipantStatus status;
  @override
  final String id;
}

/// 固定 SDK 登录资料并允许显式模拟退出，不触发真实登录接口。
final class _LoginStore extends ChangeNotifier implements LoginStore {
  _LoginStore(this._account);

  /// 模拟当前账号；空值表示退出登录，驱动横幅权限立即失效。
  String? _account;

  /// 先切换身份再通知视图，允许测试上一帧按钮的二次权限校验。
  set account(String? value) {
    _account = value;
    notifyListeners();
  }

  @override
  LoginState get loginState => LoginState(
        loginStatus:
            _account == null ? LoginStatus.unlogin : LoginStatus.logined,
        loginUserInfo: _account == null ? null : UserProfile(userID: _account!),
      );

  @override
  dynamic noSuchMethod(Invocation call) => super.noSuchMethod(call);
}

final class _CallState extends Fake implements CallState {
  @override
  final ValueNotifier<CallInfo> activeCall =
      ValueNotifier<CallInfo>(_CallInfo(''));
  @override
  final ValueNotifier<CallParticipantInfo> selfInfo =
      ValueNotifier<CallParticipantInfo>(
          _Participant(CallParticipantStatus.none));
}

final class _CallStore extends Fake implements CallStore {
  @override
  final _CallState state = _CallState();
  void dispose() {
    state.activeCall.dispose();
    state.selfInfo.dispose();
  }
}

final class _JoinObserver implements TUIObserver {
  /// 最近一次本地加入事件携带的离场确认。
  Object? departure;
  final calls = <String>[];
  final mediaTypes = <CallMediaType>[];
  final activeParticipantAccounts = <String?>[];
  @override
  void onNotify(String event, String? key, NotifyParams? params) {
    calls.add(params!.data!['callId'] as String);
    departure = params.data!['confirmedDeparture'];
    mediaTypes.add(params.data!['mediaType'] as CallMediaType);
    activeParticipantAccounts.add(
        params.data!['activeParticipantAccount'] as String?);
  }
}
