import 'dart:developer';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;

/// 在 Profile 采样中记录聊天进场的关键阶段，只输出阶段名和单调时钟。
abstract final class ChatEntryTrace {
  /// 采样构建显式开启，常规构建不记录进场事件。
  static const enabled = bool.fromEnvironment('TIM_ENTRY_TRACE');

  /// 用同一个单调时钟串联宿主、消息列表和缓存阶段。
  static void mark(String phase) {
    if (!enabled) return;
    final timestamp = Timeline.now;
    Timeline.instantSync(phase);
    debugPrintSynchronously('TIM_ENTRY $timestamp $phase');
  }
}
