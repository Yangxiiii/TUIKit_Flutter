import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/quote_preview_bar.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/video_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/quote_message_preview.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/rendering/paragraph.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/widgets/rich_text.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

void main() {
  testWidgets('语音输入引用和已发送引用统一使用秒数摘要', (tester) async {
    final payload = AudioMessagePayload(audioDuration: 60);
    final message =
        MessageInfo(messageType: MessageType.audio, messagePayload: payload);
    final quote = MessageQuoteInfo(
        msgID: 'voice',
        status: MessageStatus.sendSuccess,
        messageType: MessageType.audio,
        messagePayload: payload);
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(
        body: Column(children: [
          QuotePreviewBar(
              quotedMessage: message, onClose: () {}, compactReply: true),
          QuotePreviewBar(quotedMessage: message, onClose: () {}),
          QuoteMessagePreview(
              quoteInfo: quote, compactIdentifier: 'test.quote'),
          QuoteMessagePreview(quoteInfo: quote),
        ]),
      ),
    ));
    final summaries = tester.renderObjectList<ExtendedRenderParagraph>(
        find.byType(ExtendedRichText));
    expect(summaries.map((item) => item.text.toPlainText()),
        List.filled(4, '[语音] 60″'));
  });

  testWidgets('带换行的引用摘要只在实际溢出时省略', (tester) async {
    final longTail = List.filled(30, '末尾内容').join('');
    for (final (original, displayed, overflows) in [
      ('甲\r\n乙', '甲 乙', false),
      ('甲\r\n乙\r丙\n$longTail', '甲 乙 丙 $longTail', true),
    ]) {
      final payload = TextMessagePayload(text: original);
      final message = MessageInfo(
        status: MessageStatus.sendSuccess,
        messageType: MessageType.text,
        messagePayload: payload,
      );
      final quote = MessageQuoteInfo(
        msgID: 'source',
        status: MessageStatus.sendSuccess,
        messageType: MessageType.text,
        messagePayload: payload,
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
            child: SizedBox(
              width: 160,
              child: Column(children: [
                QuotePreviewBar(
                    quotedMessage: message, onClose: () {}, compactReply: true),
                QuotePreviewBar(quotedMessage: message, onClose: () {}),
                QuoteMessagePreview(
                    quoteInfo: quote, compactIdentifier: 'test.quote'),
                QuoteMessagePreview(quoteInfo: quote),
              ]),
            ),
          ),
        ),
      ));

      final summaries = tester
          .renderObjectList<ExtendedRenderParagraph>(
              find.byType(ExtendedRichText))
          .toList();
      expect(summaries.map((summary) => summary.maxLines), [1, 1, 1, 2]);
      for (final summary in summaries) {
        expect(summary.text.toPlainText(), displayed);
        expect(summary.overflow, TextOverflow.ellipsis);
        expect(summary.ellipsis, '...');
        expect(summary.didExceedMaxLines, overflows);
      }
      expect(payload.text, original);
      expect(tester.takeException(), isNull);
    }
  });

  for (final (platform, isGroup, screenWidth, textScale) in [
    (TargetPlatform.android, false, 390.0, 1.0),
    (TargetPlatform.iOS, true, 390.0, 1.0),
    (TargetPlatform.ohos, true, 320.0, 1.6),
    (TargetPlatform.ohos, false, 600.0, 1.0),
  ]) {
    for (final isSelf in [false, true]) {
      testWidgets('引用气泡沿用普通宽度（${platform.name}，宽=$screenWidth，发送=$isSelf）',
          (tester) async {
        tester.view.physicalSize = Size(screenWidth, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final longText = List.filled(50, '内容用于核对气泡的最大宽度').join(' ');
        final quote = MessageQuoteInfo(
          msgID: 'source',
          status: MessageStatus.sendSuccess,
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: longText),
        );
        final taps = <String>[];
        const config = ChatMessageListConfig(
          isShowLeftAvatar: true,
          isShowRightAvatar: true,
          enableReadReceipt: true,
        );

        TextMessagePayload text(String value) =>
            TextMessagePayload(text: value);
        CustomMessagePayload rich(RichContentBlock block) =>
            CustomMessagePayload(
                customData: RichContentMessage([block]).toCustomData());
        final file = FileMessagePayload(fileName: '布局测试.pdf', fileSize: 128);
        // 横向媒体足够宽，能测出引用外框是否在原宽度上限内预留两侧间距。
        final media = [
          (
            'image',
            ImageMessageWidget,
            ImageMessagePayload(
                originalImageWidth: 1600, originalImageHeight: 400)
          ),
          (
            'video',
            VideoMessageWidget,
            VideoMessagePayload(
                videoSnapshotWidth: 1600, videoSnapshotHeight: 400)
          ),
        ];
        final richFile = rich(const RichFileBlock(
            'https://files.test/layout.pdf',
            '布局测试.pdf',
            128,
            'application/pdf'));
        MessageItem row(String id, MessagePayload payload,
                {MessageQuoteInfo? compact, bool legacy = false}) =>
            MessageItem(
              message: MessageInfo(
                msgID: id,
                isSentBySelf: isSelf,
                from: MessageSenderInfo(userID: isSelf ? 'me' : 'peer'),
                conversationType:
                    isGroup ? ConversationType.group : ConversationType.c2c,
                messageType: switch (payload) {
                  ImageMessagePayload() => MessageType.image,
                  VideoMessagePayload() => MessageType.video,
                  FileMessagePayload() => MessageType.file,
                  CustomMessagePayload() => MessageType.custom,
                  _ => MessageType.text,
                },
                messagePayload: payload,
                status: MessageStatus.sendSuccess,
                needReadReceipt: true,
                readReceiptInfo: MessageReceipt(isPeerRead: true, readCount: 1),
                quoteInfo: legacy ? quote : null,
              ),
              conversationID: isGroup ? 'group_team' : 'c2c_peer',
              isGroup: isGroup,
              config: config,
              maxWidth: screenWidth - 32,
              horizontalPadding: 16,
              messageListStore: null,
              isHighlighted: false,
              replyQuote: compact,
              onQuotePreviewTap: (message) => taps.add(message.msgID),
            );

        await tester.pumpWidget(MaterialApp(
          theme: AppThemeFactory.create(
                  const AppNormalColorScheme(), Brightness.light)
              .copyWith(platform: platform),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
              body: SingleChildScrollView(
                  child: Column(children: [
            row('plain', text(longText.substring(0, 90))),
            row('compact', text('好'), compact: quote),
            row('short', text('好'),
                compact: MessageQuoteInfo(
                  msgID: 'short-source',
                  status: MessageStatus.sendSuccess,
                  messagePayload: TextMessagePayload(text: '短'),
                )),
            row('legacy', text('好'), legacy: true),
            row('plain-rich', rich(RichTextBlock(longText.substring(0, 90)))),
            row('quoted-rich', rich(const RichTextBlock('好')), compact: quote),
            row('plain-file', file),
            row('quoted-file', file, compact: quote),
            row('plain-rich-file', richFile),
            row('quoted-rich-file', richFile, compact: quote),
            for (final (id, _, payload) in media) ...[
              row(id, payload),
              row('compact-$id', payload, compact: quote),
              row('legacy-$id', payload, legacy: true),
            ],
          ]))),
        ));
        await tester.pumpAndSettle();

        Finder bubble(String id) =>
            find.bySemanticsIdentifier('tim.chat.message.$id');
        for (final (id, plain) in [
          ('compact', 'plain'),
          ('legacy', 'plain'),
          ('quoted-rich', 'plain-rich'),
          ('quoted-file', 'plain-file'),
          ('quoted-rich-file', 'plain-rich-file'),
        ]) {
          final rect = tester.getRect(bubble(id));
          final reference = tester.getRect(bubble(plain));
          expect(rect.width, lessThanOrEqualTo(reference.width + .01),
              reason: '$id 实际 ${rect.width}，普通气泡 ${reference.width}');
          expect(isSelf ? rect.right : rect.left,
              closeTo(isSelf ? reference.right : reference.left, .01));
        }
        expect(tester.getSize(bubble('short')).width,
            lessThan(tester.getSize(bubble('compact')).width));

        // 按实际缩略图边界测量，引用摘要本身的留白不计入正文内边距。
        for (final (id, type, _) in media) {
          Rect thumbnail(String key) => tester.getRect(
              find.descendant(of: bubble(key), matching: find.byType(type)));
          expect(thumbnail(id), tester.getRect(bubble(id)));
          for (final key in ['compact-$id', 'legacy-$id']) {
            final outer = tester.getRect(bubble(key));
            final body = thumbnail(key);
            final preview = tester.getRect(find.descendant(
                of: bubble(key), matching: find.byType(QuoteMessagePreview)));
            final vertical = isGroup ? 10.0 : 8.0;
            expect(outer.width, lessThanOrEqualTo(thumbnail(id).width + .01));
            expect(body.left - outer.left, closeTo(14, .01));
            expect(outer.right - body.right, closeTo(14, .01));
            expect(body.top - preview.bottom, closeTo(vertical, .01));
            expect(outer.bottom - body.bottom, closeTo(vertical, .01));
          }
        }

        final summary = find.bySemanticsIdentifier('tim.reply.quote.compact');
        expect(summary, findsOneWidget);
        final summaryTextFinder = find.descendant(
            of: summary,
            matching: find.byWidgetPredicate(
                (widget) => widget is ExtendedText && widget.data == longText));
        final summaryText = tester.widget<ExtendedText>(summaryTextFinder);
        expect(summaryText.maxLines, 1);
        expect(summaryText.overflow, TextOverflow.ellipsis);
        await tester.ensureVisible(summaryTextFinder);
        await tester.tap(summaryTextFinder);
        final legacyPreview = find.descendant(
            of: bubble('legacy'), matching: find.byType(QuoteMessagePreview));
        await tester.ensureVisible(legacyPreview);
        await tester.tap(legacyPreview);
        expect(taps, ['compact', 'legacy']);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
