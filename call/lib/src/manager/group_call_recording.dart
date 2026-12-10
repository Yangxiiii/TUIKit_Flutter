import 'dart:math';

import 'package:flutter/foundation.dart';

/// 保存云端录制偏移，开始传入当前 SDK 的字符串房间号，结束传入同一片段 ID。
typedef GroupCallRecordingHandler =
    Future<String> Function(
      String callId,
      int seconds,
      String? recordId,
      String? roomId,
    );

/// 管理录制预约和云端片段，并保留同一登录会话内重入所需的原发起人身份。
class GroupCallRecording extends ChangeNotifier {
  GroupCallRecording({DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// 以 UTC 当前时间换算相对整场通话起点的视频偏移秒数。
  final DateTime Function() _now;

  /// 与宿主登录会话绑定，清除后不再发出旧请求。
  GroupCallRecordingHandler? _handler;

  /// 每场只保留当前正在提交或尚未结束的片段，旧场次可独立异步收尾。
  final _segments = <String, _RecordingSegment>{};

  /// 按真实 SDK 通话 ID 保留最近 64 场本机发起的多人通话，换号时清空。
  final _initiatedCalls = <String, ({String account, int? connectedAtMs})>{};

  /// 当前呼叫的录制预约，可用接通前已知的本地标识保存。
  String? _scheduledCallKey;

  /// 当前登录会话是否已注册云端录制接口，发起人资格由当前场次校验。
  bool get available => _handler != null;

  /// 服务器返回片段 ID 后才进入录制中状态。
  bool isRecording(String callId) => _segments[callId]?.recordId != null;

  /// 接口请求未完成时，入口显示等待状态。
  bool isPending(String callId) => _segments[callId]?.pending == true;

  /// 等待对端接通时固定显示零秒，并允许取消本场预约。
  bool isScheduled(String callId, {String? reservationKey}) =>
      _scheduledCallKey == (reservationKey ?? callId);

  /// 仅记住 SDK 确认由本账号发起的多人场次，首次接通时间用于后续片段偏移。
  void rememberInitiator(
    String callId,
    String account,
    String sdkInviterId, {
    int? connectedAtMs,
  }) {
    if (!available ||
        callId.isEmpty ||
        account.isEmpty ||
        account != sdkInviterId) {
      return;
    }
    final known = _initiatedCalls[callId];
    if (known != null &&
        (known.account != account || known.connectedAtMs != null)) {
      return;
    }
    // 主动加入可刷新 SDK 时间，已记录的首次接通时间只补齐一次。
    if (known == null && _initiatedCalls.length >= 64) {
      _initiatedCalls.remove(_initiatedCalls.keys.first);
    }
    _initiatedCalls[callId] = (
      account: account,
      connectedAtMs: connectedAtMs != null && connectedAtMs > 0
          ? connectedAtMs
          : null,
    );
  }

  /// 已知同场发起人优先于重入快照，省略 SDK 身份时只核对已保存的记录。
  bool isInitiator(String callId, String account, [String sdkInviterId = '']) =>
      account.isNotEmpty &&
      account == (_initiatedCalls[callId]?.account ?? sdkInviterId);

  /// 返回本账号这场通话的首次接通时间，供重入后的新片段计算偏移。
  int? firstConnectedAtMs(String callId, String account) {
    final known = _initiatedCalls[callId];
    return known?.account == account ? known?.connectedAtMs : null;
  }

  /// 注册当前账号的保存入口，切换账号时释放旧片段和发起人记录。
  void setHandler(GroupCallRecordingHandler? handler) {
    if (identical(_handler, handler)) return;
    _handler = handler;
    _segments.clear();
    _initiatedCalls.clear();
    _scheduledCallKey = null;
    notifyListeners();
  }

  /// 等待时可用本地标识预约，实际提交新片段需要 SDK 通话 ID 和房间号。
  bool canToggle(
    String callId,
    String roomId,
    int? connectedAtMs, {
    String? reservationKey,
  }) {
    final segment = _segments[callId];
    return available &&
        segment?.pending != true &&
        segment?.endSecond == null &&
        (isScheduled(callId, reservationKey: reservationKey) ||
            segment?.recordId != null ||
            ((connectedAtMs ?? 0) <= 0
                ? (reservationKey ?? callId).isNotEmpty
                : callId.isNotEmpty && roomId.isNotEmpty));
  }

  /// 接通前切换本场预约；接通后保存发起方的片段，结束成功时返回 true。
  Future<bool> toggle({
    required String callId,
    required String roomId,
    required int? connectedAtMs,
    String? reservationKey,
  }) async {
    if (!canToggle(
      callId,
      roomId,
      connectedAtMs,
      reservationKey: reservationKey,
    )) {
      return false;
    }
    // 本地标识只跟踪等待状态，首名远端成员加入后才用 SDK 标识提交录制。
    final key = reservationKey ?? callId;
    if (isScheduled(callId, reservationKey: reservationKey)) {
      _cancelScheduled(key);
      return false;
    }
    if (_segments[callId] == null && (connectedAtMs ?? 0) <= 0) {
      _scheduledCallKey = key;
      notifyListeners();
      return false;
    }
    return _save(callId, roomId, connectedAtMs);
  }

  /// 首次接通并取得房间后消耗预约，从整场通话的零秒开始保存。
  Future<void> startScheduled({
    required String callId,
    required String roomId,
    required int connectedAtMs,
    String? reservationKey,
  }) async {
    if (callId.isEmpty ||
        roomId.isEmpty ||
        connectedAtMs <= 0 ||
        !isScheduled(callId, reservationKey: reservationKey)) {
      return;
    }
    // 提交前消耗预约，防止成员状态和接通事件重复触发录制。
    _scheduledCallKey = null;
    await _save(callId, roomId, connectedAtMs, startAtConnection: true);
  }

  /// 仅清理原场次的本地预约，防止迟到结束事件误取消新呼叫。
  void _cancelScheduled(String key) {
    if (_scheduledCallKey != key) return;
    _scheduledCallKey = null;
    notifyListeners();
  }

  /// 统一保存开始和结束请求；调用前已经校验场次，未接通的预约不会进入这里。
  Future<bool> _save(
    String callId,
    String roomId,
    int? connectedAtMs, {
    bool startAtConnection = false,
  }) async {
    final handler = _handler!;
    final segment = _segments.putIfAbsent(
      callId,
      () => _RecordingSegment(connectedAtMs!),
    );
    final recordId = segment.recordId;
    final seconds = startAtConnection ? 0 : _offset(segment);
    // 在通知界面前锁定场次，开始和结束请求都不能并发提交。
    segment.pending = true;
    notifyListeners();
    try {
      final id = await handler(
        callId,
        seconds,
        recordId,
        recordId == null ? roomId : null,
      );
      if (!_isCurrent(callId, segment)) return false;
      // 服务端确认开始后保留片段 ID，确认结束后才释放片段。
      if (recordId == null) {
        segment.recordId = id;
        segment.startSecond = seconds;
      } else {
        _segments.remove(callId);
      }
    } finally {
      // 挂断可能发生在开始回包前，拿到 ID 后仍用真实结束时刻收尾。
      segment.pending = false;
      if (_isCurrent(callId, segment)) {
        if (segment.recordId == null) {
          _segments.remove(callId);
        } else if (segment.endSecond != null) {
          await _finish(callId, segment);
        }
      }
      if (identical(_handler, handler)) notifyListeners();
    }
    return recordId != null && identical(_handler, handler);
  }

  /// 主叫发出挂断时锁定录制结束秒数，确认离场后再撤销未启动的预约。
  Future<void> end(
    String callId, {
    String? reservationKey,
    bool callEnded = true,
  }) async {
    if (callEnded) _cancelScheduled(reservationKey ?? callId);
    final segment = _segments[callId];
    if (segment == null) return;
    // 挂断回包或回调可以早于停录回包，只确认离场，不重发请求或覆盖结束时间。
    if (callEnded) segment.callEnded = true;
    segment.endSecond ??= _offset(segment);
    if (!segment.pending) await _finish(callId, segment);
  }

  /// 串行停止同一片段；失败时仅给尚未确认离场的通话保留重试机会。
  Future<void> _finish(String callId, _RecordingSegment segment) async {
    segment.pending = true;
    var stopped = false;
    try {
      await _handler?.call(
        callId,
        max(segment.startSecond, segment.endSecond!),
        segment.recordId!,
        null,
      );
      stopped = true;
    } finally {
      if (_isCurrent(callId, segment)) {
        segment.pending = false;
        if (stopped || segment.callEnded) {
          _segments.remove(callId);
        } else {
          // 停录失败且通话可能仍在进行，允许手动停录或由后续结束事件收尾。
          segment.endSecond = null;
        }
        notifyListeners();
      }
    }
  }

  bool _isCurrent(String callId, _RecordingSegment segment) =>
      identical(_segments[callId], segment);

  /// 本机时钟回拨时仍保证片段结束偏移不早于开始偏移。
  int _offset(_RecordingSegment segment) => max(
        segment.startSecond,
        (_now().millisecondsSinceEpoch - segment.connectedAtMs) ~/ 1000,
      );
}

/// 保存待提交片段的时间锚点及服务器身份，避免换场或缩小浮窗后串用 ID。
class _RecordingSegment {
  _RecordingSegment(this.connectedAtMs);

  /// 同一场最初 SDK 接通的 UTC 毫秒时间，晚加入和重入均使用它。
  final int connectedAtMs;

  /// 服务器开始成功后分配的片段 ID。
  String? recordId;

  /// 开始成功时的偏移秒数，结束时间不能早于它。
  int startSecond = 0;

  /// 挂断请求或离场事件对应的偏移秒数，与接口回包时间无关。
  int? endSecond;

  /// SDK 已确认本端离场，停录失败时也释放本场的本地记录。
  bool callEnded = false;

  /// 当前片段已有请求在途，后续的挂断操作只登记停录时间。
  bool pending = false;
}
