import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown/markdown.dart' as md;

import '../../conversation_list/conversation_preview.dart';
import '../../emoji_picker/emoji_manager.dart';

/// 编辑器、聊天和列表共用的格式叠加规则，保留父级样式及全部文字装饰。
TextStyle richContentMarkdownStyle(TextStyle base, Iterable<String> markers) {
  final decorations = [
    if (base.decoration != null) base.decoration!,
    if (markers.contains('~~')) TextDecoration.lineThrough,
    if (markers.contains('~')) TextDecoration.underline,
  ];
  return base.copyWith(
    fontWeight: markers.contains('**') ? FontWeight.bold : null,
    fontStyle: markers.contains('*') ? FontStyle.italic : null,
    decoration:
        decorations.isEmpty ? null : TextDecoration.combine(decorations),
  );
}

/// 图片占位也会继承段落里的文字装饰，只重置文字格式，保留字号、行高和基线。
TextStyle? richContentEmojiStyle(TextStyle? parent) {
  if (parent == null ||
      ((parent.fontWeight ?? FontWeight.normal) == FontWeight.normal &&
          (parent.fontStyle ?? FontStyle.normal) == FontStyle.normal &&
          (parent.decoration ?? TextDecoration.none) == TextDecoration.none)) {
    return null;
  }
  return const TextStyle(
    fontWeight: FontWeight.normal,
    fontStyle: FontStyle.normal,
    decoration: TextDecoration.none,
  );
}

/// 正文与摘要共用的行内样式转换；传入摘要图片标签时压缩块布局和表情。
/// 会话和搜索启用 [plainText] 时保留表情编码，交给行组件统一处理高亮和图片。
/// 链接识别器由聊天组件创建并释放，列表不传入以保留整行点击行为。
/// 气泡传入链接色时只着色，外层显式格式继续继承。
/// [emojiExtent] 指定气泡的行内表情边长，缺省时跟随所在文字字号。
/// 气泡可在指定链接的样式树之后附加预览卡片。
TextSpan richContentMarkdownSpan(
  md.Node node,
  TextStyle style, {
  String? compactImageLabel,
  bool plainText = false,
  Color? linkColor,
  double? emojiExtent,
  GestureRecognizer? Function(String? href)? linkRecognizer,
  GestureRecognizer? inheritedRecognizer,
  TextSpan Function(md.Element node, TextSpan span)? buildLinkSpan,
  TextSpan? Function(
          String text, TextStyle style, GestureRecognizer? inherited)?
      mentionSpan,
}) {
  final compact = compactImageLabel != null;
  if (node is! md.Element) {
    final mentioned =
        mentionSpan?.call(node.textContent, style, inheritedRecognizer);
    if (mentioned != null) return mentioned;
    // 列表会先合并各段文字，此处提前生成图片会在转为纯文本时丢失表情。
    final source = compact
        ? singleLineConversationPreview(node.textContent)
        : node.textContent;
    final text =
        compact && !plainText ? EmojiManager.previewText(source) : source;
    final hasEmoji = !compact && EmojiManager.tokenPattern.hasMatch(text);
    return TextSpan(
        text: hasEmoji ? null : text,
        // 只给表情占位重置格式，两侧文字继续继承父级的样式和链接。
        children: hasEmoji
            ? EmojiManager.buildInlineSpans(text,
                size: emojiExtent ?? style.fontSize ?? 16,
                emojiStyle: richContentEmojiStyle(style))
            : null,
        style: style,
        recognizer: inheritedRecognizer);
  }
  if (node.tag == 'img') {
    return TextSpan(
        text: compactImageLabel ?? node.attributes['alt'] ?? '', style: style);
  }
  if (node.tag == 'br') return TextSpan(text: compact ? ' ' : '\n');

  // 递归叠加样式，装饰必须合并，不能用父节点的纯文字替换已经解析的子节点。
  final nodeStyle = plainText
      ? style
      : switch (node.tag) {
          'strong' ||
          'h1' ||
          'h2' ||
          'h3' ||
          'h4' ||
          'h5' ||
          'h6' =>
            richContentMarkdownStyle(style, const ['**']),
          'em' => richContentMarkdownStyle(style, const ['*']),
          'a' when linkColor != null => style.copyWith(color: linkColor),
          'a' || 'u' => richContentMarkdownStyle(style, const ['~']),
          'del' => richContentMarkdownStyle(style, const ['~~']),
          'code' => style.copyWith(fontFamily: 'monospace'),
          _ => style,
        };
  final recognizer = node.tag == 'a'
      ? linkRecognizer?.call(node.attributes['href'])
      : inheritedRecognizer;
  final children = node.children ?? const <md.Node>[];
  final isList = node.tag == 'ul' || node.tag == 'ol';
  final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
  final separator = switch (node.tag) {
    'ul' ||
    'ol' ||
    'li' ||
    'blockquote' ||
    'table' ||
    'thead' ||
    'tbody' ||
    'tr' =>
      compact ? ' ' : '\n',
    _ => '',
  };

  // 块之间保留可读的分隔；默认摘要还展示列表和引用标识。
  final showBlockMarkers = compact && !plainText;
  final span = TextSpan(style: nodeStyle, children: [
    if (showBlockMarkers && node.tag == 'blockquote')
      const TextSpan(text: '▎ '),
    for (final (index, child) in children.indexed) ...[
      if (index > 0 && separator.isNotEmpty) TextSpan(text: separator),
      if (showBlockMarkers && isList)
        TextSpan(text: node.tag == 'ul' ? '• ' : '${start + index}. '),
      richContentMarkdownSpan(child, nodeStyle,
          compactImageLabel: compactImageLabel,
          plainText: plainText,
          linkColor: linkColor,
          emojiExtent: emojiExtent,
          linkRecognizer: linkRecognizer,
          inheritedRecognizer: recognizer,
          buildLinkSpan: buildLinkSpan,
          mentionSpan: mentionSpan),
    ],
  ]);
  return node.tag == 'a' ? buildLinkSpan?.call(node, span) ?? span : span;
}
