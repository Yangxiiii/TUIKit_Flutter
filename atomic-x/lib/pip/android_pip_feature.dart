import 'dart:async';

import 'package:flutter/foundation.dart';

import 'android_pip_method_channel.dart';

/// 将通话资格同步到 Android 主窗口，系统事件才是实际进入和离开的依据。
class AndroidPipFeature {
  final AndroidPipChannel _channel = AndroidPipChannel();

  /// 在请求启用前订阅，避免首个系统回调先于方法回包到达。
  StreamSubscription<PictureInPictureState>? _subscription;

  /// 每次离场或重新启用都作废在途回执，避免上一通的异步结果覆盖本次状态。
  int _revision = 0;

  /// 仅当前代次的成功回执可以置为启用。
  bool _isEnabled = false;

  /// 由系统进入和退出事件更新，离场时立即清空。
  bool _isInPipMode = false;

  /// 系统确认进入后切换当前通话布局。
  VoidCallback? onEnterPip;

  /// 系统退出后恢复仍然存在的通话页。
  VoidCallback? onLeavePip;

  /// 系统已接受本次配置。
  bool get isEnabled => _isEnabled;

  /// 当前通话仍在系统小窗中。
  bool get isInPipMode => _isInPipMode;

  /// 只有本次启用的回执可以改变监听状态，不支持画中画时保留普通通话。
  Future<bool> enable({bool autoEnterPip = true}) async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    final revision = ++_revision;
    if (autoEnterPip) _startListening();
    final success = await _channel.enablePictureInPicture(true);
    if (_revision != revision) return false;
    _isEnabled = success;
    if (!success) _stopListening();
    return success;
  }

  /// 先取消旧布局回调，再按调用顺序收起原生窗口和撤销自动进入。
  Future<bool> disable() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    ++_revision;
    _isEnabled = false;
    _isInPipMode = false;
    _stopListening();
    // 即使进入事件尚未送达，也由宿主复核窗口状态，普通前台页面不会被收起。
    unawaited(_channel.closePictureInPicture());
    return _channel.enablePictureInPicture(false);
  }

  /// 仅请求收起当前系统窗口，不改变通话本身的状态。
  Future<bool> closePictureInPicture() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    return _channel.closePictureInPicture();
  }

  /// 重复系统通知只触发一次路由切换。
  void _startListening() {
    _subscription ??= _channel.listen(
      onEnter: () {
        if (_isInPipMode) return;
        _isInPipMode = true;
        onEnterPip?.call();
      },
      onLeave: () {
        if (!_isInPipMode) return;
        _isInPipMode = false;
        onLeavePip?.call();
      },
    );
  }

  void _stopListening() {
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  /// 释放事件订阅及通道缓存，防止跨引擎复用。
  void dispose() {
    unawaited(disable());
    _channel.dispose();
  }
}
