import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown/markdown.dart' as md;

import '../message_list/utils/rich_content_markdown_parser.dart';
import '../message_list/utils/rich_content_message.dart';
import '../message_list/utils/rich_content_markdown_span.dart';
import 'conversation_preview.dart';

/// 为一个会话行复用协议和 Markdown 解析结果，由当前主题及语言构建摘要。
class RichContentConversationPreviewCache {
  /// 按当前载荷全文判断编辑和提及切换，消息对象本身可能原地修改。
  String? _source;

  /// 缓存协议解析结果，未知协议会保留空值直到原载荷改变。
  RichContentMessage? _content;

  /// 只保存当前载荷中的语法节点，避免会话行滚动时积累整段历史。
  final _markdown = <String, List<md.Node>>{};

  RichContentMessage? _readContent(String? source) {
    if (source != _source) {
      _source = source;
      _markdown.clear();
      _content = source == null ? null : RichContentMessage.tryParse(source);
    }
    return _content;
  }

  List<md.Node> _readMarkdown(String text) =>
      _markdown.putIfAbsent(text, () => parseRichContentMarkdown(text));
}

/// 会话摘要使用的媒体文案，转发时可在进入异步发送前取出当前语言的快照。
typedef RichContentPreviewLabels = ({String image, String video, String file});

/// 读取当前页面使用的图片、视频和文件标签。
RichContentPreviewLabels richContentPreviewLabels(BuildContext context) {
  final locale = AppLocalization.of(context);
  return (
    image: locale.messageTypeImage,
    video: locale.messageTypeVideo,
    file: locale.messageTypeFile,
  );
}

/// 将有效富文本转为单行摘要，发送者由外层按场景决定是否展示。
/// 会话和搜索用 [plainText] 去掉 Markdown 排版，保留链接文字、文件名及待渲染的表情编码。
/// 搜索用 [requireFile] 限定为带非视频附件的富文本，其他消息沿用原有摘要。
TextSpan? richContentConversationPreview(
  BuildContext context,
  MessageInfo? message,
  TextStyle style, {
  RichContentConversationPreviewCache? cache,
  bool plainText = false,
  bool requireFile = false,
}) =>
    _richContentPreview(message, style,
        context: context,
        cache: cache,
        plainText: plainText,
        requireFile: requireFile);

/// 合并卡片只保存文字，沿用会话摘要的完整内容及顺序。
String? richContentConversationSummary(
  MessageInfo? message, {
  RichContentPreviewLabels? labels,
  bool plainText = false,
}) =>
    _richContentPreview(message, const TextStyle(),
            labels: labels, plainText: plainText)
        ?.toPlainText();

/// 统一按原顺序生成摘要，其他协议和撤回消息交给调用方处理。
TextSpan? _richContentPreview(
  MessageInfo? message,
  TextStyle style, {
  BuildContext? context,
  RichContentPreviewLabels? labels,
  RichContentConversationPreviewCache? cache,
  bool plainText = false,
  bool requireFile = false,
}) {
  final payload = message?.messagePayload;
  final source = message?.status != MessageStatus.revoked &&
          message?.messageType == MessageType.custom &&
          payload is CustomMessagePayload
      ? payload.customData
      : null;
  // 先判断撤回等展示边界，状态变化会清除该行持有的旧原文。
  final content = cache != null
      ? cache._readContent(source)
      : (source == null ? null : RichContentMessage.tryParse(source));
  if (content == null) return null;
  if (requireFile &&
      !content.blocks.any((block) =>
          block is RichFileBlock && !block.mimeType.startsWith('video/'))) {
    return null;
  }

  final mediaLabels = labels ??
      (context == null
          ? (image: '[图片]', video: '[视频]', file: '[文件]')
          : richContentPreviewLabels(context));
  // 保留全部块的发送顺序，媒体仅占文字宽度，不在会话行中加载或播放资源。
  return TextSpan(style: style, children: [
    for (final (index, block) in content.blocks.indexed) ...[
      if (index > 0) const TextSpan(text: ' '),
      switch (block) {
        RichTextBlock(:final text) => TextSpan(children: [
            for (final (index, node) in (cache?._readMarkdown(text) ??
                    parseRichContentMarkdown(text))
                .indexed) ...[
              if (index > 0) const TextSpan(text: ' '),
              richContentMarkdownSpan(node, style,
                  compactImageLabel: mediaLabels.image, plainText: plainText),
            ],
          ]),
        RichImageBlock() => TextSpan(text: mediaLabels.image),
        // 会话、搜索和通知的纯文本摘要附加文件名，合并卡片保留原占位。
        RichFileBlock(:final mimeType, :final name) => TextSpan(
            text: mimeType.startsWith('video/')
                ? mediaLabels.video
                : plainText
                    ? fileConversationPreview(mediaLabels.file, name)
                    : mediaLabels.file,
          ),
      },
    ],
  ]);
}
