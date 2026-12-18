import 'package:tencent_chat_uikit/src/message_list/utils/oa_sticker_message.dart';
import '../../chat_display_name.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/big_file_message.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:app_ui/app_ui.dart' show AppIcons, AppColorBuildContext;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/message_input/src/chat_special_text_span_builder.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/extended_text.dart';
import '../../conversation_list/conversation_preview.dart';
import '../../message_list/utils/message_utils.dart';

/// 在回复输入区显示单行引用摘要，原生引用可同时展示媒体缩略图。
class QuotePreviewBar extends StatelessWidget {
  /// 用户当前选择回复的原消息。
  final MessageInfo quotedMessage;

  /// 清除输入区当前引用，保留已经输入的正文。
  final VoidCallback onClose;

  /// 单聊回复的摘要位于共享输入卡片内，旧引用仍展示对应媒体预览。
  final bool compactReply;

  /// 回复栏采用的业务摘要，撤回提示仍优先于该快照。
  final String? summaryOverride;

  const QuotePreviewBar({
    super.key,
    required this.quotedMessage,
    required this.onClose,
    this.compactReply = false,
    this.summaryOverride,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final locale = AppLocalization.of(context);
    final senderName =
        chatSenderDisplayName(context, quotedMessage, showUserId: false);
    final appColors = context.appColors;

    if (compactReply) {
      final prefix = senderName.isEmpty ? '' : '$senderName：';
      final summary = quotedMessage.status == MessageStatus.revoked
          ? '此消息已撤回'
          : summaryOverride ??
              (quotedMessage.messagePayload is FaceMessagePayload
                  ? _getContentSummary(locale)
                  : MessageUtil.getMessageAbstract(quotedMessage, context));
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        constraints: const BoxConstraints(minHeight: 32),
        decoration: BoxDecoration(
          color: appColors.referenceBackground,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          children: [
            // 关闭动作固定在左侧，摘要使用剩余宽度。
            Semantics(
              identifier: 'tim.reply.cancel',
              label: '取消回复',
              button: true,
              child: InkWell(
                onTap: onClose,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(AppIcons.close,
                      size: 14, color: appColors.textSecondary),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: ExtendedText(
                // 原文换行会让单行摘要直接裁去后文，展开成空格后由宽度决定是否省略。
                singleLineConversationPreview('$prefix$summary'),
                specialTextSpanBuilder: ChatSpecialTextSpanBuilder(
                  colorScheme: colors,
                  onTapUrl: (_) {},
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                ellipsis: chatDisplayEllipsis,
                style: FontScheme.caption2Regular.copyWith(
                  color: appColors.chatMessageSecondary,
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colors.bgColorDefault,
        border: Border(
          top: BorderSide(
              color: colors.strokeColorPrimary.withValues(alpha: 0.2),
              width: 0.5),
        ),
      ),
      child: Row(
        children: [
          const SizedBox(width: 4),
          // Content area - single line: "sender: content"
          //
          // 内容区 - 单行：“发送者：内容”
          Expanded(
            child: _buildSingleLineContent(
                colors, locale, senderName, appColors.chatMessageSecondary),
          ),
          // Thumbnail (for image/video)
          //
          // 缩略图（针对图片/视频）
          _buildThumbnail(colors),
          const SizedBox(width: 8),
          // Close button
          //
          // 关闭按钮
          GestureDetector(
            onTap: onClose,
            child: Icon(
              Icons.close,
              size: 18,
              color: colors.textColorSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSingleLineContent(SemanticColorScheme colors,
      AppLocalizedText locale, String senderName, Color foreground) {
    final payload = quotedMessage.messagePayload;
    final textStyle = FontScheme.caption2Regular.copyWith(color: foreground);
    final prefix = senderName.isNotEmpty ? '$senderName：' : '';

    // Audio and file use Icon prefix
    //
    // 音频和文件使用图标前缀
    if (payload is AudioMessagePayload) {
      final duration = payload.audioDuration;
      final minutes = duration ~/ 60;
      final seconds = duration % 60;
      final timeText =
          '${minutes > 0 ? "$minutes:" : ""}${seconds.toString().padLeft(2, '0')}"';
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (prefix.isNotEmpty)
            Text(prefix,
                style: textStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
          Icon(Icons.volume_up, size: 14, color: colors.textColorSecondary),
          const SizedBox(width: 2),
          Flexible(
              child: Text(timeText,
                  style: textStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)),
        ],
      );
    }
    if (payload is FileMessagePayload) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (prefix.isNotEmpty)
            Text(prefix,
                style: textStyle, maxLines: 1, overflow: TextOverflow.ellipsis),
          Icon(Icons.insert_drive_file,
              size: 14, color: colors.textColorSecondary),
          const SizedBox(width: 2),
          Flexible(
              child: Text(payload.fileName ?? locale.messageTypeFile,
                  style: textStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)),
        ],
      );
    }

    final contentText = _getContentSummary(locale);
    final displayText = '$prefix$contentText';
    // 只整理预览里的换行，并保留 ZDEmoji 令牌供行内表情解析。
    return ExtendedText(
      singleLineConversationPreview(displayText),
      specialTextSpanBuilder: ChatSpecialTextSpanBuilder(
        colorScheme: colors,
        onTapUrl: (_) {},
      ),
      style: textStyle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      ellipsis: chatDisplayEllipsis,
    );
  }

  String _getContentSummary(AppLocalizedText locale) {
    final payload = quotedMessage.messagePayload;

    switch (payload) {
      case TextMessagePayload p:
        return p.text;
      case ImageMessagePayload _:
        return locale.messageTypeImage;
      case VideoMessagePayload _:
        return locale.messageTypeVideo;
      case AudioMessagePayload _:
        return '';
      case FileMessagePayload _:
        return '';
      case FaceMessagePayload p:
        return p.faceData?.isNotEmpty == true
            ? p.faceData!
            : locale.messageTypeSticker;
      case CustomMessagePayload p:
        if (OaStickerMessage.tryParse(p.customData) != null) {
          return OaStickerMessage.summary;
        }
        return BigFileMessage.tryParse(p.customData)?.name ??
            p.description ??
            locale.messageTypeCustom;
      case MergedMessagePayload p:
        return p.title.isNotEmpty ? p.title : locale.messageTypeMerged;
      default:
        return locale.messageTypeUnknown;
    }
  }

  Widget _buildThumbnail(SemanticColorScheme colors) {
    final payload = quotedMessage.messagePayload;

    String? imageUrl;
    bool isVideo = false;

    if (payload is ImageMessagePayload) {
      imageUrl = payload.thumbImageURL ?? payload.originalImageURL;
    } else if (payload is VideoMessagePayload) {
      imageUrl = payload.videoSnapshotURL;
      isVideo = true;
    }

    if (imageUrl == null || imageUrl.isEmpty) {
      return const SizedBox.shrink();
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        width: 32,
        height: 32,
        child: Stack(
          children: [
            CachedNetworkImage(
              imageUrl: imageUrl,
              width: 32,
              height: 32,
              fit: BoxFit.cover,
              errorWidget: (_, __, ___) => Container(
                color: colors.bgColorBubbleReciprocal,
                child: Icon(
                  isVideo ? Icons.videocam : Icons.image,
                  size: 16,
                  color: colors.textColorSecondary,
                ),
              ),
            ),
            if (isVideo)
              Positioned.fill(
                child: Center(
                  child: Icon(
                    Icons.play_circle_fill,
                    size: 16,
                    color: Colors.white.withValues(alpha: 0.8),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
