import 'dart:convert';
import 'package:app_ui/app_ui.dart' show AppUserAvatarScope;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/calling_message_data_provider.dart'
    show CallBubbleOrder, CallProtocolType;
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';

void main() {
  test('单聊同秒发起后收到文字，迟到的结束记录只接管本场位置', () {
    MessageInfo signal(String id, String? call, int action, {bool end = false}) =>
        MessageInfo(
          msgID: id,
          to: 'peer',
          timestamp: end ? 100 : 10,
          conversationType: ConversationType.c2c,
          status: MessageStatus.sendSuccess,
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(customData: jsonEncode({
            'actionType': action,
            if (call != null) 'inviteID': call,
            'inviter': 'me',
            'data': {
              'businessID': 'rtc_call',
              'call_type': 1,
              if (end) 'call_end': 90,
            },
          })),
        );
    final text = MessageInfo(msgID: 'text', timestamp: 10);
    final start = signal('start', 'first', 1);
    final next = signal('redial', 'second', 1);
    final legacy = signal('legacy', null, 1);
    final order = CallBubbleOrder();
    List<MessageInfo> show(List<MessageInfo> source) =>
        order.apply(source, source, 'me', (row) => row.timestamp);

    // 接听晚于挂断到达，取消、拒绝和超时也不能留下等待气泡。
    final accepted = signal('accepted', 'first', 3);
    final ended = signal('ended', 'first', 1, end: true);
    expect(show([accepted, ended, next, text, start, legacy]),
        [next, text, ended, legacy]);
    expect(order.displayTime(ended), 10);
    expect(ended.timestamp, 100);
    for (final action in [2, 4, 5]) {
      final result = signal('end-$action', 'first', action);
      expect(show([result, next, text, start]), [next, text, result]);
      expect(order.isUpdate(result), isTrue);
    }
    final missing = signal('unknown', null, 1, end: true);
    expect(show([missing, text, legacy]), [missing, text, legacy]);
    expect(order.isUpdate(missing), isFalse);
  });

  testWidgets('双端接听和拒绝只覆盖同场被叫的气泡与摘要', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox.shrink();
    })));
    const device = CallMessageDeviceState(directResults: {
      'accepted': (
        accountId: 'callee',
        peerId: 'caller',
        handoff: DirectCallHandoff.accepted,
      ),
      'rejected': (
        accountId: 'callee',
        peerId: 'caller',
        handoff: DirectCallHandoff.rejected,
      ),
    });
    CallingMessageDataProvider signal(
      String id,
      int action, {
      String viewer = 'callee',
      String peer = 'caller',
      String? declaredId,
      Object? seconds = 9,
      bool started = false,
    }) =>
        CallingMessageDataProvider(
          MessageInfo(
            from:
                MessageSenderInfo(userID: viewer == 'callee' ? 'callee' : peer),
            to: viewer == 'callee' ? peer : 'callee',
            isSentBySelf: true,
            conversationType: ConversationType.c2c,
            messageType: MessageType.custom,
            messagePayload: CustomMessagePayload(
                customData: jsonEncode({
              'actionType': action,
              'inviteID': id,
              'inviter': peer,
              'inviteeList': ['callee'],
              'data': {
                'businessID': 'rtc_call',
                'call_type': 1,
                if (action == 1 && !started && seconds != null)
                  'call_end': seconds,
                'data': {
                  'inviter': peer,
                  'cmd': action == 1 && !started ? 'hangup' : 'audioCall',
                  if (declaredId != null) 'call_id': declaredId,
                },
              },
            })),
          ),
          context,
          viewerId: viewer,
        );

    for (final (id, action, expected) in [
      ('accepted', 1, '通话时长 00:09'),
      ('accepted', 3, '已在其它设备接听'),
      ('rejected', 4, '已在其它设备拒绝'),
    ]) {
      final call = signal(id, action);
      expect(call.usesDeviceState, isTrue);
      expect(
          call.contentForAcceptedAttempt(null, deviceState: device), expected);
      expect(call.conversationPreview(null, device), '[语音通话] $expected');
    }
    // 同一动作也可表示发起。先到的发起消息保留接听提示，挂断后迟到的回调不能恢复提示。
    final start = signal('accepted', 1, started: true);
    expect(start.conversationPreview(null, device), '[语音通话] 已在其它设备接听');
    final finished = signal('accepted', 1);
    expect(finished.conversationPreview(), '[语音通话] 通话时长 00:09');
    expect(finished.conversationPreview(null, device), '[语音通话] 通话时长 00:09');
    // 挂断与接听回调乱序时仍以挂断记录为准，零秒和无有效时长的旧记录要区分。
    final ended = AppLocalization.of(context).callEndedTheCall;
    for (final seconds in [0, null, -1, 'invalid']) {
      final call = signal('accepted', 1, seconds: seconds);
      final expected = seconds == 0 ? '通话时长 00:00' : ended;
      expect(call.replacesDirectAcceptance('accepted'), isTrue);
      expect(call.replacesDirectAcceptance('other'), isFalse);
      expect(
          call.contentForAcceptedAttempt(null, deviceState: device), expected);
      expect(call.conversationPreview(null, device), '[语音通话] $expected');
    }
    expect(
        signal('rejected', 4, viewer: 'caller')
            .conversationPreview(null, device),
        '[语音通话] 对方已拒绝');
    expect(
        signal('rejected', 4, peer: 'different')
            .conversationPreview(null, device),
        '[语音通话] 已拒绝');
    expect(
        signal('rejected', 4, declaredId: 'different')
            .conversationPreview(null, device),
        '[语音通话] 已拒绝');
    expect(
        signal('legacy-invite', 4, declaredId: 'rejected')
            .conversationPreview(null, device),
        '[语音通话] 已在其它设备拒绝');
  });

  testWidgets('桌面拒接同步到单聊只显示一条，两次来电各保留一条', (tester) async {
    for (final viewer in ['callee', 'caller']) {
      final peer = viewer == 'callee' ? 'caller' : 'callee';
      MessageInfo reject(String id, String inviteId, {bool legacy = false}) {
        final data = {
          'businessID': legacy ? 'av_call' : 'rtc_call',
          'call_type': 1,
        };
        return MessageInfo(
          msgID: id,
          timestamp: 123,
          from: MessageSenderInfo(userID: 'callee'),
          to: peer,
          isSentBySelf: viewer == 'callee',
          conversationType: ConversationType.c2c,
          status: MessageStatus.sendSuccess,
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(
              customData: jsonEncode({
            'actionType': 4,
            'inviteID': inviteId,
            'inviter': 'caller',
            'inviteeList': ['callee'],
            'data': legacy ? jsonEncode(data) : data,
          })),
        );
      }

      final desktop = reject('desktop', 'invite-1');
      final sync = reject('synced', 'invite-1', legacy: true);
      final next = reject('next', 'invite-2');
      Future<void> show(List<MessageInfo> messages) async {
        await tester.pumpWidget(ProviderScope(
          child: AppUserAvatarScope(
            accountId: viewer,
            requestUsers: null,
            child: MaterialApp(
                home: Scaffold(
              body: Column(children: [
                MessageList(
                  key: ValueKey(peer),
                  conversationID: 'c2c_$peer',
                  config: const ChatMessageListConfig(),
                  offlineMessages: messages,
                )
              ]),
            )),
          ),
        ));
        await tester.pumpAndSettle();
      }

      final label = viewer == 'callee' ? '已拒绝' : '对方已拒绝';
      await show([desktop]);
      expect(find.text(label), findsOneWidget);
      await show([sync, desktop]);
      expect(find.text(label), findsOneWidget);
      expect(tester.widget<MessageItem>(find.byType(MessageItem)).message.msgID,
          'desktop');
      await show([next, desktop, sync]);
      expect(find.text(label), findsNWidgets(2));
    }
  });

  test('单聊拒接保留能识别主叫的可见副本，兼容无邀请标识的历史和其他通话事件', () {
    MessageInfo signal(
      String id, {
      String? invite = 'one',
      String peer = 'caller',
      bool hasInviter = true,
      bool hidden = false,
      bool busy = false,
      bool multi = false,
      int action = 4,
      MessageStatus status = MessageStatus.sendSuccess,
    }) =>
        MessageInfo(
          msgID: id,
          to: peer,
          conversationType: ConversationType.c2c,
          from: MessageSenderInfo(userID: 'callee'),
          status: status,
          messageType: MessageType.custom,
          rawMessage: hidden
              ? V2TimMessage.fromJson({
                  'message_risk_type_identified': 0,
                  'message_elem_array': [],
                  'message_is_excluded_from_unread_count': true,
                  'message_excluded_from_last_message': true,
                })
              : null,
          messagePayload: CustomMessagePayload(
              customData: jsonEncode({
            'actionType': action,
            if (invite != null) 'inviteID': invite,
            'inviteeList': ['callee', if (multi) 'another'],
            'data': {
              'businessID': 'rtc_call',
              'call_type': 2,
              'room_id': 123,
              if (busy) 'line_busy': 1,
              if (hasInviter) 'data': {'inviter': peer},
            },
          })),
        );

    final original = signal('original');
    final oldCopy = signal('old', hasInviter: false);
    final imported = signal('import',
        status: MessageStatus.localImported, hasInviter: false);
    final silent = signal('silent', hidden: true);
    for (final batch in [
      [silent, oldCopy, imported, original],
      [original, imported, oldCopy, silent],
    ]) {
      expect(
          CallingMessageDataProvider.visibleSdkCallHistory(batch), [original]);
    }
    final independent = [
      original,
      signal('redial', invite: 'two'),
      signal('another-peer', peer: 'another'),
      signal('no-id', invite: null),
      signal('blank-id', invite: ' '),
      signal('accepted', action: 3),
      signal('busy', busy: true),
      signal('missed', action: 5),
      signal('multi', multi: true),
      signal('failed', status: MessageStatus.sendFail),
      signal('recalled', status: MessageStatus.revoked),
    ];
    expect(CallingMessageDataProvider.visibleSdkCallHistory(independent),
        independent);
  });

  testWidgets('单聊信令按当前会话账号和原发起人决定气泡方向', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(AppUserAvatarScope(
      accountId: 'me',
      requestUsers: null,
      child: MaterialApp(home: Builder(builder: (context) {
        page = context;
        return const SizedBox();
      })),
    ));

    /// 同一发起人的拒绝信令可能来自另一侧，兼容旧版内层未带发起人。
    MessageInfo signal(String sender, {String? inviter, bool inner = false}) =>
        MessageInfo(
          from: MessageSenderInfo(userID: sender),
          to: 'peer',
          isSentBySelf: sender == 'me',
          conversationType: ConversationType.c2c,
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(
              customData: jsonEncode({
            'actionType': 4,
            if (inviter != null) 'inviter': inviter,
            'data': jsonEncode({
              'businessID': 'rtc_call',
              'call_type': 1,
              if (inner) 'data': {'cmd': 'audioCall', 'inviter': inviter},
            }),
          })),
        );

    for (final inner in [false, true]) {
      final incoming = CallingMessageDataProvider(
          signal('me', inviter: 'peer', inner: inner), page);
      expect(incoming.callerId, 'peer');
      expect(incoming.isOutgoingCall, isFalse);
      final outgoing = CallingMessageDataProvider(
          signal('peer', inviter: 'me', inner: inner), page);
      expect(outgoing.callerId, 'me');
      expect(outgoing.isOutgoingCall, isTrue);
    }
    final noInviter = CallingMessageDataProvider(signal('peer'), page);
    expect(noInviter.callerId, 'peer');
    expect(noInviter.isOutgoingCall, isFalse);
  });

  testWidgets('群通话发起及挂断信令不占消息行或摘要，保留普通消息及单聊通话', (tester) async {
    MessageInfo signal(String id, String group, Object data) => MessageInfo(
          msgID: id,
          to: group,
          from: MessageSenderInfo(userID: 'caller'),
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(
              customData: jsonEncode({
            'businessID': 1,
            'actionType': 1,
            'groupID': group,
            'inviteeList': ['peer'],
            'data': data,
          })),
        );
    final audio = signal('audio-start', 'group',
        jsonEncode({'businessID': 'av_call', 'call_type': 1}));
    final video = signal('video-start', 'group', {
      'businessID': 'rtc_call',
      'data': {'cmd': 'videoCall', 'inviter': 'caller'},
    });
    final result = jsonEncode({
      'businessID': 'rtc_call',
      'version': 4,
      'call_type': 1,
      'call_end': 0,
      'data': {
        'cmd': 'hangup',
        'inviter': 'caller',
        'excludeFromHistoryMessage': false,
      },
    });
    final hangup = signal('hangup', 'group', result);
    final direct = signal('direct', '', result);
    final text = MessageInfo(
      msgID: 'text',
      messageType: MessageType.text,
      messagePayload: TextMessagePayload(text: '普通群消息'),
    );
    late BuildContext page;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: Column(children: [
            Builder(builder: (context) {
              page = context;
              return MessageList(
                conversationID: 'group_group',
                config: const ChatMessageListConfig(),
                offlineMessages: [text, hangup, video, audio],
              );
            }),
          ]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<MessageItem>(find.byType(MessageItem))
            .map((item) => item.message.msgID),
        ['text']);
    for (final message in [audio, video, hangup]) {
      expect(CallingMessageDataProvider.isSdkGroupCallSignal(message), isTrue);
      for (final viewer in ['caller', 'peer']) {
        final parsed =
            CallingMessageDataProvider(message, page, viewerId: viewer);
        expect(parsed.excludeFromHistory, isTrue);
        expect(parsed.content, isEmpty);
      }
      expect(MessageUtil.getMessageAbstract(message, page), isEmpty);
    }
    expect(CallingMessageDataProvider.isSdkGroupCallSignal(direct), isFalse);
    expect(CallingMessageDataProvider(direct, page, viewerId: 'peer').content,
        '通话时长 00:00');
  });

  testWidgets('离线通话载荷保留媒体、时长与列表摘要，拒绝异常 JSON', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      page = context;
      return const SizedBox();
    })));
    MessageInfo message(String raw) => MessageInfo(
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(customData: raw));
    for (final (type, prefix) in [(1, '[语音通话]'), (2, '[视频通话]')]) {
      for (final (seconds, label) in [
        (5, '00:05'),
        (600, '10:00'),
        (3599, '59:59'),
        (3600, '01:00:00'),
        (3601, '01:00:00')
      ]) {
        final info = message(jsonEncode({
          'actionType': 1,
          'groupID': '',
          'inviteeList': ['peer'],
          'data': jsonEncode({
            'businessID': 'av_call',
            'call_type': type,
            'call_end': seconds,
          }),
        }));
        final parsed = CallingMessageDataProvider(info, page);
        expect(parsed.isCallingSignal, isTrue);
        expect(parsed.content, '通话时长 $label');
        expect(
            MessageUtil.getMessageAbstract(info, page), '$prefix 通话时长 $label');
      }
    }
    for (final raw in [
      '{',
      '[]',
      '{}',
      '{"data":4}',
      '{"data":"[]"}',
      '{"data":{"businessID":"av_call","data":5}}'
    ]) {
      expect(CallingMessageDataProvider(message(raw), page).isCallingSignal,
          isFalse);
    }
    final multi = message(jsonEncode({
      'actionType': 1,
      'groupID': '',
      'inviteeList': ['peer', 'another'],
      'data': jsonEncode({'businessID': 'av_call', 'call_type': 1}),
    }));
    expect(
        CallingMessageDataProvider(multi, page).isTemporaryMultiParty, isTrue);
  });

  testWidgets('单聊信令为两种媒体分别按主叫和被叫展示气泡及摘要', (tester) async {
    late BuildContext page;
    for (final viewer in ['caller', 'callee']) {
      await tester.pumpWidget(AppUserAvatarScope(
        accountId: viewer,
        requestUsers: null,
        child: MaterialApp(home: Builder(builder: (context) {
          page = context;
          return const SizedBox();
        })),
      ));
      for (final (media, prefix, callCmd) in [
        (1, '[语音通话]', 'audioCall'),
        (2, '[视频通话]', 'videoCall'),
      ]) {
        for (final (action, extra, callerText, calleeText) in [
          (
            4,
            {
              'data': {'cmd': 'line_busy'}
            },
            '对方忙线中',
            '未接听'
          ),
          (4, {'line_busy': ''}, '对方忙线中', '未接听'),
          (
            1,
            {
              'data': {'cmd': callCmd}
            },
            '发起通话',
            '发起通话'
          ),
          (2, <String, Object?>{}, '已取消', '对方已取消'),
          (5, <String, Object?>{}, '对方未接听', '未接听'),
          (3, <String, Object?>{}, '已接听', '已接听'),
          (
            1,
            {
              'call_end': 12,
              'data': {'cmd': 'hangup'}
            },
            '通话时长 00:12',
            '通话时长 00:12'
          ),
          (4, <String, Object?>{}, '对方已拒绝', '已拒绝'),
        ]) {
          final isCaller = viewer == 'caller';
          final sender = action == 3 || action == 4 ? 'callee' : 'caller';
          final data = {'call_type': media, ...extra};
          for (final legacy in [false, true]) {
            final inner = {
              'businessID': legacy ? 'av_call' : 'rtc_call',
              ...data,
            };
            final message = MessageInfo(
              isSentBySelf: sender == viewer,
              from: MessageSenderInfo(userID: sender),
              to: isCaller ? 'callee' : 'caller',
              conversationType: ConversationType.c2c,
              messageType: MessageType.custom,
              messagePayload: CustomMessagePayload(
                  customData: jsonEncode({
                'actionType': action,
                'inviter': 'caller',
                'inviteeList': ['callee'],
                'data': legacy ? jsonEncode(inner) : inner,
              })),
            );
            final expected = isCaller ? callerText : calleeText;
            final parsed = CallingMessageDataProvider(message, page);
            expect(parsed.content, expected);
            expect(parsed.isOutgoingC2c, isCaller);
            expect(MessageUtil.getMessageAbstract(message, page),
                '$prefix $expected');
          }
        }
      }
    }
  });

  testWidgets('异常时长不伪造通话时长，取消与超时仍保持不同事件', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      page = context;
      return const SizedBox();
    })));
    CallingMessageDataProvider parse(int action, Map<String, Object?> data) =>
        CallingMessageDataProvider(
            MessageInfo(
                messageType: MessageType.custom,
                messagePayload: CustomMessagePayload(
                    customData: jsonEncode({
                  'actionType': action,
                  'data': jsonEncode(
                      {'businessID': 'av_call', 'call_type': 1, ...data})
                }))),
            page);
    expect(parse(1, {'call_end': 'invalid'}).content,
        AppLocalization.of(page).callEndedTheCall);
    expect(parse(2, {}).protocolType, CallProtocolType.cancel);
    expect(parse(5, {}).protocolType, CallProtocolType.timeout);
    expect(parse(2, {}).conversationPreview(), '[语音通话] 对方已取消');
    expect(parse(5, {}).conversationPreview(), '[语音通话] 未接听');
  });
}
