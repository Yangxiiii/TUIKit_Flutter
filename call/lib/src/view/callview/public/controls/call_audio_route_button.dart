import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../common/platform/call_audio_output.dart';
import '../../../../manager/call_manager.dart';
import 'call_audio_output_menu.dart';

/// 单聊与群聊共用通话输出按钮，鸿蒙继续使用自己的通话浮层定位菜单。
class CallAudioRouteButton extends StatefulWidget {
  const CallAudioRouteButton({
    super.key,
    required this.identifier,
    required this.speakerOn,
    required this.onSpeaker,
    required this.buildSpeaker,
    this.onAudioOutput,
  });

  /// 单聊和群聊的扬声器有不同的语义标识。
  final String identifier;

  /// 系统路由暂不可用时沿用 SDK 的扬声器状态。
  final bool speakerOn;

  /// 不支持原生通话设备菜单的平台保留 SDK 两态切换。
  final VoidCallback onSpeaker;

  /// 按操作区的原有布局绘制扬声器。
  final Widget Function(bool, VoidCallback, {VoidCallback? onLongPress})
  buildSpeaker;

  /// 鸿蒙通话浮层接收按钮坐标并负责展示菜单。
  final ValueChanged<Rect>? onAudioOutput;

  @override
  State<CallAudioRouteButton> createState() => _CallAudioRouteButtonState();
}

/// 菜单随操作区卸载，系统选择只在发起操作的通话代次内更新界面。
class _CallAudioRouteButtonState extends State<CallAudioRouteButton> {
  /// 使用 Flutter 的浮层生命周期，通话页收起或关闭时自动移除菜单。
  final _menu = OverlayPortalController();

  /// 系统当前的设备结果，同时驱动扬声器状态和菜单选中项。
  CallAudioOutput? _output;

  /// 系统原生选择器及设备插拔触发更新，操作区卸载时解除监听。
  StreamSubscription<CallAudioOutput>? _routes;

  /// 打开时记录圆钮位置，菜单切换到外设列表后仍锚定原按钮。
  Rect _anchor = Rect.zero;

  /// 外设列表仅在本次菜单打开期间存在。
  bool _showExternalDevices = false;

  /// 系统未确认前串行处理短按和菜单选择，避免两条切换请求互相覆盖。
  bool _switching = false;

  /// 部分设备请求成功后异步完成系统切换，等待期间持续回读实际路由。
  static const _routeCheckInterval = Duration(milliseconds: 100);
  static const _routeChecks = 6;
  /// 蓝牙建立通话音频链路通常比内置设备慢，预留更长的系统回读窗口。
  static const _externalRouteChecks = 30;

  bool get _speakerOn => switch (_output?.current) {
    'speaker' => true,
    null => widget.speakerOn,
    _ => false,
  };

  bool get _usesMobileMenu =>
      widget.onAudioOutput == null && CallAudioOutput.supported;

  @override
  void initState() {
    super.initState();
    if (_usesMobileMenu) unawaited(_observeRoutes());
  }

  @override
  void dispose() {
    unawaited(_routes?.cancel());
    super.dispose();
  }

  /// 只在原生通道确认可用时订阅，预览和旧宿主仍能使用原来的短按切换。
  Future<void> _observeRoutes() async {
    final epoch = CallManager.instance.sessionEpoch;
    if (await _refresh() == null ||
        !mounted ||
        CallManager.instance.sessionEpoch != epoch) {
      return;
    }
    _routes = CallAudioOutput.changes.listen(
      (result) {
        if (mounted && CallManager.instance.sessionEpoch == epoch) {
          setState(() => _output = result);
        }
      },
      onError: (Object error) {
        // 路由观察不可用时仍可在打开菜单及切换后读取设备。
      },
    );
  }

  @override
  void didUpdateWidget(CallAudioRouteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_usesMobileMenu && oldWidget.speakerOn != widget.speakerOn) {
      unawaited(_refresh());
    }
  }

  /// 只回读系统值。通话切走后丢弃迟到的结果，避免覆盖下一场。
  Future<CallAudioOutput?> _refresh() async {
    final epoch = CallManager.instance.sessionEpoch;
    try {
      final result = await CallAudioOutput.read();
      if (!mounted || CallManager.instance.sessionEpoch != epoch) return null;
      setState(() => _output = result);
      return result;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 用通话页面所在 Overlay 为坐标原点，锚点只包含 60 像素的圆钮。
  Rect _buttonRect({RenderObject? ancestor}) {
    final box = context.findRenderObject() as RenderBox;
    return box.localToGlobal(
          Offset((box.size.width - 60) / 2, 0),
          ancestor: ancestor,
        ) &
        const Size.square(60);
  }

  /// 首屏立即展开，系统回读后同步勾选和外设入口。
  void _showMenu() {
    final overlay = Overlay.of(context);
    _anchor = _buttonRect(ancestor: overlay.context.findRenderObject());
    _showExternalDevices = false;
    _menu.show();
    unawaited(_refresh());
  }

  /// 等原生确认目标设备实际生效。用户在等待接听选择后，接通流程须沿用该路由。
  Future<void> _select(String id) async {
    if (_switching) return;
    final manager = CallManager.instance;
    final epoch = manager.sessionEpoch;
    bool isCurrent() => mounted && manager.sessionEpoch == epoch;
    _switching = true;
    try {
      await manager.selectMobileAudioOutput(id);
      final checks = id == 'speaker' || id == 'earpiece'
          ? _routeChecks
          : _externalRouteChecks;
      for (var attempt = 0; attempt < checks && isCurrent(); attempt++) {
        if (attempt > 0) await Future<void>.delayed(_routeCheckInterval);
        if (!isCurrent()) return;
        if ((await _refresh())?.current == id) return;
      }
    } on PlatformException {
      // 内置切换已提交给 SDK，辅助系统指令失败时仍以实际路由确认结果。
      if (isCurrent() && (await _refresh())?.current == id) return;
    } on MissingPluginException {
      // 原生插件不可用时保持当前选中项，统一显示失败。
    } finally {
      _switching = false;
    }
    if (mounted && manager.sessionEpoch == epoch) {
      AppToast.show('暂时无法切换音频输出', context: context);
    }
  }

  /// 外设展开时保持菜单锚点，选中具体设备后才提交系统指令。
  void _onMenuSelection(String action) {
    switch (action) {
      case 'selectExternalAudio':
      case 'back':
        setState(() => _showExternalDevices = action == 'selectExternalAudio');
      default:
        _menu.hide();
        unawaited(
          _select(switch (action) {
            'selectSpeaker' => 'speaker',
            'selectEarpiece' => 'earpiece',
            _ => action,
          }),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectOutput = widget.onAudioOutput;
    if (selectOutput != null) {
      return widget.buildSpeaker(
        widget.speakerOn,
        widget.onSpeaker,
        onLongPress: () => selectOutput(_buttonRect()),
      );
    }
    if (!_usesMobileMenu) {
      return widget.buildSpeaker(widget.speakerOn, widget.onSpeaker);
    }
    return OverlayPortal(
      controller: _menu,
      overlayChildBuilder: (_) {
        final devices = _output?.devices ?? const [];
        final current = _output?.current;
        final isExternal =
            current != null && current != 'speaker' && current != 'earpiece';
        return CallAudioOutputMenu(
          anchor: _anchor,
          speakerOn: _speakerOn,
          externalAvailable: devices.isNotEmpty,
          current: !_showExternalDevices && isExternal ? 'external' : current,
          externalDevices: _showExternalDevices ? devices : null,
          systemPicker: defaultTargetPlatform == TargetPlatform.iOS
              ? _buildSystemPicker(context)
              : null,
          onSelect: _onMenuSelection,
          onDismiss: _menu.hide,
        );
      },
      child: widget.buildSpeaker(_speakerOn, () {
        if (_output == null) {
          widget.onSpeaker();
          return;
        }
        unawaited(_select(_speakerOn ? 'earpiece' : 'speaker'));
      }, onLongPress: _showMenu),
    );
  }

  /// 保留 iOS 自带的投送与系统路由入口，由原生控件接收点击并显示选择器。
  Widget _buildSystemPicker(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 16, right: 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            '系统音频设备',
            style: TextStyle(fontSize: 12, color: context.appColors.onScrim),
          ),
        ),
        SizedBox.square(
          dimension: 36,
          child: Semantics(
            identifier: 'call.audio.output.system',
            child: UiKitView(
              viewType: 'tencent_calls_uikit/video_audio_route',
              creationParams: 'call.audio.output.system',
              creationParamsCodec: const StandardMessageCodec(),
            ),
          ),
        ),
      ],
    ),
  );
}
