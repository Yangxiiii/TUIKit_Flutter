import '../../../emoji_picker/emoji_manager.dart';
import '../../../message_input/mention/mention_info.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../../utils/rich_content_markdown_parser.dart';
import '../../utils/rich_content_markdown_span.dart';
import 'chat_mention_span.dart';

/// 展示令牌关联原始提及坐标和当次渲染的名称，不能用新名字重新计算坐标。
typedef _MarkdownMention = ({MentionInfo mention, String displayName});

/// 在聊天气泡的文字块中展示 Markdown，不创建独立滚动区域。
class RichContentMarkdown extends StatelessWidget {
  /// 原始 Markdown 文本，由富文本消息的文字块提供。
  final String data;

  /// 继承当前气泡的字号与前景色。
  final TextStyle textStyle;

  /// 聊天和消息详情启用气泡的链接、引用与列表样式，独立正文沿用 Markdown 样式。
  final bool useChatBubbleStyle;

  /// 聊天段落保留编辑时的空格、软换行和段落之间的空白行。
  final bool preserveParagraphWhitespace;

  /// 首段为协议标记的独立标题，仍沿用标题与正文的段间距。
  final bool hasLeadingTitle;

  /// 离线图文仍绘制链接样式，只开放文字拖选。
  final bool enableLinkTap;

  /// 已按当前块原文验证的提及定位。
  final List<MentionInfo> mentions;

  /// 有确切来源群时才为结构化提及读取该群的昵称。
  final String? mentionGroupId;

  /// 仅接收端群聊传入当前账号，用于标出匹配该账号的个人提及。
  final String? highlightedMentionUserId;

  /// 成员点击交还宿主复核权限。
  final void Function(BuildContext, String)? onMentionTap;

  /// 按已校验的提及成员 ID 生成行内回执，普通 Markdown 无需提供。
  final Widget? Function(String)? buildMentionReceipt;

  /// 当前文字块末次出现的链接及已加载的预览，普通正文布局负责确定其位置。
  final ({Uri uri, Widget card})? linkPreview;

  const RichContentMarkdown({
    super.key,
    required this.data,
    required this.textStyle,
    this.useChatBubbleStyle = false,
    this.preserveParagraphWhitespace = false,
    this.hasLeadingTitle = false,
    this.enableLinkTap = true,
    this.mentions = const [],
    this.mentionGroupId,
    this.highlightedMentionUserId,
    this.onMentionTap,
    this.buildMentionReceipt,
    this.linkPreview,
  });

  /// 逆序读取聊天 Markdown 的链接节点，跳过代码、附件和不可点击的地址。
  static Uri? lastLink(String data, {required bool hasLeadingTitle}) {
    Uri? lastIn(List<md.Node> nodes) {
      for (final node in nodes.reversed) {
        if (node is! md.Element) continue;
        if (node.tag == 'a') {
          final uri = _richContentLinkUri(node.attributes['href']);
          if (uri != null) return uri;
        }
        final children = node.children;
        if (children == null) continue;
        final uri = lastIn(children);
        if (uri != null) return uri;
      }
      return null;
    }

    return lastIn(parseRichContentMarkdown(
      data,
      blockSyntaxes: [
        const _ChatBlockquoteSyntax(),
        if (_preservesWhitespace(data, hasLeadingTitle))
          _ChatParagraphSyntax(hasLeadingTitle),
      ],
    ));
  }

  /// 标题的换行由块样式处理，正文换行和两端输入空格由聊天段落保留。
  static bool _preservesWhitespace(String data, bool hasLeadingTitle) {
    final titleBoundary = hasLeadingTitle ? data.indexOf('\n\n') : -1;
    final body = titleBoundary < 0 ? data : data.substring(titleBoundary + 2);
    return body.trim() != body || body.contains('\n') || body.contains('\r');
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final direction = Directionality.of(context);
    final linkColor = useChatBubbleStyle ? colors.chatLink : null;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final markdownTheme = MarkdownStyleSheet.fromTheme(theme);
    final style = markdownTheme.copyWith(
      p: textStyle,
      pPadding: EdgeInsets.zero,
      blockquote: useChatBubbleStyle
          ? textStyle.copyWith(
              color: isDark ? const Color(0xFFD1D5DB) : const Color(0xFF606266),
            )
          : textStyle,
      // 聊天气泡的引用沿用 uni-app 的底色、起始侧竖线和内边距。
      blockquoteDecoration: useChatBubbleStyle
          ? BoxDecoration(
              color: isDark ? const Color(0xFF1F1F1F) : const Color(0xFFF3F4F6),
              border: BorderDirectional(
                start: BorderSide(
                  color: isDark
                      ? const Color(0xFF3A3A3C)
                      : const Color(0xFFE4E7ED),
                  width: 3,
                ),
              ),
            )
          : null,
      blockquotePadding: useChatBubbleStyle
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 4)
          : null,
      // 任务列表沿用 Markdown 的复选框列，普通标记按实际文字宽度布局。
      listBullet: markdownTheme.listBullet?.copyWith(color: linkColor),
      listBulletPadding: useChatBubbleStyle
          ? const EdgeInsetsDirectional.only(end: 4).resolve(direction)
          : null,
      // 代码块保留背景与排版，字体与消息正文一致。
      code: textStyle,
      a: textStyle.copyWith(
        color: linkColor,
        decoration:
            useChatBubbleStyle ? TextDecoration.none : TextDecoration.underline,
      ),
      blockSpacing: 4,
    );
    // 仅在 Markdown 的展示副本置入无语法标记的令牌；原文与消息位置始终保留。
    var prefix = '\uE510';
    while (data.contains(prefix)) {
      prefix += '\uE512';
    }
    final mentionsByToken = <String, _MarkdownMention>{};
    var display = data;
    for (final (index, mention) in mentions.indexed.toList().reversed) {
      final token = '$prefix$index\uE511';
      mentionsByToken[token] = (
        mention: mention,
        displayName: chatMentionDisplayName(context, mention, mentionGroupId),
      );
      display =
          display.replaceRange(mention.startIndex, mention.endIndex - 1, token);
    }
    // 只有原文带换行或段落边缘空格时才启用保留空白的解析规则。
    final preserveWhitespace = preserveParagraphWhitespace &&
        _preservesWhitespace(display, hasLeadingTitle);
    final inlineBuilder = _InlineFormatBuilder(
      textStyle,
      linkColor,
      enableLinkTap,
      mentionsByToken,
      highlightedMentionUserId,
      onMentionTap,
      buildMentionReceipt,
      emojiExtent: useChatBubbleStyle ? EmojiManager.messageEmojiExtent : null,
      quoteColor: useChatBubbleStyle ? style.blockquote?.color : null,
      linkPreview: linkPreview,
    );
    final hasEmoji = EmojiManager.tokenPattern.hasMatch(display);
    // 表情和后续文字共用一个段落，避免 Markdown 的 Wrap 把整段文字推到下一行。
    final inlineParagraph = preserveWhitespace ||
        linkPreview != null ||
        (useChatBubbleStyle && hasEmoji);
    // 富文本保留消息原始字号，仅跟随系统无障碍缩放，不叠加普通文字的应用档位。
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: MediaQueryData.fromView(View.of(context)).textScaler,
      ),
      child: _ChatMarkdownBody(
        // Markdown 会缓存相同正文的节点，排版模式、权限或接收者变化时重建。
        key: ValueKey((
          mentionsByToken.isEmpty ? null : highlightedMentionUserId,
          enableLinkTap,
          preserveWhitespace,
          inlineParagraph,
          hasLeadingTitle,
          linkPreview?.uri,
        )),
        data: display,
        styleSheet: style,
        softLineBreak: true,
        extensionSet: richContentMarkdownExtensionSet,
        blockSyntaxes: [
          if (useChatBubbleStyle) const _ChatBlockquoteSyntax(),
          if (preserveWhitespace) _ChatParagraphSyntax(hasLeadingTitle),
        ],
        // 列表标记和正文之间只放一个普通空格，保持标记在气泡正文前缘。
        bulletBuilder: useChatBubbleStyle
            ? (bullet) => _ChatListMarker(
                  bullet.style == BulletStyle.orderedList
                      ? '${bullet.index + 1}. '
                      : '• ',
                  style: style.listBullet,
                )
            : null,
        inlineSyntaxes: [
          if (mentionsByToken.isNotEmpty) _MentionSyntax(prefix),
          if (hasEmoji) _EmojiSyntax(),
          if (preserveWhitespace) _ChatLineEndSpacesSyntax(),
        ],
        // 与会话列表共用行内样式转换，块级排版继续使用 MarkdownBody。
        builders: {
          if (useChatBubbleStyle) 'blockquote': inlineBuilder,
          for (final tag in ['strong', 'em', 'u', 'del', 'a', 'code'])
            if (tag != 'code' || mentionsByToken.isNotEmpty) tag: inlineBuilder,
          if (mentionsByToken.isNotEmpty) 'zd-mention': inlineBuilder,
          if (hasEmoji) _EmojiSyntax.tag: inlineBuilder,
          if (inlineParagraph) 'p': inlineBuilder,
        },
        // 消息文字中的 Markdown 图片不是附件块，不允许借此读取本地资源。
        imageBuilder: (uri, title, alt) => Text(alt ?? '', style: textStyle),
      ),
    );
  }
}

/// 正文点击和预览定位共用协议、主机及账号信息校验。
Uri? _richContentLinkUri(String? href) {
  final uri = href == null ? null : Uri.tryParse(href);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

/// 保留 Markdown 的列表内容和换行布局，将气泡的普通列表标记改为按文字占宽。
final class _ChatMarkdownBody extends MarkdownBody {
  const _ChatMarkdownBody({
    super.key,
    required super.data,
    super.styleSheet,
    super.softLineBreak,
    super.extensionSet,
    super.blockSyntaxes,
    super.bulletBuilder,
    super.inlineSyntaxes,
    super.builders,
    super.imageBuilder,
  });

  @override
  Widget build(BuildContext context, List<Widget>? children) => super.build(
        context,
        bulletBuilder == null
            ? children
            : children?.map(_fitListMarkers).toList(),
      );

  /// 仅遍历 Markdown 的块级容器，让嵌套列表和引用中的列表也使用自然宽度。
  Widget _fitListMarkers(Widget block) {
    // Markdown 为列表行生成固定宽度的标记列，保留正文的弹性布局及基线设置。
    if (block
        case Row(children: [final SizedBox gutter, final Flexible body])) {
      final marker = gutter.child;
      return Row(
        mainAxisSize: block.mainAxisSize,
        crossAxisAlignment: block.crossAxisAlignment,
        textBaseline: block.textBaseline,
        children: [
          if (marker case Padding(child: final _ChatListMarker text))
            text
          else
            gutter,
          Flexible(
            flex: body.flex,
            fit: body.fit,
            child: _fitListMarkers(body.child),
          ),
        ],
      );
    }

    // 沿用引用的装饰与留白，行内组件和其他块直接复用 Markdown 的渲染结果。
    return switch (block) {
      Column() => Column(
          mainAxisSize: block.mainAxisSize,
          crossAxisAlignment: block.crossAxisAlignment,
          children: block.children.map(_fitListMarkers).toList(),
        ),
      DecoratedBox(child: final child?) => DecoratedBox(
          decoration: block.decoration,
          position: block.position,
          child: _fitListMarkers(child),
        ),
      Padding(child: final child?) =>
        Padding(padding: block.padding, child: _fitListMarkers(child)),
      _ => block,
    };
  }
}

/// 标识可按实际文字宽度布局的编号和圆点，复选框继续使用 Markdown 的默认列。
final class _ChatListMarker extends Text {
  const _ChatListMarker(super.data, {super.style})
      : super(textAlign: TextAlign.start);
}

/// 将只以空行隔开的同级引用绘成一组，引用内部仍由标准 Markdown 解析。
final class _ChatBlockquoteSyntax extends md.BlockquoteSyntax {
  const _ChatBlockquoteSyntax();

  @override
  md.Element parse(md.BlockParser parser) {
    final quote = super.parse(parser) as md.Element;
    while (!parser.isDone && parser.current.isBlankLine) {
      // 仅在空行之后仍是同级引用时消费空行，普通段落和其他块交回解析器。
      var gap = 1;
      while (parser.peek(gap)?.isBlankLine == true) {
        gap++;
      }
      final next = parser.peek(gap);
      if (next == null || !pattern.hasMatch(next.content)) break;
      for (var i = 0; i < gap; i++) {
        parser.advance();
      }
      // 外层列表仍能识别空行，继续沿用 Markdown 的宽松列表排版。
      parser.encounteredBlankLine = true;
      final followingQuote = super.parse(parser) as md.Element;
      quote.children!.addAll(followingQuote.children!);
    }
    return quote;
  }
}

/// 为聊天普通段落保留原始空白，列表、引用、标题及围栏代码继续使用 Markdown 块语法。
final class _ChatParagraphSyntax extends md.ParagraphSyntax {
  const _ChatParagraphSyntax(this._hasLeadingTitle);

  /// 消息协议合并的标题有独立段落间隔，正文才按原始空白排列。
  final bool _hasLeadingTitle;

  /// 已在同一行闭合且后面没有冒号的方括号标签只属于行内内容。
  static final _inlineBracketLabel =
      RegExp(r'^ {0,3}\[(?:\\.|[^\]\\])*\](?!:)');

  @override
  bool canParse(md.BlockParser parser) {
    if (parser.parentSyntax != null ||
        (_hasLeadingTitle && identical(parser.current, parser.lines.first))) {
      return false;
    }
    // 自定义语法在默认语法前运行，只接管本应由普通段落处理的内容。
    for (final syntax in parser.blockSyntaxes) {
      if (identical(syntax, this)) continue;
      if (syntax is md.ParagraphSyntax) return true;
      if (!syntax.canParse(parser)) continue;
      if (syntax is md.LinkReferenceDefinitionSyntax &&
          _inlineBracketLabel.hasMatch(parser.current.content)) {
        // 默认定义语法也会抢先尝试行首链接和表情，明确的行内标签仍由段落处理。
        continue;
      }
      if (syntax is md.CodeBlockSyntax &&
          parser.lines.length == (_hasLeadingTitle ? 3 : 1)) {
        // 单行聊天正文原有的缩进是输入空格；围栏代码和多行缩进代码仍走块级解析。
        final unindented =
            parseRichContentMarkdown(parser.current.content.trim())
                .singleOrNull;
        if (unindented is md.Element && unindented.tag == 'p') continue;
      }
      return false;
    }
    return false;
  }

  @override
  md.Node? parse(md.BlockParser parser) {
    final (first, firstIsHeading) = _readParagraph(parser);
    if (firstIsHeading) return null;
    final children = <md.Node>[md.UnparsedContent(first.join('\n'))];

    // 普通段落彼此独立解析行内格式，显示时用原有空白连接成同一个文本流。
    while (!parser.isDone) {
      final blankLines = <String>[];
      while (!parser.isDone && parser.current.content.trim().isEmpty) {
        blankLines.add(parser.current.content);
        parser.advance();
      }
      if (blankLines.isEmpty) break;
      if (parser.isDone || !canParse(parser)) {
        parser.retreatBy(blankLines.length);
        break;
      }
      final (next, nextIsHeading) = _readParagraph(parser);
      if (nextIsHeading) {
        // 把空行和标题候选行交回块解析器，保持标题下划线的原有语义。
        parser.retreatBy(blankLines.length + next.length);
        break;
      }
      children.add(md.Text('\n${blankLines.join('\n')}\n'));
      children.add(md.UnparsedContent(next.join('\n')));
    }
    return md.Element('p', children);
  }

  /// 复用 Markdown 的段落终止判定，同时保留交给行内解析前的完整行尾。
  (List<String>, bool) _readParagraph(md.BlockParser parser) {
    final lines = <String>[];
    md.BlockSyntax? boundary;
    do {
      lines.add(parser.current.content);
      parser.advance();
    } while (!parser.isDone && (boundary = interruptedBy(parser)) == null);
    return (lines, boundary is md.SetextHeaderSyntax);
  }
}

/// 行尾空格先按文字保留，避免被 Markdown 的软换行或硬换行语法消费。
final class _ChatLineEndSpacesSyntax extends md.InlineSyntax {
  _ChatLineEndSpacesSyntax() : super(r'(?<![ \t])[ \t]+(?=\n)');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Text(match[0]!));
    return true;
  }
}

/// 把已注册表情交给行内渲染器，普通段落也能和加粗等格式共用表情展示。
final class _EmojiSyntax extends md.InlineSyntax {
  // 方括号后紧跟链接地址时，保留 Markdown 对链接标签的解释。
  _EmojiSyntax()
      : super('(?:${EmojiManager.tokenPattern.pattern})(?!\\()',
            startCharacter: 0x5b);

  /// 仅供气泡展示用的节点，原始消息正文及表情编码不变。
  static const tag = 'zd-emoji';

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text(tag, match[0]!));
    return true;
  }
}

/// 仅识别当前展示副本注入的令牌，避免手打姓名成为链接。
final class _MentionSyntax extends md.InlineSyntax {
  _MentionSyntax(String prefix) : super('${RegExp.escape(prefix)}[0-9]+\uE511');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('zd-mention', match[0]!));
    return true;
  }
}

/// 将聊天窗口的行内节点交给共用样式转换，保留 MarkdownBody 提供的段落上下文。
class _InlineFormatBuilder extends MarkdownElementBuilder {
  _InlineFormatBuilder(
    this.baseStyle,
    this.linkColor,
    this.enableLinkTap,
    this.mentions,
    this.highlightedMentionUserId,
    this.onMentionTap,
    this.buildMentionReceipt, {
    required this.emojiExtent,
    required this.quoteColor,
    required this.linkPreview,
  });

  /// 当前文字块从展示令牌到已校验身份的映射。
  final Map<String, _MarkdownMention> mentions;

  /// 当前接收者 ID。段落拆分或嵌套格式不会改变提及对象。
  final String? highlightedMentionUserId;

  /// 仅用户提及会触发宿主名片入口。
  final void Function(BuildContext, String)? onMentionTap;

  /// 提及正文和回执共享同一份令牌定位。
  final Widget? Function(String)? buildMentionReceipt;

  /// 段落未提供父级样式时沿用聊天正文样式。
  final TextStyle baseStyle;

  /// 聊天气泡的表情边长，独立图文正文缺省时沿用各段字号。
  final double? emojiExtent;

  /// 气泡中的链接色，向下传给嵌套格式。
  final Color? linkColor;

  /// 正文可选中时仍按宿主权限决定是否创建链接识别器。
  final bool enableLinkTap;

  /// 自定义段落也要继承引用文字颜色，链接与提及继续使用自身样式。
  final Color? quoteColor;

  /// 已完成的卡片只绑定到实际渲染树中最后一次出现的目标地址。
  final ({Uri uri, Widget card})? linkPreview;

  /// Markdown 完成遍历后，承载目标元素的段落才会构建行内样式。
  md.Element? _previewAnchor;

  int _quoteDepth = 0;

  @override
  void visitElementBefore(md.Element element) {
    if (element.tag == 'blockquote') _quoteDepth++;
    if (element.tag == 'a' &&
        linkPreview != null &&
        _richContentLinkUri(element.attributes['href']) == linkPreview!.uri) {
      _previewAnchor = element;
    }
  }

  @override
  Widget? visitElementAfterWithContext(BuildContext context, md.Element element,
      TextStyle? preferredStyle, TextStyle? parentStyle) {
    if (element.tag == 'blockquote') {
      _quoteDepth--;
      return null;
    }
    final style = parentStyle ?? baseStyle;
    return _InlineFormattedText(
      element: element,
      style: _quoteDepth > 0 ? style.copyWith(color: quoteColor) : style,
      emojiExtent: emojiExtent,
      linkColor: linkColor,
      enableLinkTap: enableLinkTap,
      mentions: mentions,
      highlightedMentionUserId: highlightedMentionUserId,
      onMentionTap: onMentionTap,
      buildMentionReceipt: buildMentionReceipt,
      preview: () {
        final anchor = _previewAnchor;
        final preview = linkPreview;
        return anchor == null || preview == null
            ? null
            : (anchor: anchor, card: preview.card);
      },
    );
  }
}

/// 渲染共享的行内样式，并负责聊天链接识别器的创建与释放。
class _InlineFormattedText extends StatefulWidget {
  const _InlineFormattedText({
    required this.element,
    required this.style,
    required this.emojiExtent,
    required this.linkColor,
    required this.enableLinkTap,
    required this.mentions,
    required this.highlightedMentionUserId,
    required this.onMentionTap,
    required this.buildMentionReceipt,
    required this.preview,
  });

  /// 当前消息块中的定位令牌及成员 ID。
  final Map<String, _MarkdownMention> mentions;

  /// 当前接收者 ID，按令牌绑定的成员身份匹配。
  final String? highlightedMentionUserId;

  /// 宿主按真实成员 ID 处理点击。
  final void Function(BuildContext, String)? onMentionTap;

  /// 为个人提及附加回执，不参与 Markdown 源文本解析。
  final Widget? Function(String)? buildMentionReceipt;

  /// MarkdownBody 已解析的完整子树，包含全部嵌套格式及链接地址。
  final md.Element element;

  /// 当前段落继承的文字样式，不缓存主题颜色。
  final TextStyle style;

  /// 有值时用于段落内的全部表情，包括提及令牌前后的文字。
  final double? emojiExtent;

  /// 仅覆盖锚点和链接子节点的颜色。
  final Color? linkColor;

  /// 链接颜色与导航权限独立，离线沿用相同的 Markdown 布局。
  final bool enableLinkTap;

  /// 文档完成遍历后返回目标元素和卡片，避免同地址的前一次出现产生卡片。
  final ({md.Element anchor, Widget card})? Function() preview;

  @override
  State<_InlineFormattedText> createState() => _InlineFormattedTextState();
}

/// 链接识别器只跟随当前已挂载的文字存活，避免消息重建后遗留手势资源。
class _InlineFormattedTextState extends State<_InlineFormattedText> {
  /// 当前样式树使用的识别器；重建和销毁时释放。
  final _linkRecognizers = <TapGestureRecognizer>[];

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview();
    if (preview == null || !_containsAnchor(widget.element, preview.anchor)) {
      return _buildText();
    }
    return LayoutBuilder(
      builder: (context, constraints) => _buildText(
        anchor: preview.anchor,
        card: SizedBox(
          width: constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width,
          child: SelectionContainer.disabled(child: preview.card),
        ),
      ),
    );
  }

  /// 行内容器和父段落可能都收到同一锚点，只给实际含该节点的样式树插入卡片。
  bool _containsAnchor(md.Node node, md.Element anchor) =>
      identical(node, anchor) ||
      (node is md.Element &&
          (node.children?.any((child) => _containsAnchor(child, anchor)) ??
              false));

  Widget _buildText({md.Element? anchor, Widget? card}) {
    // 先释放上一棵样式树的识别器，再按当前消息子树重新建立链接。
    _clearLinkRecognizers();
    return Text.rich(richContentMarkdownSpan(
      widget.element,
      widget.style,
      emojiExtent: widget.emojiExtent,
      linkColor: widget.linkColor,
      linkRecognizer: widget.enableLinkTap ? _newLinkRecognizer : null,
      // 占满一行的占位组件紧跟完整链接，后续文字继续在同一段落流中排版。
      buildLinkSpan: card == null
          ? null
          : (node, span) => identical(node, anchor)
              ? TextSpan(children: [span, WidgetSpan(child: card)])
              : span,
      mentionSpan: widget.mentions.isEmpty ? null : _mentionSpan,
    ));
  }

  /// 按令牌渲染成员名称；提及点击优先于父链接，原文坐标仍来自消息。
  TextSpan? _mentionSpan(
      String text, TextStyle style, GestureRecognizer? inherited) {
    final pattern = RegExp(widget.mentions.keys.map(RegExp.escape).join('|'));
    if (!pattern.hasMatch(text)) return null;
    final spans = <InlineSpan>[];
    var offset = 0;
    for (final match in pattern.allMatches(text)) {
      if (offset < match.start) {
        spans.add(_ordinarySpan(
            text.substring(offset, match.start), style, inherited));
      }
      final (:mention, :displayName) = widget.mentions[match[0]!]!;
      final open = widget.onMentionTap;
      final tap = !mention.isAtAll && open != null
          ? (TapGestureRecognizer()
            ..onTap = () => open(context, mention.userID))
          : null;
      if (tap != null) _linkRecognizers.add(tap);
      spans.add(buildChatMentionSpan(
        context,
        mention,
        style: style,
        highlightedUserId: widget.highlightedMentionUserId,
        displayName: displayName,
        recognizer: tap,
      ));
      // 无论提及处于何种嵌套格式，全体提及都没有个人回执。
      final receipt = mention.isAtAll
          ? null
          : widget.buildMentionReceipt?.call(mention.userID);
      if (receipt != null) {
        spans.add(WidgetSpan(
          alignment: PlaceholderAlignment.top,
          child: SelectionContainer.disabled(child: receipt),
        ));
      }
      offset = match.end;
    }
    if (offset < text.length) {
      spans.add(_ordinarySpan(text.substring(offset), style, inherited));
    }
    return TextSpan(style: style, children: spans);
  }

  /// 提及两侧的普通正文与其他段落共用表情样式，保留原有的链接点击行为。
  TextSpan _ordinarySpan(
          String text, TextStyle style, GestureRecognizer? tap) =>
      EmojiManager.tokenPattern.hasMatch(text)
          ? TextSpan(
              children: EmojiManager.buildInlineSpans(text,
                  size: widget.emojiExtent ?? style.fontSize ?? 16,
                  emojiStyle: richContentEmojiStyle(style)),
              recognizer: tap)
          : TextSpan(text: text, recognizer: tap);

  /// 只为无账号信息的 HTTP(S) 地址创建聊天点击行为。
  GestureRecognizer? _newLinkRecognizer(String? href) {
    final uri = _richContentLinkUri(href);
    if (uri == null) return null;
    final recognizer = TapGestureRecognizer()
      ..onTap = () => launchUrl(uri, mode: LaunchMode.externalApplication);
    _linkRecognizers.add(recognizer);
    return recognizer;
  }

  /// 重建前及组件销毁时清理当前持有的手势资源。
  void _clearLinkRecognizers() {
    for (final recognizer in _linkRecognizers) {
      recognizer.dispose();
    }
    _linkRecognizers.clear();
  }

  @override
  void dispose() {
    _clearLinkRecognizers();
    super.dispose();
  }
}
