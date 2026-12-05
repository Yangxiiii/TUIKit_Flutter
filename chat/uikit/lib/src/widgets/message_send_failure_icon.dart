import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';

/// 在聊天气泡和会话摘要中显示同一红底叹号。
final class MessageSendFailureIcon extends StatelessWidget {
  const MessageSendFailureIcon({super.key, this.size = 18});

  /// 图标槽的逻辑像素尺寸，圆底四周各留一像素。
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final diameter = size - 2;
    return SizedBox.square(
      dimension: size,
      child: Center(
        child: Container(
          width: diameter,
          height: diameter,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: colors.textColorError,
            shape: BoxShape.circle,
          ),
          // 只保留字体库叹号的中心笔画，圆底随主题错误色变化。
          child: ClipRect(
            child: Align(
              widthFactor: .42,
              heightFactor: .56,
              child: Icon(
                AppIcons.noticeLine,
                size: diameter,
                color: colors.textColorButton,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
