import 'package:app_ui/app_ui.dart';
import 'package:flutter/gestures.dart';
import '../../../message_input/mention/mention_info.dart';
import '../../../message_input/mention/message_mentions.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/message_input/src/chat_special_text_span_builder.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_status_mixin.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/extended_text.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:tencent_chat_uikit/src/common/utils/uikit_util.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../common/utils/chat_http_links.dart';
import '../../utils/rich_content_markdown_format.dart';
import '../../utils/rich_content_markdown_span.dart';
import '../message_actions_scope.dart';
import 'chat_link_preview_list.dart';
import 'chat_mention_span.dart';
import 'message_text_selection.dart';

typedef BackgroundBuilder = Widget Function(Widget child);

/// 已成功加载的末条链接预览，使用原文偏移区分相同地址的多次出现。
typedef _TextLinkPreview = ({ChatHttpLink link, Widget card});

/// 为文本、纯表情及通话记录共用气泡，普通文本可附加宿主提供的网页预览。
class TextMessageWidget extends StatefulWidget {
  /// 当前正文及发送状态的数据来源。
  final MessageInfo message;

  /// 记录正文复制时的来源会话，非聊天展示入口可省略。
  final String conversationId;

  /// 仅决定己方与对方气泡颜色，不推断已读状态。
  final bool isSelf;

  /// 外层消息项分配的最大宽度，单位为逻辑像素。
  final double maxWidth;

  /// 正文单击回调；为空时保留链接自身的点击行为。
  final VoidCallback? onTap;

  /// 长按操作由外层消息菜单处理。
  final VoidCallback? onLongPress;

  /// 可复制正文的长按入口，带引用的正文也使用完整消息的菜单。
  final MessageSelectionMenu? onTextSelectionMenu;

  /// 供菜单定位与高亮复用的正文气泡锚点。
  final GlobalKey? bubbleKey;

  /// 自定义背景包裹器；未提供时使用配置中的气泡外观。
  final BackgroundBuilder? backgroundBuilder;

  /// 可替换正文以保留业务图标，传入的样式与普通消息正文一致。
  final Widget Function(TextStyle style)? contentBuilder;

  /// 交由业务重发失败消息，不在展示组件内创建发送任务。
  final VoidCallback? onResendTap;

  /// 正文圆角、时间和回执等展示配置。
  final MessageListConfigProtocol config;

  /// 合并消息详情中关闭原会话的回执操作。
  final bool isInMergedDetailView;

  /// 文字正文和引用外框共用的上限，取消息项可用逻辑宽度的九成。
  static double bubbleMaxWidth(double rowWidth) => rowWidth * 0.9;

  const TextMessageWidget({
    super.key,
    required this.message,
    this.conversationId = '',
    required this.isSelf,
    required this.maxWidth,
    required this.config,
    this.onTap,
    this.onLongPress,
    this.onTextSelectionMenu,
    this.bubbleKey,
    this.backgroundBuilder,
    this.contentBuilder,
    this.onResendTap,
    this.isInMergedDetailView = false,
  });

  @override
  State<TextMessageWidget> createState() => _TextMessageWidgetState();
}

/// 保留正文链接、格式和手势，按消息配置绘制统一圆角气泡。
class _TextMessageWidgetState extends State<TextMessageWidget>
    with MessageStatusMixin {
  /// 大多数消息无网址，先检查协议标记再解析正文样式。
  static final _httpScheme = RegExp(r'https?://', caseSensitive: false);

  // The translation bubble used to be rendered here as a sibling of the
  // text bubble inside a Column. That made the read-receipt and status
  // icon (placed by MessageItem with CrossAxisAlignment.end) drift to
  // the bottom of the column whenever the translation expanded, see
  // Bug-956459. The translation bubble is now built by
  // `MessageAttachmentBuilder` and rendered by `MessageItem` *outside*
  // the row that holds the receipt — see
  // `lib/src/message_list/widgets/message_attachments.dart`.
  //
  // 翻译气泡以前是在 Column 里的文本气泡的同级中渲染的。这会导致已读回执和状态图标（由带 CrossAxisAlignment.end 的 MessageItem
  // 放置）在翻译扩展时漂到列的底部，见 Bug-956459。现在翻译气泡是由 `MessageAttachmentBuilder` 构建，并由 `MessageItem` 渲染在放置回执的行的*外面*
  // —— 参见 `lib/src/message_list/widgets/message_attachments.dart`。

  /// 每次构建更新按成员身份绑定的点击处理，销毁时统一释放。
  final _mentionTaps = <TapGestureRecognizer>[];

  /// 正文链接与成员提及共用当前富文本渲染树的手势生命周期。
  final _urlTaps = <TapGestureRecognizer>[];

  /// 装配宿主链接能力的气泡走统一 HTTP(S) 识别，其他调用方沿用存量链接入口。
  bool get _linkifyHttpUrls =>
      widget.config.onOpenTextLink != null ||
      widget.config.loadLinkPreview != null;

  /// 回收上一棵正文的识别器，避免沿用旧消息的联系人或网址。
  void _clearTextTaps() {
    for (final recognizer in _mentionTaps) {
      recognizer.dispose();
    }
    _mentionTaps.clear();
    for (final recognizer in _urlTaps) {
      recognizer.dispose();
    }
    _urlTaps.clear();
  }

  @override
  void dispose() {
    _clearTextTaps();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final payload = widget.message.messagePayload;
    final text = switch (payload) {
      TextMessagePayload(:final text) => text,
      FaceMessagePayload(:final faceData) => faceData ?? '',
      _ => '',
    };
    final mentions = payload is TextMessagePayload &&
            !widget.isInMergedDetailView &&
            widget.contentBuilder == null
        ? MessageMentions.read(widget.message, text, 0)
        : const <MentionInfo>[];
    final highlightedUserId = widget.isSelf || mentions.isEmpty
        ? null
        : incomingGroupMentionUserId(widget.message);
    // 仅含一个胶囊时，用它的内边距占去对应外边距，保持设计中的气泡高度。
    final singleHighlightedMention = mentions.length == 1 &&
        !mentions.single.isAtAll &&
        mentions.single.userID == highlightedUserId &&
        text.trim() == '@${mentions.single.displayName}';
    // 只有发送链路已确认的普通文本才进入独立的网页读取流程。
    final linkPreviewLoader = widget.config.loadLinkPreview;
    final canPreview = payload is TextMessagePayload &&
        widget.contentBuilder == null &&
        !widget.isInMergedDetailView &&
        widget.message.status == MessageStatus.sendSuccess &&
        linkPreviewLoader != null;
    final lastLink =
        canPreview ? _lastPreviewLink(colors, text, mentions) : null;
    Widget buildBody(_TextLinkPreview? preview) => _buildTextWithStatusAndTime(
          colors,
          text,
          mentions,
          highlightedUserId,
          linkLayout: lastLink != null,
          preview: preview,
        );

    final content = Container(
      key: widget.bubbleKey,
      constraints: BoxConstraints(
        maxWidth: TextMessageWidget.bubbleMaxWidth(widget.maxWidth),
      ),
      // 链接变体使用 10 像素内边距，普通文本保留原有行距和边距。
      padding: lastLink != null
          ? const EdgeInsets.all(10)
          : EdgeInsets.symmetric(
              horizontal: 14,
              vertical: singleHighlightedMention
                  ? 6
                  : widget.message.conversationType == ConversationType.group
                      ? 10
                      : 8),
      child: lastLink == null
          ? buildBody(null)
          : ChatLinkPreviewList(
              key: ValueKey(widget.message.msgID),
              messageId: widget.message.msgID,
              links: [(text: lastLink.text, uri: lastLink.uri)],
              load: linkPreviewLoader!,
              open: _openHttpLink,
              bodyBuilder: (card) =>
                  buildBody(card == null ? null : (link: lastLink, card: card)),
            ),
    );

    final bubble = widget.backgroundBuilder?.call(content) ??
        Container(
          decoration: BoxDecoration(
            color: _getBubbleColor(colors),
            borderRadius: _getBubbleBorderRadius(),
          ),
          child: content,
        );

    return GestureDetector(
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: bubble,
    );
  }

  /// 只从实际会着色的正文段落定位最后一条链接，跳过代码和提及令牌。
  ChatHttpLink? _lastPreviewLink(
      SemanticColorScheme colors, String text, List<MentionInfo> mentions) {
    if (!_httpScheme.hasMatch(text)) return null;
    ChatHttpLink? lastLink;
    var offset = 0;
    final scanner = ChatSpecialTextSpanBuilder(
      colorScheme: colors,
      onTapUrl: _launchUrl,
      linkifyHttpUrls: true,
      buildHttpLink: (link, span) {
        lastLink = (
          start: offset + link.start,
          end: offset + link.end,
          text: link.text,
          uri: link.uri,
        );
        return span;
      },
    );
    // 与气泡绘制使用相同的提及边界，转换回整条消息的 UTF-16 偏移。
    for (final mention in mentions) {
      if (offset < mention.startIndex) {
        scanner.build(text.substring(offset, mention.startIndex));
      }
      offset = mention.endIndex - 1;
    }
    if (offset < text.length) scanner.build(text.substring(offset));
    return lastLink;
  }

  /// 只有实际显示内部时间或状态时才预留间隔，普通正文不保留空白尾槽。
  Widget _buildTextWithStatusAndTime(
    SemanticColorScheme colors,
    String text,
    List<MentionInfo> mentions,
    String? highlightedUserId, {
    required bool linkLayout,
    _TextLinkPreview? preview,
  }) {
    final style = FontScheme.caption1Regular.copyWith(
      height: !linkLayout &&
              widget.message.conversationType == ConversationType.group
          ? 20 / 16
          : 1.5,
      color:
          widget.isSelf ? colors.textColorAntiPrimary : colors.textColorPrimary,
    );
    final indicators = buildStatusAndTimeWidgets(
      message: widget.message,
      isSelf: widget.isSelf,
      colors: colors,
      onResendTap: widget.onResendTap,
      isShowTimeInBubble: widget.config.isShowTimeInBubble,
      enableReadReceipt: widget.config.enableReadReceipt,
      isInMergedDetailView: widget.isInMergedDetailView,
    );
    Widget body = widget.contentBuilder?.call(style) ??
        _buildTextContent(
            colors, style, text, mentions, highlightedUserId, preview);
    // 只让正文参与选区，气泡内的时间、回执和链接预览继续处理各自的手势。
    final menu = widget.onTextSelectionMenu;
    final platform = Theme.of(context).platform;
    if (body is ExtendedText &&
        menu != null &&
        text.isNotEmpty &&
        supportsMessageTextSelection(platform)) {
      body = MessageTextSelection(
        key: ValueKey((widget.message.msgID, text)),
        source: text,
        conversationId: widget.conversationId,
        onOpenMenu: menu,
        child: body,
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Flexible(child: body),
        if (indicators.isNotEmpty) ...[
          const SizedBox(width: 8),
          ...indicators,
        ],
      ],
    );
  }

  /// 保留正文的链接及表情解析，追加 SDK 或归档数据确认的编辑标签。
  Widget _buildTextContent(
    SemanticColorScheme colorsTheme,
    TextStyle style,
    String text,
    List<MentionInfo> mentions,
    String? highlightedUserId,
    _TextLinkPreview? preview,
  ) {
    final config = MessageActionsScope.maybeOf(context)?.config;
    final edited =
        (config?.editedMessageIds.contains(widget.message.msgID) ?? false) ||
            (config?.isArchivedMessageEdited?.call(widget.message) ?? false);
    // 编辑标识仅是展示文本，复制、引用和SDK正文仍使用原messagePayload。
    ChatSpecialTextSpanBuilder builderAt(int offset) =>
        ChatSpecialTextSpanBuilder(
          colorScheme: colorsTheme,
          onTapUrl: _launchUrl,
          showAtBackground: true,
          spaceMessageEmoji: true,
          linkifyHttpUrls: _linkifyHttpUrls,
          httpLinkColor: context.appColors.chatLink,
          httpLinkRecognizer: (uri) {
            final tap = TapGestureRecognizer()
              ..onTap = () => _openHttpLink(uri);
            _urlTaps.add(tap);
            return tap;
          },
          buildHttpLink: preview == null
              ? null
              : (link, span) =>
                  _buildLinkWithPreview(link, span, offset, preview),
        );
    final editedStyle =
        TextStyle(fontSize: 12, color: context.appColors.chatMessageSecondary);
    _clearTextTaps();
    if (mentions.isNotEmpty) {
      final children = <InlineSpan>[];
      final open = widget.config.onMentionTap;

      // 成员外层继承正文格式，名称、点击和回执仍按原提及身份生成。
      void addMention(MentionInfo mention, TextStyle mentionStyle) {
        final tap = !mention.isAtAll && open != null
            ? (TapGestureRecognizer()
              ..onTap = () => open(context, mention.userID))
            : null;
        if (tap != null) _mentionTaps.add(tap);
        final label = buildChatMentionSpan(
          context,
          mention,
          style: mentionStyle,
          highlightedUserId: highlightedUserId,
          displayName: chatMentionDisplayName(
            context,
            mention,
            widget.message.conversationType == ConversationType.group
                ? widget.message.to
                : null,
          ),
          recognizer: tap,
        );
        children.add(mentionStyle == style
            ? label
            : TextSpan(style: mentionStyle, children: [label]));
        // 回执紧跟个人提及，全体提及不占回执空间。
        final receipt = mention.isAtAll
            ? null
            : widget.config.mentionReceiptBuilder
                ?.call(widget.message, mention.userID);
        if (receipt != null) {
          children.add(WidgetSpan(
            alignment: PlaceholderAlignment.top,
            child: receipt,
          ));
        }
      }

      // 普通片段仍走原有表情和链接解析，预览卡片的偏移始终相对消息原文。
      void addText(int start, int end, TextStyle current) {
        if (start >= end) return;
        children.add(builderAt(start).build(
            _getContentSpan(text.substring(start, end)),
            textStyle: current));
      }

      // 定位已按原文排序且不重叠，各层共用游标，避免重复生成成员和回执。
      var index = 0;

      // 先识别跨提及的成对格式，再拆分成员和正文，避免两端标记分别变成普通文字。
      void addRange(int start, int end, TextStyle current) {
        var offset = start;
        nextMention:
        while (index < mentions.length && mentions[index].startIndex < end) {
          final mention = mentions[index];
          var search = offset;
          while (search < mention.startIndex) {
            if (text[search] != '*' && text[search] != '~') {
              search++;
              continue;
            }
            final format = parseRichContentMarkdownFormatAt(text, search);
            if (format == null || format.closeEnd > end) {
              search++;
              continue;
            }
            if (format.contentEnd < mention.endIndex - 1) {
              search = format.closeEnd;
              continue;
            }
            addText(offset, search, current);
            addRange(format.contentStart, format.contentEnd,
                richContentMarkdownStyle(current, format.markers));
            offset = format.closeEnd;
            continue nextMention;
          }
          addText(offset, mention.startIndex, current);
          addMention(mention, current);
          offset = mention.endIndex - 1;
          index++;
        }
        addText(offset, end, current);
      }

      addRange(0, text.length, style);
      if (edited) {
        children.add(ChatDisplayOnlySpan(text: ' (已编辑)', style: editedStyle));
      }
      return ExtendedText.rich(TextSpan(children: children), style: style);
    }
    final content = _getContentSpan(text);
    final builder = builderAt(0);
    if (!edited) {
      return ExtendedText(content,
          specialTextSpanBuilder: builder, style: style);
    }
    // 此版本ExtendedText.rich不能同时使用specialTextSpanBuilder，先构建正文再附加标签。
    return ExtendedText.rich(
        TextSpan(children: [
          builder.build(content, textStyle: style),
          ChatDisplayOnlySpan(text: ' (已编辑)', style: editedStyle),
        ]),
        style: style);
  }

  /// 末次出现的链接独立限行，卡片另占一行且不写进正文的复制结果。
  InlineSpan _buildLinkWithPreview(
      ChatHttpLink link, TextSpan span, int offset, _TextLinkPreview preview) {
    if (offset + link.start != preview.link.start ||
        link.uri != preview.link.uri) {
      return span;
    }
    return TextSpan(children: [
      ExtendedWidgetSpan(
        actualText: link.text,
        start: link.start,
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: Text.rich(span, maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
      // 占满正文可用宽度，强制在链接下方另起一行，后续文字继续排版。
      ExtendedWidgetSpan(
        actualText: '',
        start: link.end,
        child: SizedBox(
          width: double.infinity,
          child: SelectionContainer.disabled(child: preview.card),
        ),
      ),
    ]);
  }

  void _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final open = widget.config.onOpenTextLink;
    if (open != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      open(context, uri);
      return;
    }
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    } else {
      debugPrint('cannot open url: $url');
    }
  }

  /// 原文字链接和卡片都交给同一个宿主行动入口。
  void _openHttpLink(Uri uri) {
    final open = widget.config.onOpenTextLink;
    if (open != null) {
      open(context, uri);
    } else {
      _launchUrl(uri.toString());
    }
  }

  String _getContentSpan(String text) {
    if (_linkifyHttpUrls) return text;
    String contentData = "";
    Iterable<RegExpMatch> matches = UIKitUtil.urlReg.allMatches(text);

    int index = 0;
    for (RegExpMatch match in matches) {
      String c = text.substring(match.start, match.end);
      if (match.start == index) {
        index = match.end;
      }
      if (index < match.start) {
        String a = text.substring(index, match.start);
        index = match.end;
        contentData += a;
      }

      if (UIKitUtil.urlReg.hasMatch(c)) {
        contentData += '${HttpText.flag}$c${HttpText.flag}';
      } else {
        contentData += c;
      }
    }

    if (index < text.length) {
      String a = text.substring(index, text.length);
      contentData += a;
    }

    return contentData.isNotEmpty ? contentData : text;
  }

  Color _getBubbleColor(SemanticColorScheme colorsTheme) {
    if (widget.isSelf) {
      return colorsTheme.bgColorBubbleOwn;
    } else {
      return colorsTheme.bgColorBubbleReciprocal;
    }
  }

  /// 方向由气泡左右归属表达，四角统一使用宿主配置的圆角。
  BorderRadius _getBubbleBorderRadius() =>
      BorderRadius.circular(widget.config.textBubbleCornerRadius);
}
