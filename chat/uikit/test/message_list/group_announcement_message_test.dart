import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_actions_scope.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

import '../fixtures/emoji_fixture.dart';

const _group = 'group_group-001';
const _id = '9007199254740993';
const _summary = '明天下午三点召开项目会议，请准时参加。';
const _richBody = '[{"type":"text","text":"**会议通知**","title":false},'
    '{"type":"image","url":"https://example.com/notice.png","name":"image.png"}]';
const _wire = '''
{
  "businessID": "oa_group_announcement",
  "version": 1,
  "payload": {
    "announcementId": "$_id",
    "groupId": "group-001",
    "summary": "$_summary"
  }
}
''';

String _wireWithContent(Map<String, String> fields) => jsonEncode({
      'businessID': 'oa_group_announcement',
      'version': 1,
      'payload': {
        'announcementId': _id,
        'groupId': 'group-001',
        ...fields,
      },
    });

MessageInfo _message(String data,
        {MessageStatus status = MessageStatus.sendSuccess}) =>
    MessageInfo(
      msgID: 'announcement-message',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      messageType: MessageType.custom,
      status: status,
      from: MessageSenderInfo(userID: 'author', nickname: '发布者'),
      messagePayload: CustomMessagePayload(customData: data),
    );

void main() {
  setUp(configureEmojiFixture);
  tearDown(() =>
      EmojiManager.configure(assetPackage: 'feature_tim', emojis: const []));

  test('公告摘要在提取可见正文或回退后转换已注册表情，保留未知编码和原始载荷', () {
    const source =
        '请查收[ZDEmoji_Like][ZDEmoji_Smile][ZDEmoji_Unknown][TUIEmoji_Smile]🙂';
    const expected = '请查收[点赞][微笑][ZDEmoji_Unknown][TUIEmoji_Smile]🙂';
    for (final fields in [
      {'summary': source},
      {'content': '[{"type":"image"}]', 'summary': source},
      {'content': '<p><strong>$source</strong></p>'},
    ]) {
      final data = _wireWithContent(fields);
      final message = _message(data)
        ..conversationType = ConversationType.group
        ..to = 'group-001';
      final card = GroupAnnouncementMessage.fromConversation(message, _group);
      expect(card?.summary, expected);
      expect(ChatStickyPreview.fromMessage(message).text, '[群公告]$expected');
      expect((message.messagePayload as CustomMessagePayload).customData, data);
    }
    expect(GroupAnnouncementMessage.formatSummary('[ZDEmoji_Smile]'), '[微笑]');
  });

  test('识别群公告 v1，远端长 ID 保持为字符串，跨群和无效消息不识别', () {
    final card =
        GroupAnnouncementMessage.fromConversation(_message(_wire), _group);
    expect(card?.announcementId, _id);
    expect(card?.preview, '[群公告]$_summary');
    for (final invalid in [
      '{',
      _wire.replaceFirst('"version": 1', '"version": 2'),
      _wire.replaceFirst('"$_id"', _id),
      _wire.replaceFirst('"$_summary"', 'null'),
    ]) {
      expect(
          GroupAnnouncementMessage.fromConversation(_message(invalid), _group),
          isNull);
    }
    expect(
        GroupAnnouncementMessage.fromConversation(
            _message(_wire), 'group_other'),
        isNull);
    expect(
        GroupAnnouncementMessage.fromConversation(
            _message(_wire), 'c2c_author'),
        isNull);
    expect(
      GroupAnnouncementMessage.fromConversation(
        _message(_wire, status: MessageStatus.revoked),
        _group,
      ),
      isNull,
    );
  });

  test('公告从正文或摘要读取富文本块，异常正文回退到摘要', () {
    GroupAnnouncementMessage? parse(Map<String, String> fields) =>
        GroupAnnouncementMessage.fromConversation(
            _message(_wireWithContent(fields)), _group);
    expect(parse({'content': _richBody})?.summary, '会议通知 [图片]');
    expect(
      parse({'content': _richBody, 'summary': _summary})?.summary,
      '会议通知 [图片]',
    );
    expect(parse({'summary': _richBody})?.preview, '[群公告]会议通知 [图片]');
    expect(parse({'summary': '[图片]'})?.summary, '[图片]');
    expect(
      parse({'content': '[{"type":"image"}]', 'summary': _summary})?.summary,
      _summary,
    );
    expect(
      parse({'content': '[{"type":"image"}]'})?.summary,
      '公告内容暂无法显示',
    );
  });

  test('后台 HTML 群公告生成可读摘要，空段优先回退到备用摘要', () {
    final card = GroupAnnouncementMessage.fromConversation(
      _message(_wireWithContent({
        'content': '<h2>会议通知</h2><ol><li>签到</li><li>\n<p>入场</p></li></ol>'
            '<p><a href="https://example.com/room?x=1&amp;y=2">A &amp; B</a>'
            '<img src="https://example.com/notice.png"></p>'
            '<style>.hidden {color: red}</style>',
      })),
      _group,
    );
    expect(card?.preview, '[群公告]会议通知 签到 入场 A & B [图片]');
    expect(
      GroupAnnouncementMessage.formatSummary('<p>&nbsp;<br></p>',
          fallback: _summary),
      _summary,
    );
    expect(
        GroupAnnouncementMessage.formatSummary('A < B，B > C'), 'A < B，B > C');
  });

  testWidgets('旧摘要、图文和 HTML 公告卡按顺序显示花花图片，保留未知编码和手输名称', (tester) async {
    // 只在本用例补充报障表情，其他用例沿用公共测试目录。
    const blossom = EmojiPickerModelItem(
      name: '[ZDEmoji_Blossom]',
      label: '花花',
      path: 'assets/images/zd_emoji/zd_emoji_blossom.png',
    );
    EmojiManager.configure(
      assetPackage: 'feature_tim',
      emojis: [...EmojiManager.emojis, blossom],
    );
    const source = '❄️[ZDEmoji_Blossom][ZDEmoji_Blossom][花花][ZDEmoji_Unknown]';
    for (final fields in [
      {'summary': source},
      {'content': '[{"type":"text","text":"$source","title":false}]'},
      {'content': '<p>$source</p>'},
      {'content': '[{"type":"image"}]', 'summary': source},
    ]) {
      final message = _message(_wireWithContent(fields));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageBubble(
            key: UniqueKey(),
            message: message,
            conversationID: _group,
            isSelf: false,
            maxWidth: 350,
            messageListStore: null,
            config: const ChatMessageListConfig(),
          ),
        ),
      ));
      final images = find.image(const AssetImage(
        'assets/images/zd_emoji/zd_emoji_blossom.png',
        package: 'feature_tim',
      ));
      expect(images, findsNWidgets(2), reason: fields.toString());
      expect(
          find.text('❄️\uFFFC\uFFFC[花花][ZDEmoji_Unknown]', findRichText: true),
          findsOneWidget);
      expect(
          GroupAnnouncementMessage.fromConversation(message, _group)?.summary,
          '❄️[花花][花花][花花][ZDEmoji_Unknown]');
    }
  });

  testWidgets('公告卡仅省略末尾被截断的表情编码，文字摘要保留原内容', (tester) async {
    const source = '[通知][ZDEmoji_Unknown][ZDEmoji_Like][ZDEmoji_Smi';
    final message = _message(_wireWithContent({'summary': source}));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageBubble(
          message: message,
          conversationID: _group,
          isSelf: false,
          maxWidth: 350,
          messageListStore: null,
          config: const ChatMessageListConfig(),
        ),
      ),
    ));
    expect(find.text('[通知][ZDEmoji_Unknown]\uFFFC…', findRichText: true),
        findsOneWidget);
    expect(GroupAnnouncementMessage.fromConversation(message, _group)?.summary,
        '[通知][ZDEmoji_Unknown][点赞][ZDEmoji_Smi');
  });

  testWidgets('富文本公告卡显示两行摘要，整卡把长 ID 交给宿主', (tester) async {
    GroupAnnouncementMessage? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageBubble(
            message: _message(_wireWithContent({
              'content': _richBody.replaceFirst('会议通知', '会议通知[ZDEmoji_Like]'),
            })),
            conversationID: _group,
            isSelf: false,
            maxWidth: 350,
            messageListStore: null,
            config: ChatMessageListConfig(
              onGroupAnnouncementTap: (_, card) => opened = card,
            ),
          ),
        ),
      ),
    );
    expect(find.text('群公告'), findsOneWidget);
    final preview = tester.widget<RichText>(
      find.text('会议通知\uFFFC [图片]', findRichText: true),
    );
    expect(preview.maxLines, 2);
    expect(preview.overflow, TextOverflow.ellipsis);
    await tester.tap(find.byType(Image));
    expect(opened?.announcementId, _id);
  });

  testWidgets('会话首页显示发送者和单行群公告摘要', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationItem(
            conversation: ConversationInfo(
              conversationID: _group,
              type: ConversationType.group,
              title: '项目群',
              avatarURL: '',
              lastMessage:
                  _message(_wireWithContent({'summary': '开会[ZDEmoji_Smile]'})),
            ),
            contentBuilder: (_, subtitle) => subtitle,
            config: const ChatConversationActionConfig(),
          ),
        ),
      ),
    );
    final preview = find.text('发布者：[群公告]开会[微笑]');
    expect(tester.widget<Text>(preview).maxLines, 1);
  });

  testWidgets('含表情的公告菜单保留本地删除，置灰复制和转发且无撤回入口', (tester) async {
    Map<String, bool>? actions;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageActionsScope(
            config: null,
            onMessagesChanged: (_) {},
            // 固定操作即使置灰也会出现在面板中，按回调是否存在判断可用性。
            showActions: (message, anchor, row, items, react) => actions = {
              for (final item in items)
                if (item.id case final String id) id: item.onTap != null,
            },
            child: MessageBubble(
              message:
                  _message(_wireWithContent({'summary': '开会[ZDEmoji_Like]'})),
              conversationID: _group,
              isSelf: true,
              maxWidth: 350,
              messageListStore: MessageListStore.create(conversationID: _group),
              config: const ChatMessageListConfig(
                isSupportCopy: true,
                isSupportRecall: true,
                isSupportForward: true,
                isSupportDelete: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.longPress(find.text('开会\uFFFC', findRichText: true));
    expect(actions, containsPair('delete', true));
    expect(actions, containsPair('copy', false));
    expect(actions, isNot(contains('recall')));
    expect(actions, containsPair('forward', false));
  });
}
