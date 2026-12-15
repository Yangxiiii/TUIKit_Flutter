import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../tui_call_kit_impl.dart';

/// 转发系统提交的返回事件，并保存通话展示依赖的前后台状态。
class AppLifecycle with WidgetsBindingObserver {
  static final AppLifecycle _instance = AppLifecycle._internal();

  /// SDK 判断通话窗口是否需要随宿主进入前后台时读取此状态。
  final ValueNotifier<AppLifecycleState?> _currentState = ValueNotifier(null);
  static AppLifecycle instance = _instance;

  final List<VoidCallback> _listeners = [];

  /// 预测性返回绑定手势开始时的通话和上层页面，取消时直接丢弃。
  VoidCallback? _predictiveBack;

  AppLifecycle._internal() {
    WidgetsBinding.instance.addObserver(this);
    _currentState.value = WidgetsBinding.instance.lifecycleState;
  }

  bool get isForeground => _currentState.value == AppLifecycleState.resumed;

  bool get isBackground =>
      _currentState.value == AppLifecycleState.paused ||
      _currentState.value == AppLifecycleState.inactive ||
      _currentState.value == AppLifecycleState.detached;

  ValueListenable<AppLifecycleState?> get currentState => _currentState;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    _currentState.value = state;
  }

  @override
  Future<bool> didPopRoute() => TUICallKitImpl.instance.pageRouter.handleBack();

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    _predictiveBack = backEvent.isButtonEvent
        ? null
        : TUICallKitImpl.instance.pageRouter.preparePredictiveBack();
    return _predictiveBack != null;
  }

  @override
  void handleCommitBackGesture() {
    final action = _predictiveBack;
    _predictiveBack = null;
    action?.call();
  }

  @override
  void handleCancelBackGesture() => _predictiveBack = null;

  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _predictiveBack = null;
    _listeners.clear();
  }
}
