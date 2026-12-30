import 'dart:async';

import 'package:flutter/widgets.dart';

/// 主叫首帧只使用发起参数，不向通话引擎写入虚构的场次或成员状态。
typedef OutgoingCallTarget = ({
  String selfId,
  List<String> invitees,
  String groupId,
  bool video,
});

/// 提交信令后本地取消失效，等待真实场次接管挂断操作。
typedef OutgoingCallPreview = ({
  OutgoingCallTarget target,
  VoidCallback? cancel,
});

/// 协调主叫授权、校验和提交，三端的呼叫浮层直接订阅准备状态。
final class OutgoingCallPreparation extends ChangeNotifier {
  /// 仅限制提交成功后等待展示快照的时间，不改变邀请超时或撤销已发送的邀请。
  static const _presentationTimeout = Duration(seconds: 3);

  /// 仅当前尝试可发邀请、关闭呼叫浮层或提示错误。
  _OutgoingAttempt? _attempt;

  /// 未授权或已交给真实场次时不再展示准备状态。
  OutgoingCallPreview? _preview;

  /// 呼叫浮层使用同一份目标资料和当前可用的取消动作。
  OutgoingCallPreview? get preview => _preview;

  /// 先完成设备授权，首帧显示联系人后再清理本人状态并校验群权限和占用状态。
  Future<void> start({
    required OutgoingCallTarget target,
    required bool Function() isCurrent,
    required Future<bool> Function() authorize,
    Future<bool> Function(bool Function() isCurrent)? prepareAccount,
    required Future<void> Function() validate,
    required Future<void> Function() submit,
    required void Function(Object) onFailure,
  }) async {
    if (_attempt != null) return;
    final attempt = _OutgoingAttempt();
    _attempt = attempt;
    bool canContinue() => identical(_attempt, attempt) && isCurrent();
    try {
      if (!await authorize() || !canContinue()) return;
      // 旧按钮或预测性返回可能在提交后才触发，不能撤销已经提交的信令。
      _preview = (
        target: target,
        cancel: () {
          if (!attempt.submitting) _finish(attempt);
        },
      );
      notifyListeners();
      await WidgetsBinding.instance.endOfFrame;
      if (!canContinue()) return;

      // 取消只能结束等待，不能中止网络回包。清理接口发送前还须调用同一轮的有效性检查。
      if (prepareAccount != null) {
        final ready = await Future.any([
          prepareAccount(canContinue),
          attempt.closed.future.then((_) => false),
        ]);
        if (!ready || !canContinue()) return;
      }
      // 取消立即释放发起入口，旧校验迟到时不会影响重拨。
      await Future.any([validate(), attempt.closed.future]);
      if (!canContinue()) return;
      attempt.submitting = true;
      _preview = (target: target, cancel: null);
      notifyListeners();
      await submit();
      // 成功回包可能先于场次快照。短暂保留原画面，避免闪回聊天或丢失回调时一直遮挡。
      if (canContinue()) {
        await attempt.closed.future.timeout(
          _presentationTimeout,
          onTimeout: () {},
        );
      }
    } on Object catch (error) {
      if (!canContinue()) return;
      // 等浮层移除后再提示，保留尝试标识，以便同帧来电或切号作废旧错误。
      if (_preview != null) {
        _preview = null;
        notifyListeners();
        await WidgetsBinding.instance.endOfFrame;
      }
      if (canContinue()) onFailure(error);
    } finally {
      _finish(attempt);
    }
  }

  /// 来电或登录失效优先，禁止未提交的旧请求继续发起。
  void invalidate() {
    if (_attempt case final attempt?) _finish(attempt);
  }

  /// 只有已提交的主叫才由真实通话接管，迟到的提交结果不再控制浮层。
  void handOff() {
    if (_attempt case final attempt? when attempt.submitting) _finish(attempt);
  }

  /// 只释放本次尝试，旧请求的清理不能撤掉新拨号或来电。
  void _finish(_OutgoingAttempt attempt) {
    if (!identical(_attempt, attempt)) return;
    _attempt = null;
    attempt.closed.complete();
    if (_preview == null) return;
    _preview = null;
    notifyListeners();
  }
}

/// 将异步校验和取消动作绑定到同一次发起，重拨即使名单相同也互不干扰。
final class _OutgoingAttempt {
  /// 开始提交后只有引擎能确认邀请是否成立。
  bool submitting = false;

  /// 取消、失效或接管后结束当前阶段的等待。
  final closed = Completer<void>();
}
