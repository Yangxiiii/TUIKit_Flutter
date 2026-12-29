import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/common/utils/uikit_util.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_manager.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_markdown_format.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_markdown_span.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/extended_text.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../../common/utils/chat_http_links.dart';

/// 为聊天输入框和消息正文渲染表情、链接和 Markdown。
///
/// 显示样式不改变底层原始文本，确保光标位置、草稿和发送内容仍使用同一份 Markdown。
class ChatSpecialTextSpanBuilder extends SpecialTextSpanBuilder {
  /// 直接定位表情和链接起始标记，避免逐字符复制此前的普通正文。
  static final _chatTokenStartPattern = RegExp(
      '${RegExp.escape(HttpText.flag)}|${RegExp.escape(EmojiText.flag)}');

  /// 点击可识别 URL 时的回调。
  final ValueChanged<String> onTapUrl;

  /// 输入框当前使用的语义颜色。
  SemanticColorScheme colorScheme;

  /// 是否为 ExtendedTextField 输出带原文映射的隐藏标签。
  final bool mapMarkdownMarkers;

  /// 编辑区已选提及的 UTF-16 起止范围，用于叠加蓝色而不改写原文。
  final Map<int, int> mentionRanges;

  /// 消息正文在表情和相邻内容之间留出 2 像素，编辑框沿用原有宽度。
  final bool spaceMessageEmoji;

  /// 为原文的 HTTP(S) 范围上色，不写入任何额外的编辑令牌。
  final bool linkifyHttpUrls;

  /// 正文提供并持有点击识别器，编辑区只着色并保留原文选择行为。
  final TapGestureRecognizer Function(Uri)? httpLinkRecognizer;

  /// 指定气泡网址色时不自动加下划线，编辑器沿用自身链接样式。
  final Color? httpLinkColor;

  Color get _linkColor => httpLinkColor ?? colorScheme.textColorLink;

  /// 消息气泡可按原文位置定制链接的展示，编辑区沿用普通链接样式。
  final InlineSpan Function(ChatHttpLink link, TextSpan span)? buildHttpLink;

  ChatSpecialTextSpanBuilder({
    this.mentionRanges = const {},
    this.showAtBackground = false,
    this.mapMarkdownMarkers = false,
    this.spaceMessageEmoji = false,
    this.linkifyHttpUrls = false,
    this.httpLinkRecognizer,
    this.httpLinkColor,
    this.buildHttpLink,
    required this.onTapUrl,
    required this.colorScheme,
  });

  /// 是否为 @ 提醒显示输入背景。
  final bool showAtBackground;

  /// 子类支持额外令牌时，将对应的起始标记加入此规则。
  RegExp get tokenStartPattern => _chatTokenStartPattern;

  @override
  TextSpan build(
    String data, {
    TextStyle? textStyle,
    SpecialTextGestureTapCallback? onTap,
  }) {
    if (data.isEmpty) return TextSpan(text: '', style: textStyle);
    final children = <InlineSpan>[];
    final emojis = <int, _InlineMatch>{};
    var lastEmojiEnd = -1;
    var textStart = 0;
    var offset = 0;

    // 表情只记录原文位置，格式配对时保留连续正文，旧链接和附件仍独立排版。
    void appendText(int end) {
      if (textStart >= end) return;
      children.addAll(_buildMarkdownSpans(
        data.substring(textStart, end),
        textStyle,
        textStart,
        emojis,
      ));
      emojis.clear();
    }

    for (final match in tokenStartPattern.allMatches(data)) {
      // 跳过已被前一个令牌消费的范围，其中的起始标记属于该令牌正文。
      if (match.start < offset) continue;
      final token = createSpecialText(
        match[0]!,
        textStyle: textStyle,
        onTap: onTap,
        index: match.end - 1,
      );
      if (token == null) continue;
      final end = data.indexOf(token.endFlag, match.end);
      // 输入尚未闭合时保留原文，包括它后面的候选标记。
      if (end < 0) break;
      offset = end + token.endFlag.length;
      token.appendContent(data.substring(match.end, offset));
      if (token is EmojiText) {
        // 相邻表情只由前一个表情留间距，编辑框不额外占宽。
        final span = token.finishText(
          margin: spaceMessageEmoji
              ? EdgeInsets.only(
                  left: match.start > 0 && lastEmojiEnd != match.start ? 2 : 0,
                  right: offset < data.length ? 2 : 0,
                )
              : EdgeInsets.zero,
        );
        // 未注册表情保留文字边界，避免相邻网址把它和后面的正文一起吞入。
        emojis[match.start] = (span: span, length: offset - match.start);
        if (span is ImageSpan) lastEmojiEnd = offset;
        continue;
      }
      appendText(match.start);
      children.add(token.finishText());
      textStart = offset;
    }
    appendText(data.length);
    return TextSpan(children: children, style: textStyle);
  }

  /// 直接按普通文字在原文中的起点叠加提及色，避免隐藏标记和表情改变后续位置。
  List<InlineSpan> _highlightMentions(TextSpan part, int offset) {
    final text = part.text;
    if (mentionRanges.isEmpty || text == null || text.isEmpty) return [part];
    final result = <InlineSpan>[];
    var cursor = 0;
    for (final range in mentionRanges.entries) {
      final start = (range.key - offset).clamp(0, text.length);
      final end = (range.value - offset).clamp(0, text.length);
      if (start < cursor || start >= end) continue;
      if (cursor < start) {
        result.add(
            TextSpan(text: text.substring(cursor, start), style: part.style));
      }
      result.add(TextSpan(
        text: text.substring(start, end),
        style: (part.style ?? const TextStyle())
            .copyWith(color: colorScheme.textColorLink),
      ));
      cursor = end;
    }
    if (cursor == 0) return [part];
    if (cursor < text.length) {
      result.add(TextSpan(text: text.substring(cursor), style: part.style));
    }
    return result;
  }

  /// 先配对正文格式，再按原文位置插入表情，代码中只替换表情。
  List<InlineSpan> _buildMarkdownSpans(
    String text,
    TextStyle? baseStyle,
    int sourceStart,
    Map<int, _InlineMatch> emojis, {
    bool isCode = false,
  }) {
    final spans = <InlineSpan>[];
    var offset = 0;
    var plainStart = 0;
    // 仅隐藏已经完整配对的共享格式片段，未闭合的输入和普通文字必须原样保留。
    final pattern = isCode ? EmojiText.flag : richContentMarkdownStartPattern;
    while ((offset = text.indexOf(pattern, offset)) >= 0) {
      final inline = emojis[sourceStart + offset] ??
          (isCode
              ? null
              : _markdownAt(text, offset, sourceStart, baseStyle, emojis));
      // 未知令牌可能包含格式边界，不能把下一段原文带入当前子段。
      if (inline == null || offset + inline.length > text.length) {
        offset++;
        continue;
      }
      if (plainStart < offset) {
        spans.addAll(_plainSpans(
          text.substring(plainStart, offset),
          baseStyle,
          sourceStart + plainStart,
          isCode: isCode,
        ));
      }
      // 编辑控件的图片自带原文和删除范围，仅在有文字格式时用父节点隔开样式。
      final emojiStyle =
          inline.span is ImageSpan ? richContentEmojiStyle(baseStyle) : null;
      spans.add(emojiStyle == null
          ? inline.span
          : TextSpan(style: emojiStyle, children: [inline.span]));
      offset += inline.length;
      plainStart = offset;
    }
    if (plainStart < text.length) {
      spans.addAll(_plainSpans(
        text.substring(plainStart),
        baseStyle,
        sourceStart + plainStart,
        isCode: isCode,
      ));
    }
    return spans.isEmpty ? [TextSpan(text: text, style: baseStyle)] : spans;
  }

  /// 仅处理未被 Markdown 或表情消费的文字，保持表情与选择偏移。
  Iterable<InlineSpan> _plainSpans(
    String text,
    TextStyle? style,
    int sourceStart, {
    required bool isCode,
  }) sync* {
    var offset = 0;
    if (linkifyHttpUrls && !isCode) {
      for (final link in chatHttpLinks(text)) {
        if (offset < link.start) {
          yield* _highlightMentions(
            TextSpan(text: text.substring(offset, link.start), style: style),
            sourceStart + offset,
          );
        }
        final linkSpan = TextSpan(
          text: link.text,
          style: (style ?? const TextStyle()).copyWith(color: _linkColor),
          recognizer: httpLinkRecognizer?.call(link.uri),
        );
        // 回调使用当前正文片段的原始偏移，格式标记不改变链接的定位。
        yield buildHttpLink?.call((
              start: sourceStart + link.start,
              end: sourceStart + link.end,
              text: link.text,
              uri: link.uri,
            ), linkSpan) ??
            linkSpan;
        offset = link.end;
      }
    }
    if (offset < text.length) {
      yield* _highlightMentions(
        TextSpan(text: text.substring(offset), style: style),
        sourceStart + offset,
      );
    }
  }

  /// 用共用格式边界叠加样式，隐藏标签仍保留编辑器所需的原文偏移。
  _InlineMatch? _markdownAt(
    String text,
    int start,
    int sourceStart,
    TextStyle? baseStyle,
    Map<int, _InlineMatch> emojis,
  ) {
    final nested = parseRichContentMarkdownFormatAt(text, start);
    if (nested == null) {
      final match = richContentMarkdownPattern.matchAsPrefix(text, start);
      if (match == null) return null;
      return (
        span: _buildMarkdownSpan(match, sourceStart, baseStyle, emojis),
        length: match.end - start,
      );
    }
    final markers = nested.markers;
    final closing = markers.reversed.join();

    final contentStyle = richContentMarkdownStyle(
      baseStyle ?? const TextStyle(),
      markers,
    );
    final hiddenStyle = (baseStyle ?? const TextStyle()).copyWith(
      color: Colors.transparent,
      fontSize: 0.01,
      height: 0.01,
    );
    return (
      length: nested.closeEnd - start,
      span: TextSpan(
        children: [
          _hiddenMarkdownMarker(
            markers.join(),
            sourceStart + start,
            hiddenStyle,
          ),
          TextSpan(
            style: contentStyle,
            // 子格式继续使用同一解析入口，原文偏移累加以保留选择和删除位置。
            children: _buildMarkdownSpans(
              text.substring(nested.contentStart, nested.contentEnd),
              contentStyle,
              sourceStart + nested.contentStart,
              emojis,
            ),
          ),
          _hiddenMarkdownMarker(
            closing,
            sourceStart + nested.contentEnd,
            hiddenStyle,
          ),
        ],
      ),
    );
  }

  /// 为链接和代码保留隐藏标记及原文偏移，正文格式由共用入口递归处理。
  InlineSpan _buildMarkdownSpan(
    Match match,
    int sourceStart,
    TextStyle? baseStyle,
    Map<int, _InlineMatch> emojis,
  ) {
    final hiddenStyle = (baseStyle ?? const TextStyle()).copyWith(
      color: Colors.transparent,
      fontSize: 0.01,
      height: 0.01,
    );
    // 链接的标签正文可以继续嵌套格式，地址仍作为不可见原文保存，避免影响编辑位置。
    if (match.group(10) case final label?) {
      final base = baseStyle ?? const TextStyle();
      final linkStyle = (httpLinkColor == null
              ? richContentMarkdownStyle(base, const ['~'])
              : base)
          .copyWith(color: _linkColor);
      return TextSpan(
        children: [
          _hiddenMarkdownMarker('[', sourceStart + match.start, hiddenStyle),
          TextSpan(
            style: linkStyle,
            children: _buildMarkdownSpans(
                label, linkStyle, sourceStart + match.start + 1, emojis),
          ),
          _hiddenMarkdownMarker(
            '](${match.group(11)})',
            sourceStart + match.start + label.length + 1,
            hiddenStyle,
          ),
        ],
      );
    }
    // 代码内容不进入格式解析，星号及波浪号在这里都是用户需要保留的字面内容。
    final code = match.group(13) ?? '';
    return TextSpan(
      children: [
        _hiddenMarkdownMarker('```', sourceStart + match.start, hiddenStyle),
        ..._buildMarkdownSpans(
          code,
          (baseStyle ?? const TextStyle()).copyWith(
            // 代码块沿用宿主字体，避免输入与普通消息使用不同字族。
            backgroundColor: colorScheme.bgColorInput,
          ),
          sourceStart + match.start + 3,
          emojis,
          isCode: true,
        ),
        _hiddenMarkdownMarker('```', sourceStart + match.end - 3, hiddenStyle),
      ],
    );
  }

  /// 为普通 TextField 保留等长标签，为 ExtendedTextField 建立原文偏移映射。
  InlineSpan _hiddenMarkdownMarker(
    String marker,
    int start,
    TextStyle hiddenStyle,
  ) {
    if (!mapMarkdownMarkers) {
      return ChatDisplayOnlySpan(text: marker, style: hiddenStyle);
    }
    return SpecialTextSpan(
      text: '',
      actualText: marker,
      start: start,
      deleteAll: true,
      style: hiddenStyle,
    );
  }

  @override
  SpecialText? createSpecialText(
    String flag, {
    TextStyle? textStyle,
    SpecialTextGestureTapCallback? onTap,
    int? index,
  }) {
    if (flag == '') {
      return null;
    }

    /// index 是起始标记的结束索引，因此文本起始索引应为 index-(flag.length-1)
    if (isStart(flag, HttpText.flag)) {
      return HttpText(
        linkColor: _linkColor,
        textStyle,
        onTap,
        onTapUrl: onTapUrl,
        start: index! - (HttpText.flag.length - 1),
      );
    } else if (isStart(flag, EmojiText.flag)) {
      return EmojiText(
        colorScheme: colorScheme,
        textStyle,
        start: index! - (EmojiText.flag.length - 1),
      );
    }
    return null;
  }
}

/// 保留富文本排版占位，复制消息选区时跳过这类标记和展示标签。
class ChatDisplayOnlySpan extends TextSpan {
  const ChatDisplayOnlySpan({required String text, super.style})
      : super(text: text);
}

/// 行内元素及其占用的原文 UTF-16 长度，隐藏标记和表情均按原文推进。
typedef _InlineMatch = ({InlineSpan span, int length});

/// 为已注册业务表情创建带原文偏移的图片，保留输入、复制与整项删除语义。
class EmojiText extends SpecialText {
  /// 仅识别业务表情命名空间，旧腾讯令牌不进入图片解析。
  static const String flag = '[ZDEmoji_';

  /// 令牌在原文中的UTF-16偏移，供输入框定位与删除。
  final int? start;

  /// 当前语义颜色，由输入与正文渲染入口提供。
  SemanticColorScheme colorScheme;

  EmojiText(TextStyle? textStyle, {this.start, required this.colorScheme})
      : super(EmojiText.flag, ']', textStyle);

  @override
  InlineSpan finishText({EdgeInsets margin = EdgeInsets.zero}) {
    final String key = toString();
    final emoji = EmojiManager.getEmoji(key);
    // 未知令牌可能来自其他客户端，保留原文以避免空路径图片和错误的整项删除。
    if (emoji == null) return TextSpan(text: key, style: textStyle);

    return ImageSpan(
      AssetImage(emoji.path, package: EmojiManager.assetPackage),
      actualText: key,
      imageWidth: EmojiManager.messageEmojiExtent,
      imageHeight: EmojiManager.messageEmojiExtent,
      semanticLabel: emoji.label,
      start: start!,
      margin: margin,
    );
  }
}

/// 把旧版网址令牌转换为可点击的原文，兼容未启用预览的消息入口。
class HttpText extends SpecialText {
  /// 旧版网址令牌共用的起止标识。
  static const String flag = '!@TURL#*&\$';

  /// 令牌在原文中的 UTF-16 起点。
  final int? start;

  /// 当前正文或编辑器提供的网址颜色。
  final Color linkColor;

  HttpText(
    TextStyle? textStyle,
    SpecialTextGestureTapCallback? onTap, {
    required this.linkColor,
    required this.onTapUrl,
    this.start,
  }) : super(flag, flag, textStyle, onTap: onTap);

  /// 点击时交付完整网址。
  final ValueChanged<String> onTapUrl;

  @override
  InlineSpan finishText() {
    final String text = getContent();
    final isValidUrl = UIKitUtil.urlReg.hasMatch(text);
    return isValidUrl
        ? SpecialTextSpan(
            text: text,
            actualText: toString(),
            start: start!,

            // 旧令牌仍以整段为单位删除。
            deleteAll: true,
            style: TextStyle(color: linkColor),
            recognizer: TapGestureRecognizer()
              ..onTap = () {
                onTapUrl(text);
              },
          )
        : TextSpan(text: toString(), style: textStyle);
  }
}
