import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';

/// 原主叫观察到的中途参会变化。endedAt 为空时成员仍在通话，elapsed 只累计已经结束的区间。
typedef GroupCallAttendanceReport = ({
  String callId,
  String groupId,
  String callerId,
  String attendeeId,
  CallMediaType mediaType,
  Duration elapsed,
  DateTime? endedAt,
  bool interrupted,
  int revision,
});

/// 交给宿主维护当前场次和参会成员对应的同一条历史消息。
typedef GroupCallAttendanceHandler =
    Future<void> Function(GroupCallAttendanceReport report);

/// 由原主叫按 SDK 实际在场状态计时，重复快照不产生新的记录版本。
final class GroupCallAttendanceTracker {
  GroupCallAttendanceTracker({
    DateTime Function()? now,
    required void Function(Object, StackTrace) onError,
  }) : _now = now ?? DateTime.now,
       _onError = onError;

  final DateTime Function() _now;
  final void Function(Object, StackTrace) _onError;

  /// 仅跟踪本机作为原主叫的有效群通话，切换场次后释放旧计时。
  ({String callId, String groupId, String callerId, CallMediaType mediaType})?
  _call;

  /// 场次首次观察时冻结初始邀请名单，初始邀请仍沿用原来的记录协议。
  Set<String> _invitees = {};

  /// 同场保留已离开的成员，重入仍累加原记录。
  final _members = <String, _MemberAttendance>{};

  /// 宿主登录会话内的历史写入入口，退出时移除并清理当前计时。
  GroupCallAttendanceHandler? _handler;

  /// 注册宿主写入回调，解绑时不替旧账号发送待处理结果。
  void setHandler(GroupCallAttendanceHandler? handler) {
    _handler = handler;
    clear();
  }

  /// 收到同场 SDK 在席数据时开启或结算参与区间，初始邀请成员由原流程处理。
  void observe({
    required String callId,
    required String groupId,
    required String callerId,
    required CallMediaType mediaType,
    required Iterable<String> inviteeIds,
    required Iterable<String> joinedIds,
    DateTime? observedAt,
  }) {
    if (_handler == null ||
        callId.isEmpty ||
        groupId.isEmpty ||
        callerId.isEmpty) {
      return;
    }
    // 新场次会收尾上一场已观察到的时间，初始受邀范围固定在本场第一次有效快照。
    if (_call?.callId != callId) {
      if (_call case final previous?) finish(previous.callId, observedAt: observedAt);
      _call = (
        callId: callId,
        groupId: groupId,
        callerId: callerId,
        mediaType: mediaType,
      );
      _invitees = {callerId, ...inviteeIds};
    }
    if (_call?.callerId != callerId || _call?.groupId != groupId) return;
    // 跨原生通道时使用 SDK 采样时刻，避免后台排队期间的时长算在成员身上。
    final now = observedAt ?? _now();
    final joined = joinedIds
        .where((id) => id.isNotEmpty && !_invitees.contains(id))
        .toSet();
    // 成员重新出现时继续旧计时项，只在实际进入或离开时生成版本。
    for (final id in joined) {
      final member = _members.putIfAbsent(id, _MemberAttendance.new);
      if (member.joinedAt != null) continue;
      member.joinedAt = now;
      _report(id, member);
    }
    for (final entry in _members.entries) {
      if (!joined.contains(entry.key)) _leave(entry.key, entry.value, now);
    }
  }

  /// 原主叫离场时结算仍在场成员的可观察时长，换场且缺少结束原因时保留中断。
  void finish(
    String callId, {
    CallEndReason reason = CallEndReason.unknown,
    DateTime? observedAt,
  }) {
    if (_call?.callId != callId) return;
    final now = observedAt ?? _now();
    // 挂断人只表示谁触发了结束，其他已接通的中途成员也应正常结算。
    final interrupted = reason != CallEndReason.hangup;
    for (final entry in _members.entries) {
      _leave(entry.key, entry.value, now, interrupted: interrupted);
    }
    clear();
  }

  /// 作废当前计时上下文，退出登录时不写旧场次。
  void clear() {
    _call = null;
    _invitees = {};
    _members.clear();
  }

  /// 每次离席只结算一次，保护计时免受系统时钟回拨影响。
  void _leave(
    String id,
    _MemberAttendance member,
    DateTime now, {
    bool interrupted = false,
  }) {
    final start = member.joinedAt;
    if (start == null) return;
    if (now.isAfter(start)) member.elapsed += now.difference(start);
    member.joinedAt = null;
    _report(id, member, endedAt: now, interrupted: interrupted);
  }

  /// 快照生成时固定版本和累计值，后台写入失败不影响原生通话。
  void _report(
    String id,
    _MemberAttendance member, {
    DateTime? endedAt,
    bool interrupted = false,
  }) {
    final call = _call!;
    final report = (
      callId: call.callId,
      groupId: call.groupId,
      callerId: call.callerId,
      attendeeId: id,
      mediaType: call.mediaType,
      elapsed: member.elapsed,
      endedAt: endedAt,
      interrupted: interrupted,
      revision: ++member.revision,
    );
    unawaited(Future.sync(() => _handler!(report)).catchError(_onError));
  }
}

/// 保留同一成员在本场的多个实际参与区间。
final class _MemberAttendance {
  /// 当前区间的起点，离开后为空。
  DateTime? joinedAt;

  /// 已结算区间累计值，精度在生成记录时才转换为秒。
  Duration elapsed = Duration.zero;

  /// 首次接通从 1 开始，离开或重入各推进一次。
  int revision = 0;
}
