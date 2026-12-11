import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 管理主叫等待页，准备阶段不创建 SDK 场次，也不占用真正的通话浮层。
final class OutgoingCallPreparation {
  /// 当前页面及权限弹窗所属的尝试，取消后旧网络回包不能提交。
  _OutgoingAttempt? _attempt;

  /// 先授权，再展示页面等待联网校验；失败仅在页面收起后交给原提示入口。
  Future<void> start({
    required NavigatorState navigator,
    required bool Function() isCurrent,
    required Future<bool> Function() authorize,
    required Future<void> Function() validate,
    required Future<void> Function() submit,
    required void Function(Object) onFailure,
  }) async {
    if (_attempt != null) return;
    final attempt = _OutgoingAttempt(navigator);
    _attempt = attempt;
    bool canContinue() =>
        identical(_attempt, attempt) && navigator.mounted && isCurrent();
    try {
      if (!await authorize() || !canContinue()) return;
      // 先让准备状态绘制一帧，避免快速失败时才在原页面看到反馈。
      attempt.show(() => _abort(attempt));
      await WidgetsBinding.instance.endOfFrame;
      if (!canContinue()) return;
      // 返回立即释放入口，不能等无关的旧权限查询超时后才允许再拨。
      await Future.any([validate(), attempt.cancelled.future]);
      if (!canContinue()) return;
      // 提交后由真实 SDK 呼叫界面接管取消，准备页不能假装撤回已发信令。
      attempt.submitting.value = true;
      await submit();
    } on Object catch (error) {
      await attempt.close();
      if (canContinue() && !attempt.handedOff) onFailure(error);
    } finally {
      await attempt.close();
      if (identical(_attempt, attempt)) _attempt = null;
      attempt.submitting.dispose();
    }
  }

  /// 来电或登录失效优先，撤走准备页并禁止未提交的旧请求继续发起。
  void invalidate() {
    if (_attempt case final attempt?) _abort(attempt);
  }

  /// 只撤掉本次准备页，不触碰接管后的 SDK 通话界面。
  void handOff() {
    if (_attempt case final attempt? when attempt.submitting.value) {
      attempt.handedOff = true;
      unawaited(attempt.close());
    }
  }

  void _abort(_OutgoingAttempt attempt) {
    if (!identical(_attempt, attempt)) return;
    _attempt = null;
    attempt.cancelled.complete();
    unawaited(attempt.close());
  }
}

/// 只持有本次路由，关闭时不弹出可能已经出现的另一个页面。
final class _OutgoingAttempt {
  _OutgoingAttempt(this.navigator);

  final NavigatorState navigator;

  /// 实际提交 SDK 后停止本地取消，由 SDK 通话页面负责撤回邀请。
  final submitting = ValueNotifier(false);

  /// 取消时让入口立即返回，旧业务查询不再控制页面或发送状态。
  final cancelled = Completer<void>();

  /// 真实场次已接管结束提示，SDK 迟到回包不得再覆盖它。
  bool handedOff = false;

  /// 等待失败或取消时只移除本次页面。
  PageRoute<void>? _route;

  /// 路由由外部导航替换时作废请求，内部有意移除则保留失败提示或接管状态。
  bool _closing = false;

  void show(VoidCallback cancel) {
    final route = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => ValueListenableBuilder<bool>(
        valueListenable: submitting,
        builder: (_, sending, _) => PopScope<void>(
          // 返回与取消使用同一作废入口，已发送的请求留给 SDK 页面。
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !sending) cancel();
          },
          child: _OutgoingPreparationPage(sending: sending, cancel: cancel),
        ),
      ),
    );
    _route = route;
    unawaited(navigator.push(route).then((_) {
      if (!_closing && !submitting.value) cancel();
    }));
  }

  Future<void> close() async {
    final route = _route;
    if (route == null) return;
    _closing = true;
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    await route.completed;
  }
}

/// 呈现尚无真实场次的主叫准备阶段，只提供取消，不挂载媒体控件。
final class _OutgoingPreparationPage extends AppBasePage {
  const _OutgoingPreparationPage({required this.sending, required this.cancel});

  /// SDK 开始提交后不再把退出当作取消准备。
  final bool sending;

  /// 撤销本次尚未发给 SDK 的发起请求。
  final VoidCallback cancel;

  @override
  bool get showAppBar => false;

  @override
  Widget buildBody(BuildContext context, _, Locale locale) {
    final text = AppLocalization.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(text.resolve(LocaleKeys.chat_uikit_callPreparing, '正在准备通话…')),
          const SizedBox(height: 16),
          Semantics(
            identifier: 'tim.call.preparing.cancel',
            child: TextButton(
              onPressed: sending ? null : cancel,
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
          ),
        ],
      ),
    );
  }
}
