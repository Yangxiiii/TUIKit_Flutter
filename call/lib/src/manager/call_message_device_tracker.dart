import 'package:flutter/foundation.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show CallMessageDeviceState;

/// 将当前登录会话的 SDK 事件投影为本机气泡状态，不改写 IM 正文。
final class CallMessageDeviceTracker
    extends ValueNotifier<CallMessageDeviceState> {
  CallMessageDeviceTracker() : super(const CallMessageDeviceState());

  /// 按 SDK 场次保存最近的邀请标识和接听事实，迟到回调只影响对应场次。
  final _invitations =
      <String, ({String account, String? attemptId, bool? elsewhere})>{};

  /// 仅保留近期邀请，已结束的通话由 IM 历史提供展示。
  static const _maxInvitations = 64;

  /// 同场重新邀请时清除上一次接听投影，等待本次 SDK 回调。
  void invited(String callId, String? attemptId, {required String account}) {
    if (callId.isEmpty || account.isEmpty) return;
    final old = _invitations.remove(callId);
    _invitations[callId] = (
      account: account,
      attemptId: attemptId ?? (old?.account == account ? old?.attemptId : null),
      elsewhere: value.connectedCallId == callId ? false : null,
    );
    if (_invitations.length > _maxInvitations) {
      _invitations.remove(_invitations.keys.first);
    }
    _publish(value.connectedCallId);
  }

  /// SDK 确认本机真正入会后，同场参会消息可以显示本机已接听。
  void connected(String callId) {
    if (callId.isEmpty) return;
    if (_invitations[callId] case final invitation?) {
      _invitations[callId] = (
        account: invitation.account,
        attemptId: invitation.attemptId,
        elsewhere: false,
      );
    }
    _publish(callId);
  }

  /// SDK 确认由同账号另一端接听，只更新对应的邀请且不覆盖本机接通。
  void acceptedElsewhere(String callId) {
    final invitation = _invitations[callId];
    if (invitation == null ||
        invitation.elsewhere != null ||
        value.connectedCallId == callId) {
      return;
    }
    _invitations[callId] = (
      account: invitation.account,
      attemptId: invitation.attemptId,
      elsewhere: true,
    );
    _publish(value.connectedCallId);
  }

  /// 清理对应的本机接通状态，旧场次的结束回调不会影响新场次。
  void ended(String callId) {
    if (value.connectedCallId == callId) _publish(null);
  }

  /// 注销或重新登录时丢弃本机接听事实和邀请映射。
  void clear() {
    _invitations.clear();
    _publish(null);
  }

  /// 仅把已确认跨端接听的邀请交给聊天展示，不暴露等待和本机接听的内部记录。
  Set<String> get _elsewhereAttempts => {
    for (final entry in _invitations.values)
      if (entry.elsewhere == true && entry.attemptId != null) entry.attemptId!,
  };

  /// 忽略重复 SDK 状态，避免聊天窗口和摘要无意义刷新。
  void _publish(String? connectedCallId) {
    final elsewhere = _elsewhereAttempts;
    final invitations = {
      for (final e in _invitations.entries) e.key: e.value.account,
    };
    final attempt = _invitations[connectedCallId]?.attemptId;
    if (value.connectedCallId == connectedCallId &&
        value.connectedAttempt == attempt &&
        mapEquals(value.invitedAccounts, invitations) &&
        setEquals(value.acceptedElsewhereAttempts, elsewhere)) {
      return;
    }
    value = CallMessageDeviceState(
      connectedCallId: connectedCallId,
      connectedAttempt: attempt,
      invitedAccounts: Map.unmodifiable(invitations),
      acceptedElsewhereAttempts: Set.unmodifiable(elsewhere),
    );
  }
}
