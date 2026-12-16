import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../common/platform/call_audio_output.dart';
import '../../../../manager/call_manager.dart';
import '../../../../manager/call_full_screen_route.dart';
import 'call_audio_output_menu.dart';

/// 鸿蒙浮层定位输出菜单，按钮把菜单和短按的选择交给同一条切换流程。
typedef CallAudioOutputActions = ({
  /// 按按钮坐标展示菜单，选择后回传原菜单动作。
  void Function(Rect anchor, ValueChanged<String> onSelect) showMenu,

  /// 接收明确的系统设备目标或打开外设面板的请求，失败时返回原生异常。
  Future<void> Function(String id) select,
});

/// 单聊与群聊共用通话输出按钮，鸿蒙继续使用自己的通话浮层定位菜单。
class CallAudioRouteButton extends StatefulWidget {
  const CallAudioRouteButton({
    super.key,
    required this.identifier,
    required this.connected,
    required this.speakerOn,
    required this.onSpeaker,
    required this.buildSpeaker,
    this.audioOutputActions,
  });

  /// 单聊和群聊的扬声器有不同的语义标识。
  final String identifier;

  /// 接通后可先确认 SDK 路由，等待阶段仍让系统切换拨号音的输出。
  final bool connected;

  /// 系统路由暂不可用时沿用 SDK 的扬声器状态。
  final bool speakerOn;

  /// 不支持原生通话设备菜单的平台保留 SDK 两态切换。
  final VoidCallback onSpeaker;

  /// 按操作区的原有布局绘制扬声器。
  final Widget Function(bool, VoidCallback, {VoidCallback? onLongPress})
  buildSpeaker;

  /// 鸿蒙浮层提供菜单定位与原生设备指令，共用按钮的选择顺序。
  final CallAudioOutputActions? audioOutputActions;

  @override
  State<CallAudioRouteButton> createState() => _CallAudioRouteButtonState();
}

/// 菜单随操作区卸载，系统选择只在发起操作的通话代次内更新界面。
class _CallAudioRouteButtonState extends State<CallAudioRouteButton> {
  /// 使用 Flutter 的浮层生命周期，通话页收起或关闭时自动移除菜单。
  final _menu = OverlayPortalController();

  /// 全屏返回先关闭音频菜单，下一次返回才允许缩小通话。
  LocalHistoryEntry? _menuHistory;

  /// 系统当前的设备结果，同时驱动扬声器状态和菜单选中项。
  CallAudioOutput? _output;

  /// 首次系统查询结束后恢复实际设备或 SDK 状态，兼容缺少原生通道的旧宿主。
  bool _showInitialSpeaker = true;

  /// 系统原生选择器及设备插拔触发更新，操作区卸载时解除监听。
  StreamSubscription<CallAudioOutput>? _routes;

  /// 回读期间若收到新系统事件，事件中的设备优先于可能迟到的旧快照。
  int _routeEvents = 0;

  /// 打开时记录圆钮位置，菜单切换到外设列表后仍锚定原按钮。
  Rect _anchor = Rect.zero;

  /// 外设列表仅在本次菜单打开期间存在。
  bool _showExternalDevices = false;

  /// 本场最后一次设备选择。短按目标仅供连点计算，图标和菜单以实际设备为准。
  ({String id, int epoch, bool fromShortTap})? _requestedOutput;

  /// 部分设备请求成功后异步完成系统切换，等待期间持续回读实际路由。
  static const _routeCheckInterval = Duration(milliseconds: 100);
  static const _routeChecks = 6;

  /// 安卓回读可能被系统音频服务阻塞，给正常的慢查询留出时间，过期快照不再更新界面。
  static const _androidReadTimeout = Duration(milliseconds: 750);

  /// 蓝牙建立通话音频链路通常比内置设备慢，预留更长的系统回读窗口。
  static const _externalRouteChecks = 30;

  bool get _speakerOn => switch (_output?.current) {
    'speaker' => true,
    null => _initialSpeaker ?? widget.speakerOn,
    _ => false,
  };

  /// 主叫从本场初始目标起步，得到系统设备后由实际回读驱动。
  bool? get _initialSpeaker {
    if (!_showInitialSpeaker) return null;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android when !widget.connected =>
        CallManager.instance.initialAndroidSpeaker,
      TargetPlatform.iOS when CallManager.instance.hasIosOutgoingVoiceRoute =>
        false,
      _ => null,
    };
  }

  bool get _usesMobileMenu =>
      widget.audioOutputActions == null && CallAudioOutput.supported;

  @override
  void initState() {
    super.initState();
    if (_usesMobileMenu) unawaited(_observeRoutes());
  }

  @override
  void dispose() {
    final history = _menuHistory;
    _menuHistory = null;
    history?.remove();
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
          _routeEvents++;
          _showOutput(result);
        }
      },
      onError: (Object error) {
        // 路由观察不可用时仍可在打开菜单及切换后读取设备。
      },
    );
  }

  /// iOS 音频会话重配期间可能暂报空设备，继续显示同场最后一次确认的路由。
  void _showOutput(CallAudioOutput result) {
    final previous = _output;
    final known = previous?.current;
    final output =
        defaultTargetPlatform == TargetPlatform.iOS &&
            result.current == null &&
            known != null
        ? result.withCurrent(known)
        : result;
    if (previous != null &&
        previous.current == output.current &&
        listEquals(previous.devices, output.devices)) {
      return;
    }
    setState(() => _output = output);
  }

  @override
  void didUpdateWidget(CallAudioRouteButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_usesMobileMenu &&
        _requestedOutput == null &&
        oldWidget.speakerOn != widget.speakerOn) {
      unawaited(_refresh());
    }
  }

  /// 只回读系统值。通话切走后丢弃迟到的结果，避免覆盖下一场。
  Future<CallAudioOutput?> _refresh({bool confirming = false}) async {
    final manager = CallManager.instance;
    final epoch = manager.sessionEpoch;
    final initial = _output == null && _initialSpeaker != null;
    try {
      // 第一次回读可能赶在默认路由前，先等待同场准备再展示真实设备和菜单。
      if (initial) {
        await (defaultTargetPlatform == TargetPlatform.iOS
            ? manager.prepareIosOutgoingVoiceAudio()
            : manager.initialAndroidAudioReady);
        if (!mounted || manager.sessionEpoch != epoch) return null;
      }
      // 首次查询与菜单打开都不占用切换队列，迟到时不能覆盖已经确认的新路由。
      final eventsBeforeRead = _routeEvents;
      final previous = _output;
      final read = CallAudioOutput.read();
      final result =
          await (confirming && defaultTargetPlatform == TargetPlatform.android
              ? read.timeout(_androidReadTimeout)
              : read);
      if (!mounted || manager.sessionEpoch != epoch) return null;
      if (eventsBeforeRead == _routeEvents && identical(previous, _output)) {
        _showOutput(result);
      }
      return _output;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TimeoutException {
      if (kDebugMode) debugPrint('OA 安卓音频设备回读超时');
      return null;
    } finally {
      if (initial && mounted && manager.sessionEpoch == epoch) {
        setState(() => _showInitialSpeaker = false);
      }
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
    final route = ModalRoute.of(context);
    if (route is CallFullScreenRoute && _menuHistory == null) {
      late final LocalHistoryEntry history;
      history = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          if (_menuHistory != history) return;
          _menuHistory = null;
          _menu.hide();
        },
      );
      route.addLocalHistoryEntry(history);
      _menuHistory = history;
    }
    _menu.show();
    unawaited(_refresh());
  }

  /// 关闭浮层时一并移除返回历史，避免下一次返回命中已经关闭的菜单。
  void _hideMenu() {
    final history = _menuHistory;
    if (history == null) {
      _menu.hide();
    } else {
      history.remove();
    }
  }

  /// 连点只替换尚未发送的目标，已交给系统的选择完成后再提交最后一次选择。
  void _requestOutput(String id, {bool fromShortTap = false}) {
    if (!mounted) return;
    final start = _requestedOutput == null;
    // 仅记录内置目标和排队情况，便于真机对照系统路由，不输出外设和通话标识。
    if (kDebugMode && defaultTargetPlatform == TargetPlatform.android) {
      final target = id == 'speaker' || id == 'earpiece' ? id : '外设';
      debugPrint('OA 安卓音频输出${start ? '请求' : '更新'} $target');
    }
    _requestedOutput = (
      id: id,
      epoch: CallManager.instance.sessionEpoch,
      fromShortTap: fromShortTap,
    );
    if (start) unawaited(_applyOutputRequests());
  }

  /// 回包只收尾同场的最后一次意图，旧选择失败时由新的目标接续。
  Future<void> _applyOutputRequests() async {
    final manager = CallManager.instance;
    while (mounted && _requestedOutput != null) {
      final request = _requestedOutput!;
      var success = false;
      try {
        if (manager.sessionEpoch == request.epoch) {
          success = await _select(request.id, request.epoch);
        }
      } catch (error, stack) {
        // SDK 同步抛错或通道返回异常数据时也要收尾，避免所有后续点按只替换目标。
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            context: ErrorDescription('切换通话音频设备时发生异常'),
          ),
        );
      }
      if (!mounted) return;

      // 中间点按已经被覆盖；只在最终目标改变时重新执行设备切换。
      final latest = _requestedOutput;
      if (latest == null ||
          latest.id != request.id ||
          latest.epoch != request.epoch) {
        continue;
      }
      _requestedOutput = null;
      if (!success && manager.sessionEpoch == request.epoch) {
        final message = widget.audioOutputActions == null || latest.fromShortTap
            ? '暂时无法切换音频输出'
            : switch (request.id) {
                'speaker' => '暂时无法切换至扬声器',
                'earpiece' => '暂时无法切换至听筒',
                _ => '暂时无法打开系统音频设备选择',
              };
        AppToast.show(message, context: context);
      }
    }
  }

  /// 原生提交后等实际路由生效；鸿蒙由浮层回读设备，其余移动端使用系统设备通道。
  Future<bool> _select(String id, int epoch) async {
    final manager = CallManager.instance;
    final actions = widget.audioOutputActions;
    final androidConnected =
        actions == null &&
        widget.connected &&
        defaultTargetPlatform == TargetPlatform.android;
    bool isCurrent() =>
        mounted &&
        manager.sessionEpoch == epoch &&
        (!androidConnected || _requestedOutput?.id == id);
    try {
      // 安卓请求被后续点按替换时跳过未执行的兜底，已提交的系统请求仍按顺序收尾。
      if (actions == null) {
        await manager.selectMobileAudioOutput(
          id,
          connected: widget.connected,
          isRequested: androidConnected ? isCurrent : null,
        );
        if (!isCurrent()) return false;
        if (androidConnected && _output?.current == id) return true;
      } else {
        await actions.select(id);
        // 鸿蒙外设由系统面板继续选择，打开面板后即可处理下一次输入。
        if (id == 'selectExternalAudio') return true;
      }

      // 系统更新可能晚于通道回包，保留针对内置设备和蓝牙的原有确认窗口。
      final checks = id == 'speaker' || id == 'earpiece'
          ? _routeChecks
          : _externalRouteChecks;
      for (var attempt = 0; attempt < checks && isCurrent(); attempt++) {
        if (attempt > 0) await Future<void>.delayed(_routeCheckInterval);
        if (!isCurrent()) break;
        if (actions != null) {
          if (widget.speakerOn == (id == 'speaker')) return true;
        } else {
          final output = await _refresh(confirming: true);
          if (output?.current == id) return true;
          // 安卓通道无回包时不再串行等六次，允许重新点按或从菜单选择。
          if (output == null &&
              defaultTargetPlatform == TargetPlatform.android) {
            return isCurrent() && _output?.current == id;
          }
        }
      }
    } on TimeoutException {
      // 系统可能已经切换成功但丢失了提交回包，优先采用同场回执或重新读取。
      if (kDebugMode) debugPrint('OA 安卓音频设备切换超时');
      return actions == null &&
          isCurrent() &&
          (_output?.current == id ||
              (await _refresh(confirming: true))?.current == id);
    } on PlatformException {
      // 内置切换已提交给 SDK，辅助系统指令失败时仍以实际路由确认结果。
      return actions == null &&
          isCurrent() &&
          (await _refresh(confirming: true))?.current == id;
    } on MissingPluginException {
      // 原生插件不可用时保持当前选中项，统一显示失败。
    }
    return false;
  }

  /// 菜单选择提交明确的目标，而不是根据可能滞后的路由反转状态。
  void _selectMenuOutput(String action) {
    _requestOutput(switch (action) {
      'selectSpeaker' => 'speaker',
      'selectEarpiece' => 'earpiece',
      _ => action,
    });
  }

  /// 外设展开时保持菜单锚点，选中具体设备后才提交系统指令。
  void _onMenuSelection(String action) {
    switch (action) {
      case 'selectExternalAudio':
      case 'back':
        setState(() => _showExternalDevices = action == 'selectExternalAudio');
      default:
        _hideMenu();
        _selectMenuOutput(action);
    }
  }

  @override
  Widget build(BuildContext context) {
    final actions = widget.audioOutputActions;
    if (actions != null) {
      return widget.buildSpeaker(
        _speakerOn,
        _toggleSpeaker,
        onLongPress: () => actions.showMenu(_buttonRect(), _selectMenuOutput),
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
          onDismiss: _hideMenu,
        );
      },
      child: widget.buildSpeaker(
        _speakerOn,
        _toggleSpeaker,
        onLongPress: _showMenu,
      ),
    );
  }

  /// 连点从同场上一短按目标反转，实际路由迟到时也能保留最终选择。
  void _toggleSpeaker() {
    if (widget.audioOutputActions == null &&
        _output == null &&
        _initialSpeaker == null) {
      widget.onSpeaker();
      return;
    }
    final request = _requestedOutput;
    final speakerOn =
        request != null &&
            request.fromShortTap &&
            request.epoch == CallManager.instance.sessionEpoch
        ? request.id == 'speaker'
        : _speakerOn;
    _requestOutput(speakerOn ? 'earpiece' : 'speaker', fromShortTap: true);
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
