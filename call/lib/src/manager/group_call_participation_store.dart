import 'package:app_core/app_core.dart' show maxCallDurationSeconds;
import 'package:shared_preferences/shared_preferences.dart';

/// 按腾讯应用和账号保存本机实际接通过的群场次。群属性仍负责确认是否可重入。
final class GroupCallParticipationStore {
  GroupCallParticipationStore(
    this.sdkAppId,
    this.accountId, {
    DateTime Function()? now,
    Future<SharedPreferences> Function() preferences =
        SharedPreferences.getInstance,
  }) : _key = 'oa.groupCall.participation.v1.$sdkAppId.$accountId',
       _preferences = preferences,
       _now = now ?? DateTime.now;

  /// 不同腾讯应用即使复用相同账号和场次号也不能共享记录。
  final int sdkAppId;

  /// 仅接收本次登录账号的接通事件，不能用群成员名单推断本人参会。
  final String accountId;

  /// 版本、应用和账号共同隔离本机记录，群和场次标识按原值保存。
  final String _key;

  /// 复用宿主的本地存储，获取失败时允许后续接通重新尝试。
  final Future<SharedPreferences> Function() _preferences;

  /// 读取和写入共用同一时钟，超过通话时长上限的记录只能用于历史文案。
  final DateTime Function() _now;

  /// 与本机参会状态共用容量上限，避免历史场次无限累积。
  static const limit = 64;

  /// 每条记录依次保存接通毫秒数、群和场次，使用独立列表元素保留标识内的分隔符。
  static const _width = 3;

  /// 历史和重入共用原来的最近 64 场。结构破损时放弃本批，避免错配场次。
  List<String> _validRows(SharedPreferences prefs, int now) {
    final rows = prefs.get(_key);
    if (rows is! List || rows.length % _width != 0) return [];
    final valid = <String>[];
    final first = rows.length > limit * _width
        ? rows.length - limit * _width
        : 0;
    // 两种用途都拒绝未来时间、空标识和破损记录。
    for (var i = first; i < rows.length; i += _width) {
      final time = rows[i];
      final group = rows[i + 1];
      final call = rows[i + 2];
      final started = time is String ? int.tryParse(time) : null;
      if (started == null ||
          started <= 0 ||
          started > now ||
          group is! String ||
          group.isEmpty ||
          group.trim() != group ||
          call is! String ||
          call.isEmpty ||
          call.trim() != call) {
        continue;
      }
      valid.addAll([time, group, call]);
    }
    return valid;
  }

  /// 仅返回重入时限内的参会记录，不恢复振铃、在席状态或通话权限。
  Future<Map<String, String>> read() async => (await readSnapshot()).recent;

  /// 一次读取按同一时刻区分重入记录和仅用于修正历史文案的记录。
  Future<({Map<String, String> recent, Map<String, String> history})>
  readSnapshot() async {
    final prefs = await _preferences();
    final now = _now().millisecondsSinceEpoch;
    final rows = _validRows(prefs, now);
    final recent = <String, String>{};
    final history = <String, String>{};
    // 到达一小时边界后不能再把历史接听事实交给群横幅。
    for (var i = 0; i < rows.length; i += _width) {
      final age = now - int.parse(rows[i]);
      final target = age < maxCallDurationSeconds * 1000 ? recent : history;
      target[rows[i + 2]] = rows[i + 1];
    }
    return (recent: recent, history: history);
  }

  /// 同场重入替换旧时间，接通即写入，无需等待离场回调或个人结果消息。
  Future<void> record(String groupId, String callId) async {
    final joinedAtMs = _now().millisecondsSinceEpoch;
    final prefs = await _preferences();
    final rows = _validRows(prefs, joinedAtMs);
    // 同一场次只保留最后一次接通，优先淘汰最早的记录。
    for (var i = rows.length - _width; i >= 0; i -= _width) {
      if (rows[i + 2] == callId) rows.removeRange(i, i + _width);
    }
    if (rows.length >= limit * _width) rows.removeRange(0, _width);
    rows.addAll([joinedAtMs.toString(), groupId, callId]);
    if (!await prefs.setStringList(_key, rows)) {
      throw StateError('群参会记录保存失败');
    }
  }

  /// 明确登出时仅清理当前应用和账号，正常离场仍保留原场次。
  Future<void> remove() async {
    final prefs = await _preferences();
    if (prefs.containsKey(_key) && !await prefs.remove(_key)) {
      throw StateError('群参会记录清理失败');
    }
  }
}
