import 'dart:async';

import 'package:tuikit_atomic_x/atomicx.dart' show CompletionHandler;

/// 主叫检查只对明确的占用显示原忙线提示，接口失败或操作失效时静默退出。
enum OutgoingCallDecision { ready, busy, stop }

/// 每次主叫独立持有取消意图，平台只接收本次准备页的首次挂断。
final class OutgoingCallCancellation {
  /// 即使在平台开始提交前取消，后续也不能再发送邀请。
  bool _canceled = false;

  /// 发起回执可能迟于本机退出，消费回执前须复核此标记。
  bool get canceled => _canceled;

  /// 仅在本轮进入平台提交时登记，返回本机撤销的处理进度。
  Future<void> Function()? onCancel;

  /// 同一按钮的重复事件不能重复下发挂断。
  Future<void> cancel() async {
    if (_canceled) return;
    _canceled = true;
    await onCancel?.call();
  }
}

/// 通话发起、接听或加入前的网络自检结论。
enum CallNetworkPrecheckResult {
  /// 网络可用或状态未知，不阻断主流程。
  ok,

  /// 弱网或高延迟，放行并提示用户注意通话质量。
  weak,

  /// 明确离线或 IM 断连，0ms 快速拦截，避免 SDK 卡在等待态。
  offline,
}

/// 宿主提供的通话前网络自检回调，避免将业务网络栈耦合进通话组件。
typedef CallNetworkPrecheck = Future<CallNetworkPrecheckResult> Function();

/// 宿主按当前登录会话维护本人的通话状态，通话组件不持有业务凭证。
abstract interface class OutgoingCallStatus {
  /// 清除前必须再次核对发起尝试和本机空闲状态，取消或新来电优先。
  Future<OutgoingCallDecision> prepare(
    String account,
    bool Function() isCurrent,
    Future<bool> Function() isIdle,
  );

  /// 只对已成功提交且本机实际接通的这一场回传设备信息。
  Future<void> bind(
    String account,
    String callId,
    String roomId,
    bool Function() isCurrent,
  );
}

/// 沿用旧发起接口的失败契约，让结果页区分静默中止和需要提示的 SDK 错误。
final class SilentCallFailure extends CompletionHandler {
  SilentCallFailure() {
    errorCode = -1;
  }
}

/// 合并同一次主叫提交回执和实际接通事件，兼容接通早于回执及重复通知。
final class OutgoingCallBinding {
  /// 宿主换号或解绑时，正在等待 SDK 或网络的旧场次立即失效。
  OutgoingCallStatus? _service;

  /// 只持有最近一次本机新建的场次，接听、追加邀请和加入不会创建记录。
  _Submission? _submission;

  /// 未接入宿主的独立组件沿用原有呼叫流程。
  OutgoingCallStatus? get service => _service;
  set service(OutgoingCallStatus? value) {
    _submission = null;
    _service = value;
  }

  /// 发送邀请前记录本次身份，返回的回调只能确认这一轮的 SDK 结果。
  void Function(bool) begin(String account, bool Function() isCurrent) {
    final submission = _submission = _Submission(account, isCurrent);
    return (success) {
      if (!identical(submission, _submission)) return;
      if (!success || !isCurrent()) {
        _submission = null;
        return;
      }
      submission.accepted = true;
      _bindIfReady(submission);
    };
  }

  /// 仅消费本机主叫的接通事件，房号与通话标识均来自 SDK。
  void connected(String account, String callId, String roomId) {
    final submission = _submission;
    if (submission == null ||
        submission.account != account ||
        callId.isEmpty ||
        submission.connected != null) {
      return;
    }
    submission.connected = (callId: callId, roomId: roomId);
    _bindIfReady(submission);
  }

  /// 先消费绑定机会再异步请求；接口失败或待确认时都不重复上报。
  void _bindIfReady(_Submission submission) {
    final service = _service;
    final call = submission.connected;
    bool current() =>
        identical(submission, _submission) && submission.isCurrent();
    if (service == null ||
        call == null ||
        !submission.accepted ||
        submission.sent ||
        !current()) {
      return;
    }
    submission.sent = true;
    unawaited(
      service.bind(submission.account, call.callId, call.roomId, current),
    );
  }

  /// 挂断、来电或切换登录时撤销绑定资格，旧结束事件不能清掉其他已接通场次。
  void end([String? callId]) {
    final connected = _submission?.connected;
    if (connected != null && callId != null && callId != connected.callId) {
      return;
    }
    _submission = null;
  }
}

/// 提交回执与接通事件的先后顺序由各平台决定，二者均确认后才允许上报。
final class _Submission {
  _Submission(this.account, this.isCurrent);

  /// 提交时的主叫账号。
  final String account;

  /// 登录或本机场次变化后禁止沿用旧回执。
  final bool Function() isCurrent;

  /// SDK 已确认发起成功，单独的页面展示事件不能作为依据。
  bool accepted = false;

  /// 本轮接通时的真实场次和媒体房间。
  ({String callId, String roomId})? connected;

  /// 已开始本场唯一一次绑定，即使结果待确认也不能重发。
  bool sent = false;
}
