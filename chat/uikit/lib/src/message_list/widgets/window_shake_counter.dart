import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'message_types/system_message_widget.dart';

/// 仅向合并行传递次数，不把展示状态写入 SDK 消息或持久化快照。
final class WindowShakeCounter extends InheritedWidget {
  const WindowShakeCounter({
    required this.counter,
    required this.animate,
    required super.child,
    super.key,
  });

  /// 当前分组的次数和末条正式消息标识，用于连续收发时重启动画。
  final ({int count, String latestId}) counter;

  /// 仅实时增长的首帧允许启动动画，历史加载和离线窗口保持静止。
  final bool animate;

  /// 作为系统行尾部的行内组件，只有次数缩放，姓名和文案保持原字号。
  static Widget? suffix(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<WindowShakeCounter>();
    if (scope == null) return null;
    final text = Text(' x${scope.counter.count}',
        style: chatSystemMessageTextStyle(context).copyWith(height: 16 / 12));
    if (MediaQuery.disableAnimationsOf(context)) return text;
    // 同一末条的普通重建保持动画进度，连续到达的新 ID 从头播放。
    return TweenAnimationBuilder<double>(
      key: ValueKey(scope.counter.latestId),
      tween: Tween(begin: scope.animate ? 0.0 : 1.0, end: 1.0),
      duration: const Duration(milliseconds: 300),
      builder: (_, value, child) => Transform.scale(
        scale: 1 + 0.25 * math.sin(math.pi * value),
        child: child,
      ),
      child: text,
    );
  }

  @override
  bool updateShouldNotify(WindowShakeCounter oldWidget) =>
      counter != oldWidget.counter || animate != oldWidget.animate;
}
