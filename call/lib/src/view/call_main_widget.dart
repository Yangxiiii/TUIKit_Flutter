import 'dart:async';
import 'dart:math';
import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:tuikit_atomic_x/permission/permission.dart';
import 'package:app_ui/app_ui.dart';
import 'callview/public/float/call_compact_widget.dart';
import 'callview/public/float/call_minimize_button.dart';
import 'callview/public/multi/group_call_compact_widget.dart';
import 'callview/public/multi/group_call_header_actions.dart';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tencent_calls_uikit/src/bridge/voip/fcm_data_sync_handler.dart';
import 'package:tencent_calls_uikit/src/common/utils/foreground_service.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'package:tencent_calls_uikit/src/manager/call_full_screen_route.dart';
import 'package:tencent_calls_uikit/src/view/callview/call_view.dart';

/// 管理通话全屏、应用内小窗和系统画中画，保留 SDK 前台生命周期。
class CallMainWidget extends StatefulWidget {
  /// 路由层提供的浮窗、邀请和恢复动作，不持有第二套通话状态。
  final CallPageCallbacks? callbacks;

  /// 当前路由展示类型，更新时只改变画面形态。
  final CallPageType? callPageType;

  /// 全屏通话资格变化时同步宿主预测性返回，其他展示形态无需监听。
  final VoidCallback? onBackAvailabilityChanged;

  const CallMainWidget({
    super.key,
    this.callbacks,
    this.callPageType,
    this.onBackAvailabilityChanged,
  });

  @override
  State<CallMainWidget> createState() => _CallMainWidgetState();
}

/// 跟随 SDK 页面类型维护浮窗拖动与恢复，生命周期订阅在销毁时解除。
class _CallMainWidgetState extends State<CallMainWidget>
    with WidgetsBindingObserver {
  final GlobalKey _callViewKey = GlobalKey();
  bool isMultiPerson = false;

  /// 当前展示形态，由路由更新，不复制 SDK 通话事实。
  CallPageType? _currentPageType;

  /// 等待路由切换首帧结束后才允许恢复，避免初始化期间重复切换。
  bool _isInitializing = true;

  /// 只在自己的全屏路由上注册，换场或切成小窗时随页面解除。
  CallFullScreenRoute? _backRoute;

  /// SDK 补齐信令、接通或写入未接结果均可能改变是否允许缩小。
  final _minimizeState = Listenable.merge([
    CallStore.shared.state.activeCall,
    CallStore.shared.state.selfInfo,
    GlobalState.instance.groupCall,
  ]);

  double get originWidth =>
      widget.callbacks?.getOriginScreenSize?.call().width ?? 0;
  double get originHeight =>
      widget.callbacks?.getOriginScreenSize?.call().height ?? 0;

  @override
  void initState() {
    _currentPageType = widget.callPageType;
    _isInitializing = true;
    WidgetsBinding.instance.addObserver(this);
    if (widget.onBackAvailabilityChanged != null) {
      _minimizeState.addListener(_refreshBackAvailability);
    }
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      ForegroundService.start();
    }

    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {
          _isInitializing = false;
        });
      }
    });

    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is CallFullScreenRoute && _backRoute != route) {
      _backRoute = route;
      route.prepareMinimize = _prepareBackMinimize;
    }
    _refreshBackAvailability();
  }

  void _refreshBackAvailability() => widget.onBackAvailabilityChanged?.call();

  @override
  void didUpdateWidget(CallMainWidget oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.callPageType != widget.callPageType) {
      _currentPageType = widget.callPageType;
      _isInitializing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {
            _isInitializing = false;
          });
        }
      });
    }
  }

  @override
  void dispose() {
    _backRoute?.prepareMinimize = null;
    if (widget.onBackAvailabilityChanged != null) {
      _minimizeState.removeListener(_refreshBackAvailability);
      _refreshBackAvailability();
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      FcmDataSyncHandler().closeNotificationView();
      ForegroundService.start();
    }
    super.didChangeAppLifecycleState(state);
  }

  @override
  Widget build(BuildContext context) {
    final view = View.of(context);
    final realScreenSize = view.physicalSize / view.devicePixelRatio;
    final mediaSize = MediaQuery.of(context).size;
    final bestWidth = max(mediaSize.width, realScreenSize.width);
    final bestHeight = max(mediaSize.height, realScreenSize.height);
    widget.callbacks?.setOriginScreenSize?.call(Size(bestWidth, bestHeight));

    final pageType = _currentPageType ?? widget.callPageType;

    switch (pageType) {
      case CallPageType.calling:
        return _buildCallingPageWidget();
      case CallPageType.floating:
        return _buildFloatWindowWidget();
      case CallPageType.pip:
        return _buildPipWindowWidget();
      default:
        return _buildCallingPageWidget();
    }
  }

  Widget _buildPipWindowWidget() {
    final pipWidth = MediaQuery.of(context).size.width;
    final pipHeight = MediaQuery.of(context).size.height;
    final scale = originWidth > 0 ? pipWidth / originWidth : 1.0;

    return Scaffold(
      body: SizedBox(
        width: pipWidth,
        height: pipHeight,
        child: Container(
          width: pipWidth,
          height: pipHeight,
          decoration: const BoxDecoration(color: Colors.transparent),
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              size: Size(
                originWidth > 0 ? originWidth : pipWidth,
                originHeight > 0 ? originHeight : pipHeight,
              ),
            ),
            child: ClipRect(
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.center,
                child: OverflowBox(
                  maxWidth: originWidth,
                  maxHeight: originHeight,
                  alignment: Alignment.center,
                  child: CallView(
                    key: _callViewKey,
                    isPipMode: true,
                    enableAITranscriber:
                        GlobalState.instance.enableAITranscriber,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 由外层接收整个悬浮窗的拖动和恢复手势。
  Widget _buildFloatWindowWidget() => Semantics(
        identifier: 'call.restore',
        button: true,
        onTap: _openCallingPage,
        label: AppLocalization.of(context)
            .resolve('chat.uikit.callRestore', '返回通话'),
        child: GestureDetector(
          // 即使腾讯视频区域忽略触摸，点击画面仍能恢复全屏。
          behavior: HitTestBehavior.opaque,
          onTap: _openCallingPage,
          excludeFromSemantics: true,
          onPanUpdate: (details) => widget.callbacks?.onFloatDragUpdate
              ?.call(details, MediaQuery.sizeOf(context)),
          child: _buildCompactContent(),
        ),
      );

  /// 群和临时多人使用可读的白卡，避免将整页控件缩成不可点的小图。
  Widget _buildCompactContent() {
    final call = CallStore.shared.state.activeCall.value;
    final group = GlobalState.instance.groupCall.value != null ||
        call.chatGroupId.isNotEmpty ||
        call.inviteeIds.length > 1;
    if (group) {
      return GroupCallCompactWidget(
          onRestore: _openCallingPage,
          isCurrentPresentation: () =>
              widget.callbacks?.isCurrentPresentation?.call() ?? false);
    }
    return CallCompactWidget(
        onRestore: _openCallingPage,
        isCurrentPresentation: () =>
            widget.callbacks?.isCurrentPresentation?.call() ?? false);
  }

  Widget _buildCallingPageWidget() {
    return AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark),
        child: Scaffold(
          body: SizedBox(
            width: MediaQuery.of(context).size.width,
            height: MediaQuery.of(context).size.height,
            child: Stack(
              children: [
                _buildCallView(),
                _buildHeaderActions(),
              ],
            ),
          ),
        ));
  }

  Widget _buildCallView() {
    return Positioned(
      width: MediaQuery.of(context).size.width,
      height: MediaQuery.of(context).size.height,
      child: CallView(
        key: _callViewKey,
        enableAITranscriber: GlobalState.instance.enableAITranscriber,
        isCurrentPresentation: widget.callbacks?.isCurrentPresentation,
      ),
    );
  }

  Widget _buildFloatingWindowBtnWidget() {
    return GlobalState.instance.enableFloatWindow
        ? CallMinimizeButton(onPressed: _openFloatWindow)
        : const SizedBox();
  }

  /// 群与临时多人使用共享页头，单聊保留原浮窗入口及布局。
  Widget _buildHeaderActions() => ListenableBuilder(
        listenable: Listenable.merge([
          CallStore.shared.state.activeCall,
          CallStore.shared.state.selfInfo,
          GlobalState.instance.groupCall
        ]),
        builder: (context, _) {
          final call = CallStore.shared.state.activeCall.value;
          final self = CallStore.shared.state.selfInfo.value;
          final result = GlobalState.instance.groupCall.value;
          final group = result != null ||
              call.chatGroupId.isNotEmpty ||
              call.inviteeIds.length > 1;
          if (!group) return Stack(children: [_buildFloatingWindowBtnWidget()]);
          final incoming = result?.ended != true &&
              call.inviterId != self.id &&
              self.status == CallParticipantStatus.waiting;
          // 全员未接结果页仍可缩成小卡片，并为下一次重呼选人。
          final showsActions = result?.ended != true || result?.canRetry == true;
          return GroupCallHeaderActions(
              incoming: incoming,
              showMinimize:
                  GlobalState.instance.enableFloatWindow && showsActions,
              showInvite: !incoming && showsActions,
              inviteEnabled: CallManager.instance.canInviteInActiveCall ||
                  result?.canRetry == true,
              onMinimize: _openFloatWindow,
              onInvite: _openInviteUser);
        },
      );
  /// 活跃通话按平台处理权限，可重呼结果直接缩成应用内卡片。
  Future<void> _openFloatWindow({bool Function()? canContinue}) =>
      AppServiceLocator.get<ActionGuard>().singleFlight(
        'tim.call.minimize',
        () async {
          if (canContinue?.call() == false) return;
          // 超时卡片只留在应用内，SDK 媒体已结束，无需系统悬浮权限。
          final result = GlobalState.instance.groupCall.value;
          if (result?.canRetry == true) {
            if (mounted &&
                (_currentPageType ?? CallPageType.calling) ==
                    CallPageType.calling &&
                widget.callbacks?.isCurrentPresentation?.call() == true) {
              widget.callbacks?.onShowFloating?.call();
            }
            return;
          }
          final callId = CallStore.shared.state.activeCall.value.callId;
          if (!_canMinimize(callId)) return;
          if (defaultTargetPlatform == TargetPlatform.android &&
              await Permission.check(PermissionType.systemAlertWindow) !=
                  PermissionStatus.granted) {
            if (!_canMinimize(callId) || canContinue?.call() == false) return;
            // 悬浮窗没有运行时弹窗；直接进入系统专用授权页并在返回时核对权限。
            const permission = PermissionType.systemAlertWindow;
            final status = (await Permission.request([permission]))[permission];
            if (!mounted || !_canMinimize(callId) || canContinue?.call() == false) {
              return;
            }
            if (status == PermissionStatus.permanentlyDenied) {
              await _showFloatPermissionPrompt(
                permission,
                isCurrent: () =>
                    _canMinimize(callId) && canContinue?.call() != false,
              );
            }
            if (status != PermissionStatus.granted) return;
          }
          // 设置页面停留期间，旧通话可能结束或被另一通电话替换。
          if (_canMinimize(callId) && canContinue?.call() != false) {
            widget.callbacks?.onShowFloating?.call();
          }
        },
      );

  /// 将悬浮权限指引显示在通话导航栈顶，返回只关闭指引。
  Future<void> _showFloatPermissionPrompt(
    PermissionType permission, {
    required bool Function() isCurrent,
  }) async {
    if (!mounted || !isCurrent()) return;
    // 宿主 Navigator 位于全屏通话下方，指引必须挂在当前通话的内层路由。
    final navigator = Navigator.of(context);
    final route = DialogRoute<bool>(
      context: context,
      barrierColor: context.appColors.scrim.withValues(alpha: .4),
      barrierDismissible: false,
      builder: (dialogContext) => Permission.buildSettingsPrompt(
        dialogContext,
        permission,
        onCancel: () => Navigator.of(dialogContext).pop(false),
        onConfirm: () => Navigator.of(dialogContext).pop(true),
      ),
    );
    // 原场结束可直接销毁导航栈，释放本次缩小的去重锁。
    final agreed = await Future.any<bool?>([
      navigator.push(route),
      route.completed,
    ]);
    if (agreed == true && mounted && isCurrent()) {
      await Permission.openAppSettings();
    }
  }

  /// 返回取用手势开始时的场次，提交和权限回执均复核仍在可缩小的顶层。
  VoidCallback? _prepareBackMinimize() {
    final epoch = CallManager.instance.sessionEpoch;
    final callId = CallStore.shared.state.activeCall.value.callId;
    final result = GlobalState.instance.groupCall.value;
    final retryId = result?.canRetry == true ? result?.callId : null;
    bool sameCall() {
      if (!mounted ||
          !GlobalState.instance.enableFloatWindow ||
          epoch != CallManager.instance.sessionEpoch ||
          widget.callbacks?.isCurrentPresentation?.call() != true) {
        return false;
      }
      final currentResult = GlobalState.instance.groupCall.value;
      if (retryId != null) {
        return currentResult?.canRetry == true &&
            currentResult?.callId == retryId;
      }
      return currentResult?.ended != true && _canMinimize(callId);
    }

    if (!sameCall()) return null;
    bool stillExposed() =>
        sameCall() &&
        _backRoute?.isCurrent == true &&
        _backRoute?.willHandlePopInternally == false &&
        _backRoute?.isExposed() == true;
    return () {
      if (stillExposed()) {
        unawaited(_openFloatWindow(canContinue: stillExposed));
      }
    };
  }

  /// 只有仍在全屏展示的原通话可以响应最小化。
  bool _canMinimize(String callId) {
    if (!mounted) return false;
    final state = CallStore.shared.state;
    return (_currentPageType ?? CallPageType.calling) == CallPageType.calling &&
        state.activeCall.value.mediaType != null &&
        matchesFloatingCall(
          expectedId: callId,
          call: state.activeCall.value,
          self: state.selfInfo.value,
          isGroup: GlobalState.instance.groupCall.value != null,
          isCurrentPresentation:
              widget.callbacks?.isCurrentPresentation?.call() ?? false,
        );
  }

  void _openInviteUser() {
    widget.callbacks?.onShowInvitePage?.call();
  }

  void _openCallingPage() {
    if (_isInitializing) {
      return;
    }
    widget.callbacks?.onShowCalling?.call();
  }
}
