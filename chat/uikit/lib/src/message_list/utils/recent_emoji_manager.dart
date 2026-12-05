import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:tuikit_atomic_x/base_component/utils/storage_util.dart';
import '../../emoji_picker/emoji_manager.dart';
import '../../emoji_picker/emoji_picker_model.dart';

/// 记录表情选择次数和近期顺序，供聊天输入和消息回应各自排序。
class RecentEmojiManager {
  /// 使用独立缓存键，弃用腾讯表情的近期排序。
  static const String _recentEmojiKey = 'zd_emoji_v1_recent_reactions';

  /// 按有效表情令牌记录累计次数，保留近期列表的存储格式。
  static const String _usageCountsKey = 'zd_emoji_v1_usage_counts';

  /// 串行读取、累加和写入，避免连续点击或不同入口同时更新时丢失次数。
  static Future<void>? _pendingUsageWrites;

  /// 最多保留二十项近期表情，避免缓存无限增长。
  static const int _maxRecentCount = 20;

  /// 消息操作栏的快捷区最多展示六项表情。
  static const int _quickEmojiCount = 6;

  /// 只返回仍在当前目录中的令牌，损坏或过期的存储项不会进入面板。
  static Future<List<String>> getRecentEmojiIds() async =>
      _currentEmojiIds(await StorageUtil.get(_recentEmojiKey));

  /// 旧列表只提供存在记录，同一令牌重复出现也只保留一项。
  static List<String> _currentEmojiIds(Object? result) {
    if (result is! List) return [];
    return result
        .whereType<String>()
        .where((id) => EmojiManager.getEmoji(id) != null)
        .toSet()
        .toList();
  }

  /// 为一次输入选择或新增回应计数，同时把表情移到近期列表首位。
  static Future<void> addRecentEmoji(String emojiId) async {
    if (EmojiManager.getEmoji(emojiId) == null) return;
    final previous = _pendingUsageWrites;
    final completion = Completer<void>();
    _pendingUsageWrites = completion.future;
    try {
      if (previous != null) await previous;
      await _recordUsage(emojiId);
    } finally {
      // 本次失败仍释放队列，后续使用会继续计数。
      if (identical(_pendingUsageWrites, completion.future)) {
        _pendingUsageWrites = null;
      }
      completion.complete();
    }
  }

  /// 一次使用只累加一次，近期列表继续供原有入口读取。
  static Future<void> _recordUsage(String emojiId) async {
    final recent = await getRecentEmojiIds();
    try {
      // 先用更新前的近期列表迁移，避免把本次首次使用当作历史再计一次。
      final counts = await _readUsageCounts(legacyRecent: recent);
      counts.update(emojiId, (count) => count + 1, ifAbsent: () => 1);
      final saved =
          await StorageUtil.set<String>(_usageCountsKey, jsonEncode(counts));
      if (!saved) throw StateError('保存表情使用次数失败');
    } on Object {
      // 次数写入失败不阻断回应入口依赖的近期排序。
      debugPrint('更新表情使用次数失败');
    }
    recent.remove(emojiId);
    recent.insert(0, emojiId);
    await StorageUtil.set<List<String>>(
        _recentEmojiKey, recent.take(_maxRecentCount).toList());
  }

  /// 读取累计次数；仅有旧近期记录时，每项以一次已知使用作为起点。
  static Future<Map<String, int>> _readUsageCounts({
    List<String>? legacyRecent,
  }) async {
    final counts = _parseUsageCounts(await StorageUtil.get(_usageCountsKey));
    if (counts != null) return counts;
    final recent = legacyRecent ?? await getRecentEmojiIds();
    return {for (final id in recent) id: 1};
  }

  /// 解析以表情令牌为键的次数，旧目录条目及无效次数不参与排名。
  static Map<String, int>? _parseUsageCounts(Object? stored) {
    if (stored is String) {
      try {
        // 次数以表情令牌为键，只保留当前目录中的有效正整数。
        final decoded = jsonDecode(stored);
        if (decoded is Map<String, dynamic>) {
          return {
            for (final emoji in EmojiManager.emojis)
              if (decoded[emoji.name] case final int count when count > 0)
                emoji.name: count,
          };
        }
      } on FormatException {
        // 损坏的次数记录按旧版已有记录恢复，面板仍可打开。
      }
    }
    return null;
  }

  /// 按累计使用次数降序读取常用项。同次数沿用目录顺序，读取本身不会写入记录。
  /// [limit] 为非负的最大展示数量。
  static Future<List<EmojiPickerModelItem>> getMostUsedEmojis(int limit) async {
    final pending = _pendingUsageWrites;
    if (pending != null) await pending;
    return _rankedEmojis(await _readUsageCounts(), limit);
  }

  /// 用已加载的本地记录生成首帧排名，避免重开面板时短暂恢复为目录顺序。
  static List<EmojiPickerModelItem> cachedMostUsedEmojis(int limit) {
    final counts = _parseUsageCounts(StorageUtil.getCached(_usageCountsKey));
    final recent = _currentEmojiIds(StorageUtil.getCached(_recentEmojiKey));
    return _rankedEmojis(counts ?? {for (final id in recent) id: 1}, limit);
  }

  /// 比较次数后再比较固定序号，同次数的表情始终得到确定的顺序。
  static List<EmojiPickerModelItem> _rankedEmojis(
      Map<String, int> counts, int limit) {
    final ranked = EmojiManager.emojis.indexed.toList()
      ..sort((left, right) {
        final (leftIndex, leftEmoji) = left;
        final (rightIndex, rightEmoji) = right;
        final byCount = (counts[rightEmoji.name] ?? 0)
            .compareTo(counts[leftEmoji.name] ?? 0);
        return byCount == 0 ? leftIndex.compareTo(rightIndex) : byCount;
      });
    return ranked.take(limit).map((entry) => entry.$2).toList();
  }

  /// 先展示当前目录的近期项，再按原始目录顺序补足六项。
  static Future<List<EmojiPickerModelItem>> getQuickEmojis(
      BuildContext context) async {
    final recent = await getRecentEmojiIds();
    final ids = {...recent, ...EmojiManager.emojis.map((emoji) => emoji.name)};
    return ids
        .take(_quickEmojiCount)
        .map((id) => EmojiManager.getEmoji(id)!)
        .toList();
  }

  /// 完整回应选择器与文字面板使用相同顺序。
  static List<EmojiPickerModelItem> getAllEmojis(BuildContext context) =>
      EmojiManager.emojis.toList();

  /// 仅返回当前目录资源，旧腾讯回应不解析成图片。
  static String? getEmojiPath(String reactionID) =>
      EmojiManager.getEmoji(reactionID)?.path;

  /// 回应标识与文字令牌使用同一精确查找入口。
  static EmojiPickerModelItem? getEmojiByReactionID(
          BuildContext context, String reactionID) =>
      EmojiManager.getEmoji(reactionID);
}
