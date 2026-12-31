import 'dart:convert';

import 'package:app_ui/app_ui.dart' show AppColorBuildContext, AppIcons;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_actions_scope.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_recall_notice.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/oa_announcement_message_card.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

const _id = '9007199254740993';
const _title = '公告标题';
const _summary = '明天下午三点召开项目会议，请准时参加。';
const _payload = {
  'id': _id,
  'title': _title,
  'summary': _summary,
  'realName': '杨洋阳',
  'nickname': '一只羊',
};

String _wire({
  Object? payload = _payload,
  Object? version = 1,
  String businessID = 'oa_announcement',
}) =>
    jsonEncode({
      'businessID': businessID,
      'version': version,
      'payload': payload,
    });

MessageInfo _message(
  String data, {
  MessageStatus status = MessageStatus.sendSuccess,
  ConversationType type = ConversationType.c2c,
  String sender = 'backend-user',
  String messageId = 'oa-announcement-message',
}) =>
    MessageInfo(
      msgID: messageId,
      timestamp: 1794880800,
      messageType: MessageType.custom,
      conversationType: type,
      status: status,
      from: MessageSenderInfo(userID: sender, nickname: '公告'),
      messagePayload: CustomMessagePayload(customData: data),
    );

void main() {
  testWidgets('撤回公告复用群聊撤回样式，消息行和摘要只显示固定文案', (tester) async {
    final recalled = _message(_wire(), status: MessageStatus.revoked)
      ..revokeReason = '服务端撤回原因';
    final stripped = MessageInfo(
      conversationType: ConversationType.c2c,
      status: MessageStatus.revoked,
      to: '@RBT#notice',
    );
    for (final message in [recalled, stripped]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageBubble(
            message: message,
            conversationID: 'c2c_@RBT#notice',
            isSelf: false,
            maxWidth: 310,
            messageListStore: null,
            config: const ChatMessageListConfig(),
          ),
        ),
      ));
      final notice = find.byType(MessageRecallNotice);
      expect(notice, findsOneWidget);
      expect(
        find.descendant(of: notice, matching: find.text('公告已被撤回')),
        findsOneWidget,
      );
      expect(find.textContaining('重新编辑'), findsNothing);
      expect(find.text(_title), findsNothing);
      expect(find.text('查看详情'), findsNothing);
      expect(find.textContaining('服务端撤回原因'), findsNothing);
      final context = tester.element(find.byType(MessageBubble));
      expect(MessageUtil.getMessageAbstract(message, context), '公告已被撤回');
    }
  });

  test('公告标题与摘要独立，长 ID 原样保留且不限制后台账号', () {
    final notification = OaAnnouncementMessage.fromConversation(
      _message(_wire(), sender: 'another-backend'),
      'c2c_another-backend',
    );
    expect(notification?.id, _id);
    expect(notification?.title, _title);
    expect(notification?.summary, _summary);
    expect(notification?.preview, _title);
    expect(notification?.publisherName, '杨洋阳(一只羊)');
    expect(
      OaAnnouncementMessage.tryParse(
        _wire(payload: {..._payload, 'id': '00$_id'}),
      )?.id,
      '00$_id',
    );
  });

  test('旧公告与异常标记按未读解析，只有布尔真值表示已读', () {
    expect(OaAnnouncementMessage.tryParse(_wire())!.isRead, isFalse);
    for (final value in [false, null, 1, 'true', true]) {
      final card = OaAnnouncementMessage.tryParse(
        _wire(payload: {..._payload, 'isRead': value}),
      );
      expect(card!.isRead, value == true);
      expect(card.preview, _title);
    }
  });

  test('公告机器人卡片摘要兼容后台 HTML', () {
    final notification = OaAnnouncementMessage.fromConversation(
      _message(_wire(payload: {
        ..._payload,
        'summary': '<p><strong>会议安排</strong><br>时间 &amp; 地点</p>'
            '<p><a href="javascript:void(0)">查看安排</a></p>'
            '<script>不可见脚本</script>',
      })),
      'c2c_@RBT#notice',
    );
    expect(notification?.id, _id);
    expect(notification?.preview, _title);
    expect(notification?.summary, '会议安排\n时间 & 地点\n查看安排');
  });

  test('坏 JSON、未知业务和版本以及错误字段不产生公告入口', () {
    for (final raw in [
      null,
      '',
      '{',
      '[]',
      '{}',
      _wire(businessID: 'oa_group_announcement'),
      _wire(version: '1'),
      _wire(version: 1.0),
      _wire(version: 2),
      _wire(payload: []),
      _wire(payload: {..._payload, 'id': 9007199254740993}),
      _wire(payload: {..._payload, 'id': ' '}),
      _wire(payload: {..._payload, 'title': null}),
      _wire(payload: {..._payload, 'title': ' '}),
      _wire(payload: {..._payload, 'summary': 1}),
      _wire(payload: {..._payload, 'realName': []}),
      _wire(payload: {..._payload, 'nickname': false}),
    ]) {
      expect(OaAnnouncementMessage.tryParse(raw), isNull, reason: '$raw');
    }
  });

  test('发布人快照缺失或重复时不显示空括号，不查询其他资料', () {
    for (final values in [
      ('杨洋阳', null, '杨洋阳'),
      (null, '一只羊', '一只羊'),
      ('杨洋阳', '杨洋阳', '杨洋阳'),
      (null, null, ''),
    ]) {
      final message = OaAnnouncementMessage.tryParse(_wire(payload: {
        ..._payload,
        'realName': values.$1,
        'nickname': values.$2,
      }));
      expect(message?.publisherName, values.$3);
    }
    final withoutNames = {..._payload}
      ..remove('realName')
      ..remove('nickname');
    expect(
      OaAnnouncementMessage.tryParse(_wire(payload: withoutNames))
          ?.publisherName,
      '',
    );
  });

  test('群聊、空会话、撤回、删除和违规消息不使用单聊公告展示', () {
    for (final conversation in ['', 'c2c_', 'group_backend-user']) {
      expect(
        OaAnnouncementMessage.fromConversation(_message(_wire()), conversation),
        isNull,
      );
    }
    for (final type in [ConversationType.group, ConversationType.unknown]) {
      expect(
        OaAnnouncementMessage.fromMessage(_message(_wire(), type: type)),
        isNull,
      );
    }
    for (final status in [
      MessageStatus.revoked,
      MessageStatus.deleted,
      MessageStatus.violation,
    ]) {
      expect(
        OaAnnouncementMessage.fromMessage(_message(_wire(), status: status)),
        isNull,
      );
    }
    expect(OaAnnouncementMessage.fromMessage(null), isNull);
  });

  testWidgets('通用消息摘要和会话列表均显示独立公告标题', (tester) async {
    String? preview;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(builder: (context) {
            preview =
                MessageUtil.getMessageAbstract(_message(_wire()), context);
            return ConversationItem(
              conversation: ConversationInfo(
                conversationID: 'c2c_backend-user',
                type: ConversationType.c2c,
                title: '公告',
                avatarURL: '',
                lastMessage: _message(_wire()),
              ),
              contentBuilder: (_, subtitle) => subtitle,
              config: const ChatConversationActionConfig(),
            );
          }),
        ),
      ),
    );
    expect(preview, _title);
    expect(tester.widget<Text>(find.text(_title)).maxLines, 1);
    expect(find.text(_summary), findsNothing);
  });

  testWidgets('通知卡独立显示字段，详情保留长 ID 且不把点击写为已读', (tester) async {
    final semantics = tester.ensureSemantics();
    String? opened;
    String? sourceId;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: _message(_wire()),
          conversationID: 'c2c_backend-user',
          isSelf: false,
          maxWidth: 350,
          messageListStore: null,
          config: ChatMessageListConfig(
            onOaAnnouncementTap: (_, id, messageId) {
              opened = id;
              sourceId = messageId;
            },
          ),
        ),
      ),
    ));
    expect(find.text(_title), findsOneWidget);
    final summary = tester.widget<Text>(find.text(_summary));
    expect(summary.maxLines, 2);
    expect(summary.overflow, TextOverflow.ellipsis);
    expect(find.text('杨洋阳(一只羊) 发布'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    expect(find.bySemanticsLabel('阅读状态未知'), findsOneWidget);
    expect(find.text('未读'), findsNothing);
    expect(find.text('已读'), findsNothing);
    expect(tester.getSize(find.byType(OaAnnouncementMessageCard)).width, 310);

    // 只有详情按钮响应，不把卡片正文误设为另一个导航或已读入口。
    await tester.tap(find.text(_summary));
    expect(opened, isNull);
    final detail = find
        .bySemanticsIdentifier('tim.assistant.detail.oa-announcement-message');
    expect(
      tester
          .getSemantics(detail)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    await tester.tap(detail);
    expect(opened, _id);
    expect(sourceId, 'oa-announcement-message');
    expect(find.text('—'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: _message(_wire(), messageId: ''),
          conversationID: 'c2c_backend-user',
          isSelf: false,
          maxWidth: 310,
          messageListStore: null,
          config: const ChatMessageListConfig(),
        ),
      ),
    ));
    expect(find.bySemanticsIdentifier('tim.assistant.detail.$_id'),
        findsOneWidget);
    semantics.dispose();
  });

  testWidgets('未标记公告读取业务入口，缺失或失败保持未知', (tester) async {
    for (final read in [false, true, null]) {
      String? queried;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageBubble(
            message: _message(_wire()),
            conversationID: 'c2c_backend-user',
            isSelf: false,
            maxWidth: 310,
            messageListStore: null,
            config: ChatMessageListConfig(
              oaAnnouncementReadStatus: (id) {
                queried = id;
                return read;
              },
            ),
          ),
        ),
      ));
      expect(queried, _id);
      expect(
          find.text(read == null ? '—' : (read ? '已读' : '未读')), findsOneWidget);
      if (read != null) {
        final label = tester.widget<Text>(find.text(read ? '已读' : '未读'));
        final icon = tester.widget<Icon>(
          find.byIcon(read ? AppIcons.read : AppIcons.unread),
        );
        expect(label.style?.color, const Color(0xFF8E8E99));
        expect(
            icon.color,
            read
                ? const Color(0xFF1C9B3C)
                : const Color.fromRGBO(60, 60, 67, 0.3));
      }
    }
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: _message(_wire()),
          conversationID: 'c2c_backend-user',
          isSelf: false,
          maxWidth: 310,
          messageListStore: null,
          config: ChatMessageListConfig(
            oaAnnouncementReadStatus: (_) => throw StateError('状态不可用'),
          ),
        ),
      ),
    ));
    expect(find.text('—'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('查看详情'));
    await tester.pump();
    expect(find.text('公告详情暂未开放'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets('公告卡片过滤所有手动换行，窄屏大字按自然行数占位并最多显示两行', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    // 纯文本和后台 HTML 都只在卡片上去掉换行，不改原始摘要中的空格。
    for (final (text, expected, lines, truncated) in [
      ('通知', '通知', 1, false),
      ('通知\n安排', '通知安排', 1, false),
      ('\r\n甲\r乙\n\n丙\u2028丁\u2029戊\u0085', '甲乙丙丁戊', 1, false),
      ('<p>通知<br>时间</p><p>地点</p>', '通知时间地点', 1, false),
      ('明天下午三点\n召开项目会议', '明天下午三点召开项目会议', 2, false),
      (
        '各位家人：\n\n 为了保持通道畅通、消除消防安全隐患 ，\n\n麻烦大家取走快递',
        '各位家人： 为了保持通道畅通、消除消防安全隐患 ，麻烦大家取走快递',
        2,
        true
      ),
    ]) {
      final announcement = OaAnnouncementMessage.tryParse(
        _wire(payload: {..._payload, 'summary': text}),
      )!;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: OaAnnouncementMessageCard(
              announcement: announcement,
              maxWidth: 240,
              onOpen: () {},
              detailIdentifier: 'tim.assistant.detail.$_id',
            ),
          ),
        ),
      ));

      if (!text.startsWith('<')) expect(announcement.summary, text);
      final paragraph =
          tester.renderObject<RenderParagraph>(find.text(expected));
      expect(paragraph.size.height, 24 * 1.5 * lines);
      expect(paragraph.didExceedMaxLines, truncated);
      expect(paragraph.overflow, TextOverflow.ellipsis);
      expect(find.text('查看详情'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  testWidgets('公告标题与头像使用同款不同色的喇叭，窄屏不溢出', (tester) async {
    final longSummary = List.filled(6, _summary).join();
    for (final width in [358.0, 288.0]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: MessageItem(
                message: _message(
                    _wire(payload: {..._payload, 'summary': longSummary})),
                conversationID: 'c2c_backend-user',
                maxWidth: width,
                messageListStore: null,
                isHighlighted: false,
                config: const ChatMessageListConfig(),
              ),
            ),
          ),
        ),
      ));
      expect(find.text('公告'), findsOneWidget);
      final avatar = find.byType(OaAnnouncementAvatar);
      final card = find.byType(OaAnnouncementMessageCard);
      expect(tester.getSize(avatar), const Size(40, 40));
      // 头像和标题共用字形，分别检查两处的颜色与尺寸。
      final colors = tester.element(card).appColors;
      final speaker = find.descendant(
        of: avatar,
        matching: find.byIcon(AppIcons.voice3),
      );
      expect(speaker, findsOneWidget);
      expect(tester.widget<Icon>(speaker).color, colors.onPrimary);
      expect(tester.widget<Icon>(speaker).size, 24);
      expect(tester.getCenter(speaker), tester.getCenter(avatar));
      final titleIcon = find.descendant(
        of: card,
        matching: find.byIcon(AppIcons.voice3),
      );
      expect(titleIcon, findsOneWidget);
      expect(find.byIcon(AppIcons.notice), findsNothing);
      expect(tester.widget<Icon>(titleIcon).color, colors.warning);
      expect(tester.getSize(titleIcon), const Size(20, 20));
      final titleLeft = tester.getTopLeft(find.text(_title)).dx;
      expect(titleLeft - tester.getTopRight(titleIcon).dx, 4);
      expect(tester.getSize(card).width, width - 48);
      expect(tester.getTopLeft(card).dx - tester.getTopLeft(avatar).dx, 48);
      // 长文在两种宽度下均由卡片按两行省略，原始摘要不截断。
      final paragraph =
          tester.renderObject<RenderParagraph>(find.text(longSummary));
      expect(paragraph.didExceedMaxLines, isTrue);
      expect(paragraph.overflow, TextOverflow.ellipsis);
      expect(paragraph.size.height, 48);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('通知消息长按不展示普通消息写操作', (tester) async {
    var openedMenu = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageActionsScope(
          config: null,
          onMessagesChanged: (_) {},
          showActions: (_, __, ___, ____, _____) => openedMenu = true,
          child: MessageBubble(
            message: _message(_wire()),
            conversationID: 'c2c_backend-user',
            isSelf: false,
            maxWidth: 310,
            messageListStore:
                MessageListStore.create(conversationID: 'c2c_backend-user'),
            config: const ChatMessageListConfig(),
          ),
        ),
      ),
    ));
    await tester.longPress(find.text(_summary));
    expect(openedMenu, isFalse);
  });
}
