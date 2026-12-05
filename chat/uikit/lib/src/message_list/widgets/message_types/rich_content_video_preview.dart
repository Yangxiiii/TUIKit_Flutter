import 'package:app_ui/app_ui.dart' show AppIcons, AppColorBuildContext;
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    show SemanticColorScheme;
import '../chat_media_placeholder.dart';

/// 共用视频封面；编辑态展示时长角标，消息气泡保留中央播放入口。
final class RichContentVideoPreview extends StatelessWidget {
  /// 发送方提供的封面或草稿的本地相册封面，始终优先加载。
  final ImageProvider? image;

  /// 消息无可用封面时才解析视频首帧，编辑态只展示相册封面。
  final ImageProvider? fallbackImage;

  /// 视频封面首帧就绪之前使用的宿主占位图。
  final ImageProvider? loadingPlaceholder;

  /// 已按当前正文宽度和封面比例限制的展示尺寸。
  final Size size;

  /// 消息气泡使用的原色播放图标，不随主题染色；编辑态忽略此项。
  final ImageProvider? playIcon;

  /// 编辑态使用 4px 圆角及右下角时长，不创建播放交互。
  final bool isEditing;

  /// 独立正文使用左下角时长和视频标记，封面点击由正文接管。
  final bool showInlineDuration;

  /// 视频时长，单位为毫秒；旧草稿缺少时以未知时长展示。
  final int? durationMs;

  const RichContentVideoPreview(
      {super.key,
      required this.image,
      this.fallbackImage,
      this.loadingPlaceholder,
      required this.size,
      this.playIcon,
      this.isEditing = false,
      this.showInlineDuration = false,
      this.durationMs});

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    return IgnorePointer(
      child: SizedBox.fromSize(
        size: size,
        child: ClipRRect(
          borderRadius:
              BorderRadius.circular(isEditing || showInlineDuration ? 4 : 8),
          child: Stack(fit: StackFit.expand, children: [
            // 编辑尺寸已按原比例计算，完整显示封面；消息气泡沿用原展示方式。
            ColoredBox(color: colors.bgColorInput),
            _buildCover(colors),
            // 覆盖在占位和首帧图上，封面加载状态不会改变播放入口的位置。
            if (isEditing || showInlineDuration)
              _buildDurationBadge(context, colors)
            else
              Center(
                  child: playIcon == null
                      ? Icon(AppIcons.videoPlay,
                          size: 40, color: colors.textColorAntiPrimary)
                      : Image(
                          image: playIcon!,
                          width: 40,
                          height: 40,
                          fit: BoxFit.contain,
                          excludeFromSemantics: true)),
          ]),
        ),
      ),
    );
  }

  /// 优先加载消息封面，失败后才取帧；取帧失败仍保留视频占位和播放入口。
  Widget _buildCover(SemanticColorScheme colors) {
    final placeholder = ChatMediaPlaceholder(image: loadingPlaceholder);
    Widget render(ImageProvider provider, BoxFit fit,
            ImageErrorWidgetBuilder onError) =>
        Image(
          image: provider,
          fit: fit,
          frameBuilder: (_, child, frame, synchronous) =>
              synchronous || frame != null ? child : placeholder,
          errorBuilder: onError,
        );

    final fallback = fallbackImage;
    // 历史视频可能没有宽高，保留完整画面，避免按默认横屏盒子裁切竖屏首帧。
    Widget renderFallback() => fallback == null
        ? placeholder
        : render(fallback, BoxFit.contain, (_, __, ___) => placeholder);

    final cover = image;
    if (cover == null) return renderFallback();
    return render(cover, isEditing ? BoxFit.contain : BoxFit.cover,
        (_, __, ___) {
      // 编辑器等未接入取帧的入口保留其已有的封面错误提示。
      return fallback == null
          ? Icon(Icons.broken_image_outlined, color: colors.textColorTertiary)
          : renderFallback();
    });
  }

  /// 编辑器的时长放在右下角，独立正文按公告设计放在左下角。
  Widget _buildDurationBadge(BuildContext context, SemanticColorScheme colors) {
    // 使用深色遮罩上的白色前景，避免浅色主题的反色正文把角标染成黑色。
    final foreground = context.appColors.onScrim;
    final seconds = durationMs == null ? null : durationMs! ~/ 1000;
    final duration = seconds == null
        ? '--:--'
        : '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Positioned(
      left: showInlineDuration ? 6 : null,
      right: showInlineDuration ? null : 4,
      bottom: 4,
      child: Container(
        height: 18,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: colors.textColorSecondary,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(AppIcons.cameraOn, size: 16, color: foreground),
          const SizedBox(width: 2),
          Text(duration,
              style: TextStyle(fontSize: 10, height: 1, color: foreground)),
        ]),
      ),
    );
  }
}
