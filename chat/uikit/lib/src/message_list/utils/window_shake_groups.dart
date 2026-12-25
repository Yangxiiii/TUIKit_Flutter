import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart' show DateUtils;

import 'conversation_notice.dart';

/// 按单聊的完整窗口计算展示行，历史、分页游标和搜索仍使用所有原始消息。
final class WindowShakeGroups {
  WindowShakeGroups._();

  /// 组内其余消息的原始索引指向最早一条，列表按新到旧排列。
  final _anchors = <int, int>{};

  /// 首屏估算只扣除折入其他行的成员，搜索与分页仍保留全部原始索引。
  int get hiddenCount => _anchors.length;

  /// 仅多次抖动需要展示计数，记录最新成员以区分实时增长和历史重排。
  final _counts = <int, ({int count, String latestId})>{};

  /// 定位命中组内任意消息时返回首条，普通消息和未命中索引保持原值。
  int anchor(int index) => _anchors[index] ?? index;

  /// 单次不显示次数，合并行只在首条原位绘制。
  ({int count, String latestId})? counter(int index) => _counts[index];

  /// 输入为已按会话去重的可见消息；补页、窗口替换和分隔线变化后从最早一条重算。
  static WindowShakeGroups build(
    List<MessageInfo> messages, {
    required int unreadDivider,
    bool Function(String olderId, String newerId)? hasHistoryGap,
  }) {
    final result = WindowShakeGroups._();
    int? first;
    (String?, String?) ids = (null, null);
    for (var i = messages.length - 1; i >= 0; i--) {
      final message = messages[i];
      final notice = ConversationNotice.fromMessage(message);
      final time = message.timestamp;
      // 隔断只发生在实际展示的消息之间，未投递的抖动已在窗口去重之前排除。
      if (notice?.isWindowShake != true ||
          message.status != MessageStatus.sendSuccess ||
          message.msgID.isEmpty ||
          time == null ||
          time <= 0) {
        first = null;
        continue;
      }
      final current = notice!.windowShakeIds;
      final start = first == null ? null : messages[first];
      // 首条决定时间范围，缺口只检查相邻两条。新消息可以接在已交接的组尾。
      if (start == null ||
          i == unreadDivider ||
          start.from.userID != message.from.userID ||
          start.to != message.to ||
          start.isSentBySelf != message.isSentBySelf ||
          (ids.$1 != null && current.$1 != null && ids.$1 != current.$1) ||
          (ids.$2 != null && current.$2 != null && ids.$2 != current.$2) ||
          hasHistoryGap?.call(messages[i + 1].msgID, message.msgID) == true ||
          !_withinWindow(start.timestamp!, time)) {
        first = i;
        ids = current;
        continue;
      }

      // 旧记录缺失的一侧可由同方向的新记录补足，不能掩盖后续明确的身份变化。
      ids = (ids.$1 ?? current.$1, ids.$2 ?? current.$2);
      result._anchors[i] = first!;
      result._counts[first] = (
        count: (result._counts[first]?.count ?? 1) + 1,
        latestId: message.msgID,
      );
    }
    return result;
  }

  /// 使用首条的服务器秒数，恰好十秒或跨本地自然日都重新起算。
  static bool _withinWindow(int first, int current) =>
      current >= first &&
      current - first < 10 &&
      DateUtils.isSameDay(DateTime.fromMillisecondsSinceEpoch(first * 1000),
          DateTime.fromMillisecondsSinceEpoch(current * 1000));
}
