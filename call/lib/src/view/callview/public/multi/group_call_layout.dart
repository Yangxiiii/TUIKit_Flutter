import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';

/// 宫格和两排控件共用同一宽屏条件。短边排除横屏手机，实际宽度排除窄分屏和安全区。
bool useWideGroupCallLayout(BuildContext context, double availableWidth) {
  const breakpoint = 600.0;
  final window = MediaQuery.sizeOf(context);
  final area = Size(math.min(availableWidth, window.width), window.height);
  if (area.shortestSide >= breakpoint) return true;
  // 安卓近方形内屏有时先交付较窄的竖屏兼容窗口，实际空间足够时先铺开宫格。
  // 同时检查容器短边和比例，避免横屏手机或窄分屏误用宽屏布局。
  return defaultTargetPlatform == TargetPlatform.android &&
      area.shortestSide >= 520 &&
      area.shortestSide >= area.longestSide * 0.72;
}

/// 从原来的行数逐步减行，让矮宽的平板窗口也能容纳所有成员，避免画面过扁。
int wideGroupCallColumns(int count, Size area) {
  final maxRows = count <= 2 ? 1 : (count <= 6 ? 2 : 3);
  for (var rows = maxRows; rows > 1; rows--) {
    final columns = (count / rows).ceil();
    // 允许常见的双列和三列宫格适当变宽，超过比例上限才改用更少的行。
    if (area.width / columns <= area.height / rows * 2.25) return columns;
  }
  return count;
}
