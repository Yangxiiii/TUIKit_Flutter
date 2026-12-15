import 'dart:async';

import 'package:flutter/material.dart';

/// 全屏通话保留在自己的导航栈中，返回提交后交由当前页面切换为小窗。
final class CallFullScreenRoute extends PageRouteBuilder<void> {
  CallFullScreenRoute({
    required WidgetBuilder builder,
    required this.isExposed,
    this.onLocalHistoryChanged,
    required super.settings,
  }) : super(
         pageBuilder: (context, _, _) => builder(context),
         transitionDuration: Duration.zero,
         reverseTransitionDuration: Duration.zero,
       );

  /// 宿主或通话内有更高层级的页面时，返回由该页面处理。
  final bool Function() isExposed;

  /// 页内历史项改变时，通知宿主重新计算由哪一层处理返回。
  final VoidCallback? onLocalHistoryChanged;

  /// 只在页内历史项从无到有或清空时更新宿主。
  bool _hasLocalHistory = false;

  /// 页内菜单重新打开时递增，旧手势不得关闭重新打开的菜单。
  int _localHistoryRevision = 0;

  /// 返回手势开始和提交时比较该代次，确认页内历史仍属于原菜单。
  int get localHistoryRevision => _localHistoryRevision;

  /// 从已挂载的全屏页面取得当时的缩小操作，供手势提交时复核。
  VoidCallback? Function()? prepareMinimize;

  /// 边缘拖动期间持有手势起始时的场次，PointerCancel 会提前作废它。
  VoidCallback? _gestureAction;

  /// 仅当前发起边缘拖动的指针可以取消这次返回。
  int? _gesturePointer;

  @override
  bool get popGestureEnabled =>
      super.popGestureEnabled &&
      isCurrent &&
      isExposed() &&
      prepareMinimize?.call() != null;

  @override
  void changedInternalState() {
    super.changedInternalState();
    final hasLocalHistory = willHandlePopInternally;
    if (_hasLocalHistory == hasLocalHistory) return;
    _hasLocalHistory = hasLocalHistory;
    _localHistoryRevision++;
    onLocalHistoryChanged?.call();
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (Theme.of(context).platform != TargetPlatform.iOS) return child;
    // Cupertino 自行识别前缘拖动。监听指针取消，避免超过阈值的系统取消变成提交。
    return Listener(
      onPointerDown: (event) {
        if (popGestureInProgress) return;
        _gesturePointer = event.pointer;
        _gestureAction = popGestureEnabled ? prepareMinimize?.call() : null;
      },
      onPointerCancel: (event) {
        if (_gesturePointer == event.pointer) _gestureAction = null;
      },
      child: const CupertinoPageTransitionsBuilder().buildTransitions(
        this,
        context,
        animation,
        secondaryAnimation,
        child,
      ),
    );
  }

  @override
  bool didPop(void result) {
    if (!popGestureInProgress) return super.didPop(result);
    final action = _gestureAction;
    _gestureAction = null;
    _gesturePointer = null;
    // Cupertino 提交时 Navigator 仍锁定。先保留全屏路由，解锁后恢复动画并切换原小窗。
    scheduleMicrotask(() {
      if (!isActive) return;
      controller?.value = 1;
      if (isCurrent && isExposed()) action?.call();
    });
    return false;
  }
}
