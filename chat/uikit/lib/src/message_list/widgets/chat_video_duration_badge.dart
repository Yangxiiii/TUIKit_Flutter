import 'package:app_ui/app_ui.dart' show AppColorBuildContext, AppIcons;
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    show SemanticColorScheme;

/// 在视频封面上叠加编辑器和聊天共用的时长角标，点击和长按仍由外层处理。
final class ChatVideoDurationBadge extends StatelessWidget {
  const ChatVideoDurationBadge(
      {super.key, required this.seconds, this.onLeft = false});

  /// 视频总秒数。缺少时长时保留未知标记，显式的零秒仍可显示。
  final int? seconds;

  /// 独立正文的历史视频沿用左下角，聊天和编辑器使用右下角。
  final bool onLeft;

  /// 角标高度，气泡内的可选发送时间需为它留出空间。
  static const double height = 18;

  @override
  Widget build(BuildContext context) {
    final foreground = context.appColors.onScrim;
    final total = seconds;
    // 与编辑器一致，超过一小时继续累计分钟，秒数始终补足两位。
    final duration = total == null || total < 0
        ? '--:--'
        : '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
    return Positioned(
      left: onLeft ? 6 : 4,
      right: 4,
      bottom: 4,
      child: IgnorePointer(
        child: Align(
          alignment: onLeft ? Alignment.bottomLeft : Alignment.bottomRight,
          child: Container(
            height: height,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              color: SemanticColorScheme.of(context).textColorSecondary,
              borderRadius: BorderRadius.circular(4),
            ),
            // 在窄竖屏视频或大字号下整体缩放图标和时长，避免文字换行或溢出封面。
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(AppIcons.cameraOn, size: 16, color: foreground),
                const SizedBox(width: 2),
                Text(duration,
                    style:
                        TextStyle(fontSize: 10, height: 1, color: foreground)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
