import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import '../../../emoji_picker/emoji_manager.dart';

/// 群聊、群设置和公告列表共用的公告预览，行数和文字样式由各入口决定。
final class GroupAnnouncementSummary extends StatelessWidget {
  const GroupAnnouncementSummary(
    this.text, {
    super.key,
    required this.maxLines,
    required this.style,
  });

  /// 已提取可见内容、尚未替换表情编码的摘要。
  final String text;

  /// 当前入口允许的最大行数，超出时显示省略号。
  final int maxLines;

  /// 表情边长跟随摘要字号，沿用公告正文的行内排版。
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    // 服务端可能在表情编码中间截断。只省略与已注册编码匹配的残片，不猜测原图。
    var visible = text;
    final start = text.lastIndexOf('[ZD');
    if (start >= 0 && !text.endsWith(']')) {
      final suffix = text.substring(start);
      if (EmojiManager.emojis.any((emoji) => emoji.name.startsWith(suffix))) {
        visible = '${text.substring(0, start)}…';
      }
    }
    return Text.rich(
      TextSpan(
        children:
            EmojiManager.buildInlineSpans(visible, size: style.fontSize ?? 14),
      ),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}

/// 在群聊公告摘要中显示已注册的表情图片，整卡沿用宿主的公告详情入口。
final class GroupAnnouncementMessageCard extends StatelessWidget {
  const GroupAnnouncementMessageCard({
    super.key,
    required this.summary,
    required this.maxWidth,
    required this.onOpen,
    this.reactionFooter,
  });

  /// 保留原表情编码的两行摘要，完整正文由详情接口读取。
  final String summary;

  /// 外层消息行提供的可用宽度，单位为逻辑像素。
  final double maxWidth;

  /// 详情由当前群宿主打开，历史预览可只展示卡片。
  final VoidCallback? onOpen;

  /// 有回应时在公告摘要下方共用同一张卡片边框。
  final Widget? reactionFooter;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final shape = RoundedRectangleBorder(
      side: BorderSide(color: colors.outline),
      borderRadius: BorderRadius.circular(8),
    );
    final footer = reactionFooter;
    final body = InkWell(
      onTap: onOpen,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: footer == null ? 12 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 标题和喇叭同属卡片导航，分隔线以下只显示公告摘要。
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child:
                        Icon(AppIcons.voiceOn, size: 16, color: colors.warning),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      '群公告',
                      style: TextStyle(color: colors.textPrimary, fontSize: 14),
                    ),
                  ),
                ],
              ),
            ),
            ColoredBox(color: colors.outline, child: const SizedBox(height: 1)),
            Padding(
              padding:
                  EdgeInsets.only(top: 12, bottom: footer == null ? 12 : 0),
              child: GroupAnnouncementSummary(
                summary,
                maxLines: 2,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  height: 20 / 14,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Material(
      color: colors.surface,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: maxWidth.clamp(0.0, 262.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          // 正文的详情点击与回应区的独立操作共用卡片边框。
          children: [
            // 单独识别并消耗长按，避免松手时触发详情，也不向读屏提供长按动作。
            GestureDetector(
              excludeFromSemantics: true,
              onLongPress: onOpen == null ? null : () {},
              child: body,
            ),
            if (footer != null) footer,
          ],
        ),
      ),
    );
  }
}
