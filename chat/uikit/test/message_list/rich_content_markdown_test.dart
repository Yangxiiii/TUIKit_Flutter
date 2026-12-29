import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:app_ui/app_ui.dart' show AppDarkColorScheme, AppNormalColorScheme;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/mention/message_mentions.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_markdown_parser.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_markdown.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/text_message_widget.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_user_full_info.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

void main() {
  testWidgets('富文本气泡保留单行正文空格、格式和链接', (tester) async {
    const url = 'https://example.com/path';
    for (final (title, leading, source, visible, trailing) in [
      ('', '  ', '**加粗**', '加粗', '  '),
      ('  标题  ', '    ', '**加粗**', '加粗', '　 '),
      ('', '  ', url, url, '  '),
    ]) {
      final content = RichContentDraft(title: title, blocks: [
        RichContentDraftTextBlock(1, '$leading$source$trailing'),
      ]).toMessage()!;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CustomMessageWidget(
            message: MessageInfo(
              messageType: MessageType.custom,
              messagePayload: CustomMessagePayload(
                customData: content.toCustomData(),
              ),
            ),
            isSelf: true,
            maxWidth: 400,
            config: const ChatMessageListConfig(),
          ),
        ),
      ));
      final spans = tester.widgetList<RichText>(find.descendant(
        of: find.byType(RichContentBody),
        matching: find.byType(RichText),
      ));
      expect(spans.map((widget) => widget.text.toPlainText()).join(),
          '$title$leading$visible$trailing');
      final body = spans
          .expand((widget) => _textSpans(widget.text))
          .singleWhere((span) => span.text == visible);
      if (source == url) {
        expect(body.recognizer, isA<TapGestureRecognizer>());
      } else {
        expect(body.style?.fontWeight, FontWeight.bold);
      }
    }
  });

  testWidgets('富文本气泡保留正文中间的空格和连续空白行', (tester) async {
    const source = '**甲**  \n  乙  \n \t\n\n  **丙**  丁  ';
    const visible = '甲  \n  乙  \n \t\n\n  丙  丁  ';
    final sent =
        const RichContentMessage([RichTextBlock(source)]).toCustomData();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CustomMessageWidget(
          message: MessageInfo(
            messageType: MessageType.custom,
            messagePayload: CustomMessagePayload(customData: sent),
          ),
          isSelf: false,
          maxWidth: 400,
          config: const ChatMessageListConfig(),
        ),
      ),
    ));
    final spans = tester.widgetList<RichText>(find.descendant(
      of: find.byType(RichContentBody),
      matching: find.byType(RichText),
    ));
    expect(spans.map((widget) => widget.text.toPlainText()).join(), visible);
    final paragraph = spans.singleWhere((w) => w.text.toPlainText() == visible);
    for (final word in ['甲', '丙']) {
      final span = _textSpans(paragraph.text).singleWhere((s) => s.text == word);
      expect(span.style?.fontWeight, FontWeight.bold);
    }
  });

  testWidgets('连续引用共享底色和竖线，普通段落隔开的引用各自绘制', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: RichContentMarkdown(
          data: '> 第一段引用\n\n> 第二段引用\n\n\n> 第三段引用\n\n'
              '正文\n\n> 独立引用\n\n```\n> 代码原文\n```',
          textStyle: TextStyle(fontSize: 14),
          useChatBubbleStyle: true,
          preserveParagraphWhitespace: true,
        ),
      ),
    ));

    DecoratedBox quoteOf(String text) => tester.widget<DecoratedBox>(
          find.ancestor(
            of: find.text(text, findRichText: true),
            matching: find.byWidgetPredicate((widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).border
                    is BorderDirectional),
          ),
        );

    final firstQuote = quoteOf('第一段引用');
    expect((firstQuote.decoration as BoxDecoration).color,
        const Color(0xFFF3F4F6));
    expect(quoteOf('第二段引用'), same(firstQuote));
    expect(quoteOf('第三段引用'), same(firstQuote));
    expect(quoteOf('独立引用'), isNot(same(firstQuote)));
    expect(find.text('> 代码原文', findRichText: true), findsOneWidget);
  });

  testWidgets('富文本收发气泡沿用 uni-app 引用样式并保留列表对齐', (tester) async {
    const source = '普通段落\n\n> 引用内容\n\n9. 第一项\n10. 第二项\n\n- 无序项';
    final message = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        customData:
            const RichContentMessage([RichTextBlock(source)]).toCustomData(),
      ),
    );
    for (final (isSelf, brightness) in [
      (false, Brightness.light),
      (true, Brightness.light),
      (false, Brightness.dark),
      (true, Brightness.dark),
    ]) {
      final isDark = brightness == Brightness.dark;
      final colors =
          isDark ? const AppDarkColorScheme() : const AppNormalColorScheme();
      final plainBubbleKey = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: brightness, extensions: [colors]),
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextMessageWidget(
                bubbleKey: plainBubbleKey,
                message: MessageInfo(
                  messageType: MessageType.text,
                  messagePayload: TextMessagePayload(text: '普通消息'),
                ),
                isSelf: isSelf,
                maxWidth: 400,
                config: const ChatMessageListConfig(),
              ),
              CustomMessageWidget(
                message: message,
                isSelf: isSelf,
                maxWidth: 400,
                config: const ChatMessageListConfig(),
              ),
            ],
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final quoteBox = find.ancestor(
        of: find.text('引用内容', findRichText: true),
        matching: find.byWidgetPredicate((widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).border != null),
      );
      final quote = tester.widget<DecoratedBox>(quoteBox);
      final quoteDecoration = quote.decoration as BoxDecoration;
      expect(quoteDecoration.color,
          isDark ? const Color(0xFF1F1F1F) : const Color(0xFFF3F4F6));
      expect(quoteDecoration.border, isA<BorderDirectional>());
      final border = quoteDecoration.border! as BorderDirectional;
      expect(border.start.width, 3);
      expect(border.start.color,
          isDark ? const Color(0xFF3A3A3C) : const Color(0xFFE4E7ED));
      expect(border.top, BorderSide.none);
      expect(border.end, BorderSide.none);
      expect(border.bottom, BorderSide.none);

      final plainPadding = tester.widget<Container>(find.byKey(plainBubbleKey))
          .padding!
          .resolve(TextDirection.ltr);
      final richBubble = tester.getRect(find.byWidgetPredicate(
          (widget) => widget is Container && widget.child is RichContentBody));
      final richBody = tester.getRect(find.byType(RichContentBody));
      expect(richBubble.right - richBody.right, plainPadding.right);
      expect(tester.getTopLeft(quoteBox).dx - richBubble.left, plainPadding.left);
      expect((quote.child as Padding).padding,
          const EdgeInsets.symmetric(horizontal: 12, vertical: 4));
      final quoteText = tester.widget<RichText>(
        find.descendant(of: quoteBox, matching: find.byType(RichText)),
      );
      final quoteSpan =
          _textSpans(quoteText.text).singleWhere((span) => span.text == '引用内容');
      expect(quoteSpan.style?.color,
          isDark ? const Color(0xFFD1D5DB) : const Color(0xFF606266));
      for (final (marker, label) in [
        ('9.', '第一项'),
        ('10.', '第二项'),
        ('•', '无序项'),
      ]) {
        final bullet = find.byWidgetPredicate(
            (widget) => widget is Text && widget.data?.trimRight() == marker);
        final text = tester.widget<Text>(bullet);
        expect(text.style?.color, colors.chatLink);
        expect(text.style?.fontSize,
            Theme.of(tester.element(bullet)).textTheme.bodyMedium?.fontSize);
        expect(tester.getTopLeft(bullet).dx - richBubble.left, plainPadding.left);
        expect(text.textAlign, TextAlign.start);

        final markerText = tester.widget<RichText>(find.descendant(
          of: bullet,
          matching: find.byType(RichText),
        ));
        final prefix = TextPainter(
          text: TextSpan(text: '$marker ', style: markerText.text.style),
          textDirection: TextDirection.ltr,
          textScaler: markerText.textScaler,
        )..layout();
        final prefixWidth = prefix.width;
        prefix.dispose();
        final labelStart =
            tester.getTopLeft(find.text(label, findRichText: true));
        expect(labelStart.dx - tester.getTopLeft(bullet).dx,
            closeTo(prefixWidth, .01), reason: '$marker $label');
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('引用内的嵌套列表紧贴标记，正文可在窄气泡内换行', (tester) async {
    const nestedText = '嵌套列表内容较长，需要在窄气泡里面分成多行显示';
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 220,
            child: RichContentMarkdown(
              data: '> 12. 外层列表\n>     - $nestedText',
              textStyle: TextStyle(fontSize: 14),
              useChatBubbleStyle: true,
              preserveParagraphWhitespace: true,
            ),
          ),
        ),
      ),
    ));

    final parent = find.text('外层列表', findRichText: true);
    final marker = find.text('• ');
    final body = find.text(nestedText, findRichText: true);
    expect(tester.getTopLeft(marker).dx, tester.getTopLeft(parent).dx);
    expect(tester.getTopLeft(body).dx, tester.getTopRight(marker).dx);
    expect(
      tester.getSize(body).height,
      greaterThan(tester.getSize(parent).height),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('富文本收发两侧的四个气泡角均使用聊天页配置的圆角', (tester) async {
    const url = 'https://example.com';
    final message = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        customData:
            const RichContentMessage([RichTextBlock('**正文** <$url> ~手动下划线~')])
                .toCustomData(),
      ),
    );
    for (final isSelf in [false, true]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CustomMessageWidget(
            message: message,
            isSelf: isSelf,
            maxWidth: 400,
            config: const ChatMessageListConfig(textBubbleCornerRadius: 12),
          ),
        ),
      ));
      final bubble = find.ancestor(
        of: find.byType(RichContentBody),
        matching: find.byWidgetPredicate((widget) =>
            widget is Container && widget.decoration is BoxDecoration),
      );
      final decoration =
          tester.widget<Container>(bubble).decoration as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(12));
      final spans = tester
          .widgetList<RichText>(find.descendant(
            of: find.byType(RichContentBody),
            matching: find.byType(RichText),
          ))
          .expand((widget) => _textSpans(widget.text));
      final link = spans.singleWhere((span) => span.text == url);
      expect(link.style?.color, const Color(0xFF0370ED));
      expect(link.style?.decoration?.contains(TextDecoration.underline),
          isNot(true));
      final formatted = spans.singleWhere((span) => span.text == '手动下划线');
      expect(formatted.style?.decoration?.contains(TextDecoration.underline),
          isTrue);
    }
  });

  final mobilePlatforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.ohos,
  });

  testWidgets('表情后的长句从当前行起排，只把放不下的文字折到下一行', (tester) async {
    _configureLikeEmoji();
    const emoji = '[ZDEmoji_Like]';
    for (final prefix in [emoji, '$emoji$emoji', '好$emoji']) {
      final paragraph =
          await _pumpEmojiBubble(tester, '$prefix今天下午三点在会议室讨论方案');
      final image = tester.getRect(find.byType(Image).last);
      final first = _characterCenter(paragraph, '今');
      expect(first.dx, greaterThan(image.right));
      expect(first.dy, inInclusiveRange(image.top, image.bottom));
      expect(_characterCenter(paragraph, '案').dy, greaterThan(image.bottom));
    }
  }, variant: mobilePlatforms);

  testWidgets('表情后的手动换行和连续空行在宽气泡中原样保留', (tester) async {
    _configureLikeEmoji();
    for (final separator in ['\n', '\n\n', '\n\n\n']) {
      final paragraph = await _pumpEmojiBubble(
          tester, '[ZDEmoji_Like]$separator今天',
          width: 400);
      expect(paragraph.text.toPlainText(includeSemanticsLabels: false),
          '\uFFFC$separator今天');
      final image = tester.getRect(find.byType(Image));
      expect(_characterCenter(paragraph, '今').dy, greaterThan(image.bottom));
    }
  }, variant: mobilePlatforms);

  testWidgets('群聊和单聊的富文本表情保持原尺寸，文字格式只作用于两侧正文', (tester) async {
    _configureLikeEmoji();
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final emoji =
        find.byWidgetPredicate((w) => w is Image && w.semanticLabel == '点赞');
    for (final type in [ConversationType.group, ConversationType.c2c]) {
      // 群聊在同一格式段内混排提及和表情，放大系统字号后仍应在窄气泡中正常换行。
      final scale = type == ConversationType.group ? 1.2 : 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      final mention = type == ConversationType.group ? '@小张 ' : '';
      final text = '收到[ZDEmoji_Like][ZDEmoji_Like] '
          '***~~~$mention前[ZDEmoji_Like]后~~~***\n\n- 列表[ZDEmoji_Like] [ZDEmoji_Unknown]😀';
      final message = MessageInfo(
        conversationType: type,
        messageType: MessageType.custom,
        status: type == ConversationType.group
            ? MessageStatus.sendSuccess
            : MessageStatus.localImported,
        messagePayload: CustomMessagePayload(
            customData:
                RichContentMessage([RichTextBlock(text)]).toCustomData()),
        rawMessage: type != ConversationType.group
            ? null
            : V2TimMessage.fromJson({
                'message_risk_type_identified': 0,
                'message_cloud_custom_str': jsonEncode({
                  MessageMentions.key: {
                    'version': 1,
                    'items': MessageMentions.encode(
                        text,
                        [
                          MentionInfo(
                              userID: 'member',
                              displayName: '小张',
                              startIndex: text.indexOf('@')),
                        ],
                        0),
                  },
                }),
              }),
      );
      await tester.pumpWidget(DefaultAssetBundle(
        bundle: _EmojiAssetBundle(),
        child: MaterialApp(
          home: Scaffold(
            // 与聊天列表相同，窄气泡可以随系统字号向下增高并滚动。
            body: SingleChildScrollView(
              child: CustomMessageWidget(
                message: message,
                isSelf: true,
                maxWidth: type == ConversationType.group ? 144 : 400,
                config: const ChatMessageListConfig(),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      // 连续表情、格式和提及混排的段落走不同渲染分支，逐个量实际尺寸。
      expect(emoji, findsNWidgets(4), reason: type.name);
      for (var index = 0; index < 4; index++) {
        expect(tester.getSize(emoji.at(index)), const Size.square(22));
      }
      expect(find.textContaining('[ZDEmoji_Unknown]😀', findRichText: true),
          findsOneWidget);
      expect(find.textContaining('@小张', findRichText: true),
          mention.isEmpty ? findsNothing : findsOneWidget);
      // 直接显示原文也能看到姓名，另查提及定位，确保进入对应的渲染分支。
      final markdown =
          tester.widget<RichContentMarkdown>(find.byType(RichContentMarkdown));
      expect(markdown.mentions, hasLength(mention.isEmpty ? 0 : 1));
      final paragraph = tester.renderObject<RenderParagraph>(
          find.byWidgetPredicate(
              (w) => w is RichText && w.text.toPlainText().contains('前')));
      _expectFormattedEmoji(paragraph.text);
      expect(paragraph.textScaler.scale(16), closeTo(16 * scale, .001));
      if (type == ConversationType.group) {
        expect(_characterCenter(paragraph, '后').dy,
            greaterThan(_characterCenter(paragraph, '收').dy));
      }
      expect(tester.takeException(), isNull);
    }

    await tester.pumpWidget(DefaultAssetBundle(
      bundle: _EmojiAssetBundle(),
      child: MaterialApp(
        home: Scaffold(
          body: Column(children: [
            TextMessageWidget(
              message: MessageInfo(
                messageType: MessageType.face,
                messagePayload: FaceMessagePayload(faceData: '[ZDEmoji_Like]'),
              ),
              isSelf: false,
              maxWidth: 144,
              config: const ChatMessageListConfig(),
            ),
            const RichContentBody(
              content: RichContentMessage([RichTextBlock('公告[ZDEmoji_Like]')]),
              textStyle: TextStyle(fontSize: 14),
              maxMediaWidth: 144,
              semanticsPrefix: 'test.announcement',
            ),
          ]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(emoji, findsNWidgets(2));
    expect(tester.getSize(emoji.first), const Size.square(22));
    expect(tester.getSize(emoji.last), const Size.square(14));
    expect(tester.takeException(), isNull);
  }, variant: mobilePlatforms);

  for (final rich in [false, true]) {
    testWidgets('${rich ? '图文' : '普通'}群消息只给当前接收者的个人提及添加胶囊', (tester) async {
      final sdk = TencentImSDKPlugin.v2TIMManager;
      final login = LoginStore.shared;
      final previous = login.loginState.loginUserInfo;
      TencentImSDKPlugin.v2TIMManager = _MentionLoginSdk();
      addTearDown(() async {
        await login.setSelfInfo(userInfo: previous ?? UserProfile(userID: ''));
        TencentImSDKPlugin.v2TIMManager = sdk;
      });
      await login.setSelfInfo(userInfo: UserProfile(userID: 'me'));

      const name = '同名（昵称）……';
      const text = '@$name @$name @所有人 正文（保留）……';
      final mentions = [
        MentionInfo(userID: 'other', displayName: name, startIndex: 0),
        MentionInfo(
            userID: 'me', displayName: name, startIndex: name.length + 2),
        MentionInfo(
          userID: MentionInfo.atAllUserID,
          displayName: '所有人',
          startIndex: text.indexOf('@所有人'),
        ),
      ];
      final message = MessageInfo(
        conversationType: ConversationType.group,
        messageType: rich ? MessageType.custom : MessageType.text,
        messagePayload: rich
            ? CustomMessagePayload(
                customData:
                    RichContentMessage([RichTextBlock(text)]).toCustomData())
            : TextMessagePayload(text: text),
        rawMessage: V2TimMessage.fromJson({
          'message_risk_type_identified': 0,
          'message_cloud_custom_str': jsonEncode({
            MessageMentions.key: {
              'version': 1,
              'items': MessageMentions.encode(text, mentions, 0),
            },
          }),
        }),
      );
      final clicked = <String>[];
      final config =
          ChatMessageListConfig(onMentionTap: (_, id) => clicked.add(id));
      Future<void> mount({bool isSelf = false}) =>
          tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: rich
                  ? CustomMessageWidget(
                      message: message,
                      isSelf: isSelf,
                      maxWidth: 320,
                      config: config)
                  : TextMessageWidget(
                      message: message,
                      isSelf: isSelf,
                      maxWidth: 320,
                      config: config),
            ),
          ));

      await mount();
      const colors = AppNormalColorScheme();
      final pill = find.byWidgetPredicate((widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).color == colors.chatMention &&
          (widget.decoration as BoxDecoration).borderRadius ==
              BorderRadius.circular(27));
      expect(pill, findsOneWidget);
      final label = find.descendant(of: pill, matching: find.byType(Text));
      final labelWidget = tester.widget<Text>(label);
      expect(labelWidget.data, '@同名(昵称)...');
      expect(find.textContaining('正文（保留）……', findRichText: rich), findsWidgets);
      expect(labelWidget.style?.color, colors.onPrimary);
      expect(labelWidget.style?.height, 20 / 16);
      expect(tester.getSize(pill).height, 28);
      await tester.tap(label);
      expect(clicked, ['me']);

      message.conversationType = ConversationType.c2c;
      await mount();
      expect(pill, findsNothing);
      message.conversationType = ConversationType.group;
      await mount(isSelf: true);
      expect(pill, findsNothing);
    });

    testWidgets('${rich ? '图文' : '普通'}消息仅给个人提及附加行内回执', (tester) async {
      const text = '@甲 @乙 @所有人';
      final mentions = [
        MentionInfo(userID: 'a', displayName: '甲', startIndex: 0),
        MentionInfo(userID: 'b', displayName: '乙', startIndex: 3),
        MentionInfo(
            userID: MentionInfo.atAllUserID, displayName: '所有人', startIndex: 6),
      ];
      Widget indicator(String id) =>
          SizedBox(key: ValueKey(id), width: 6, height: 6);
      final message = MessageInfo(
        messageType: MessageType.text,
        messagePayload: TextMessagePayload(text: text),
        conversationType: ConversationType.group,
        rawMessage: V2TimMessage.fromJson({
          'message_risk_type_identified': 0,
          'message_cloud_custom_str': jsonEncode({
            MessageMentions.key: {
              'version': 1,
              'items': MessageMentions.encode(text, mentions, 0),
            },
          }),
        }),
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: rich
              ? RichContentMarkdown(
                  data: text,
                  textStyle: const TextStyle(fontSize: 16),
                  mentions: mentions,
                  buildMentionReceipt: indicator,
                )
              : TextMessageWidget(
                  message: message,
                  isSelf: true,
                  maxWidth: 320,
                  config: ChatMessageListConfig(
                    mentionReceiptBuilder: (_, id) => indicator(id),
                  ),
                ),
        ),
      ));
      final a = find.byKey(const ValueKey('a'));
      final b = find.byKey(const ValueKey('b'));
      expect(a, findsOneWidget);
      expect(b, findsOneWidget);
      expect(tester.getTopLeft(a).dx, lessThan(tester.getTopLeft(b).dx));
      expect(find.byKey(ValueKey(MentionInfo.atAllUserID)), findsNothing);
    });
  }

  testWidgets('富文本用原始位置标亮同名提及，保留格式并点击正确身份', (tester) async {
    const source = '普通@同名 与 **@同名**';
    final clicked = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: RichContentMarkdown(
        data: source,
        textStyle: const TextStyle(fontSize: 16),
        mentions: [
          MentionInfo(
              userID: 'selected',
              displayName: '同名',
              startIndex: source.lastIndexOf('@')),
        ],
        onMentionTap: (_, id) => clicked.add(id),
      ),
    ));
    final found = <TextSpan>[];
    for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
      rich.text.visitChildren((span) {
        if (span is TextSpan && span.text == '@同名') found.add(span);
        return true;
      });
    }
    expect(found, hasLength(1));
    expect(found.single.style?.color, const AppNormalColorScheme().primary);
    (found.single.recognizer! as TapGestureRecognizer).onTap!();
    expect(clicked, ['selected']);
    expect(find.textContaining('普通@同名', findRichText: true), findsOneWidget);
  });

  testWidgets('富文本只跟随系统无障碍缩放，普通文字仍接受应用字号', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(2)),
      child: const Column(children: [
        Text('普通文字', style: TextStyle(fontSize: 16)),
        RichContentMarkdown(data: '富文本正文', textStyle: TextStyle(fontSize: 16)),
      ]),
    )));
    final ordinary = tester.widget<RichText>(find.descendant(
        of: find.text('普通文字'), matching: find.byType(RichText)));
    final rich = tester
        .widgetList<RichText>(find.byType(RichText))
        .singleWhere((value) => value.text.toPlainText() == '富文本正文');
    expect(ordinary.textScaler.scale(16), 32);
    expect(rich.textScaler.scale(16), closeTo(19.2, .001));
  });

  testWidgets('格式文字回车后编辑器、聊天和列表保留每行的嵌套样式', (tester) async {
    const source = '**前*甲乙*后**';
    final offset = source.indexOf('乙');
    final value =
        activeMarkdownFormatInputFormatter(() => <String>{}).formatEditUpdate(
      TextEditingValue(
          text: source, selection: TextSelection.collapsed(offset: offset)),
      TextEditingValue(
          text: source.replaceRange(offset, offset, '\n'),
          selection: TextSelection.collapsed(offset: offset + 1)),
    );
    late BuildContext context;
    late TextSpan editor;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (valueContext) {
      context = valueContext;
      editor = ChatSpecialTextSpanBuilder(
              onTapUrl: (_) {},
              colorScheme: SemanticColorScheme.of(context),
              mapMarkdownMarkers: true)
          .build(value.text, textStyle: const TextStyle(fontSize: 14));
      return RichContentMarkdown(
          data: value.text, textStyle: const TextStyle(fontSize: 14));
    })));
    expect(editor.toPlainText(), '前甲\n乙后');
    final bubble = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((w) => w.text.toPlainText())
        .join();
    expect(bubble, '前甲\n乙后');
    final preview = richContentConversationPreview(
        context,
        MessageInfo(
            messageType: MessageType.custom,
            messagePayload: CustomMessagePayload(
                customData: RichContentMessage([RichTextBlock(value.text)])
                    .toCustomData())),
        const TextStyle(fontSize: 14))!;
    expect(preview.toPlainText(), '前甲 乙后');
    for (final spans in [
      _textSpans(editor).toList(),
      tester
          .widgetList<RichText>(find.byType(RichText))
          .expand((w) => _textSpans(w.text))
          .toList(),
      _textSpans(preview).toList()
    ]) {
      for (final word in ['甲', '乙']) {
        final style = spans.singleWhere((s) => s.text == word).style!;
        expect(style.fontWeight, FontWeight.bold);
        expect(style.fontStyle, FontStyle.italic);
      }
    }
  });

  testWidgets('编辑器发送的紧邻格式段在三处展示一致', (tester) async {
    const cases = [
      '**甲****乙**',
      '~~甲~~~~乙~~',
      '~甲~~乙~',
      '***甲******乙***',
      '**~~甲~~****~~乙~~**',
    ];
    for (final source in cases) {
      final sent =
          RichContentDraft(blocks: [RichContentDraftTextBlock(1, source)])
              .toMessage()!;
      late BuildContext context;
      late TextSpan editor;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
        context = value;
        editor = ChatSpecialTextSpanBuilder(
          onTapUrl: (_) {},
          colorScheme: SemanticColorScheme.of(value),
          mapMarkdownMarkers: true,
        ).build(source, textStyle: const TextStyle(fontSize: 14));
        return RichContentMarkdown(
            data: (sent.blocks.single as RichTextBlock).text,
            textStyle: const TextStyle(fontSize: 14));
      })));
      expect(editor.toPlainText(), '甲乙', reason: '编辑器：$source');
      final bubble = tester
          .widgetList<RichText>(find.byType(RichText))
          .map((widget) => widget.text.toPlainText())
          .join();
      expect(bubble, editor.toPlainText(), reason: '聊天窗口：$source');
      final preview = richContentConversationPreview(
          context,
          MessageInfo(
            messageType: MessageType.custom,
            messagePayload:
                CustomMessagePayload(customData: sent.toCustomData()),
          ),
          const TextStyle(fontSize: 14))!;
      expect(preview.toPlainText(), editor.toPlainText(),
          reason: '会话列表：$source');
    }
  });

  testWidgets('局部嵌套不丢失外层格式，聊天链接保留点击及地址校验', (tester) async {
    const source = '**前缀 *斜体* 后缀** ~下划线 ~~叠加~~ 末尾~ '
        '[**链接**](https://example.com) ~~[删除链接](https://example.com/delete)~~';
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const RichContentMarkdown(
          data: source, textStyle: TextStyle(fontSize: 14));
    })));
    final bubbleSpans = tester
        .widgetList<RichText>(find.byType(RichText))
        .expand((widget) => _textSpans(widget.text))
        .toList();
    final preview = richContentConversationPreview(
        context,
        MessageInfo(
          messageType: MessageType.custom,
          messagePayload: CustomMessagePayload(
              customData: const RichContentMessage([RichTextBlock(source)])
                  .toCustomData()),
        ),
        const TextStyle(fontSize: 14))!;
    expect(preview.toPlainText(), '前缀 斜体 后缀 下划线 叠加 末尾 链接 删除链接');
    final editor = ChatSpecialTextSpanBuilder(
      onTapUrl: (_) {},
      colorScheme: SemanticColorScheme.of(context),
      mapMarkdownMarkers: true,
    ).build(source, textStyle: const TextStyle(fontSize: 14));
    expect(editor.toPlainText(), preview.toPlainText());
    for (final spans in [
      _textSpans(editor).toList(),
      bubbleSpans,
      _textSpans(preview).toList()
    ]) {
      TextStyle styleOf(String text) =>
          spans.singleWhere((span) => span.text == text).style!;
      expect(styleOf('斜体').fontWeight, FontWeight.bold);
      expect(styleOf('斜体').fontStyle, FontStyle.italic);
      expect(
          styleOf('叠加').decoration!.contains(TextDecoration.underline), isTrue);
      expect(styleOf('叠加').decoration!.contains(TextDecoration.lineThrough),
          isTrue);
      expect(styleOf('链接').fontWeight, FontWeight.bold);
      expect(
          styleOf('链接').decoration!.contains(TextDecoration.underline), isTrue);
      expect(styleOf('删除链接').decoration!.contains(TextDecoration.underline),
          isTrue);
      expect(styleOf('删除链接').decoration!.contains(TextDecoration.lineThrough),
          isTrue);
    }
    final link = bubbleSpans.singleWhere((span) => span.text == '链接');
    (link.recognizer as TapGestureRecognizer).onTap!();
    await tester.pump();
    expect(calls.single.method, 'launch');
    expect((calls.single.arguments as Map)['url'], 'https://example.com');
    expect(
        _textSpans(preview).every((span) => span.recognizer == null), isTrue);

    // 重建时销毁旧链接资源，非法地址仍可显示文字但不能触发外部打开。
    await tester.pumpWidget(const MaterialApp(
        home: RichContentMarkdown(
      data: '~[**非法**](file:///tmp/private)~',
      textStyle: TextStyle(fontSize: 14),
    )));
    final invalid = tester
        .widgetList<RichText>(find.byType(RichText))
        .expand((widget) => _textSpans(widget.text))
        .singleWhere((span) => span.text == '非法');
    expect(invalid.recognizer, isNull);
    expect(calls, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('代码围栏、行内代码和转义文字不进入嵌套格式解析', (tester) async {
    const cases = {
      '~~~dart\n~**代码**~\n~~~': '~**代码**~',
      '`~**行内代码**~`': '~**行内代码**~',
      r'\~\*\*原样\*\*\~': '~**原样**~',
    };
    for (final entry in cases.entries) {
      await tester.pumpWidget(MaterialApp(
          home: RichContentMarkdown(
        data: entry.key,
        textStyle: const TextStyle(fontSize: 14),
      )));
      final visible = tester
          .widgetList<RichText>(find.byType(RichText))
          .map((widget) => widget.text.toPlainText())
          .join()
          .trim();
      expect(visible, entry.value, reason: entry.key);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('编辑器、聊天和列表共用全部二至四层嵌套格式', (tester) async {
    for (final markers in _nestedFormatOrders()) {
      final source = '${markers.join()}多重嵌套${markers.reversed.join()}';
      late BuildContext context;
      late TextSpan editor;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
        context = value;
        editor = ChatSpecialTextSpanBuilder(
          onTapUrl: (_) {},
          colorScheme: SemanticColorScheme.of(value),
          mapMarkdownMarkers: true,
        ).build(source, textStyle: const TextStyle(fontSize: 14));
        return RichContentMarkdown(
            data: source, textStyle: const TextStyle(fontSize: 14));
      })));
      final bubbleSpans = tester
          .widgetList<RichText>(find.byType(RichText))
          .expand((widget) => _textSpans(widget.text))
          .toList();
      expect(
          tester
              .widgetList<RichText>(find.byType(RichText))
              .map((widget) => widget.text.toPlainText())
              .join(),
          '多重嵌套',
          reason: source);
      final preview = richContentConversationPreview(
          context,
          MessageInfo(
            messageType: MessageType.custom,
            messagePayload: CustomMessagePayload(
                customData:
                    RichContentMessage([RichTextBlock(source)]).toCustomData()),
          ),
          const TextStyle(fontSize: 14))!;
      expect(preview.toPlainText(), '多重嵌套', reason: source);
      expect(editor.toPlainText(), '多重嵌套', reason: source);
      for (final spans in [
        _textSpans(editor).toList(),
        bubbleSpans,
        _textSpans(preview).toList()
      ]) {
        final style = spans.singleWhere((span) => span.text == '多重嵌套').style!;
        expect(style.fontWeight ?? FontWeight.normal,
            markers.contains('**') ? FontWeight.bold : FontWeight.normal,
            reason: source);
        expect(style.fontStyle ?? FontStyle.normal,
            markers.contains('*') ? FontStyle.italic : FontStyle.normal,
            reason: source);
        expect(style.decoration?.contains(TextDecoration.underline) ?? false,
            markers.contains('~'),
            reason: source);
        expect(style.decoration?.contains(TextDecoration.lineThrough) ?? false,
            markers.contains('~~'),
            reason: source);
      }
    }
  });

  test('摘要保留代码和转义原文，块级排版转为文字并分隔相邻条目', () {
    const cases = {
      r'\*\*原样\*\* `**代码**`': '**原样** **代码**',
      '# 标题\n\n1. 第一项\n2. 第二项\n\n> 引用': '标题 第一项 第二项 引用',
      '```\n**代码**\n~原样~\n```': '**代码** ~原样~',
      '~~~dart\n**代码** ~原样~\n~~~': '**代码** ~原样~',
      '~ **保留空格** ~': '保留空格',
      '![替代文字](https://example.com/image.png)': '替代文字',
      'A &amp; B https://example.com/a_b?q=1&x=2':
          'A & B https://example.com/a_b?q=1&x=2',
      '**没有结束': '**没有结束',
      '**粗体*****叠加***': '粗体叠加',
    };
    for (final entry in cases.entries) {
      expect(
        singleLineConversationPreview(richContentMarkdownPlainText(entry.key)),
        entry.value,
        reason: entry.key,
      );
    }
  });

  testWidgets('文字块渲染常用 Markdown 与单波浪号下划线', (tester) async {
    const source = '**粗体** ~~删除~~ ~下划线~ *斜体* [链接](https://example.com)\n\n'
        '下划线标题\n===\n\n'
        '1. 第一项\n2. 第二项\n\n'
        '- 无序项\n\n'
        '> 引用内容\n\n'
        '```\n代码内容\n\n  保留代码缩进\n```';

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RichContentMarkdown(
              data: source,
              textStyle: TextStyle(fontSize: 14),
              preserveParagraphWhitespace: true,
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final visibleText = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((widget) => widget.text.toPlainText())
        .join(' ');
    for (final value in [
      '粗体',
      '删除',
      '下划线',
      '斜体',
      '链接',
      '下划线标题',
      '第一项',
      '第二项',
      '无序项',
      '引用内容',
      '代码内容\n\n  保留代码缩进',
    ]) {
      expect(visibleText, contains(value));
    }
    expect(visibleText, isNot(contains('~~删除~~')));
    expect(visibleText, isNot(contains('~下划线~')));
    expect(visibleText, isNot(contains('**粗体**')));
    expect(visibleText, isNot(contains('*斜体*')));
    expect(visibleText, isNot(contains('[链接]')));
    expect(
      tester
          .widgetList<RichText>(find.byType(RichText))
          .expand((widget) => _textSpans(widget.text))
          .singleWhere((span) => span.text == '下划线')
          .style
          ?.decoration,
      TextDecoration.underline,
    );
  });

  testWidgets('相邻的单格式与组合格式不会显示 Markdown 标记', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: RichContentMarkdown(
          data: '**粗体*****叠加***',
          textStyle: TextStyle(fontSize: 14),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final visibleText = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((widget) => widget.text.toPlainText())
        .join();
    expect(visibleText, contains('粗体叠加'));
    expect(visibleText, isNot(contains('*')));
  });
}

/// 只在当前用例注册点赞表情，结束时恢复原目录。
void _configureLikeEmoji() {
  final previousEmojis = EmojiManager.emojis.toList();
  final previousAssetPackage = EmojiManager.assetPackage;
  addTearDown(() => EmojiManager.configure(
      emojis: previousEmojis,
      assetPackage: previousAssetPackage.isEmpty
          ? 'tencent_chat_uikit'
          : previousAssetPackage));
  EmojiManager.configure(assetPackage: 'tencent_chat_uikit', emojis: const [
    EmojiPickerModelItem(
        name: '[ZDEmoji_Like]',
        label: '点赞',
        path: 'chat_assets/icon/loading-blue.png'),
  ]);
}

/// 用真实的气泡宽度约束渲染已发送消息，取正文所在段落测量字形位置。
Future<RenderParagraph> _pumpEmojiBubble(WidgetTester tester, String text,
    {double width = 200}) async {
  final data = RichContentMessage([RichTextBlock(text)]).toCustomData();
  await tester.pumpWidget(DefaultAssetBundle(
    bundle: _EmojiAssetBundle(),
    child: MaterialApp(
      home: Scaffold(
        body: CustomMessageWidget(
          message: MessageInfo(
            messageType: MessageType.custom,
            status: MessageStatus.sendSuccess,
            messagePayload: CustomMessagePayload(customData: data),
          ),
          isSelf: true,
          maxWidth: width,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return tester.renderObject<RenderParagraph>(find.byWidgetPredicate((widget) =>
      widget is RichText && widget.text.toPlainText().contains('今')));
}

/// 沿段落逐层合并样式，避免只检查表情自身而漏掉父节点的装饰线。
void _expectFormattedEmoji(InlineSpan root) {
  final lines = TextDecoration.combine(
      [TextDecoration.underline, TextDecoration.lineThrough]);
  final words = StringBuffer();
  void inspect(InlineSpan span, TextStyle parent) {
    final style = parent.merge(span.style);
    if (span is WidgetSpan) {
      expect(style.decoration ?? TextDecoration.none, TextDecoration.none);
      expect(style.fontWeight, isNot(FontWeight.bold));
      expect(style.fontStyle, isNot(FontStyle.italic));
    } else if (span is TextSpan) {
      // 表情两侧的文字必须保留全部格式，防止整段清除样式也通过检查。
      final word = span.text?.trim();
      if (word == '前' || word == '后') {
        words.write(word);
        expect(style.fontWeight, FontWeight.bold);
        expect(style.fontStyle, FontStyle.italic);
        expect(style.decoration, lines);
      }
      for (final child in span.children ?? const <InlineSpan>[]) {
        inspect(child, style);
      }
    }
  }

  expect(root.toPlainText(includeSemanticsLabels: false), contains('前\uFFFC后'));
  inspect(root, const TextStyle());
  expect(words.toString(), '前后');
}

/// 使用占位符计算偏移，避免把表情的无障碍标签长度算入文字位置。
Offset _characterCenter(RenderParagraph paragraph, String character) {
  final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
  final offset = text.indexOf(character);
  final box = paragraph
      .getBoxesForSelection(
          TextSelection(baseOffset: offset, extentOffset: offset + 1))
      .single;
  return paragraph.localToGlobal(box.toRect().center);
}

/// 为表情提供测试图片，避免测试依赖工作区根目录是否打包了 SDK 资源。
class _EmojiAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => key ==
          'packages/tencent_chat_uikit/chat_assets/icon/loading-blue.png'
      ? ByteData.sublistView(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNwmLAAAAKEAXHfuOXoAAAAAElFTkSuQmCC'))
      : rootBundle.load(key);
}

/// 模拟当前登录资料的本机更新，避免视觉回归依赖在线账号。
class _MentionLoginSdk extends Fake implements V2TIMManager {
  @override
  Future<V2TimCallback> setSelfInfo(
          {required V2TimUserFullInfo userFullInfo}) async =>
      V2TimCallback(code: 0, desc: '');
}

/// 枚举格式叠加顺序，覆盖下划线位于内层、外层及连续波浪号的组合。
Iterable<List<String>> _formatOrders(List<String> values) sync* {
  if (values.isEmpty) {
    yield const [];
    return;
  }
  for (var index = 0; index < values.length; index++) {
    for (final suffix in _formatOrders([...values]..removeAt(index))) {
      yield [values[index], ...suffix];
    }
  }
}

/// 展开实际渲染的文字样式，不以可见文字正确代替格式正确。
Iterable<TextSpan> _textSpans(InlineSpan span) sync* {
  if (span is TextSpan) {
    yield span;
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* _textSpans(child);
    }
  }
}

/// 枚举所有二至四层格式及顺序，避免只覆盖同时开启四种样式的情况。
Iterable<List<String>> _nestedFormatOrders() sync* {
  final seen = <String>{};
  for (final order in _formatOrders(['**', '~~', '*', '~'])) {
    for (var length = 2; length <= order.length; length++) {
      final markers = order.take(length).toList();
      if (seen.add(markers.join('|'))) yield markers;
    }
  }
}
