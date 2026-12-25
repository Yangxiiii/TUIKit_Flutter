import 'dart:convert';

import 'package:app_api/app_api_models.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:app_ui/app_ui.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/call_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/system_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/text_message_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/calling_message_data_provider.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/group_call_record_message.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_utils.dart';

/// 依据发起或终态的字段约束构造可由消息列表解析的测试记录。
MessageInfo _message(String id, String reporter,
    {int revision = 1,
    int seconds = 12,
    String mediaType = 'video',
    String group = '',
    String caller = 'caller',
    String? attendee,
    String? sender,
    String? attemptId,
    List<String>? participantIds,
    GroupCallRecordOutcome outcome = GroupCallRecordOutcome.completed,
    Map<String, GroupCallRecordOutcome> outcomes = const {}}) {
  final started = outcome == GroupCallRecordOutcome.started;
  final data = GroupCallRecordData(
      callId: started ? '' : 'call',
      groupId: group,
      callerId: caller,
      calleeId: attendee ?? (group.isEmpty ? 'peer' : ''),
      reporterId: reporter,
      participantIds: participantIds ??
          (started && group.isEmpty
              ? const ['caller', 'peer']
              : const ['caller', 'peer', 'third']),
      mediaType: mediaType,
      outcome: outcome,
      attemptId: attemptId,
      outcomesByUserId: outcomes,
      durationSeconds: started ? 0 : seconds,
      endedAtMs: started || outcome == GroupCallRecordOutcome.joined ? 0 : 1000 + revision,
      revision: started ? 0 : revision);
  return MessageInfo(
      msgID: id,
      from: MessageSenderInfo(userID: sender ?? reporter),
      to: group.isEmpty ? data.calleeId : group,
      status: MessageStatus.sendSuccess,
      conversationType:
          group.isEmpty ? ConversationType.c2c : ConversationType.group,
      messageType: MessageType.custom,
      messagePayload:
          CustomMessagePayload(customData: jsonEncode(data.toJson())));
}

void main() {
  for (final group in ['', 'group']) {
    test('${group.isEmpty ? '临时多人' : '群聊'}终态只接管同次邀请的原位置，保留真实消息和历史顺序', () {
      MessageInfo start(String id) => _message(id, 'caller',
          attemptId: id,
          group: group,
          outcome: GroupCallRecordOutcome.started)
        ..timestamp = 10;
      final first = start('first');
      final next = start('next');
      final text = MessageInfo(msgID: 'text', timestamp: 10);
      final result = _message('end', 'peer', group: group, attemptId: 'first')
        ..timestamp = 80;
      final source = [result, next, text, first];
      final history = GroupCallRecordMessage.visibleMessages(source, 'peer');
      final order = CallBubbleOrder();
      final rows = order.apply(source, history, 'peer', (row) => row.timestamp);
      expect(rows, [next, text, result]);
      expect(order.displayTime(result), 10);
      expect(order.isUpdate(result), isTrue);
      expect(order.isUpdate(next), isFalse);
      expect(result.timestamp, 80);
      expect(history, [result, next, text]);
    });
  }

  test('临时多人双方只看最后一轮，旧时长及整场结果乱序到达不覆盖新拒接', () {
    final first = _message('first', 'peer', seconds: 30);
    final refused = _message('second', 'peer', revision: 2,
        seconds: 30, outcome: GroupCallRecordOutcome.rejected);
    final end = _message('end', 'caller', seconds: 80, outcomes: {
      'peer': GroupCallRecordOutcome.completed,
    });
    final last = _message('last', 'peer', revision: 3, seconds: 50);
    for (final viewer in ['caller', 'peer']) {
      for (final list in [
        [first, refused, end],
        [end, refused, first],
        [refused, first, end],
      ]) {
        final result = GroupCallRecordMessage.visibleMessages(list, viewer);
        expect(result, [refused]);
        expect(GroupCallRecordMessage.content(
            GroupCallRecordMessage.fromMessage(result.single, viewer)!, viewer),
            viewer == 'caller' ? '对方已拒绝' : '已拒绝');
        expect(GroupCallRecordMessage.visibleMessages([last, ...list], viewer), [last]);
      }
    }
  });

  test('本人最后一轮无回执时用主叫明确的邀请结果，群主叫仍看整场时长', () {
    for (final group in ['group', '']) {
      final first = _message('first', 'peer', group: group, seconds: 30);
      final end = _message('end', 'caller', group: group,
          revision: 2, seconds: 80,
          outcomes: {'peer': GroupCallRecordOutcome.unanswered});
      for (final list in [[first, end], [end, first]]) {
        for (final viewer in ['peer', 'caller']) {
          final visible = GroupCallRecordMessage.visibleMessages(list, viewer);
          final record = GroupCallRecordMessage.fromMessage(visible.single, viewer)!;
          expect(GroupCallRecordMessage.content(record, viewer),
              viewer == 'peer' ? '未接听' : group.isEmpty ? '无人接听' : '通话时长 01:20');
        }
      }
    }
  });

  test('中途成员离场后再次超时，旧定向时长不能盖过后续本人结果', () {
    final ended = _message('ended', 'caller', group: 'group', attendee: 'peer',
        participantIds: ['caller', 'peer'], revision: 2, seconds: 30);
    final missed = _message('missed', 'peer', group: 'group', revision: 3,
        seconds: 30, outcome: GroupCallRecordOutcome.unanswered);
    for (final list in [[ended, missed], [missed, ended]]) {
      expect(GroupCallRecordMessage.visibleMessages(list, 'peer'), [missed]);
    }
  });

  test('可信同场个人或定向参会历史可以恢复群通话重入资格', () {
    bool canRejoin(List<MessageInfo> messages,
            {String viewer = 'peer', String group = 'group', String call = 'call'}) =>
        GroupCallRecordMessage.hasJoinedGroupCall(messages,
            viewerId: viewer, groupId: group, callId: call);
    final own = _message('own', 'peer', group: 'group', seconds: 0);
    final attendance = _message('attendance', 'caller',
        group: 'group', attendee: 'peer', participantIds: ['caller', 'peer'],
        outcome: GroupCallRecordOutcome.joined, seconds: 0);
    final invitation = _message('start', 'caller', group: 'group',
        attemptId: 'attempt', outcome: GroupCallRecordOutcome.started);
    final missed = _message('missed', 'peer', group: 'group',
        outcome: GroupCallRecordOutcome.unanswered, seconds: 0);
    final interruptedBeforeJoin = _message('interrupted', 'peer', group: 'group',
        outcome: GroupCallRecordOutcome.interrupted, seconds: 0);
    final invalidSender = _message('other', 'peer', group: 'group', sender: 'third');
    final local = _message('local', 'peer', group: 'group', caller: '',
        participantIds: ['peer'], outcome: GroupCallRecordOutcome.interrupted, seconds: 0)
      ..status = MessageStatus.localImported
      ..isSentBySelf = true;

    expect(canRejoin([own]), isTrue);
    expect(canRejoin([attendance]), isTrue);
    expect(canRejoin([local]), isTrue);
    expect(canRejoin([invitation, missed, interruptedBeforeJoin, invalidSender]), isFalse);
    expect(canRejoin([own], call: 'old-call'), isFalse);
    expect(canRejoin([own], group: 'other-group'), isFalse);
    expect(canRejoin([attendance], viewer: 'third'), isFalse);
  });

  test('主叫定向的中途参会记录在同一气泡展示接通和累计时长', () {
    final joined = _message('attendance', 'caller',
        group: 'group',
        attendee: 'peer',
        participantIds: ['caller', 'peer'],
        seconds: 0,
        outcome: GroupCallRecordOutcome.joined);
    final left = _message('attendance', 'caller',
        group: 'group',
        attendee: 'peer',
        participantIds: ['caller', 'peer'],
        revision: 2,
        seconds: 27);
    expect(
        GroupCallRecordMessage.content(
            GroupCallRecordMessage.fromMessage(joined, 'peer')!, 'peer'),
        '已接听');
    expect(
        GroupCallRecordMessage.content(
            GroupCallRecordMessage.fromMessage(left, 'peer')!, 'peer'),
        '通话时长 00:27');
    expect(GroupCallRecordMessage.fromMessage(left, 'third'), isNull);
    expect(GroupCallRecordMessage.fromMessage(left, 'caller'), isNull);
    expect(
        GroupCallRecordMessage.visibleMessages([joined, left], 'peer'), [left]);
  });
  testWidgets('主叫先挂断，中途成员优先展示本人完整时长，兼容旧中断记录和乱序', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final own = _message('own', 'peer',
        group: 'group', mediaType: 'audio', seconds: 35);
    final earlier = _message('earlier', 'caller',
        group: 'group', attendee: 'peer', participantIds: ['caller', 'peer'],
        mediaType: 'audio', outcome: GroupCallRecordOutcome.joined, seconds: 0);
    // 主叫与本人独立计时，两端的版本号不能直接比较。
    for (final outcome in [
      GroupCallRecordOutcome.completed,
      GroupCallRecordOutcome.interrupted,
    ]) {
      final partial = _message('partial', 'caller',
          group: 'group', attendee: 'peer', participantIds: ['caller', 'peer'],
          mediaType: 'audio', revision: 2, seconds: 12, outcome: outcome);
      for (final list in [
        [partial, own, earlier],
        [own, earlier, partial],
        [earlier, partial, own],
      ]) {
        final visible = GroupCallRecordMessage.visibleMessages(list, 'peer');
        expect(visible, [own]);
        final display = CallingMessageDataProvider(
            visible.single, context, viewerId: 'peer');
        expect(display.content, '通话时长 00:35');
        expect(display.conversationPreview(), '通话时长 00:35');
      }
      // 没有本人结果时仍保留原始记录，其他群成员看不到定向时长。
      expect(GroupCallRecordMessage.visibleMessages([partial], 'peer'), [partial]);
      expect(GroupCallRecordMessage.visibleMessages([partial, own], 'third'), isEmpty);
    }
  });

  test('重入和同秒结算保留实际参会状态，已确认的本人中断仍显示中断', () {
    final ended = _message('ended', 'caller',
        group: 'group', attendee: 'peer', participantIds: ['caller', 'peer'],
        revision: 2, seconds: 12);
    final rejoined = _message('rejoined', 'caller',
        group: 'group', attendee: 'peer', participantIds: ['caller', 'peer'],
        revision: 3, seconds: 12, outcome: GroupCallRecordOutcome.joined);
    final abnormal = _message('abnormal', 'peer', group: 'group',
        seconds: 12, outcome: GroupCallRecordOutcome.interrupted);
    final shorter = _message('shorter', 'peer', group: 'group', seconds: 8);
    final missed = _message('missed', 'peer', group: 'group',
        seconds: 0, outcome: GroupCallRecordOutcome.unanswered);

    // 旧个人结果不覆盖新一轮入场，短时长和未接通也不抹去已累计的区间。
    for (final own in [shorter, missed]) {
      expect(GroupCallRecordMessage.visibleMessages([own, ended], 'peer'), [ended]);
    }
    expect(GroupCallRecordMessage.visibleMessages(
        [rejoined, abnormal, ended], 'peer'), [rejoined]);
    expect(GroupCallRecordMessage.visibleMessages([ended, abnormal], 'peer'), [abnormal]);
    expect(GroupCallRecordMessage.content(
        GroupCallRecordMessage.fromMessage(abnormal, 'peer')!, 'peer'),
        '通话中断 00:12');
  });

  testWidgets('无主叫的本机记录只对本人可见，可由同场的较新个人记录替换', (tester) async {
    final local = _message('local', 'peer',
        group: 'group', caller: '', participantIds: ['peer'])
      ..status = MessageStatus.localImported
      ..isSentBySelf = true;
    final saved = GroupCallRecordMessage.fromMessage(local, 'peer')!;
    expect(GroupCallRecordMessage.content(saved, 'peer'), '通话时长 00:12');
    expect(GroupCallRecordMessage.fromMessage(local, 'caller'), isNull);
    final later = _message('later', 'peer', group: 'group', revision: 2);
    expect(GroupCallRecordMessage.visibleMessages([later, local], 'peer'),
        [later]);

    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox.shrink();
    })));
    final display = CallingMessageDataProvider(local, context, viewerId: 'peer');
    expect(display.isOutgoingCall, isTrue);
    expect(MessageUtil.avatarSender(local, context, call: display).userId,
        'peer');
  });

  test('多人未接通时主叫按超时、拒绝、忙线汇总，被叫仍看本人结果', () {
    const busy = GroupCallRecordOutcome.busy;
    const rejected = GroupCallRecordOutcome.rejected;
    const unanswered = GroupCallRecordOutcome.unanswered;
    for (final group in ['group', '']) {
      for (final (third, fourth, label) in [
        (rejected, unanswered, '无人接听'),
        (busy, rejected, '对方已拒绝'),
        (busy, busy, '忙线未接听'),
      ]) {
        final message = _message('failure', 'caller',
            group: group,
            seconds: 0,
            participantIds: ['caller', 'peer', 'third', 'fourth'],
            outcome: busy,
            outcomes: {'peer': busy, 'third': third, 'fourth': fourth});
        expect(
            GroupCallRecordMessage.content(
                GroupCallRecordMessage.fromMessage(message, 'caller')!,
                'caller'),
            label);
        expect(
            GroupCallRecordMessage.content(
                GroupCallRecordMessage.fromMessage(message, 'peer')!, 'peer'),
            '忙线未接听');
      }
    }
    for (final (outcome, seconds, label) in [
      (GroupCallRecordOutcome.cancelled, 0, '已取消'),
      (GroupCallRecordOutcome.completed, 12, '通话时长 00:12'),
    ]) {
      final message = _message('result', 'caller',
          group: 'group',
          seconds: seconds,
          outcome: outcome,
          outcomes: {'peer': unanswered, 'third': rejected});
      expect(
          GroupCallRecordMessage.content(
              GroupCallRecordMessage.fromMessage(message, 'caller')!, 'caller'),
          label);
    }
  });

  test('同场优先本人最高版本，乱序回放和远端时长不覆盖个人累计时长', () {
    final own1 = _message('own-1', 'peer');
    final own2 = _message('own-2', 'peer', revision: 2, seconds: 20);
    final remote = _message('remote', 'caller', revision: 9, seconds: 60);
    for (final list in [
      [own1, remote, own2],
      [own2, own1, remote],
      [remote, own1, own2]
    ]) {
      expect(GroupCallRecordMessage.visibleMessages(list, 'peer').single.msgID,
          'own-2');
    }
    expect(GroupCallRecordMessage.fromMessage(remote, 'peer'), isNull);
    expect(GroupCallRecordMessage.visibleMessages([remote], 'peer'), isEmpty);
    final ownData = GroupCallRecordMessage.fromMessage(own2, 'peer')!;
    expect(GroupCallRecordMessage.content(ownData, 'peer'), '通话时长 00:20');
    final long = GroupCallRecordMessage.fromMessage(
        _message('long', 'peer', group: 'group', seconds: 3601), 'peer')!;
    expect(GroupCallRecordMessage.content(long, 'peer'), '通话时长 01:00:01');
    final text = MessageInfo(msgID: 'text', messageType: MessageType.text);
    expect(
        GroupCallRecordMessage.visibleMessages([own1, text, own2], 'peer')
            .map((message) => message.msgID),
        ['text', 'own-2']);
  });

  test('临时多人被叫逐一离场时，主叫按单聊显示各自时长', () {
    const attempt = 'same-attempt';
    const completed = GroupCallRecordOutcome.completed;
    const interrupted = GroupCallRecordOutcome.interrupted;
    for (final (callee, seconds, outcome, label) in [
      ('peer', 12, completed, '通话时长 00:12'),
      ('third', 27, interrupted, '通话中断 00:27'),
    ]) {
      final start = _message('start', 'caller',
          attendee: callee,
          participantIds: ['caller', callee],
          attemptId: attempt,
          outcome: GroupCallRecordOutcome.started);
      final personal = _message('personal', callee,
          attendee: callee,
          attemptId: attempt,
          seconds: seconds,
          outcome: outcome);
      final end = _message('room-end', 'caller',
          attendee: callee,
          attemptId: attempt,
          revision: 9,
          seconds: 40);
      final rejoined = _message('personal-2', callee,
          attendee: callee,
          attemptId: attempt,
          revision: 2,
          seconds: seconds + 5,
          outcome: outcome);

      // 首位离场时整场结果尚未到达，原发起气泡已经由该成员的终态替换。
      expect(
          GroupCallRecordMessage.visibleMessages([start, personal], 'caller'),
          [personal]);
      final record = GroupCallRecordMessage.fromMessage(personal, 'caller')!;
      expect(GroupCallRecordMessage.content(record, 'caller'), label);
      expect(GroupCallRecordMessage.content(record, callee), label);
      final otherCallee = callee == 'peer' ? 'third' : 'peer';
      expect(GroupCallRecordMessage.fromMessage(personal, otherCallee), isNull);
      expect(GroupCallRecordMessage.fromMessage(personal, 'outsider'), isNull);
      // 主叫稍后挂断或历史乱序时，整场时长不能覆盖已收到的个人结果。
      expect(
          GroupCallRecordMessage.visibleMessages(
              [end, start, personal], 'caller'),
          [personal]);
      expect(
          GroupCallRecordMessage.visibleMessages(
              [personal, start, end], 'caller'),
          [personal]);
      expect(GroupCallRecordMessage.visibleMessages([start, end], 'caller'),
          [end]);
      expect(
          GroupCallRecordMessage.visibleMessages(
              [rejoined, end, personal, start], 'caller'),
          [rejoined]);
    }
  });

  testWidgets('临时多人一人接通三秒后离场，另一人超时的单聊不显示整场时长', (tester) async {
    const results = {
      'peer': GroupCallRecordOutcome.completed,
      'third': GroupCallRecordOutcome.unanswered,
    };
    // 主叫继续等到另一人超时，整场时长与已接听成员的个人时长不同。
    final timeout = _message('timeout', 'caller',
        attendee: 'third', mediaType: 'audio', seconds: 30, outcomes: results);
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(
        body: CallMessageWidget(
          message: timeout,
          viewerId: 'caller',
          isSelf: true,
          maxWidth: 390,
          config: ChatMessageListConfig(),
        ),
      ),
    ));
    final context = tester.element(find.byType(Scaffold));
    final caller =
        CallingMessageDataProvider(timeout, context, viewerId: 'caller');
    expect(caller.content, '无人接听');
    expect(caller.conversationPreview(), '[语音通话] 无人接听');
    expect(find.text('无人接听'), findsOneWidget);
    expect(find.byIcon(AppIcons.phone2), findsOneWidget);
    final missed =
        CallingMessageDataProvider(timeout, context, viewerId: 'third');
    expect(missed.conversationPreview(), '[语音通话] 未接听');

    // 同一场的另一条单聊仍优先显示被叫本人报告的三秒。
    final left = _message('left', 'peer', mediaType: 'audio', seconds: 3);
    final end = _message('end', 'caller',
        mediaType: 'audio', seconds: 30, outcomes: results);
    for (final viewer in ['caller', 'peer']) {
      final visible =
          GroupCallRecordMessage.visibleMessages([left, end], viewer);
      final display =
          CallingMessageDataProvider(visible.single, context, viewerId: viewer);
      expect(display.conversationPreview(), '[语音通话] 通话时长 00:03');
    }
  });

  testWidgets('临时多人已接通时按当前被叫展示未接通原因，缺少个人结果沿用旧记录', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    for (final (outcome, fallback) in [
      (GroupCallRecordOutcome.completed, '通话时长 00:12'),
      (GroupCallRecordOutcome.interrupted, '通话中断 00:12'),
    ]) {
      for (final (result, text, type) in [
        (GroupCallRecordOutcome.unanswered, '无人接听', CallProtocolType.timeout),
        (GroupCallRecordOutcome.rejected, '对方已拒绝', CallProtocolType.reject),
        (GroupCallRecordOutcome.busy, '忙线未接听', CallProtocolType.lineBusy),
        (GroupCallRecordOutcome.cancelled, '已取消', CallProtocolType.cancel),
        (null, fallback, CallProtocolType.hangup),
      ]) {
        final message = _message('end', 'caller', outcome: outcome, outcomes: {
          'third': GroupCallRecordOutcome.completed,
          if (result != null) 'peer': result,
        });
        final display =
            CallingMessageDataProvider(message, context, viewerId: 'caller');
        expect(display.conversationPreview(), '[视频通话] $text');
        expect(display.protocolType, type);
      }
    }
  });

  for (final (media, prefix) in [('audio', '[语音通话]'), ('video', '[视频通话]')]) {
    testWidgets('临时多人$prefix手机接通后，单聊跨端记录与发起摘要一致', (tester) async {
      final device = ValueNotifier(const CallMessageDeviceState());
      addTearDown(device.dispose);
      final key = GlobalKey();
      final config = ChatMessageListConfig(callMessageDeviceState: device);
      Future<void> show(MessageInfo message) => tester.pumpWidget(MaterialApp(
            theme: AppThemeFactory.create(
                const AppNormalColorScheme(), Brightness.light),
            home: Scaffold(
              body: CallMessageWidget(
                key: key,
                message: message,
                viewerId: 'peer',
                isSelf: false,
                maxWidth: 390,
                config: config,
              ),
            ),
          ));
      String preview(MessageInfo message) => CallingMessageDataProvider(
            message,
            key.currentContext!,
            viewerId: 'peer',
          ).conversationPreview(null, device.value);

      final start = _message('start', 'caller',
          mediaType: media,
          attemptId: 'a',
          outcome: GroupCallRecordOutcome.started);
      final synced = _message('synced', 'peer',
          mediaType: media,
          attemptId: 'a',
          seconds: 0,
          outcome: GroupCallRecordOutcome.otherDeviceAccepted);
      const connected = CallMessageDeviceState(
        connectedCallId: 'call',
        connectedAttempt: 'a',
        invitedAccounts: {'call': 'peer'},
      );

      // 消息列表先收到跨端结果，摘要仍指向发起记录。本机接通后已挂载的气泡也要更新。
      await show(GroupCallRecordMessage.visibleMessages([start, synced], 'peer')
          .single);
      expect(find.text('已在其它设备接听'), findsOneWidget);
      device.value = connected;
      await tester.pump();
      expect(preview(start), '$prefix 已接听');
      expect(find.text('已接听'), findsOneWidget);
      expect(preview(synced), '$prefix 已接听');

      // 接通后才收到主叫汇总，旧版记录可能缺少请求标识，仍能按账号和场次核对。
      final summary = _message('summary', 'caller',
          mediaType: media,
          outcomes: const {'peer': GroupCallRecordOutcome.otherDeviceAccepted});
      await show(summary);
      expect(find.text('已接听'), findsOneWidget);
      expect(preview(summary), '$prefix 已接听');

      // 真实时长接管跨端提示，即使该提示比挂断消息更晚到达。
      final ended = _message('end', 'peer', mediaType: media, attemptId: 'a');
      await show(GroupCallRecordMessage.visibleMessages([ended, synced], 'peer')
          .single);
      expect(find.text('通话时长 00:12'), findsOneWidget);
      expect(preview(ended), '$prefix 通话时长 00:12');

      // PC 接听、切号、其他场次及同场新邀请均不能借用本次接通状态。
      await show(synced);
      for (final state in const [
        CallMessageDeviceState(
            invitedAccounts: {'call': 'peer'},
            acceptedElsewhereAttempts: {'a'},
            groupAcceptedElsewhere: {'call': 'peer'}),
        CallMessageDeviceState(connectedCallId: 'call'),
        CallMessageDeviceState(
            connectedCallId: 'call', invitedAccounts: {'call': 'other'}),
        CallMessageDeviceState(
            connectedCallId: 'next',
            connectedAttempt: 'a',
            invitedAccounts: {'call': 'peer', 'next': 'peer'}),
        CallMessageDeviceState(
            connectedCallId: 'call',
            connectedAttempt: 'next',
            invitedAccounts: {'call': 'peer'}),
      ]) {
        device.value = state;
        await tester.pump();
        expect(find.text('已在其它设备接听'), findsOneWidget);
        expect(preview(synced), '$prefix 已在其它设备接听');
      }
    });
  }

  testWidgets('同一临时多人请求的主叫气泡和摘要按被叫分别显示接听', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox();
    })));
    const attempt = 'shared-request';
    for (final peer in ['peer', 'third']) {
      final current = _message('current', 'caller',
          attendee: peer,
          participantIds: ['caller', peer],
          attemptId: attempt,
          outcome: GroupCallRecordOutcome.started);
      final legacy = MessageInfo(
        msgID: 'legacy',
        from: MessageSenderInfo(userID: 'caller'),
        to: peer,
        status: MessageStatus.sendSuccess,
        conversationType: ConversationType.c2c,
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
          customData: jsonEncode(GroupCallStartData(
            groupId: '',
            callerId: 'caller',
            mediaType: 'video',
            inviteeIds: [peer],
            attemptId: attempt,
          ).toJson()),
        ),
      );
      // 场次接通标识对所有受邀者相同，单独使用它无法确认当前对端。
      for (final message in [current, legacy]) {
        final display = CallingMessageDataProvider(message, context,
            viewerId: 'caller');
        expect(display.contentForAcceptedAttempt(attempt), '发起通话');
        expect(display.conversationPreview(attempt), '[视频通话] 发起通话');
        const device = CallMessageDeviceState(
          connectedCallId: 'call',
          connectedAttempt: attempt,
          outgoingMultiAcceptance: (
            accountId: 'caller',
            attemptId: attempt,
            peerIds: {'peer'},
          ),
        );
        final expected = peer == 'peer' ? '已接听' : '发起通话';
        expect(display.contentForAcceptedAttempt(attempt, deviceState: device),
            expected);
        expect(display.conversationPreview(attempt, device),
            '[视频通话] $expected');
        for (final (sender, request) in [
          ('other-account', attempt),
          ('caller', 'previous-request'),
        ]) {
          expect(
              display.contentForAcceptedAttempt(attempt,
                  deviceState: CallMessageDeviceState(
                    outgoingMultiAcceptance: (
                      accountId: sender,
                      attemptId: request,
                      peerIds: {peer},
                    ),
                  )),
              '发起通话');
        }
        // 被叫接通自己的设备时继续使用本机邀请证据。
        final incoming = CallingMessageDataProvider(message, context,
            viewerId: peer);
        expect(incoming.contentForAcceptedAttempt(attempt), '已接听');
      }
    }
  });

  test('忙线文案一致，中断仅显示本人的累计时长', () {
    const busy = GroupCallRecordOutcome.busy;
    const interrupted = GroupCallRecordOutcome.interrupted;
    for (final group in ['', 'group']) {
      final busyMessage = _message('busy', 'caller',
          group: group,
          participantIds: ['caller', 'peer'],
          outcome: busy,
          outcomes: {'peer': busy});
      for (final viewer in ['caller', 'peer']) {
        expect(
            GroupCallRecordMessage.content(
                GroupCallRecordMessage.fromMessage(busyMessage, viewer)!,
                viewer),
            '忙线未接听');
      }
      final remote = _message('remote', 'caller',
          group: group,
          attemptId: 'attempt',
          outcome: interrupted,
          outcomes: {'peer': interrupted});
      final start = _message('start', 'caller',
          group: group,
          attemptId: 'attempt',
          outcome: GroupCallRecordOutcome.started);
      final own = _message('own', 'peer',
          group: group, attemptId: 'attempt', outcome: interrupted);
      expect(GroupCallRecordMessage.fromMessage(remote, 'peer'), isNull);
      expect(GroupCallRecordMessage.visibleMessages([start, remote], 'peer'),
          [start]);
      expect(
          GroupCallRecordMessage.visibleMessages([start, remote, own], 'peer'),
          [own]);
      expect(
          GroupCallRecordMessage.content(
              GroupCallRecordMessage.fromMessage(own, 'peer')!, 'peer'),
          '通话中断 00:12');
    }
  });

  test('真实sender、群归属和单聊主被叫边界不可由自定义载荷绕过', () {
    expect(
        GroupCallRecordMessage.fromMessage(
            _message('spoof', 'caller', sender: 'third'), 'peer'),
        isNull);
    expect(
        GroupCallRecordMessage.visibleMessages(
            [_message('pair', 'caller')], 'third'),
        isEmpty);
    final group = _message('group', 'peer', group: 'group');
    expect(GroupCallRecordMessage.fromMessage(group, 'peer'), isNotNull);
    expect(GroupCallRecordMessage.fromMessage(group, 'third'), isNull);
    expect(GroupCallRecordMessage.fromMessage(group, 'outsider'), isNull);
    group.to = 'different-group';
    expect(GroupCallRecordMessage.fromMessage(group, 'peer'), isNull);
    final ordinary = MessageInfo(msgID: 'text', messageType: MessageType.text);
    expect(
        GroupCallRecordMessage.visibleMessages([ordinary], 'peer'), [ordinary]);
  });

  testWidgets('两人临时多人记录保留多人身份，旧群广播不向未邀请者显示', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox();
    })));
    final record = CallingMessageDataProvider(_message('own', 'peer'), context,
        viewerId: 'peer');
    expect(record.isTemporaryMultiParty, isTrue);
    expect(record.content, '通话时长 00:12');
    final invalid = CallingMessageDataProvider(_message('own', 'peer'), context,
        viewerId: 'third');
    expect(invalid.excludeFromHistory, isTrue);
    final legacy = MessageInfo(
        from: MessageSenderInfo(userID: 'caller'),
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
            customData: jsonEncode({
          'groupID': 'group',
          'inviteeList': ['peer'],
          'actionType': 1,
          'data': jsonEncode({'businessID': 'av_call', 'call_type': 1}),
        })));
    final hidden =
        CallingMessageDataProvider(legacy, context, viewerId: 'third');
    expect(hidden.excludeFromHistory, isTrue);
    expect(hidden.content, isEmpty);
  });
  testWidgets('群视频本人未接听的气泡和摘要不显示时长，接通后零秒中断仍显示时长', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    for (final (outcome, expected) in [
      (GroupCallRecordOutcome.unanswered, '未接听'),
      (GroupCallRecordOutcome.interrupted, '通话中断 00:00'),
    ]) {
      final message = _message('own', 'peer',
          group: 'group', seconds: 0, outcome: outcome);
      final display =
          CallingMessageDataProvider(message, context, viewerId: 'peer');
      expect(display.content, expected);
      expect(display.conversationPreview(), expected);
    }
  });

  test('群通话已接通的被叫等待本人终态，未接被叫使用自身邀请结果', () {
    final start = _message('start', 'caller',
        group: 'group',
        attemptId: 'attempt',
        outcome: GroupCallRecordOutcome.started);
    final caller = _message('caller-record', 'caller',
        group: 'group',
        attemptId: 'attempt',
        outcomes: {
          'peer': GroupCallRecordOutcome.completed,
          'third': GroupCallRecordOutcome.unanswered,
        });
    final peer = _message('peer-record', 'peer',
        group: 'group', attemptId: 'attempt', seconds: 20);
    expect(GroupCallRecordMessage.fromMessage(caller, 'peer'), isNull);
    expect(GroupCallRecordMessage.visibleMessages([start, caller], 'peer'),
        [start]);
    expect(
        GroupCallRecordMessage.visibleMessages([start, caller, peer], 'peer'),
        [peer]);
    expect(
        GroupCallRecordMessage.content(
            GroupCallRecordMessage.fromMessage(peer, 'peer')!, 'peer'),
        '通话时长 00:20');
    final third = GroupCallRecordMessage.fromMessage(caller, 'third')!;
    expect(GroupCallRecordMessage.content(third, 'third'), '未接听');
  });

  test('旧发起气泡被同场个人终态覆盖，其他请求独立展示', () {
    MessageInfo start(String id) => MessageInfo(
        msgID: id,
        from: MessageSenderInfo(userID: 'caller'),
        to: 'group',
        conversationType: ConversationType.group,
        status: MessageStatus.sendSuccess,
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
            customData: jsonEncode(GroupCallStartData(
          groupId: 'group',
          callerId: 'caller',
          mediaType: 'video',
          inviteeIds: ['peer', 'third'],
          attemptId: id,
        ).toJson())));
    for (final (outcome, callerText, calleeText) in [
      (GroupCallRecordOutcome.cancelled, '已取消', '对方已取消'),
      (GroupCallRecordOutcome.unanswered, '无人接听', '未接听'),
      (GroupCallRecordOutcome.rejected, '对方已拒绝', '已拒绝'),
      (GroupCallRecordOutcome.interrupted, '通话中断 00:12', '通话中断 00:12'),
    ]) {
      final caller = _message('caller-result', 'caller',
          group: 'group', attemptId: 'current', outcome: outcome);
      final peer = _message('peer-result', 'peer',
          group: 'group', attemptId: 'current', outcome: outcome);
      expect(
          GroupCallRecordMessage.content(
              GroupCallRecordMessage.fromMessage(caller, 'caller')!, 'caller'),
          callerText);
      expect(
          GroupCallRecordMessage.content(
              GroupCallRecordMessage.fromMessage(peer, 'peer')!, 'peer'),
          calleeText);
      final previousPeer = _message('old-result', 'peer',
          group: 'group', attemptId: 'current', outcome: outcome, revision: 1);
      final latestPeer = _message('latest-result', 'peer',
          group: 'group', attemptId: 'current', outcome: outcome, revision: 2);
      expect(
          GroupCallRecordMessage.visibleMessages([
            start('previous'),
            start('current'),
            previousPeer,
            latestPeer
          ], 'peer')
              .map((message) => message.msgID),
          ['previous', 'latest-result']);
    }
    final elsewhere = _message('elsewhere', 'peer',
        group: 'group',
        attemptId: 'current',
        outcome: GroupCallRecordOutcome.otherDeviceAccepted,
        seconds: 0,
        revision: 9);
    final complete =
        _message('complete', 'peer', group: 'group', attemptId: 'current');
    expect(
        GroupCallRecordMessage.content(
            GroupCallRecordMessage.fromMessage(elsewhere, 'peer')!, 'peer'),
        '已在其它设备接听');
    expect(
        GroupCallRecordMessage.visibleMessages([elsewhere, complete], 'peer')
            .single,
        complete);
  });

  test('新协议发起和个人结果乱序到达时也只显示一条', () {
    for (final group in ['group', '']) {
      final pending = _message('pending', 'caller',
          group: group,
          attemptId: 'current',
          outcome: GroupCallRecordOutcome.started);
      final next = _message('next', 'caller',
          group: group,
          attemptId: 'next',
          outcome: GroupCallRecordOutcome.started);
      final result =
          _message('result', 'peer', group: group, attemptId: 'current');
      expect(
          GroupCallRecordMessage.visibleMessages([pending], 'peer'), [pending]);
      expect(GroupCallRecordMessage.visibleMessages([pending], 'outsider'),
          isEmpty);
      for (final messages in [
        [pending, result, next],
        [result, pending, next]
      ]) {
        expect(GroupCallRecordMessage.visibleMessages(messages, 'peer'),
            [result, next]);
      }
    }
  });

  testWidgets('仅同场同账号的跨设备证据覆盖参会气泡和摘要', (tester) async {
    final device = ValueNotifier(const CallMessageDeviceState());
    addTearDown(device.dispose);
    final contextKey = GlobalKey();
    Future<void> show(MessageInfo message) => tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(body: KeyedSubtree(
        key: contextKey,
        child: CallMessageWidget(
          message: message,
          viewerId: 'peer',
          isSelf: false,
          maxWidth: 390,
          config: ChatMessageListConfig(callMessageDeviceState: device),
        ),
      )),
    ));

    final started = _message('pending', 'caller',
        group: 'group',
        attemptId: 'attempt',
        outcome: GroupCallRecordOutcome.started);
    await show(started);
    expect(find.text('发起通话'), findsOneWidget);
    device.value = const CallMessageDeviceState(
        connectedCallId: 'call', connectedAttempt: 'attempt');
    await tester.pump();
    expect(find.text('已接听'), findsOneWidget);
    device.value = const CallMessageDeviceState(
      acceptedElsewhereAttempts: {'attempt'},
    );
    await tester.pump();
    expect(find.text('已在其它设备接听'), findsOneWidget);
    String preview(MessageInfo message) => CallingMessageDataProvider(
          message,
          contextKey.currentContext!,
          viewerId: 'peer',
        ).conversationPreview(null, device.value);
    expect(preview(started), '已在其它设备接听');

    final joined = _message('attendance', 'caller',
        group: 'group',
        attendee: 'peer',
        participantIds: ['caller', 'peer'],
        outcome: GroupCallRecordOutcome.joined,
        seconds: 0);
    device.value = const CallMessageDeviceState();
    await show(joined);
    expect(find.text('已接听'), findsOneWidget);
    expect(preview(joined), '已接听');
    device.value = const CallMessageDeviceState(connectedCallId: 'call');
    await tester.pump();
    expect(find.text('已接听'), findsOneWidget);
    device.value = const CallMessageDeviceState();
    await tester.pump();
    expect(find.text('已接听'), findsOneWidget);

    device.value = const CallMessageDeviceState(
      connectedCallId: 'different-call',
      groupAcceptedElsewhere: {'call': 'different-account', 'old-call': 'peer'},
    );
    await tester.pump();
    expect(find.text('已接听'), findsOneWidget);
    device.value = const CallMessageDeviceState(
      groupAcceptedElsewhere: {'call': 'peer'},
    );
    await tester.pump();
    expect(find.text('已在其它设备接听'), findsOneWidget);
    expect(preview(joined), '已在其它设备接听');
    device.value = const CallMessageDeviceState(
      connectedCallId: 'call',
      groupAcceptedElsewhere: {'call': 'peer'},
    );
    await tester.pump();
    expect(find.text('已接听'), findsOneWidget);

    final historicalHandoff = _message('old-handoff', 'peer',
        group: 'group',
        outcome: GroupCallRecordOutcome.otherDeviceAccepted,
        seconds: 0);
    device.value = const CallMessageDeviceState();
    await show(historicalHandoff);
    expect(find.text('已在其它设备接听'), findsOneWidget);
    // 冷启动没有在席快照，登录后恢复的参会记录必须同时匹配账号、群和场次。
    for (final (account, group, call) in [
      ('other', 'group', 'call'),
      ('peer', 'other', 'call'),
      ('peer', 'group', 'other'),
      ('peer', 'group', 'call'),
    ]) {
      device.value = CallMessageDeviceState(
        joinedGroupCalls: {call: (groupId: group, accountId: account)},
      );
      await tester.pump();
      final expected = account == 'peer' && group == 'group' && call == 'call'
          ? '已接听'
          : '已在其它设备接听';
      expect(find.text(expected), findsOneWidget);
      expect(preview(historicalHandoff), expected);
    }
    // 一小时后只有历史接听事实。本人正常时长晚到时仍由真实终态接管。
    device.value = const CallMessageDeviceState(
      pastGroupCalls: {'call': (groupId: 'group', accountId: 'peer')},
    );
    await tester.pump();
    expect(find.text('已接听'), findsOneWidget);
    expect(preview(historicalHandoff), '已接听');
    // 主叫汇总中的个人结果也可能保留旧版跨端文案，仍只修正查看者自己的结果。
    final summary = _message('summary', 'caller',
        group: 'group',
        outcomes: const {'peer': GroupCallRecordOutcome.otherDeviceAccepted});
    await show(summary);
    expect(find.text('已接听'), findsOneWidget);
    expect(preview(summary), '已接听');
    final completed = _message('finished', 'peer', group: 'group');
    await show(completed);
    expect(find.text('通话时长 00:12'), findsOneWidget);
    expect(preview(completed), '通话时长 00:12');
    await show(historicalHandoff);
    // 同一场的下一次邀请确实在其他设备接听时，不能用先前参会经历覆盖。
    device.value = const CallMessageDeviceState(
      joinedGroupCalls: {'call': (groupId: 'group', accountId: 'peer')},
      groupAcceptedElsewhere: {'call': 'peer'},
    );
    await tester.pump();
    expect(find.text('已在其它设备接听'), findsOneWidget);
    expect(preview(historicalHandoff), '已在其它设备接听');
    const localBanner = (
      groupId: 'group',
      callId: 'call',
      accountId: 'peer',
      callerId: 'caller',
      mediaType: CallMediaType.video,
      joined: true,
    );
    device.value = CallMessageDeviceState(localGroupBanner: localBanner);
    await tester.pump();
    expect(find.text('已接听'), findsOneWidget);
    expect(preview(historicalHandoff), '已接听');
    device.value = const CallMessageDeviceState(
      connectedCallId: 'call',
      invitedAccounts: {'call': 'other-account'},
    );
    await tester.pump();
    expect(find.text('已在其它设备接听'), findsOneWidget);

    device.value = const CallMessageDeviceState(
      groupAcceptedElsewhere: {'call': 'peer'},
    );
    await show(_message('attendance', 'caller',
        group: 'group',
        attendee: 'peer',
        participantIds: ['caller', 'peer'],
        revision: 2));
    expect(find.text('通话时长 00:12'), findsOneWidget);
  });

  testWidgets('群个人结果复用左右气泡，不变成系统提示也不误拨单人', (tester) async {
    var dialed = 0;
    final pickerTypes = <CallMediaType?>[];
    final accepted = ValueNotifier<String?>('current');
    addTearDown(accepted.dispose);
    for (final allowCallActions in [false, true]) {
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
          body: CallMessageWidget(
            message: _message('group-own', 'peer',
                group: 'group', attemptId: 'current'),
            viewerId: 'peer',
            isSelf: false,
            maxWidth: 390,
            allowCallActions: allowCallActions,
            config: ChatMessageListConfig(
              acceptedCallAttempt: accepted,
              onGroupCallBubbleTap: (_, media) => pickerTypes.add(media),
            ),
            onCallMessageClick: (_, __) => dialed++,
          ),
        ),
      ));
      expect(find.text('通话时长 00:12'), findsOneWidget);
      expect(find.byType(TextMessageWidget), findsOneWidget);
      expect(find.byType(SystemMessageWidget), findsNothing);
      await tester.tap(find.bySemanticsIdentifier('tim.message.call.group-own'));
      expect(dialed, 0);
      expect(pickerTypes, allowCallActions ? [CallMediaType.video] : isEmpty);
    }
  });
}
