import 'dart:convert';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

void main() {
  test('操作事件往返与未知版本、损坏字段和其他业务隔离', () {
    for (final action in ['add', 'remove']) {
      final event = StickyMessageEvent(
        action: action,
        messageId: 'im:abc',
        operatorName: '姓名',
        operatorId: '10001',
      );
      final parsed = StickyMessageEvent.tryParse(event.toCustomData())!;
      expect(parsed.preview, event.preview);
      expect(parsed.operatorId, '10001');
    }
    final source = jsonDecode(const StickyMessageEvent(
            action: 'add', messageId: 'im', operatorName: '姓名')
        .toCustomData()) as Map<String, dynamic>;
    final payload = source['payload'] as Map<String, dynamic>;
    expect(payload.containsKey('operatorId'), isFalse);
    for (final id in [
      null,
      '',
      '  ',
      10001,
      {'userId': '10001'}
    ]) {
      final raw = jsonEncode({
        ...source,
        'payload': {...payload, 'operatorId': id},
      });
      final parsed = StickyMessageEvent.tryParse(raw)!;
      expect(parsed.operatorId, isNull);
      expect(parsed.preview, '姓名 置顶了内容');
    }
    final invalidate = StickyMessageEvent.tryParse(jsonEncode({
      ...source,
      'payload': {...payload, 'action': 'invalidate', 'operatorId': '10001'},
    }))!;
    expect(invalidate.operatorIdForDirectChat('c2c_10001', 'me'), isNull);
    for (final raw in [
      '',
      '[]',
      '{',
      '{"businessID":"oa_big_file","version":1}',
      jsonEncode({...source, 'version': 1.0}),
      jsonEncode({...source, 'version': 2}),
      jsonEncode({
        ...source,
        'payload': {'action': 'delete', 'messageId': 'im', 'operatorName': '姓名'}
      }),
      jsonEncode({
        ...source,
        'payload': {'action': 'add', 'messageId': 123, 'operatorName': '姓名'}
      })
    ]) {
      expect(StickyMessageEvent.tryParse(raw), isNull, reason: raw);
    }
  });

  test('语音、失败消息和操作事件不能置顶；正文和附件类型可以', () {
    final message = MessageInfo(
        msgID: 'im',
        status: MessageStatus.sendSuccess,
        conversationType: ConversationType.c2c);
    for (final type in [
      MessageType.text,
      MessageType.image,
      MessageType.video,
      MessageType.file,
      MessageType.face
    ]) {
      message.messageType = type;
      expect(StickyMessageEvent.canPin(message), isTrue);
    }
    message.messageType = MessageType.audio;
    expect(StickyMessageEvent.canPin(message), isFalse);
    message.messageType = MessageType.custom;
    message.messagePayload = CustomMessagePayload(
        customData: const StickyMessageEvent(
                action: 'add', messageId: 'im', operatorName: '姓名')
            .toCustomData());
    expect(StickyMessageEvent.canPin(message), isFalse);
    message.messageType = MessageType.text;
    message.status = MessageStatus.revoked;
    expect(StickyMessageEvent.canPin(message), isFalse);
  });

  test('群公告可以置顶并复用摘要，跨群卡片不能操作', () {
    final message = MessageInfo(
      msgID: 'im',
      to: 'team',
      status: MessageStatus.sendSuccess,
      conversationType: ConversationType.group,
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        customData: '{"businessID":"oa_group_announcement","version":1,'
            '"payload":{"announcementId":"9007199254740993",'
            '"groupId":"team","summary":"公告摘要"}}',
      ),
    );
    expect(StickyMessageEvent.canPin(message), isTrue);
    expect(ChatStickyPreview.fromMessage(message).text, '[群公告]公告摘要');
    message.to = 'other';
    expect(StickyMessageEvent.canPin(message), isFalse);
  });

  testWidgets('群置顶按 SDK 发送人读取共享姓名，缺少资料时使用群名片', (tester) async {
    final message = MessageInfo(
      msgID: 'legacy-pin',
      to: 'team',
      messageType: MessageType.custom,
      conversationType: ConversationType.group,
      from: MessageSenderInfo(userID: 'member', nameCard: '群成员'),
      messagePayload: CustomMessagePayload(
        customData: '{"businessID":"oa_sticky_message","version":1,'
            '"payload":{"action":"add","messageId":"im","operatorName":"载荷姓名",'
            '"messageSummary":"会议通知"}}',
      ),
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(
          body: CustomMessageWidget(
              message: message, isSelf: false, maxWidth: 358)),
    ));
    expect(find.text('群成员 置顶了内容', findRichText: true), findsOneWidget);
    expect(find.textContaining('会议通知', findRichText: true), findsNothing);
    expect(find.byType(CircleAvatar), findsNothing);
    await tester.pumpWidget(MaterialApp(
      home: AppUserAvatarScope(
        accountId: 'me',
        requestUsers: null,
        profiles: const {
          (userId: 'member', groupId: null): (
            realName: '张三',
            nickname: '个人昵称',
            avatarUrl: null,
            sort: null,
            signature: null,
          ),
          (userId: 'member', groupId: 'team'): (
            realName: null,
            nickname: '当前群昵称',
            avatarUrl: null,
            sort: null,
            signature: null,
          ),
        },
        child: Scaffold(
          body: CustomMessageWidget(
              message: message, isSelf: false, maxWidth: 358),
        ),
      ),
    ));
    expect(find.text('张三(当前群昵称) 置顶了内容', findRichText: true), findsOneWidget);
    expect(find.textContaining('载荷姓名', findRichText: true), findsNothing);
  });

  testWidgets('后端置顶和取消提示按操作人 ID 显示共享资料中的姓名', (tester) async {
    for (final (type, action) in [
      ('message.pinned', '置顶了内容'),
      ('message.unpinned', '移除了置顶内容'),
    ]) {
      final message = MessageInfo(
        msgID: type,
        conversationType: ConversationType.c2c,
        messageType: MessageType.custom,
        from: MessageSenderInfo(userID: 'system'),
        messagePayload: CustomMessagePayload(
          customData: jsonEncode({
            'businessID': 'oa_system_notice',
            'version': 1,
            'eventId': type,
            'type': type,
            'occurredAt': '2026-12-03T12:00:00+08:00',
            'data': {
              'messageId': 'im',
              'operator': {'userId': 'member', 'nameSnapshot': '旧姓名'},
            },
          }),
        ),
      );
      await tester.pumpWidget(MaterialApp(
        home: AppUserAvatarScope(
          accountId: 'me',
          requestUsers: null,
          profiles: const {
            (userId: 'member', groupId: null): (
              realName: '张三',
              nickname: '个人昵称',
              avatarUrl: null,
              sort: null,
              signature: null,
            ),
          },
          child: Scaffold(
            body: CustomMessageWidget(
                message: message, isSelf: false, maxWidth: 358),
          ),
        ),
      ));
      expect(find.text('张三(个人昵称) $action', findRichText: true), findsOneWidget);
    }
  });

  testWidgets('在线和离线置顶通知按已核对的操作人打开名片', (tester) async {
    final opened = <String>[];
    for (final (kind, type, action, operatorId, online, expected) in [
      (
        ConversationType.c2c,
        'message.pinned',
        '置顶了内容',
        null,
        false,
        'operator'
      ),
      (
        ConversationType.group,
        'message.unpinned',
        '移除了置顶内容',
        null,
        false,
        'operator'
      ),
      (ConversationType.group, 'legacy', '置顶了内容', 'other', false, 'sdk-sender'),
      (ConversationType.c2c, 'legacy', '置顶了内容', null, false, null),
      (ConversationType.c2c, 'legacy', '置顶了内容', 'peer', false, 'peer'),
      (ConversationType.c2c, 'legacy', '移除了置顶内容', 'me', true, 'me'),
      (ConversationType.c2c, 'legacy', '移除了置顶内容', 'other', true, null),
      (ConversationType.c2c, 'legacy', '置顶了内容', 'other', false, null),
    ]) {
      final isGroup = kind == ConversationType.group;
      final legacy = StickyMessageEvent(
        action: action == '置顶了内容' ? 'add' : 'remove',
        messageId: 'source',
        operatorName: '同名成员',
        operatorId: operatorId,
      );
      final message = MessageInfo(
        msgID: type,
        to: isGroup ? 'team' : 'peer',
        conversationType: kind,
        messageType: MessageType.custom,
        status: MessageStatus.sendSuccess,
        from: MessageSenderInfo(userID: 'sdk-sender', nickname: '同名成员'),
        messagePayload: CustomMessagePayload(
          customData: type == 'legacy'
              ? legacy.toCustomData()
              : jsonEncode({
                  'businessID': 'oa_system_notice',
                  'version': 1,
                  'eventId': type,
                  'type': type,
                  'occurredAt': '2026-12-03T12:00:00+08:00',
                  'data': {
                    'messageId': 'source',
                    'operator': {
                      'userId': 'operator',
                      'nameSnapshot': '同名成员',
                    },
                  },
                }),
        ),
      );
      await tester.pumpWidget(MaterialApp(
        home: AppUserAvatarScope(
          accountId: 'me',
          requestUsers: null,
          child: Scaffold(
            body: MessageItem(
              message: message,
              conversationID: isGroup ? 'group_team' : 'c2c_peer',
              isGroup: isGroup,
              isHighlighted: false,
              maxWidth: 360,
              messageListStore: online ? _OnlineStickyNoticeStore() : null,
              config: ChatMessageListConfig(
                onStickyNoticePersonTap: (_, id) => opened.add(id),
              ),
            ),
          ),
        ),
      ));
      final notice = find.byWidgetPredicate(
        (widget) =>
            widget is RichText && widget.text.toPlainText() == '同名成员 $action',
      );
      final paragraph = tester.renderObject<RenderParagraph>(notice);
      final name = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 4),
          )
          .single;
      await tester.tapAt(paragraph.localToGlobal(name.toRect().center));
      // 系统投递账号和同名成员都不能代替实际操作人。
      expect(opened, expected == null ? isEmpty : [expected],
          reason: '$kind $type $action $operatorId online=$online');
      if (expected != null) {
        final nameNode = find.semantics.byPredicate(
          (node) => node.identifier == 'tim.sticky.notice.$type.$expected',
        );
        expect(nameNode.evaluate(), hasLength(1));
        tester.semantics.tap(nameNode);
        expect(opened, [expected, expected]);
      }
      opened.clear();
    }
  });

  testWidgets('置顶提示保持系统布局与统一摘要，不显示普通气泡、头像或时间', (tester) async {
    final message = MessageInfo(
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
            customData: const StickyMessageEvent(
                    action: 'remove', messageId: 'im', operatorName: '杨洋阳')
                .toCustomData()));
    await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
            body: CustomMessageWidget(
                message: message, isSelf: false, maxWidth: 358))));
    final context = tester.element(find.byType(CustomMessageWidget));
    expect(MessageUtil.isSystemStyleCustomMessagePayload(message, context),
        isTrue);
    expect(MessageUtil.getMessageAbstract(message, context), '杨洋阳 移除了置顶内容');
    expect(find.text('杨洋阳 移除了置顶内容', findRichText: true), findsOneWidget);
    expect(find.byType(CircleAvatar), findsNothing);
    expect(find.byType(GestureDetector), findsNothing);
    expect(find.text('重新编辑'), findsNothing);
    final text = tester.widget<Text>(find.byType(Text));
    expect(
        ((text.textSpan! as TextSpan).children!.first as TextSpan).style!.color,
        context.appColors.primary);
  });

  testWidgets('原文失效控制包不生成可见提示或会话摘要', (tester) async {
    final message = MessageInfo(
        conversationType: ConversationType.c2c,
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
            customData: const StickyMessageEvent(
                    action: 'invalidate', messageId: 'im', operatorName: '操作人')
                .toCustomData()));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CustomMessageWidget(
                message: message, isSelf: false, maxWidth: 358))));
    expect(
        MessageUtil.getMessageAbstract(
            message, tester.element(find.byType(CustomMessageWidget))),
        '');
    expect(find.byType(Text), findsNothing);
  });
}

/// 为置顶提示提供在线列表标记，名片点击不应读写 SDK 消息列表。
final class _OnlineStickyNoticeStore implements MessageListStore {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('置顶通知不应访问 SDK 消息列表');
}
