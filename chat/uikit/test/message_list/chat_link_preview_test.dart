import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/common/utils/chat_http_links.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/message_text_selection.dart';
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
        greaterThan(tester.getBottomLeft(compactLink).dy));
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

  testWidgets('普通文本末条链接失败后保留全部原链接', (tester) async {
    final path = List.filled(6, 'long-segment').join('/');
    final earlierUrl = 'https://earlier.example.com/$path';
    final failedUrl = 'https://failed.example.com/$path?title=甲，乙&ref=1#tail';
    final opened = <Uri>[];
    final requested = <Uri>[];
    await tester.pumpWidget(_bubble(
      '说明\n$earlierUrl\n$failedUrl\n备注',
      load: (uri) async {
        requested.add(uri);
        return null;
      },
      open: (_, uri) => opened.add(uri),
    ));
    await tester.pumpAndSettle();
    expect(requested, [Uri.parse(failedUrl)]);
    expect(find.byIcon(AppIcons.link), findsNothing);
    await tester.drag(
        find.byType(SingleChildScrollView), const Offset(0, -450));
    await tester.pumpAndSettle();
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

  testWidgets('普通文本三个蒲公英网址只在安卓链接下生成卡片', (tester) async {
    const ios = 'https://www.pgyer.com/zhongdeoa-ios';
    const harmony = 'https://www.pgyer.com/zhongdeoa-harmonyos-y';
    const android = 'https://www.pgyer.com/zhongdeoa-android';
    const source = '已更新最新包\n\n$ios\n\n$harmony\n\n$android\n补充说明';
    final requested = <Uri>[];
    final opened = <Uri>[];
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(_bubble(
      source,
      load: (uri) async {
        requested.add(uri);
        return const ChatLinkPreview(
          host: 'www.pgyer.com',
          title: '安卓下载页',
          description: '预览说明',
        );
      },
      open: (_, uri) => opened.add(uri),
      onTextSelectionMenu: (readCopy, _, __) async {
        await readCopy()?.call();
      },
    ));
    await tester.pumpAndSettle();
    expect(requested, [Uri.parse(android)]);
    expect(find.text('安卓下载页'), findsOneWidget);
    final cardTop = tester.getTopLeft(find.text('安卓下载页')).dy;
    expect(cardTop, greaterThan(tester.getBottomLeft(find.text(android)).dy));

    final paragraph = tester.renderObject<ExtendedRenderParagraph>(
      find.descendant(
        of: find.byType(ExtendedText),
        matching: find.byType(ExtendedRichText),
      ),
    );
    TapGestureRecognizer? firstLink;
    var offset = 0;
    var later = 0;
    paragraph.text.visitChildren((span) {
      if (span is TextSpan) {
        if (span.text == ios) {
          firstLink = span.recognizer as TapGestureRecognizer?;
        }
        final start = span.text?.indexOf('补充说明') ?? -1;
        if (start >= 0) later = offset + start;
        offset += span.text?.length ?? 0;
      } else {
        offset++;
      }
      return true;
    });
    final after = paragraph
        .getBoxesForSelection(
            TextSelection(baseOffset: later, extentOffset: later + 1))
        .single
        .toRect()
        .shift(paragraph.localToGlobal(Offset.zero));
    expect(after.top, greaterThan(tester.getBottomLeft(find.text('安卓下载页')).dy));
    expect(firstLink, isNotNull);
    firstLink!.onTap!();
    await tester.tap(find.text('安卓下载页'));
    expect(opened, [Uri.parse(ios), Uri.parse(android)]);

    await tester.longPressAt(after.center);
    await tester.pumpAndSettle();
    expect(copied, source);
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

  testWidgets('富文本只加载最后一次出现的链接，卡片紧跟折行链接', (tester) async {
    const first = 'https://example.com/first';
    const last = 'https://example.org/long-url-for-wrapping-in-the-bubble'
        '?token=a%2Bb#tail';
    const source = '已更新最新包\n\n$first\n\n$last\n\n$last\n后续正文';
    final requests = <Uri>[];
    final opened = <Uri>[];
    await tester.pumpWidget(_richBubble(
      const [
        RichTextBlock(source, title: true),
        RichFileBlock('https://example.com/report.pdf', '后续附件.pdf', 1024,
            'application/pdf'),
      ],
      load: (uri) async {
        requests.add(uri);
        return const ChatLinkPreview(host: 'example.org', title: '最后链接卡片');
      },
      open: (_, uri) => opened.add(uri),
    ));
    await tester.pumpAndSettle();
    expect(requests, [Uri.parse(last)]);
    expect(find.text('最后链接卡片'), findsOneWidget);

    final body = _richParagraph(tester, '后续正文');
    final text = body.text.toPlainText();
    expect(text.indexOf(last), isNot(text.lastIndexOf(last)));
    final linkEnd = text.lastIndexOf(last) + last.length;
    final cardTop = tester.getTopLeft(find.text('最后链接卡片')).dy;
    expect(_glyph(body, linkEnd - 1).bottom, lessThan(cardTop));
    expect(_glyph(body, text.indexOf('后续正文')).top, greaterThan(cardTop));
    expect(tester.getTopLeft(find.text('后续附件.pdf')).dy, greaterThan(cardTop));
    await tester.ensureVisible(find.text('最后链接卡片'));
    await tester.tap(find.text('最后链接卡片'));
    expect(opened, [Uri.parse(last)]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('富文本末条链接失败时保留正文和之前的链接', (tester) async {
    const source =
        '[第一个地址](https://example.com)\n[最后地址](https://example.org/?q=1#tail)\n'
        '`https://example.net/code`';
    final result = Completer<ChatLinkPreview?>();
    final requests = <Uri>[];
    await tester.pumpWidget(_richBubble(
      const [RichTextBlock(source)],
      load: (uri) {
        requests.add(uri);
        return result.future;
      },
    ));
    await tester.pump();
    expect(requests, [Uri.parse('https://example.org/?q=1#tail')]);
    final before = _richParagraph(tester, '最后地址').text.toPlainText();
    result.complete();
    await tester.pumpAndSettle();
    expect(_richParagraph(tester, '最后地址').text.toPlainText(), before);
    expect(before, contains('第一个地址\n最后地址'));
    expect(find.byIcon(AppIcons.link), findsNothing);
    expect(requests, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('旧富文本跨正文块只预览最后一个蒲公英地址', (tester) async {
    const last = 'https://www.pgyer.com/zhongdeoa-android';
    final requests = <Uri>[];
    final opened = <Uri>[];
    await tester.pumpWidget(_richBubble(
      const [
        RichTextBlock(
          '已更新最新包\n\nhttps://www.pgyer.com/zhongdeoa-ios\n'
          'https://www.pgyer.com/zhongdeoa-harmonyos-y',
          title: true,
        ),
        RichTextBlock('[安卓包]($last)'),
      ],
      load: (uri) async {
        requests.add(uri);
        return const ChatLinkPreview(host: 'www.pgyer.com', title: '安卓下载页');
      },
      open: (_, uri) => opened.add(uri),
    ));
    await tester.pumpAndSettle();
    expect(requests, [Uri.parse(last)]);
    expect(find.text('安卓下载页'), findsOneWidget);
    await tester.tap(find.text('安卓下载页'));
    expect(opened, [Uri.parse(last)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('富文本回复详情和发送失败的气泡只展示原链接', (tester) async {
    final requests = <Uri>[];
    for (final (status, replyDetail) in [
      (MessageStatus.sendSuccess, true),
      (MessageStatus.sendFail, false),
    ]) {
      await tester.pumpWidget(_richBubble(
        const [RichTextBlock('[说明](https://example.org)')],
        load: (uri) async {
          requests.add(uri);
          return null;
        },
        status: status,
        replyDetail: replyDetail,
      ));
      await tester.pumpAndSettle();
      expect(_richParagraph(tester, '说明'), isNotNull);
      expect(requests, isEmpty);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('富文本预览卡片不会写进长按复制的正文', (tester) async {
    const source = '正文 https://example.org/path\n后续正文';
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(_richBubble(
      const [RichTextBlock(source)],
      load: (_) async =>
          const ChatLinkPreview(host: 'example.org', title: '网页标题'),
      onTextSelectionMenu: (readCopy, _, __) async {
        await readCopy()?.call();
      },
    ));
    await tester.pumpAndSettle();
    expect(find.text('网页标题'), findsOneWidget);
    await tester.longPressAt(_glyph(_richParagraph(tester, '后续正文'), 0).center);
    await tester.pumpAndSettle();
    expect(copied, source);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

/// 从同一个富文本段落取得字形位置，验证卡片确实位于链接与后续文字之间。
RenderParagraph _richParagraph(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(find.byWidgetPredicate((widget) =>
        widget is RichText && widget.text.toPlainText().contains(text)));

/// 使用屏幕坐标对照字形和预览卡片的实际垂直位置。
Rect _glyph(RenderParagraph paragraph, int index) {
  final local = paragraph
      .getBoxesForSelection(
          TextSelection(baseOffset: index, extentOffset: index + 1))
      .single
      .toRect();
  return local.shift(paragraph.localToGlobal(Offset.zero));
}

/// 模拟在线会话的消息列表，长按时允许选择图文正文。
final class _RichLinkMessageStore extends Fake implements MessageListStore {}

/// 使用真实富文本气泡验证宿主预览回调、消息块顺序和选区协作。
Widget _richBubble(
  List<RichContentBlock> blocks, {
  required Future<ChatLinkPreview?> Function(Uri) load,
  void Function(BuildContext, Uri)? open,
  MessageSelectionMenu? onTextSelectionMenu,
  MessageStatus status = MessageStatus.sendSuccess,
  bool replyDetail = false,
}) =>
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Align(
            alignment: Alignment.topLeft,
            child: CustomMessageWidget(
              message: MessageInfo(
                msgID: 'rich-link-preview-test',
                messageType: MessageType.custom,
                messagePayload: CustomMessagePayload(
                    customData: RichContentMessage(blocks).toCustomData()),
                status: status,
              ),
              isSelf: true,
              maxWidth: 360,
              messageListStore: _RichLinkMessageStore(),
              onTextSelectionMenu: onTextSelectionMenu,
              replyDetail: replyDetail ? (receipt: null) : null,
              config: ChatMessageListConfig(
                loadLinkPreview: load,
                onOpenTextLink: open ?? (_, __) {},
              ),
            ),
          ),
        ),
      ),
    );

Widget _bubble(
  String text, {
  required Future<ChatLinkPreview?> Function(Uri) load,
  void Function(BuildContext, Uri)? open,
  bool offstage = false,
  MessageSelectionMenu? onTextSelectionMenu,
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
                onTextSelectionMenu: onTextSelectionMenu,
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
