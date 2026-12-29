import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/message_text.dart';
import 'package:tencent_chat_uikit/src/message_input/src/chat_special_text_span_builder.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_markdown_parser.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_markdown_span.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/extended_text.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

import '../fixtures/emoji_fixture.dart';

void main() {
  setUp(configureEmojiFixture);

  test('纯表情只接受完整已注册令牌，混合文字、未知令牌和Unicode保留文本', () {
    for (final text in [
      '[ZDEmoji_Like]',
      '[ZDEmoji_Like][ZDEmoji_Smile]',
      ' [ZDEmoji_Like]\n[ZDEmoji_Smile] ',
    ]) {
      expect(EmojiManager.isOnlyEmojis(text), isTrue);
    }
    for (final text in [
      '',
      ' \n ',
      '你好[ZDEmoji_Like]',
      '[ZDEmoji_Like][ZDEmoji_Unknown]',
      '[ZDEmoji_Like',
      '😀',
    ]) {
      expect(EmojiManager.isOnlyEmojis(text), isFalse);
    }
    EmojiManager.configure(assetPackage: 'feature_tim', emojis: const []);
    expect(EmojiManager.isOnlyEmojis('[ZDEmoji_Like]'), isFalse);
  });

  test('空目录不误匹配，注册后计数和退格立刻使用新目录', () {
    EmojiManager.configure(assetPackage: 'feature_tim', emojis: const []);
    expect(EmojiManager.tokenPattern.hasMatch('甲[ZDEmoji_Smile]乙'), isFalse);
    expect(messageTextCharacterCount('[ZDEmoji_Smile]'), 15);
    configureEmojiFixture();
    expect(messageTextCharacterCount('${'字' * 3999}[ZDEmoji_Smile]'), 4000);
    expect(messageTextCharacterCount('[TUIEmoji_Smile]'), 16);
    final old = deleteMessageCharacterBefore(const TextEditingValue(
        text: '[TUIEmoji_Smile]',
        selection: TextSelection.collapsed(offset: 16)));
    expect(old.text, '[TUIEmoji_Smile');
    final known = deleteMessageCharacterBefore(const TextEditingValue(
        text: '甲[ZDEmoji_Smile]乙',
        selection: TextSelection.collapsed(offset: 8)));
    expect(known.text, '甲乙');
    expect(known.selection.baseOffset, 1);
  });

  test('重复或旧编码配置失败时保留原目录，不发生部分替换', () {
    final emoji = EmojiManager.emojis.first;
    expect(
        () => EmojiManager.configure(
            assetPackage: 'feature_tim', emojis: [emoji, emoji]),
        throwsArgumentError);
    expect(
        () =>
            EmojiManager.configure(assetPackage: 'feature_tim', emojis: const [
              EmojiPickerModelItem(
                  name: '[TUIEmoji_Smile]', path: 'old.png', label: '旧'),
            ]),
        throwsArgumentError);
    expect(EmojiManager.emojis.length, 2);
    expect(EmojiManager.getEmoji('[ZDEmoji_Smile]'), isNotNull);
    expect(EmojiManager.getEmoji('[TUIEmoji_Smile]'), isNull);
  });

  testWidgets('快捷回应只使用新目录和独立近期缓存，重复与旧项被过滤', (tester) async {
    SharedPreferences.setMockInitialValues({
      'recent_reaction_emojis': ['[TUIEmoji_Smile]'],
      'zd_emoji_v1_recent_reactions': [
        '[TUIEmoji_Smile]',
        '[ZDEmoji_Smile]',
        '[ZDEmoji_Unknown]',
        '[ZDEmoji_Smile]',
      ],
    });
    await StorageUtil.init();
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox();
    })));
    expect(await RecentEmojiManager.getRecentEmojiIds(), ['[ZDEmoji_Smile]']);
    expect(
        (await RecentEmojiManager.getQuickEmojis(context)).map((e) => e.name),
        ['[ZDEmoji_Smile]', '[ZDEmoji_Like]']);
    await RecentEmojiManager.addRecentEmoji('[ZDEmoji_Like]');
    await RecentEmojiManager.addRecentEmoji('[TUIEmoji_Smile]');
    expect(await RecentEmojiManager.getRecentEmojiIds(),
        ['[ZDEmoji_Like]', '[ZDEmoji_Smile]']);
  });

  testWidgets('输入、摘要、富文本和回应共用业务目录，未知令牌不构造空图片', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox();
    })));
    const source = '甲[ZDEmoji_Smile]乙[TUIEmoji_Smile][ZDEmoji_Unknown]';
    final editor = ChatSpecialTextSpanBuilder(
            onTapUrl: (_) {}, colorScheme: SemanticColorScheme.of(context))
        .build(source);
    final images = editor.children!.whereType<ImageSpan>().toList();
    expect(images, hasLength(1));
    expect(images.single.actualText, '[ZDEmoji_Smile]');
    expect(images.single.start, 1);
    expect(images.single.width, 22);
    final display = ChatSpecialTextSpanBuilder(
      onTapUrl: (_) {},
      colorScheme: SemanticColorScheme.of(context),
      spaceMessageEmoji: true,
    );
    final spaced = display
        .build('甲[ZDEmoji_Like][ZDEmoji_Smile]乙')
        .children!
        .whereType<ImageSpan>()
        .toList();
    expect(spaced.map((span) => (span.child as Container).padding), [
      const EdgeInsets.only(left: 2, right: 2),
      const EdgeInsets.only(right: 2),
    ]);
    final adjacent = display
        .build('[ZDEmoji_Like][ZDEmoji_Smile]')
        .children!
        .whereType<ImageSpan>();
    expect(adjacent.map((span) => span.width), [24, 22]);
    expect(editor.toPlainText(), contains('[TUIEmoji_Smile][ZDEmoji_Unknown]'));
    expect(EmojiManager.createLocalizedStringFromEmojiCodes(context, source),
        '甲[微笑]乙[TUIEmoji_Smile][ZDEmoji_Unknown]');
    expect(EmojiManager.findEmojiKeyListFromText('$source😀'),
        ['[ZDEmoji_Smile]', '😀']);
    final spans = EmojiManager.buildInlineSpans(source);
    final padded = spans.whereType<WidgetSpan>().single.child as Padding;
    expect(padded.padding, const EdgeInsets.symmetric(horizontal: 2));
    final image = (padded.child as Image).image as AssetImage;
    expect(image.package, 'feature_tim');
    expect(image.assetName, endsWith('zd_emoji_smile.png'));
    expect(RecentEmojiManager.getAllEmojis(context).map((e) => e.name),
        ['[ZDEmoji_Like]', '[ZDEmoji_Smile]']);
    expect(RecentEmojiManager.getEmojiPath('[TUIEmoji_Smile]'), isNull);
    // 富文本叶子节点与普通正文读取相同目录，摘要仅显示名称。
    final nodes = parseRichContentMarkdown('**$source**');
    final rich = richContentMarkdownSpan(nodes.first, const TextStyle());
    expect(_images(rich), hasLength(1));
    final compact = richContentMarkdownSpan(
        nodes.first, const TextStyle(),
        compactImageLabel: '[图片]');
    expect(compact.toPlainText(), contains('[微笑]乙[TUIEmoji_Smile]'));
  });

  testWidgets('叠加格式中间插入表情后，输入框和气泡都保留样式及后续提及位置', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final colors =
        SemanticColorScheme.of(tester.element(find.byType(Scaffold)));
    const source = '😀**~~*~甲[ZDEmoji_Like][ZDEmoji_Smile]乙~*~~**@小张';
    for (final editing in [true, false]) {
      final rendered = ChatSpecialTextSpanBuilder(
        onTapUrl: (_) {},
        colorScheme: colors,
        mapMarkdownMarkers: editing,
        spaceMessageEmoji: !editing,
        mentionRanges: {source.indexOf('@'): source.length},
      ).build(source);
      // 输入框隐藏标记并保留控制器原文，气泡的等长透明标记也不算作可见文字。
      final visible = <TextSpan>[];
      rendered.visitChildren((span) {
        if (span is TextSpan &&
            span is! ChatDisplayOnlySpan &&
            (span.text?.isNotEmpty ?? false)) {
          visible.add(span);
        }
        return true;
      });
      expect(visible.map((span) => span.text).join(), '😀甲乙@小张');
      expect(ExtendedTextLibraryUtils.textSpanToActualText(rendered), source);
      for (final text in ['甲', '乙']) {
        final style = visible.singleWhere((span) => span.text == text).style!;
        expect(style.fontWeight, FontWeight.bold);
        expect(style.fontStyle, FontStyle.italic);
        expect(style.decoration?.contains(TextDecoration.lineThrough), isTrue);
        expect(style.decoration?.contains(TextDecoration.underline), isTrue);
      }
      expect(visible.last.style?.color, colors.textColorLink);
      final emojis = _images(rendered).toList();
      for (final emoji in emojis) {
        expect(emoji.style.fontWeight ?? FontWeight.normal, FontWeight.normal);
        expect(emoji.style.fontStyle ?? FontStyle.normal, FontStyle.normal);
        expect(
            emoji.style.decoration ?? TextDecoration.none, TextDecoration.none);
      }
      final images = emojis.map((emoji) => emoji.span as ImageSpan);
      expect(images.map((image) => image.start), [
        source.indexOf('[ZDEmoji_Like]'),
        source.indexOf('[ZDEmoji_Smile]'),
      ]);
      expect(images.map((image) => image.width), editing ? [22, 22] : [26, 24]);
    }
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('表情不吞并相邻网址，代码、未知令牌与未配对标签保留原文', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final links = <(int, int, String)>[];
    final editor = ChatSpecialTextSpanBuilder(
      onTapUrl: (_) {},
      colorScheme:
          SemanticColorScheme.of(tester.element(find.byType(Scaffold))),
      mapMarkdownMarkers: true,
      linkifyHttpUrls: true,
      buildHttpLink: (link, span) {
        links.add((link.start, link.end, link.text));
        return span;
      },
    );
    const url = 'https://example.com/path';
    const emoji = '[ZDEmoji_Like]';
    const unknown = '[ZDEmoji_Unknown]';
    const source = '**前$emoji$url$unknown后**';
    final rendered = editor.build(source);
    expect(rendered.toPlainText(), '前\uFFFC$url$unknown后');
    expect(links, [(source.indexOf(url), source.indexOf(unknown), url)]);
    expect(ExtendedTextLibraryUtils.textSpanToActualText(rendered), source);

    // 代码中的星号保持字面含义，半输入状态的标记和表情也不能被隐藏。
    const code = '```**前$emoji后** $url```';
    final literal = editor.build(code);
    expect(literal.toPlainText(), '**前\uFFFC后** $url');
    expect(ExtendedTextLibraryUtils.textSpanToActualText(literal), code);
    expect(links, hasLength(1));
    expect(editor.build('**前$emoji后').toPlainText(), '**前\uFFFC后');
    expect(editor.build('~前[ZDEmoji_Like后~').toPlainText(), '前[ZDEmoji_Like后');
  });

  testWidgets('长正文后的表情保留原文偏移，未闭合的链接继续显示原文', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (value) {
      context = value;
      return const SizedBox();
    })));
    final prefix = '汉😀' * 4000;
    const unfinished = '${HttpText.flag}https://example.com/[ZDEmoji_Smile]';
    final editor = ChatSpecialTextSpanBuilder(
      onTapUrl: (_) {},
      colorScheme: SemanticColorScheme.of(context),
      mapMarkdownMarkers: true,
    ).build('$prefix[ZDEmoji_Smile]**粗体**$unfinished');
    final image = editor.children!.whereType<ImageSpan>().single;
    expect(image.start, prefix.length);
    expect(image.actualText, '[ZDEmoji_Smile]');
    expect(editor.toPlainText(includePlaceholders: false),
        '$prefix粗体$unfinished');
  });
}

/// 沿父节点合并样式，避免只看图片自身时漏掉继承的删除线和下划线。
Iterable<({WidgetSpan span, TextStyle style})> _images(InlineSpan span,
    [TextStyle parent = const TextStyle()]) sync* {
  final style = parent.merge(span.style);
  if (span is WidgetSpan) yield (span: span, style: style);
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      yield* _images(child, style);
    }
  }
}
