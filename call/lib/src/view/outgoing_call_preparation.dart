import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';

/// 主叫首帧只使用发起参数，不向通话引擎写入虚构的场次或成员状态。
typedef OutgoingCallTarget = ({
  String selfId,
  List<String> invitees,
  String groupId,
  bool video,
});

/// 准备页始终允许显式挂断，提交后的取消由对应平台跟踪。
typedef OutgoingCallPreview = ({
  OutgoingCallTarget target,
  VoidCallback cancel,
});

/// 协调主叫授权、校验和提交，三端的呼叫浮层直接订阅准备状态。
final class OutgoingCallPreparation extends ChangeNotifier {
  /// 仅当前尝试可发邀请、关闭呼叫浮层或提示错误。
  _OutgoingAttempt? _attempt;

  /// 上一次取消的提交和本机撤销都结束后，重拨才可重新核对账号及忙线。
  Future<void>? _canceling;

  /// 未授权或已交给真实场次时不再展示准备状态。
  OutgoingCallPreview? _preview;

  /// 呼叫浮层使用同一份目标资料和当前可用的取消动作。
  OutgoingCallPreview? get preview => _preview;

  /// 撤销已提交的主叫时递增，鸿蒙按此识别取消前读取的旧展示快照。
  int _cancelRevision = 0;

  /// 手动挂断和接入超时共用撤销标记，来电或正式页面接管不影响当前读取。
  int get cancelRevision => _cancelRevision;

  /// 系统返回仍只取消校验，跨过提交边界的旧手势不能代替用户点击挂断。
  VoidCallback get cancelBeforeSubmit {
    final attempt = _attempt;
    return () {
      if (attempt != null && !attempt.submitting) _finish(attempt);
    };
  }

  /// 先完成设备授权，首帧显示联系人后再清理本人状态并校验群权限和占用状态。
  Future<void> start({
    required OutgoingCallTarget target,
    BuildContext? toastContext,
    required bool Function() isCurrent,
    required Future<bool> Function() authorize,
    Future<bool> Function(bool Function() isCurrent)? prepareAccount,
    required Future<void> Function() validate,
    required Future<void> Function() submit,
    FutureOr<void> Function()? cancelSubmission,
    required void Function(Object) onFailure,
  }) async {
    if (_attempt != null) return;
    final attempt = _OutgoingAttempt();
    _attempt = attempt;
    bool canContinue() => identical(_attempt, attempt) && isCurrent();

    // 超时与手动挂断只撤销本次请求。切号或页面失效时静默结束，不操作新会话。
    void cancel() {
      if (!identical(_attempt, attempt) || _preview == null) return;
      if (!isCurrent()) {
        _finish(attempt);
        return;
      }
      if (attempt.submission case final submission?
          when !attempt.entryTimedOut) {
        _cancelRevision++;
        unawaited(
          _cancelSubmitted(attempt, submission.future, cancelSubmission),
        );
      } else {
        _finish(attempt);
      }
    }

    try {
      if (!await authorize() || !canContinue()) return;
      _preview = (target: target, cancel: cancel);
      notifyListeners();
      await WidgetsBinding.instance.endOfFrame;
      if (!canContinue()) return;
      if (toastContext != null && !toastContext.mounted) return;
      // 等待旧撤销、账号与群校验、提交和展示快照期间均不重新计时。
      attempt.startTimers(toastContext, canContinue, cancel);

      // 先显示新目标，让用户可随时取消。旧请求未释放时不读取过期的忙线或群权限。
      if (_canceling case final pending?) {
        await Future.any([pending, attempt.closed.future]);
        if (!canContinue()) return;
      }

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
      final submission = attempt.submission = Completer<void>();
      // 取消或正式页面接管后释放入口，平台继续处理在途回执。
      await Future.any([
        Future<void>.sync(submit).whenComplete(submission.complete),
        attempt.closed.future,
      ]);
      // 提交成功可能先于正式页面接管，继续等待本轮剩余时间。
      if (canContinue()) await attempt.closed.future;
    } on Object catch (error) {
      if (!canContinue()) return;
      // 仅 SDK 提交阶段的进房网络超时保留准备页。原请求已失败，不补拨、不重置首帧时限。
      if (attempt.submitting &&
          error is PlatformException &&
          error.code == '-3307') {
        attempt.entryTimedOut = true;
        await attempt.closed.future;
        return;
      }
      // 等浮层移除后再提示，保留尝试标识，以便同帧来电或切号作废旧错误。
      if (_preview != null) {
        attempt.stopTimers();
        _preview = null;
        notifyListeners();
        await WidgetsBinding.instance.endOfFrame;
      }
      if (canContinue()) onFailure(error);
    } finally {
      _finish(attempt);
    }
  }

  /// 立即收起本次浮层，重拨只等待原操作结束，不继承它的结果或错误。
  Future<void> _cancelSubmitted(
    _OutgoingAttempt attempt,
    Future<void> submitted,
    FutureOr<void> Function()? cancel,
  ) async {
    final released = Completer<void>();
    _canceling = released.future;
    _finish(attempt);
    try {
      await Future.wait([
        submitted,
        if (cancel != null) Future<void>.sync(cancel),
      ]);
    } on Object catch (error) {
      // 取消失败不重放挂断，下一通仍须检查本机和远端是否已空闲。
      debugPrint('主叫撤销失败：${error.runtimeType}');
    } finally {
      // 切号后旧回执不能放行新会话里仍在撤销的另一通。
      if (identical(_canceling, released.future)) _canceling = null;
      released.complete();
    }
  }

  /// 新登录会话不等待旧账号的提交，原平台仍按旧请求标识处理迟到回执。
  void resetSession() {
    _canceling = null;
    invalidate();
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
    attempt.stopTimers();
    _attempt = null;
    attempt.closed.complete();
    if (_preview == null) return;
    _preview = null;
    notifyListeners();
  }
}

/// 将异步校验和取消动作绑定到同一次发起，重拨即使名单相同也互不干扰。
final class _OutgoingAttempt {
  /// 只清除本轮接入提示，保留占用同一浮层的其他业务消息。
  static const _hintId = 'tim.call.preparing.waiting';

  /// 从接入首帧开始等待，授权耗时不计入。
  static const _hintDelay = Duration(seconds: 10);

  /// 等待提示只在接入的第 10 至 20 秒展示。
  static const _hintDuration = Duration(seconds: 10);

  /// 正式呼叫接管前的总时限，超时静默撤销，不影响正式振铃。
  static const _preparationTimeout = Duration(seconds: 30);

  /// 本轮接入提示尚未展示时，提前结束需取消延迟任务。
  Timer? _showHint;

  /// 从首帧计算提示的结束时间，避免后台恢复后延长展示。
  Timer? _hideHint;

  /// 只负责本轮超时撤销，不随提示的出现或消失重新计时。
  Timer? _timeout;

  /// 提示不改变提交状态，等待期间仍可挂断或由正式呼叫接管。
  void startTimers(
    BuildContext? context,
    bool Function() isCurrent,
    VoidCallback cancel,
  ) {
    _timeout = Timer(_preparationTimeout, cancel);
    _showHint = Timer(_hintDelay, () {
      if (!isCurrent() || (context != null && !context.mounted)) return;
      AppToast.show(
        '对方可能正忙，正在等待接听',
        context: context,
        semanticsIdentifier: _hintId,
        duration: _hintDuration,
      );
    });
    _hideHint = Timer(
      _hintDelay + _hintDuration,
      () => AppToast.clear(_hintId),
    );
  }

  /// 原错误提示和下一通均可立即使用浮层，迟到的旧计时器不能清除新提示。
  void stopTimers() {
    _timeout?.cancel();
    _showHint?.cancel();
    _hideHint?.cancel();
    AppToast.clear(_hintId);
  }

  /// 仅在开始提交后创建，成功和失败均释放等待中的重拨。
  Completer<void>? submission;

  /// SDK 已明确进房超时，手动挂断或到期只关闭本机页面，无需再向平台发挂断。
  bool entryTimedOut = false;

  /// 提交后保留系统返回保护，允许真实场次接管页面。
  bool get submitting => submission != null;

  /// 取消、失效或接管后结束当前阶段的等待。
  final closed = Completer<void>();
}
