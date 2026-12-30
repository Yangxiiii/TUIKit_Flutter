import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart' show mergeSort;

/// 补齐本机首屏和归档续页，并保留撤回与删除事实，防止迟到窗口恢复旧正文。
class LocalMessageWindow {
  /// 仅保留 SDK 尚未接管的本机与归档候选，游标和退出位置由列表持有。
  final Map<String, MessageInfo> _pending = {};

  /// 仅在首屏交接期间保留同一批本机消息的身份，不能用单聊序号推断连续性。
  final Set<String> _entryIds = {};

  /// 本地读取期间可能已收到删除事件，迟到的本地结果不能重新插入这些消息。
  final Set<String> _deleted = {};

  /// 已撤回的消息及群聊操作人。旧回调只提供消息 ID，空值仍代表已撤回。
  final _revoked = <String, ({UserProfile revoker, String? reason})?>{};

  /// 即使源消息不在当前页，已收到的撤回事实仍用于隐藏 Web 引用摘要。
  bool isRevoked(String id) => _revoked.containsKey(id);

  /// 预览可直接读取候选资源地址，SDK 接管后应恢复使用它的媒体窗口。
  bool isPending(String id) => _pending.containsKey(id);

  /// 存在未由 SDK 接管的消息时，列表为这些气泡准备相邻媒体快照。
  bool get hasPendingMessages => _pending.isNotEmpty;

  /// 安装本地首屏或归档续页；已确认的删除、撤回和修改优先于迟到候选。
  void seed(List<MessageInfo> messages, {bool isDirectEntry = false}) {
    reconcileRevocations(messages);
    for (final message in messages) {
      if (!_deleted.contains(message.msgID)) {
        _pending.putIfAbsent(message.msgID, () => message);
        if (isDirectEntry) _entryIds.add(message.msgID);
      }
    }
  }

  /// 两侧来自不同窗口时，只有同批本机首屏已覆盖相邻两条才允许跨来源合并。
  bool hasHistoryGap(String olderId, String newerId) =>
      isPending(olderId) != isPending(newerId) &&
      !(_entryIds.contains(olderId) && _entryIds.contains(newerId));

  /// SDK 结果优先并按 ID 去重，同秒消息保留来源顺序。
  List<MessageInfo> merge(Iterable<MessageInfo> newestFirst) {
    final latest = newestFirst.toList();
    reconcileRevocations(latest);
    final byId = <String, MessageInfo>{};
    for (final message in latest) {
      _pending.remove(message.msgID);
      if (!_deleted.contains(message.msgID)) {
        byId.putIfAbsent(message.msgID, () => message);
      }
    }
    if (_pending.isEmpty) _entryIds.clear();
    byId.addAll(_pending);
    // 同一秒内的对端消息仍须留在原位，作为下一段连续发送的分界。
    final ordered = byId.values.toList();
    mergeSort(ordered,
        compare: (a, b) => (b.timestamp ?? 0).compareTo(a.timestamp ?? 0));
    return ordered;
  }

  /// 显式删除作为墓碑，避免云端或本地迟到结果使旧消息复活。
  void delete(Iterable<String> ids) {
    _deleted.addAll(ids);
    for (final id in ids) {
      _pending.remove(id);
    }
  }

  /// 本地候选尚未进入 SDK 窗口时，也必须响应撤回或正文修改。
  void update(MessageInfo message) {
    reconcileRevocations([message]);
    if (!_deleted.contains(message.msgID)) _pending[message.msgID] = message;
  }

  /// 本机成功状态、远端事件及离开前快照均可确认撤回，后续普通状态不能降级它。
  void reconcileRevocations(List<MessageInfo> messages) {
    // 先收集整批事实，避免同ID的旧副本排在撤回结果前面时恢复正文。
    for (final message in messages) {
      if (message.status != MessageStatus.revoked) continue;
      final revoker = message.conversationType == ConversationType.group
          ? message.revokerInfo
          : null;
      // 旧 SDK 快照可能回填原发送人。仅允许实际代撤人纠正这个回退值，不能反向覆盖。
      final known = _revoked[message.msgID];
      final replacesSender = known?.revoker.userID == message.from.userID &&
          revoker != null &&
          revoker.userID != message.from.userID;
      if (known == null || replacesSender) {
        revoke(message.msgID, revoker: revoker, reason: message.revokeReason);
      }
    }
    for (final message in messages) {
      if (isRevoked(message.msgID)) _applyRevocation(message);
    }
  }

  /// 保留明确撤回事件，迟到的本地或云端普通状态不能覆盖它。
  void revoke(String id, {UserProfile? revoker, String? reason}) {
    if (id.isEmpty) return;
    // 新旧回调顺序不固定，后到的纯 ID 通知不得清空实际撤回人。
    if (revoker != null && revoker.userID.isNotEmpty) {
      _revoked[id] = (revoker: revoker, reason: reason);
    } else {
      _revoked.putIfAbsent(id, () => null);
    }
    final pending = _pending[id];
    if (pending != null) _applyRevocation(pending);
  }

  /// 保持删除优先级，仅为群聊补齐回调中的操作人，不改变原发送者与消息方向。
  void _applyRevocation(MessageInfo message) {
    if (message.status == MessageStatus.deleted) return;
    message.status = MessageStatus.revoked;
    final info = _revoked[message.msgID];
    if (info == null || message.conversationType != ConversationType.group) {
      return;
    }
    message.revokerInfo = info.revoker;
    message.revokeReason = info.reason;
  }

  /// 显式跳转到历史位置后，最新本地窗口不能混入新的定位结果。
  void clear() {
    _pending.clear();
    _entryIds.clear();
  }
}
