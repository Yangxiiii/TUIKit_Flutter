import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/conversation_list/rich_content_preview.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_markdown.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

import '../fixtures/emoji_fixture.dart';

void main() {
  testWidgets('iOS 会话摘要、草稿、富文本和提及统一使用 14 号字', (tester) async {
    final plain = MessageInfo(
      messageType: MessageType.text,
      messagePayload: TextMessagePayload(text: '普通摘要'),
    );
    final rich = MessageInfo(
      from: MessageSenderInfo(userID: 'sender'),
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        customData: const RichContentMessage([RichTextBlock('**富文本摘要**')])
            .toCustomData(),
      ),
    );
    final file = MessageInfo(
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(fileName: 'xxx.mp3'),
    );
    final big = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        customData: const BigFileMessage(
          url: 'https://example.com/download',
          name: '报告.pdf',
          size: 12,
        ).toCustomData(),
      ),
    );
    for (final (message, draft, mentions, label) in [
      (plain, null, false, '普通摘要'),
      (file, null, false, '[文件]xxx.mp3'),
      (big, null, false, '[文件]报告.pdf'),
      (rich, '草稿摘要', false, '草稿摘要'),
      (rich, null, true, '富文本摘要'),
    ]) {
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.25),
          ),
          child: child!,
        ),
        home: Scaffold(
          body: ConversationItem(
            conversation: ConversationInfo(
              conversationID: mentions ? 'group_summary' : 'c2c_summary',
              type: mentions ? ConversationType.group : ConversationType.c2c,
              lastMessage: message,
              draft: draft,
              unreadCount: mentions ? 1 : 0,
              groupAtInfoList: [
                if (mentions) GroupAtInfo(msgSeq: 1, atType: GroupAtType.atMe),
              ],
            ),
            contentBuilder: (_, subtitle) => subtitle,
            groupSenderNameBuilder: (context, message) => '群昵称',
            config: const ChatConversationActionConfig(),
          ),
        ),
      ));

      final subtitle = tester.widget<RichText>(find.descendant(
        of: find.byType(ConversationItem),
        matching: find.byType(RichText),
      ));
      expect(subtitle.text.toPlainText(), contains(label));
      // 通知仅提取该条消息，草稿和提及标记属于接收设备的会话行。
      expect(
          conversationPushDescription(
              tester.element(find.byType(ConversationItem)), message),
          message == rich ? '富文本摘要' : label);
      if (mentions) {
        final locale =
            AppLocalization.of(tester.element(find.byType(ConversationItem)));
        expect(
            subtitle.text.toPlainText(), contains(locale.conversationListAtMe));
        expect(subtitle.text.toPlainText(), contains('群昵称：富文本摘要'));
      }
      if (draft != null) {
        expect(subtitle.text.toPlainText(), isNot(contains('富文本摘要')));
      }
      final sizes = _textSpans(subtitle.text)
          .where((span) => span.text?.trim().isNotEmpty == true)
          .map((span) => span.style?.fontSize);
      expect(sizes, everyElement(14), reason: label);
      if (identical(message, plain) && draft == null) {
        expect(subtitle.textScaler.scale(14), 17.5);
      }
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('会话摘要的最新消息发送失败时使用叹号', (tester) async {
    for (final status in [MessageStatus.sendFail, MessageStatus.sendSuccess]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ConversationItem(
            conversation: ConversationInfo(
              conversationID: 'c2c_status',
              lastMessage: MessageInfo(
                status: status,
                isSentBySelf: true,
                messageType: MessageType.text,
                messagePayload: TextMessagePayload(text: '消息'),
              ),
            ),
            config: const ChatConversationActionConfig(),
          ),
        ),
      ));
      expect(find.byIcon(AppIcons.noticeLine),
          status == MessageStatus.sendFail ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('会话摘要隐藏群描述提示，行仍可打开会话', (tester) async {
    var openedChats = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ConversationItem(
          conversation: ConversationInfo(
            conversationID: 'group_team',
            type: ConversationType.group,
            lastMessage: MessageInfo(
              msgID: 'notice',
              messageType: MessageType.custom,
              conversationType: ConversationType.group,
              messagePayload: CustomMessagePayload(customData: '''
{"businessID":"oa_system_notice","version":1,"eventId":"notice",
 "type":"group.description_changed","occurredAt":"2026-12-01T12:00:00Z",
 "data":{"operator":{"userId":"operator","nameSnapshot":"张三(小张)"},
         "newDescription":"新描述"}}
'''),
            ),
          ),
          config: const ChatConversationActionConfig(),
          contentBuilder: (_, subtitle) =>
              SizedBox(width: 400, child: subtitle),
          onTap: () => openedChats++,
        ),
      ),
    ));
    final summary = find.text('张三(小张) 更新了群描述：新描述');
    expect(summary, findsNothing);
    expect(
        find.bySemanticsIdentifier(
          'tim.conversation.groupInfoOperator.group_team',
        ),
        findsNothing);
    await tester.tap(find.byType(ConversationItem));
    expect(openedChats, 1);
  });

  testWidgets('直发推送按图文顺序展示附件，移除排版并保留可见的链接文字', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(ScaffoldMessenger));
    final message = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        description: 'oarichimage',
        customData:
            '{"businessID":"oa_rich_content","version":1,"payload":{"blocks":['
            '{"type":"image","url":"https://example.com/a.png","width":24,"height":24},'
            '{"type":"text","text":"**收到**[详情](https://example.com)"}]}}',
      ),
    );
    expect(conversationPushDescription(context, message), '[图片] 收到详情');
    expect(
        conversationPushDescription(
            context, MessageInfo(messageType: MessageType.merged)),
        '[会话记录]');
    final prefix = '字' * 49;
    expect(clipConversationPush('$prefix🙂后'), '$prefix🙂');
  });

  test('媒体转文件时保留语言和隐藏详情设置', () {
    expect(filePushDescription('[视频]', '拍摄.mp4'), '[文件]拍摄.mp4');
    expect(filePushDescription('[Image]', 'a.pdf'), '[File]a.pdf');
    expect(filePushDescription('你收到一条新消息', 'a.pdf'), isNull);
  });

  test('语音会话摘要保留空格和设计秒号，历史未知秒数不伪造', () {
    expect(voiceConversationPreview('[语音]', 1), '[语音] 1″');
    expect(voiceConversationPreview('[语音]', 10), '[语音] 10″');
    expect(voiceConversationPreview('[语音]', 60), '[语音] 60″');
    expect(voiceConversationPreview('[Voice]', 12), '[Voice] 12″');
    expect(voiceConversationPreview('[语音]', 0), '[语音]');
    expect(voiceConversationPreview('[语音]', -1), '[语音]');
    expect(voiceConversationPreview('[语音]', null), '[语音]');
  });
  testWidgets('单行富文本保留列表、引用、代码和转义，撤回及未知协议不使用旧正文', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox();
    })));
    const cases = {
      '1. **第一项**\n2. 第二项': '1. 第一项 2. 第二项',
      '- 第一项\n- 第二项': '• 第一项 • 第二项',
      '> 引用': '▎ 引用',
      r'\*\*原样\*\* `**代码**`': '**原样** **代码**',
      '![原图](https://example.com/a.png)': '[图片]',
    };
    for (final entry in cases.entries) {
      final preview = richContentConversationPreview(
          context,
          MessageInfo(
            messageType: MessageType.custom,
            messagePayload: CustomMessagePayload(
                customData: RichContentMessage([RichTextBlock(entry.key)])
                    .toCustomData()),
          ),
          const TextStyle(fontSize: 14));
      expect(preview!.toPlainText(), entry.value);
    }
    for (final message in [
      MessageInfo(
        status: MessageStatus.revoked,
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
            customData: const RichContentMessage([RichTextBlock('不可显示的正文')])
                .toCustomData()),
      ),
      MessageInfo(
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(customData: 'invalid-json')),
      MessageInfo(
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '**普通消息原文**')),
    ]) {
      expect(
          richContentConversationPreview(
              context, message, const TextStyle(fontSize: 14)),
          isNull);
    }
  });

  testWidgets('已缓存的摘要跟随原地编辑、主题样式及撤回状态刷新', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox();
    })));
    final cache = RichContentConversationPreviewCache();
    final payload = CustomMessagePayload(
      customData:
          const RichContentMessage([RichTextBlock('**原文**')]).toCustomData(),
    );
    final message = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: payload,
    );
    TextSpan? read(Color color) => richContentConversationPreview(
        context, message, TextStyle(color: color),
        cache: cache);
    expect(read(Colors.black)!.toPlainText(), '原文');
    expect(read(Colors.red)!.style!.color, Colors.red);
    payload.customData =
        const RichContentMessage([RichTextBlock('修改')]).toCustomData();
    expect(read(Colors.black)!.toPlainText(), '修改');
    message.status = MessageStatus.revoked;
    expect(read(Colors.black), isNull);
  });

  testWidgets('会话行显示富文本可见文字和文件名，图片视频保留占位且点击进入会话', (tester) async {
    const content = RichContentMessage([
      RichTextBlock(
          '**粗体** *斜体* ~下划线~ ~~删除~~ [链接](https://example.com) **~组合~** '
          'https://example.com/a?q=1\n\n> 引用\n\n- 第一项\n- 第二项'),
      RichImageBlock('https://example.com/image.png', 640, 360),
      RichTextBlock('**后续**'),
      RichFileBlock(
          'https://example.com/a.pdf', '报告.pdf', 1024, 'application/pdf'),
      RichFileBlock('https://example.com/a.mp4', '视频.mp4', 1024, 'video/mp4',
          width: 160, height: 90),
    ]);
    var openCount = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: ConversationItem(
        conversation: ConversationInfo(
          conversationID: 'c2c_rich',
          avatarURL: '',
          lastMessage: MessageInfo(
            messageType: MessageType.custom,
            messagePayload:
                CustomMessagePayload(customData: content.toCustomData()),
          ),
        ),
        contentBuilder: (_, subtitle) => SizedBox(width: 320, child: subtitle),
        config: const ChatConversationActionConfig(
            isSupportPin: false, isSupportDelete: false),
        onTap: () => openCount++,
      )),
    ));
    final preview = tester.widget<RichText>(find.byType(RichText));
    expect(
        preview.text.toPlainText(),
        '粗体 斜体 下划线 删除 链接 组合 https://example.com/a?q=1 引用 第一项 第二项 '
        '[图片] 后续 [文件]报告.pdf [视频]');
    expect(preview.maxLines, 1);
    expect(preview.overflow, TextOverflow.ellipsis);
    final span = _textSpans(preview.text).single;
    expect(span.style?.fontWeight, FontScheme.caption2Regular.fontWeight);
    expect(span.style?.fontStyle, isNot(FontStyle.italic));
    expect(span.style?.decoration ?? TextDecoration.none, TextDecoration.none);
    expect(span.recognizer, isNull);
    await tester.tap(find.byType(RichText));
    expect(openCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('富文本摘要与聊天气泡显示相同文字，不暴露格式及链接语法', (tester) async {
    const source = '**粗体** ~~删除~~ ~下划线~ *斜体* [链接](https://example.com)';
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (value) {
        context = value;
        return const RichContentMarkdown(
          data: source,
          textStyle: TextStyle(fontSize: 14),
        );
      }),
    ));
    final visibleText = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((widget) => widget.text.toPlainText())
        .join();
    final message = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        customData:
            const RichContentMessage([RichTextBlock(source)]).toCustomData(),
      ),
    );
    expect(visibleText, '粗体 删除 下划线 斜体 链接');
    expect(MessageUtil.getMessageAbstract(message, context), visibleText);
    expect(
      MessageUtil.getMessageAbstract(
        MessageInfo(
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: source),
        ),
        context,
      ),
      source,
    );
  });

  test('摘要按一个换行替换一个空格且保持URL原样', () {
    const source = '甲\r\n乙\r丙\nhttps://example.com/a?q=1';
    expect(
      singleLineConversationPreview(source),
      '甲 乙 丙 https://example.com/a?q=1',
    );
    expect(source, contains('\r\n'));
  });

  testWidgets('会话及两种草稿只渲染已注册的表情，保留手打名称、未知及旧编码', (tester) async {
    configureEmojiFixture();
    addTearDown(() {
      EmojiManager.configure(assetPackage: 'feature_tim', emojis: const []);
    });
    const source =
        '好[ZDEmoji_Like][ZDEmoji_Smile]\r\n[点赞][ZDEmoji_Unknown][TUIEmoji_Smile]';
    const expected = '好\uFFFC\uFFFC [点赞][ZDEmoji_Unknown][TUIEmoji_Smile]';
    for (final draft in [
      null,
      source,
      const RichContentDraft(blocks: [RichContentDraftTextBlock(1, source)])
          .toPersistedString(),
    ]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ConversationItem(
            conversation: ConversationInfo(
              conversationID: 'c2c_emoji',
              draft: draft,
              lastMessage: MessageInfo(
                messageType: MessageType.text,
                messagePayload: TextMessagePayload(text: source),
              ),
            ),
            contentBuilder: (_, subtitle) => subtitle,
            config: const ChatConversationActionConfig(),
          ),
        ),
      ));
      final subtitle = find.descendant(
        of: find.byType(ConversationItem),
        matching: find.byType(RichText),
      );
      final line = tester.widget<RichText>(subtitle);
      expect(line.text.toPlainText(), contains(expected));
      expect(line.maxLines, 1);
      expect(line.overflow, TextOverflow.ellipsis);
      final images = tester.widgetList<Image>(
          find.descendant(of: subtitle, matching: find.byType(Image)));
      expect(images.map((image) => image.semanticLabel), ['点赞', '微笑']);
      expect(images.map((image) => image.height), everyElement(18));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('群摘要保留发送者和提及，普通表情用图片，纯文字推送仍用名称', (tester) async {
    configureEmojiFixture();
    addTearDown(() {
      EmojiManager.configure(assetPackage: 'feature_tim', emojis: const []);
    });
    const rich = RichContentMessage([
      RichTextBlock('**收到**[ZDEmoji_Like]'),
      RichFileBlock('https://example.com/a.mp3', '示例.mp3', 12, 'audio/mpeg'),
    ]);
    final message = MessageInfo(
      from: MessageSenderInfo(userID: 'sender'),
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(customData: rich.toCustomData()),
    );
    // 同一消息分别走会话行和纯文本出口，图片只出现在可视行。
    expect(richContentConversationSummary(message), '收到[点赞] [文件]');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ConversationItem(
          conversation: ConversationInfo(
            conversationID: 'group_team',
            type: ConversationType.group,
            lastMessage: message,
            unreadCount: 1,
            groupAtInfoList: [GroupAtInfo(msgSeq: 1, atType: GroupAtType.atMe)],
          ),
          groupSenderNameBuilder: (context, message) => '群昵称',
          contentBuilder: (_, subtitle) =>
              SizedBox(width: 230, child: subtitle),
          config: const ChatConversationActionConfig(),
        ),
      ),
    ));
    final line = tester.widget<RichText>(find.byType(RichText));
    expect(line.text.toPlainText(), contains('群昵称：收到\uFFFC [文件]示例.mp3'));
    expect(
        line.text.toPlainText(),
        contains(
            AppLocalization.of(tester.element(find.byType(ConversationItem)))
                .conversationListAtMe));
    expect(tester.widget<Image>(find.byType(Image)).semanticLabel, '点赞');
    expect(tester.takeException(), isNull);
  });
}

/// 展开样式树，核对实际送入会话行渲染的文字及格式。
Iterable<TextSpan> _textSpans(InlineSpan span) sync* {
  if (span is TextSpan) {
    yield span;
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* _textSpans(child);
    }
  }
}
