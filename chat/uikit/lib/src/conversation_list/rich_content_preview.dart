import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown/markdown.dart' as md;

import '../message_list/utils/rich_content_markdown_parser.dart';
import '../message_list/utils/rich_content_message.dart';
import '../message_list/utils/rich_content_markdown_span.dart';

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

/// 将有效富文本转为单行样式摘要；撤回及其他消息继续使用原有展示入口。
TextSpan? richContentConversationPreview(
  BuildContext context,
  MessageInfo? message,
  TextStyle style, {
  RichContentConversationPreviewCache? cache,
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

  final locale = AppLocalization.of(context);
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
              richContentMarkdownSpan(context, node, style, compact: true),
            ],
          ]),
        RichImageBlock() => TextSpan(text: locale.messageTypeImage),
        RichFileBlock(:final mimeType) => TextSpan(
            text: mimeType.startsWith('video/')
                ? locale.messageTypeVideo
                : locale.messageTypeFile,
          ),
      },
    ],
  ]);
}
