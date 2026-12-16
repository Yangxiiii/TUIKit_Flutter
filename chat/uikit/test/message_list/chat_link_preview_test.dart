import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/common/utils/chat_http_links.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/text_message_widget.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/rendering/paragraph.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/widgets/rich_text.dart';
import 'package:tencent_chat_uikit/src/third_party/visibility_detector/visibility_detector.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

void main() {
  final visibility = VisibilityDetectorController.instance;
  final initialInterval = visibility.updateInterval;
  setUp(() => visibility.updateInterval = Duration.zero);
  tearDown(() => visibility.updateInterval = initialInterval);

  test('提取范围保留路径、查询串、片段和配对括号', () {
    const text = '正文（https://example.com/a(b)?x=1#尾）'
        '，另见 (HTTPS://example.org/docs)！';
    final links = chatHttpLinks(text).toList();
    expect(links.map((link) => link.text), [
      'https://example.com/a(b)?x=1#尾',
      'HTTPS://example.org/docs',
    ]);
    for (final link in links) {
      expect(text.substring(link.start, link.end), link.text);
    }
    expect(chatHttpLinks('https://a..com ftp://example.com http://'), isEmpty);
  });

  test('保留路径的全角括号和参数值的中文标点及原文偏移', () {
    const pathUrl = 'https://example.com/文件（终版）.pdf?from=chat#page';
    const queryUrl = 'https://example.com/?title=甲，乙、丙&token=a%2Bb#尾';
    const encodedUrl = 'http://example.org/?title=甲%EF%BC%8C乙&token=a%2Bb#尾';
    const text = '📎 见（$pathUrl），再看【$queryUrl】和 $encodedUrl。';
    final links = chatHttpLinks(text).toList();
    expect(links.map((link) => link.text), [pathUrl, queryUrl, encodedUrl]);
    for (final link in links) {
      expect(text.substring(link.start, link.end), link.text);
      expect(link.uri, Uri.parse(link.text));
    }
    expect(links.first.uri.pathSegments, ['文件（终版）.pdf']);
    expect(links[1].uri.queryParameters, {'title': '甲，乙、丙', 'token': 'a+b'});
    expect(links[1].uri.fragment, '%E5%B0%BE');
  });

  test('中文正文标点分隔没有参数续接的文字及紧邻的独立网址', () {
    const first = 'https://example.com/doc?q=1';
    const second = 'https://example.org/doc?q=2&source=chat';
    const third = 'https://example.net/doc';
    const text = '（$first），$second。$third，后面是正文。';
    expect(
        chatHttpLinks(text).map((link) => link.text), [first, second, third]);
    expect(
      chatHttpLinks('$first，后面是正文。').map((link) => link.text),
      [first],
    );
    const plain = 'https://example.com/doc';
    expect(chatHttpLinks('$plain（$third）').map((link) => link.text),
        [plain, third]);
  });

  testWidgets('编辑高亮保持原文，链接没有点击或整段删除能力', (tester) async {
    const url = 'https://example.com/文件（终版）.pdf?q=甲，乙&src=chat#end';
    const text = '请看（$url），然后回复';
    late TextSpan result;
    late Color linkColor;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        final colors = SemanticColorScheme.of(context);
        linkColor = colors.textColorLink;
        result = ChatSpecialTextSpanBuilder(
          colorScheme: colors,
          onTapUrl: (_) {},
          linkifyHttpUrls: true,
          mapMarkdownMarkers: true,
        ).build(text);
        return const SizedBox.shrink();
      }),
    ));
    expect(result.toPlainText(), text);
    TextSpan? link;
    result.visitChildren((span) {
      if (span is TextSpan && span.text == url) {
        link = span;
      }
      return true;
    });
    expect(link?.style?.color, linkColor);
    expect(link?.recognizer, isNull);
  });

  testWidgets('长原网址解析中完整，成功后只显示两行且打开完整链接', (tester) async {
    final url =
        'https://example.com/${List.filled(6, 'long-segment').join('/')}'
        '/文件（终版）.pdf?title=甲，乙&from=message#tail';
    final original = '请看这个链接\n$url';
    final result = Completer<ChatLinkPreview?>();
    final opened = <Uri>[];
    await tester.pumpWidget(_bubble(
      original,
      load: (_) => result.future,
      open: (_, uri) => opened.add(uri),
    ));
    await tester.pump();
    expect(find.text('网站标题'), findsNothing);

    final paragraph = find.descendant(
      of: find.byType(ExtendedText),
      matching: find.byType(ExtendedRichText),
    );
    final rendered = tester.renderObject<ExtendedRenderParagraph>(paragraph);
    expect(rendered.text.toPlainText(), original);
    rendered.text.visitChildren((span) {
      if (span is TextSpan && span.text == url) {
        expect(span.style?.color, const Color(0xFF0370ED));
      }
      return true;
    });
    expect(
        rendered.getBoxesForSelection(TextSelection(
          baseOffset: original.length - 4,
          extentOffset: original.length,
        )),
        isNotEmpty);
    expect(rendered.didExceedMaxLines, isFalse);
    expect(rendered.size.height, greaterThan(72));
    final finalGlyph = rendered
        .getBoxesForSelection(TextSelection(
          baseOffset: original.length - 1,
          extentOffset: original.length,
        ))
        .single;
    await tester.tapAt(rendered.localToGlobal(finalGlyph.toRect().center));
    expect(opened, [Uri.parse(url)]);
    opened.clear();

    result.complete(const ChatLinkPreview(
      host: 'example.com',
      title: '网站标题',
      description: '网页简介',
    ));
    await tester.pumpAndSettle();
    expect(find.text('网页简介'), findsOneWidget);
    expect(find.byIcon(AppIcons.link), findsOneWidget);
    expect(tester.widget<Text>(find.text('网页简介')).style?.color,
        const AppNormalColorScheme().chatHistoryMediaSecondary);
    final compactLink = find.text(url);
    expect(compactLink, findsOneWidget);
    final compactText = tester.widget<Text>(compactLink);
    expect(compactText.maxLines, 2);
    expect(compactText.overflow, TextOverflow.ellipsis);
    expect(compactText.textSpan?.style?.color, const Color(0xFF0370ED));
    expect(
        compactText.textSpan?.style?.decoration
            ?.contains(TextDecoration.underline),
        isNot(true));
    final compactParagraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: compactLink, matching: find.byType(RichText)),
    );
    expect(compactParagraph.didExceedMaxLines, isTrue);
    final firstGlyph = compactParagraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
        )
        .single;
    await tester
        .tapAt(compactParagraph.localToGlobal(firstGlyph.toRect().center));
    expect(opened, [Uri.parse(url)]);
    opened.clear();
    expect(tester.getTopLeft(find.text('网站标题')).dy,
        greaterThan(tester.getBottomLeft(paragraph).dy));
    await tester.ensureVisible(find.text('网页简介'));
    await tester.pumpAndSettle();
    expect(find.byIcon(AppIcons.more), findsNothing);
    await tester.tap(find.text('网页简介'));
    expect(opened, [Uri.parse(url)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('新网址回退到网址，旧解析结果不会覆盖当前气泡', (tester) async {
    final first = Completer<ChatLinkPreview?>();
    final second = Completer<ChatLinkPreview?>();
    final failure = Completer<ChatLinkPreview?>();
    Future<ChatLinkPreview?> load(Uri uri) => switch (uri.host) {
          'old.example.com' => first.future,
          'new.example.com' => second.future,
          _ => failure.future,
        };
    const newUrl = 'https://new.example.com/path?message=1#end';
    final original = '请看 $newUrl';
    await tester.pumpWidget(_bubble('https://old.example.com', load: load));
    await tester.pump();
    await tester.pumpWidget(_bubble(original, load: load));
    await tester.pump();
    first.complete(const ChatLinkPreview(host: '旧域名', title: '旧标题'));
    second.complete(const ChatLinkPreview(
      host: '新域名',
      title: '新标题',
      description: '  ',
    ));
    await tester.pumpAndSettle();
    expect(find.text('旧标题'), findsNothing);
    expect(find.text('新标题'), findsOneWidget);
    final fallbackUrl = find
        .byWidgetPredicate((widget) => widget is Text && widget.data == newUrl);
    expect(fallbackUrl, findsOneWidget);
    expect(
        tester.widget<Text>(fallbackUrl).style?.color, const Color(0xFF0370ED));
    expect(
        tester
            .widget<Text>(fallbackUrl)
            .style
            ?.decoration
            ?.contains(TextDecoration.underline),
        isNot(true));

    const failingUrl = 'https://failed.example.com/path?q=1#end';
    await tester.pumpWidget(_bubble(failingUrl, load: load));
    await tester.pump();
    failure.complete();
    await tester.pumpAndSettle();
    expect(find.text('新标题'), findsNothing);
    expect(tester.widget<ExtendedText>(find.byType(ExtendedText)).data,
        failingUrl);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('同一气泡只截断解析成功的链接，失败链接仍完整显示', (tester) async {
    final path = List.filled(6, 'long-segment').join('/');
    final successUrl = 'https://success.example.com/$path';
    final failedUrl = 'https://failed.example.com/$path?title=甲，乙&ref=1#tail';
    final opened = <Uri>[];
    await tester.pumpWidget(_bubble(
      '说明\n$successUrl\n$failedUrl\n备注',
      load: (uri) async => uri.host == 'success.example.com'
          ? const ChatLinkPreview(host: 'success.example.com', title: '标题')
          : null,
      open: (_, uri) => opened.add(uri),
    ));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(successUrl).first).maxLines, 2);
    final paragraph = tester.renderObject<ExtendedRenderParagraph>(
      find.descendant(
          of: find.byType(ExtendedText),
          matching: find.byType(ExtendedRichText)),
    );
    final rendered = paragraph.text.toPlainText();
    expect(rendered, contains('$failedUrl\n备注'));
    final failedSpans = <TextSpan>[];
    paragraph.text.visitChildren((span) {
      if (span is TextSpan && span.text == failedUrl) failedSpans.add(span);
      return true;
    });
    expect(failedSpans.single.style?.color, const Color(0xFF0370ED));
    final end = rendered.indexOf('#tail') + '#tail'.length;
    final finalGlyph = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: end - 1, extentOffset: end),
        )
        .single;
    await tester.tapAt(paragraph.localToGlobal(finalGlyph.toRect().center));
    expect(opened, [Uri.parse(failedUrl)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('屏外气泡不读取网站，显示后只启动一次', (tester) async {
    const url = 'https://example.com';
    final requested = <Uri>[];
    Future<ChatLinkPreview?> load(Uri uri) async {
      requested.add(uri);
      return null;
    }

    await tester.pumpWidget(_bubble(url, load: load, offstage: true));
    await tester.pumpAndSettle();
    expect(requested, isEmpty);
    await tester.pumpWidget(_bubble(url, load: load));
    await tester.pumpAndSettle();
    expect(requested, [Uri.parse(url)]);
    await tester.pumpWidget(_bubble(url, load: load, offstage: true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_bubble(url, load: load));
    await tester.pumpAndSettle();
    expect(requested, [Uri.parse(url)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

Widget _bubble(
  String text, {
  required Future<ChatLinkPreview?> Function(Uri) load,
  void Function(BuildContext, Uri)? open,
  bool offstage = false,
}) =>
    MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(primary: Colors.deepOrange),
          Brightness.light),
      home: Scaffold(
        body: Offstage(
          offstage: offstage,
          child: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: TextMessageWidget(
                message: MessageInfo(
                  msgID: 'link-preview-test',
                  messageType: MessageType.text,
                  messagePayload: TextMessagePayload(text: text),
                  timestamp: 0,
                  status: MessageStatus.sendSuccess,
                ),
                isSelf: false,
                maxWidth: 240,
                config: ChatMessageListConfig(
                  isShowTimeInBubble: false,
                  loadLinkPreview: load,
                  onOpenTextLink: open ?? (_, __) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
