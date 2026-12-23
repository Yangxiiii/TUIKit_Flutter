import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 将全屏群通话的可见生命周期交给安卓宿主，由宿主按当前屏幕设置方向。
class AndroidGroupCallWindow extends StatefulWidget {
  const AndroidGroupCallWindow({
    super.key,
    required this.enabled,
    required this.child,
  });

  /// 群通话全屏展示时为真，结束结果和其它展示形态释放方向。
  final bool enabled;
  final Widget child;

  @override
  State<AndroidGroupCallWindow> createState() => _AndroidGroupCallWindowState();
}

/// 每个页面使用独立标识，旧页面退出时只撤销自己的窗口请求。
class _AndroidGroupCallWindowState extends State<AndroidGroupCallWindow>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('oa/group_call_window');
  static int _lastOwner = 0;
  final int _owner = ++_lastOwner;

  /// 仅释放已经向原生报告过的展示。
  bool _entered = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.enabled) _enterAfterFrame();
  }

  @override
  void didUpdateWidget(AndroidGroupCallWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled == widget.enabled) return;
    if (widget.enabled) {
      _enterAfterFrame();
    } else {
      _leave();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 预热引擎可重新附着到新窗口，回到前台时同步该页的真实展示状态。
    if (state == AppLifecycleState.resumed && widget.enabled) {
      _enterAfterFrame();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _leave();
    super.dispose();
  }

  /// 等待 Flutter 安装当帧的路由和视图，已换场或缩小的页面不再请求方向。
  void _enterAfterFrame() {
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted || !widget.enabled) return;
      _entered = true;
      unawaited(_notify('enter'));
    });
    binding.ensureVisualUpdate();
  }

  void _leave() {
    if (!_entered) return;
    _entered = false;
    unawaited(_notify('leave'));
  }

  /// 旧版宿主无此通道时仍能按实际窗口尺寸渲染通话页。
  Future<void> _notify(String action) async {
    try {
      await _channel.invokeMethod<void>(action, _owner);
    } on MissingPluginException {
      // UIKit 独立宿主没有方向协商，保留原窗口。
    } on PlatformException catch (error) {
      debugPrint('群通话窗口方向同步失败：${error.code}');
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
