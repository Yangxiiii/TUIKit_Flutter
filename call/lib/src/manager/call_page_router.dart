import 'dart:async';
import 'dart:math';
import 'dart:io';
import 'package:app_ui/app_ui.dart';
import 'call_full_screen_route.dart';
import '../state/global_state.dart';
import '../state/group_control_state.dart';
import '../tui_call_kit.dart' show GroupCallPickerContact;
import '../common/utils/error_parser.dart';
import 'call_manager.dart';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import '../common/metrics/key_metrics.dart';
import '../view/call_main_widget.dart';
import '../view/call_presentation_theme.dart';
import '../view/outgoing_call_preparation.dart';
import '../view/outgoing_call_scene.dart';
import '../view/callview/public/float/call_compact_widget.dart';
import '../view/callview/public/multi/group_device_open_dialog.dart';
import '../view/callview/public/participant/call_video_view.dart';
import '../view/component/incoming_banner/incoming_banner_widget.dart';
import '../view/component/inviter/invite_user_widget.dart';

/// 仅本机有效场次可占用系统窗口，单聊语音不因异常摄像头状态升级为视频。
String? androidPipCallId({
  required String callId,
  required bool visible,
  required bool accepted,
  required bool ended,
  required bool video,
  required bool group,
}) => visible && accepted && !ended && callId.isNotEmpty && (video || group)
    ? callId
    : null;

enum CallPageType { none, calling, floating, invite, banner, pip }

class CallPageCallbacks {
  final VoidCallback? onShowCalling;
  final VoidCallback? onShowFloating;
  final VoidCallback? onShowPip;
  final VoidCallback? onShowInvitePage;
  final void Function(DragUpdateDetails details, Size screenSize)?
      onFloatDragUpdate;
  final Size Function()? getOriginScreenSize;
  final void Function(Size size)? setOriginScreenSize;

  /// 路由是否仍属于原通话浮层，可在 SDK 尚未分配呼叫标识时校验操作。
  final bool Function()? isCurrentPresentation;

  const CallPageCallbacks({
    this.onShowCalling,
    this.onShowFloating,
    this.onShowPip,
    this.onShowInvitePage,
    this.onFloatDragUpdate,
    this.getOriginScreenSize,
    this.setOriginScreenSize,
    this.isCurrentPresentation,
  });
}

class InviteUserCallbacks {
  final VoidCallback? onShowCalling;

  const InviteUserCallbacks({this.onShowCalling});
}

/// 以单一浮层协调通话、来电横幅与小窗，权限提示只负责引导系统设置。
class CallPageRouter {
  /// 浮层关闭或系统画中画切换时换键，使旧导航栈排队的跳转失效。
  GlobalKey<NavigatorState> _callNavigatorKey = GlobalKey<NavigatorState>();

  /// 仅系统画中画与来源页同帧交接本机预览，普通路由转场可能同时展示两页。
  GlobalKey _localPreviewKey = GlobalKey();

  final NavigatorState? Function() _navigatorGetter;

  /// 告知 Android 宿主是否应将当前返回留给上方的通话导航栈。
  final ValueChanged<bool>? _setHostCallHandlesBack;

  /// 跟随通话导航栈换代，返回提交时核对原来位于最上层的通话子路由。
  late _CallTopRouteObserver _callRoutes =
      _CallTopRouteObserver(_updateHostBackAvailability);

  /// 仅记录当前全屏路由，换场或关闭时随浮层一起清除。
  CallFullScreenRoute? _callingRoute;

  /// 按显示顺序保留宿主权限提示，来电横幅插在提示下方，离场只清理本场提示。
  final _permissionAlerts = <({
    OverlayState host,
    OverlayEntry entry,
    OverlayEntry? coveredCall,
    VoidCallback dismiss,
  })>[];

  /// 当前通话独占主窗口的系统画中画，切场时先撤销旧场次的进入资格。
  final AndroidPipFeature pipController = AndroidPipFeature();

  /// 监听本机接通、场次变化和多人结果，避免只在首次打开页面时判断。
  Listenable? _pipSource;

  /// 仅在资格变化时下发配置，避免成员音量等高频事件反复切换系统开关。
  String? _pipCallId;

  /// 当前通话浮层的实际展示形态。
  CallPageType _currentPageType = CallPageType.none;
  CallPageType getCurrentPageRoute() => _currentPageType;

  CallPageType _pageTypeBeforeInvite = CallPageType.none;

  OverlayEntry? _callOverlayEntry;

  /// 切换通话页或离场前取消所属确认，不干扰后续页面路由。
  VoidCallback? _cancelDeviceOpen;

  bool _hasManuallyShownCalling = false;
  bool _shouldAnimateRect = false;

  Size _originScreenSize = Size.zero;
  Size get originScreenSize => _originScreenSize;
  void setOriginScreenSize(Size size) {
    // Only grow, never shrink — prevents small-window constraints from polluting the value.
    //
    // 只增长，绝不缩小——防止小窗口限制污染数值。
    _originScreenSize = Size(
      max(size.width, _originScreenSize.width),
      max(size.height, _originScreenSize.height),
    );
  }

  /// 应用内小窗遵循当前媒体尺寸，不缩放整个通话页导致文字不可读。
  double get _floatWindowWidth => _isSingleCall
      ? (_isVideoCall ? 98 : CallCompactAudioContent.dimension)
      : 80;
  double get _floatWindowHeight => _isSingleCall
      ? (_isVideoCall ? 211 : CallCompactAudioContent.dimension)
      : 80;

  /// 群及临时多人统一显示 80 像素头像浮窗，两人临时多人以展示快照区分。
  bool get _isSingleCall =>
      GlobalState.instance.groupCall.value == null &&
      CallStore.shared.state.activeCall.value.chatGroupId.isEmpty &&
      CallStore.shared.state.activeCall.value.inviteeIds.length <= 1;
  bool get _isVideoCall =>
      CallStore.shared.state.activeCall.value.mediaType == CallMediaType.video;

  /// 单聊语音和多人状态小窗共用卡片外壳，单聊视频仍直接展示画面。
  bool get _showsCompactCard =>
      _currentPageType == CallPageType.floating &&
      (!_isSingleCall ||
          CallStore.shared.state.activeCall.value.mediaType ==
              CallMediaType.audio);

  /// 保留既有拖动坐标系，共用卡片样式的小窗以状态栏底部定位。
  static const double _initialFloatViewTop = 148.0;

  /// 初始位置对齐聊天右上角；拖动仍由现有路由统一维护。
  double _floatViewTop = _initialFloatViewTop;

  /// 小窗距右侧的逻辑像素偏移，拖动由同一路由持有。
  double _floatViewRight = 8.0;

  NavigatorState? get callNavigator => _callNavigatorKey.currentState;

  /// 准备时占用通话浮层，真实场次接管前不启动媒体、画中画或通话导航。
  final OutgoingCallPreparation? _outgoing;

  CallPageRouter({
    required NavigatorState? Function() navigatorGetter,
    OutgoingCallPreparation? outgoing,
    ValueChanged<bool>? setHostCallHandlesBack,
  }) : _navigatorGetter = navigatorGetter,
       _outgoing = outgoing,
       _setHostCallHandlesBack = setHostCallHandlesBack {
    _outgoing?.addListener(_syncOutgoing);
  }

  /// 已有通话和来电优先，旧准备回调不能修改接管后的浮层。
  OutgoingCallPreview? get _preview =>
      _currentPageType == CallPageType.none ? _outgoing?.preview : null;

  /// 取消或失败时只移除尚未交接的浮层。
  void _syncOutgoing() {
    if (_currentPageType != CallPageType.none) return;
    if (_preview == null) {
      if (_callOverlayEntry != null) _removeCallOverlay();
      return;
    }
    final overlay = _navigatorGetter()?.overlay;
    if (overlay == null || !overlay.mounted) {
      _outgoing?.invalidate();
      return;
    }
    if (_callOverlayEntry == null) {
      SystemChannels.textInput.invokeMethod('TextInput.hide');
      _insertOverlay(overlay);
    } else {
      _callOverlayEntry!.markNeedsBuild();
    }
  }

  /// 首帧直接使用呼叫布局，收到真实场次后在当前浮层挂载通话导航栈。
  void _insertOverlay(OverlayState overlay, {OverlayEntry? below}) {
    _callOverlayEntry = OverlayEntry(
      builder: (_) => CallPresentationTheme(builder: (context) {
        final preview = _preview;
        if (preview != null) return OutgoingCallScene(preview: preview);
        return _buildCallNavigator(context);
      }),
    );
    overlay.insert(_callOverlayEntry!, below: below);
    _updateHostBackAvailability();
  }

  /// 宿主 Navigator 的路由绘制在通话 OverlayEntry 下方，应用公共弹窗才覆盖通话层。
  bool get _hostDialogIsAboveCall => AppDialog.hasInteractiveOverlay;

  /// 全屏通话与选人页共用内层导航，其他展示形态沿用宿主返回。
  bool get _usesCallBack =>
      _preview != null ||
      _currentPageType == CallPageType.calling ||
      _currentPageType == CallPageType.invite;

  /// 呼叫前打开的权限提示在横幅和小窗期间仍能操作，全屏通话会遮住它。
  bool get _hostPermissionExposed =>
      _callOverlayEntry == null ||
      _currentPageType == CallPageType.floating ||
      _currentPageType == CallPageType.banner;

  /// 仅宿主浮层最上方且可见的权限提示参与通话返回。
  VoidCallback? get _visiblePermissionAlert {
    final alert = _permissionAlerts.where((item) => item.host.mounted).lastOrNull;
    if (_hostPermissionExposed ||
        identical(_callOverlayEntry, alert?.coveredCall)) {
      return alert?.dismiss;
    }
    return null;
  }

  bool get _fullScreenExposed =>
      _currentPageType == CallPageType.calling &&
      _visiblePermissionAlert == null &&
      !_hostDialogIsAboveCall;

  /// 捕获当前最上层全屏场次，供返回提交时复核缩小资格。
  VoidCallback? _prepareFullScreenBack() {
    final route = _callingRoute;
    if (!_fullScreenExposed ||
        route == null ||
        !route.isCurrent ||
        route.willHandlePopInternally) {
      return null;
    }
    return route.prepareMinimize?.call();
  }

  /// Android 手势在开始时绑定通话和上层页面，提交只操作当时的返回目标。
  VoidCallback? preparePredictiveBack() {
    final permissionAlert = _visiblePermissionAlert;
    if (_hostDialogIsAboveCall) {
      if (!_usesCallBack && permissionAlert == null) return null;
      // 本次手势由公共弹窗处理，暂不可缩小的通话也不能让底层路由同时接管。
      _setHostCallHandlesBack?.call(true);
      scheduleMicrotask(_updateHostBackAvailability);
      // 公共弹窗结束或换成新弹窗后，旧手势不走系统的普通返回兜底。
      return AppDialog.prepareBack() ?? () {};
    }

    // 权限提示是独立浮层，手势期间被替换时不关闭后来打开的提示。
    if (permissionAlert != null) {
      return () {
        if (!_hostDialogIsAboveCall &&
            identical(_visiblePermissionAlert, permissionAlert)) {
          permissionAlert();
        }
      };
    }

    // 手势开始时固定本次取消动作，提交后原动作自动失效。
    if (_preview != null) return _outgoing!.cancelBeforeSubmit;
    final type = _currentPageType;
    final top = _callRoutes.top;
    final presentation = _callOverlayEntry;
    if (top == null || presentation == null || !_usesCallBack) {
      return null;
    }
    if (top == _callingRoute && !top.willHandlePopInternally) {
      return _prepareFullScreenBack();
    }
    final historyRevision =
        top is CallFullScreenRoute ? top.localHistoryRevision : null;
    // 固定原浮层、子路由和页内菜单，提交前再核对实际顶层。
    return () {
      if (identical(_callOverlayEntry, presentation) &&
          _currentPageType == type &&
          identical(_callRoutes.top, top) &&
          (top is! CallFullScreenRoute ||
              (top.willHandlePopInternally &&
                  top.localHistoryRevision == historyRevision)) &&
          _visiblePermissionAlert == null) {
        unawaited(handleBack());
      }
    };
  }

  /// 系统返回先处理现有上层页面，仅由当前全屏页面决定是否缩小。
  Future<bool> handleBack() async {
    if (_hostDialogIsAboveCall) return false;
    final permissionAlert = _visiblePermissionAlert;
    if (permissionAlert != null) {
      permissionAlert();
      return true;
    }
    // 提交过程中也要消费返回，不能误退底层聊天。
    if (_preview != null) {
      _outgoing!.cancelBeforeSubmit();
      return true;
    }
    final type = _currentPageType;
    final navigator = callNavigator;
    if (navigator == null || !_usesCallBack) return false;
    final route = _callingRoute;
    if (type == CallPageType.calling && route?.isActive != true) return false;
    // 选人、管理页、弹窗和页内历史项先按内层 Navigator 的顺序回退。
    if (type == CallPageType.invite ||
        route?.isCurrent == false ||
        route?.willHandlePopInternally == true) {
      final handled = await navigator.maybePop();
      if (handled &&
          type == CallPageType.invite &&
          navigator == callNavigator &&
          route?.isCurrent == true) {
        _currentPageType = _pageTypeBeforeInvite;
        _pageTypeBeforeInvite = CallPageType.none;
        _callOverlayEntry?.markNeedsBuild();
        _updateHostBackAvailability();
      }
      return handled;
    }
    final action = _prepareFullScreenBack();
    if (action == null) return false;
    action();
    return true;
  }

  /// 当前通话可接收返回时，避免被遮挡的 Android 页面抢到预测性返回。
  void _updateHostBackAvailability() {
    _syncAndroidPip();
    final route = _callingRoute;
    _setHostCallHandlesBack?.call(
      _visiblePermissionAlert != null ||
          _preview != null ||
          _currentPageType == CallPageType.invite ||
          (_currentPageType == CallPageType.calling &&
              (route?.prepareMinimize?.call() != null ||
                  (route?.isActive == true &&
                      (route?.isCurrent == false ||
                          route?.willHandlePopInternally == true)))),
    );
  }

  /// 只在可操作的通话页获取本人同意，到期只关闭该指令自己的弹窗。
  Future<bool?> confirmGroupDeviceOpen(
      GroupControlDevice device, Future<void> cancelled) async {
    final navigator = callNavigator;
    if (_currentPageType != CallPageType.calling ||
        navigator == null ||
        _cancelDeviceOpen != null) {
      return null;
    }
    late final DialogRoute<bool> route;
    void finish(bool agreed) {
      if (navigator.mounted && route.isActive) {
        navigator.removeRoute(route, agreed);
      }
    }

    route = DialogRoute<bool>(
        context: navigator.context,
        barrierDismissible: false,
        builder: (context) =>
            buildGroupDeviceOpenDialog(context, device, finish));
    // 关闭当前确认路由，避免进入小窗时替换到弹窗而非通话页。
    void cancel() => finish(false);
    _cancelDeviceOpen = cancel;
    // 撤销只关闭本次请求创建的路由，避免迟到回调关闭下一次确认。
    unawaited(cancelled.then((_) => cancel()));
    try {
      return await navigator.push(route) == true &&
          _currentPageType == CallPageType.calling;
    } finally {
      if (identical(_cancelDeviceOpen, cancel)) _cancelDeviceOpen = null;
    }
  }

  /// 仅已接通的单聊视频、群聊和临时多人通话可在离开应用时进入系统画中画。
  String? _eligiblePipCall() {
    final state = CallStore.shared.state;
    final call = state.activeCall.value;
    final group = GlobalState.instance.groupCall.value;
    // 选人、权限提示或管理界面覆盖通话时，不把这些内容带到桌面。
    final visible = _currentPageType == CallPageType.pip ||
        ((_currentPageType == CallPageType.floating ||
                (_currentPageType == CallPageType.calling &&
                    _callingRoute?.isCurrent == true)) &&
            _visiblePermissionAlert == null &&
            !_hostDialogIsAboveCall);
    return androidPipCallId(
      callId: call.callId,
      visible: visible,
      accepted: state.selfInfo.value.status == CallParticipantStatus.accept,
      ended: group?.ended == true,
      video: _isVideoCall,
      group: !_isSingleCall || state.allParticipants.value.length > 2,
    );
  }

  /// Android 的启用请求与进入事件分离，旧场次和被遮挡的页面不能抢新路由。
  void _syncAndroidPip() {
    if (_pipSource == null) return;
    final id = _eligiblePipCall();
    if (_pipCallId == id) return;
    _pipCallId = id;
    if (id == null) {
      unawaited(pipController.disable());
      return;
    }
    pipController.onEnterPip = () {
      if (_pipCallId == id && _eligiblePipCall() == id) {
        showPipPage();
      }
    };
    pipController.onLeavePip = () {
      if (_currentPageType == CallPageType.pip && _pipCallId == id) {
        _showPage(CallPageType.calling, isManualSwitch: true);
      }
    };
    unawaited(pipController.enable());
  }

  /// 在真正的通话浮层挂载后订阅，预拨号、来电横幅和其他端不配置主窗口。
  void _watchAndroidPip() {
    if (!Platform.isAndroid ||
        _pipSource != null ||
        _callOverlayEntry == null) {
      return;
    }
    final state = CallStore.shared.state;
    _pipSource = Listenable.merge([
      state.selfInfo,
      state.activeCall,
      state.allParticipants,
      GlobalState.instance.groupCall,
    ])..addListener(_syncAndroidPip);
    _syncAndroidPip();
  }

  /// 可直接替换来电横幅，使群聊接听或系统唤回后的首帧展示完整通话页。
  void showCallingPage({bool replaceIncomingBanner = false}) {
    _showPage(
      CallPageType.calling,
      isManualSwitch: true,
      replaceIncomingBanner: replaceIncomingBanner,
    );
    _watchAndroidPip();
    // 等首帧才准备本机设备，系统来电预建的页面须等 App 真正回到前台。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => prepareVisibleWaitingMedia(),
    );
  }

  /// 回到 OA 时立即创建原通话的全屏路由，并在首帧构建后确认原生窗口可以退出。
  bool restoreLockedCallPage(ValueChanged<bool> onPresented) {
    if (_navigatorGetter()?.overlay?.mounted != true) return false;
    if (_currentPageType != CallPageType.calling) _removeCallOverlay();
    showCallingPage();
    final entry = _callOverlayEntry;
    if (entry == null) return false;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      onPresented(
        identical(entry, _callOverlayEntry) &&
            entry.mounted &&
            _callingRoute?.isCurrent == true,
      );
    });
    binding.ensureVisualUpdate();
    return true;
  }

  /// 全屏页可见后重新核对场次和前台状态，横幅及小窗不触发默认采集。
  void prepareVisibleWaitingMedia() {
    final presentation = _callOverlayEntry;
    if (_currentPageType != CallPageType.calling || presentation == null) return;
    unawaited(CallManager.instance.prepareRingingDevices(
      isVisible: () => identical(presentation, _callOverlayEntry) &&
          _currentPageType == CallPageType.calling,
    ));
  }

  void showFloatingPage() =>
      _showPage(CallPageType.floating, isManualSwitch: true);
  void showPipPage() => _showPage(CallPageType.pip, isManualSwitch: true);

  /// 通话中追加邀请；全员未接时通过同一个宿主选人入口准备下次呼叫。
  void showInvitePage() {
    final callId = CallStore.shared.state.activeCall.value.callId;
    final epoch = CallManager.instance.sessionEpoch;
    final result = GlobalState.instance.groupCall.value;
    if (result case final retry? when retry.canRetry) {
      unawaited(_pickRetryInvitees(retry, epoch));
      return;
    }
    unawaited(_pickInvitees(callId, epoch));
  }

  /// 选人只更新下一次呼叫参数，返回时确认仍在原结果页及登录代次。
  Future<void> _pickRetryInvitees(GroupCallSnapshot result, int epoch) async {
    final context = _callNavigatorKey.currentContext;
    final presentation = _callOverlayEntry;
    final manager = CallManager.instance;
    final retryIds = manager.groupRetryParticipantIds(result.callId);
    if (context == null || presentation == null || retryIds == null) return;
    final text = AppLocalization.of(context);
    final picker = GlobalState.instance.groupMemberPicker;
    if (picker == null) {
      AppToast.show(text.resolve(
          'chat.uikit.groupCallPickerUnavailable', '暂时无法添加成员，请稍后重试'));
      return;
    }
    bool isCurrent() =>
        context.mounted &&
        identical(presentation, _callOverlayEntry) &&
        epoch == manager.sessionEpoch &&
        manager.groupRetryParticipantIds(result.callId) != null;
    try {
      // 原场次已经结束，选人确认后只保存名单，由「重新呼叫」发起新场次。
      final selected = await picker(
          context,
          result.groupId.isEmpty ? null : result.groupId,
          _pickerContacts(retryIds, {result.inviterId}),
          CallManager.maxParticipants - 1);
      if (selected == null || selected.isEmpty || !isCurrent()) return;
      if (manager.saveGroupRetryInvitees(result.callId, selected)) {
        AppToast.show(text.resolve(
            'chat.uikit.groupCallRetryMembersAdded', '已加入下次呼叫名单'));
      }
    } on Object {
      if (isCurrent()) {
        AppToast.show(text.resolve(
            'chat.uikit.groupCallPickerUnavailable', '暂时无法添加成员，请稍后重试'));
      }
    }
  }

  /// 根据本场占位打开宿主选人，返回时按原场次与实时容量提交。
  Future<void> _pickInvitees(String callId, int epoch) async {
    final manager = CallManager.instance;
    final call = CallStore.shared.state.activeCall.value;
    final accountId = LoginStore.shared.loginState.loginUserInfo?.userID;
    final context = _callNavigatorKey.currentContext;
    final presentation = _callOverlayEntry;
    if (context == null || !manager.canInviteInActiveCall) return;
    // 满员仍可查看名单；等待中和已接通的成员一起锁定。
    final occupied = manager.occupiedUserIds;
    final remaining = max(0, CallManager.maxParticipants - occupied.length);
    // 宿主可提供完整组织选人；只有明确群来源才允许退回 SDK 群成员列表。
    final picker = GlobalState.instance.groupMemberPicker;
    if (picker == null) {
      if (call.chatGroupId.isNotEmpty) {
        _pageTypeBeforeInvite = _currentPageType;
        _showPage(CallPageType.invite, isManualSwitch: true);
      } else {
        AppToast.show(AppLocalization.of(context).resolve(
            'chat.uikit.groupCallPickerUnavailable', '暂时无法添加成员，请稍后重试'));
      }
      return;
    }
    bool isCurrent() =>
        context.mounted &&
        identical(presentation, _callOverlayEntry) &&
        epoch == manager.sessionEpoch &&
        accountId == LoginStore.shared.loginState.loginUserInfo?.userID &&
        (callId.isEmpty ||
            callId == CallStore.shared.state.activeCall.value.callId) &&
        manager.canInviteInActiveCall;
    try {
      // 选人完成不能直接邀请：原浮层、账号、场次及代次必须都还有效。
      final selected = await picker(
          context,
          call.chatGroupId.isEmpty ? null : call.chatGroupId,
          _pickerContacts(occupied, occupied),
          remaining);
      if (!context.mounted ||
          !isCurrent() ||
          selected == null ||
          selected.isEmpty) {
        return;
      }
      // 选人期间可能由振铃转为接通，提交使用同一代次中已补齐的信令 ID。
      final result = await manager.invite(selected,
          expectedCallId: CallStore.shared.state.activeCall.value.callId);
      if (!context.mounted || !isCurrent() || result.errorCode == 0) return;
      final text = AppLocalization.of(context);
      AppToast.show(
          result.errorCode == 101010
              ? text.resolve('chat.uikit.groupCallFull', '已达人员上限')
              : ErrorParser.getErrorMessage(result.errorCode, text) ??
                  text.callFailedToInitiateOrJoinCall,
          context: context);
    } catch (_) {
      if (context.mounted && isCurrent()) {
        AppToast.show(
            AppLocalization.of(context).callFailedToInitiateOrJoinCall);
      }
    }
  }

  /// 选人名单以当前占位为准，SDK 资料缺失时使用同场历史快照的姓名和头像。
  List<GroupCallPickerContact> _pickerContacts(
      Set<String> ids, Set<String> lockedIds) {
    final state = CallStore.shared.state;
    final sdk = {
      for (final member in state.allParticipants.value) member.id: member,
      state.selfInfo.value.id: state.selfInfo.value,
    };
    final history = {
      for (final member in GlobalState.instance.groupCall.value?.members ?? [])
        member.id: member,
    };
    return [
      for (final id in ids)
        (
          id: id,
          name: sdk[id]?.name.isNotEmpty == true
              ? sdk[id]!.name
              : history[id]?.name ?? '',
          avatar: sdk[id]?.avatarURL.isNotEmpty == true
              ? sdk[id]!.avatarURL
              : history[id]?.avatarURL,
          locked: lockedIds.contains(id),
        ),
    ];
  }

  void showIncomingBanner() {
    if (_hasManuallyShownCalling) return;
    _showPage(CallPageType.banner, isManualSwitch: false);
  }

  void closeCallingPage() => _hidePage(CallPageType.calling);
  void closeFloatingPage() => _hidePage(CallPageType.floating);
  void closeInvitePage() => _hidePage(CallPageType.invite);
  void closeIncomingBanner() => _hidePage(CallPageType.banner);

  /// 结束通话时先撤销系统小窗，再移除通话浮层，避免露出底层聊天内容。
  void closeAllPage() {
    _removeCallOverlay();
    _hasManuallyShownCalling = false;
    _originScreenSize = Size.zero;
  }

  void dispose() {
    _outgoing?.removeListener(_syncOutgoing);
    _removeCallOverlay();
    _hasManuallyShownCalling = false;
  }

  /// 需要立即展示全屏时替换来电浮层，其他窗口切换沿用原动画。
  void _showPage(
    CallPageType pageType, {
    bool isManualSwitch = false,
    bool replaceIncomingBanner = false,
  }) {
    KeyMetrics.instance.countUV(EventId.wakeup);

    final overlay = _navigatorGetter()?.overlay;
    if (overlay == null) return;
    if (AppLifecycle.instance.currentState.value ==
        AppLifecycleState.detached) {
      return;
    }
    // 宿主路由重建后，旧 Overlay 的提示不能作为新横幅的插入位置。
    final firstAlert =
        _permissionAlerts.where((item) => item.host == overlay).firstOrNull;
    if (_currentPageType == CallPageType.banner &&
        (replaceIncomingBanner ||
            (pageType == CallPageType.calling && firstAlert != null))) {
      // 系统接听可绕过应用内横幅，重建全屏浮层以免沿用权限提示下方的层级。
      _removeCallOverlay();
      _shouldAnimateRect = false;
    }

    if (isManualSwitch &&
        (pageType == CallPageType.calling ||
            pageType == CallPageType.floating ||
            pageType == CallPageType.pip)) {
      _hasManuallyShownCalling = true;
    }

    if (_currentPageType == pageType && _callOverlayEntry != null) {
      _shouldAnimateRect = false;
      _callOverlayEntry?.markNeedsBuild();
      return;
    }

    _cancelDeviceOpen?.call();
    SystemChannels.textInput.invokeMethod('TextInput.hide');

    if (_callOverlayEntry == null) {
      _currentPageType = pageType;
      // 先处理已有权限提示，关闭后原横幅即可响应展开、接听和拒绝。
      _insertOverlay(overlay,
          below: pageType == CallPageType.banner ? firstAlert?.entry : null);
      return;
    }

    // 准备阶段没有内层路由，直接用收到的首个真实场次创建导航栈。
    if (_currentPageType == CallPageType.none) {
      _currentPageType = pageType;
      _callOverlayEntry!.markNeedsBuild();
      _updateHostBackAvailability();
      return;
    }

    final previousPageType = _currentPageType;
    final targetPageType = pageType;
    final navigatorKey = _callNavigatorKey;
    final isFromSmallToFull =
        _isSmallWindow(previousPageType) && !_isSmallWindow(targetPageType);

    if (previousPageType == CallPageType.pip ||
        targetPageType == CallPageType.pip) {
      // 系统已接管窗口尺寸，本帧直接按目标页创建内层导航，避免旧页面再布局一帧。
      // 保留宿主浮层和本机预览，返回资格由新路由挂载时同步。
      _shouldAnimateRect = false;
      _currentPageType = targetPageType;
      _resetCallNavigator();
      _callOverlayEntry?.markNeedsBuild();
    } else if (isFromSmallToFull) {
      // Small window → Fullscreen:
      // Immediately update page type and rebuild overlay, then navigate route.
      //
      // 小窗口 → 全屏：立即更新页面类型并重建覆盖层，然后导航路由。
      _shouldAnimateRect = true;
      _currentPageType = targetPageType;
      _updateHostBackAvailability();
      _callOverlayEntry?.markNeedsBuild();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navigateToPage(targetPageType, navigatorKey);
      });
      // Reset after AnimatedPositioned finishes (250ms), so subsequent
      // rebuilds (e.g. drag updates) use Duration.zero instead of animating.
      //
      // AnimatedPositioned 完成后重置（250毫秒），这样后续重建（例如拖动更新）使用 Duration.zero 而不是动画。
      Future.delayed(const Duration(milliseconds: 250), () {
        _shouldAnimateRect = false;
      });
    } else {
      // Fullscreen → Small window, or same-size switch:
      // Animate when at least one side is not a small window;
      // skip animation for small↔small transitions (e.g. floating → banner).
      //
      // 全屏 → 小窗口，或同尺寸切换：
      //
      // 跳过小↔小过渡动画（例如浮动 → 横幅）。
      _shouldAnimateRect =
          !_isSmallWindow(previousPageType) || !_isSmallWindow(targetPageType);
      _currentPageType = targetPageType;
      _updateHostBackAvailability();
      _callOverlayEntry?.markNeedsBuild();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navigateToPage(targetPageType, navigatorKey);
      });
      if (_shouldAnimateRect) {
        Future.delayed(const Duration(milliseconds: 250), () {
          _shouldAnimateRect = false;
        });
      }
    }
  }

  void _hidePage(CallPageType type) {
    if (_currentPageType != type) return;

    if (type == CallPageType.invite) {
      final navigator = _callNavigatorKey.currentState;
      if (navigator != null && navigator.canPop()) {
        navigator.pop();
        _currentPageType = _pageTypeBeforeInvite;
        _pageTypeBeforeInvite = CallPageType.none;
        _callOverlayEntry?.markNeedsBuild();
        _updateHostBackAvailability();
        return;
      }
    }

    _removeCallOverlay();
  }

  /// 结束、换场和引擎销毁共用同一清理入口。
  void _removeCallOverlay() {
    // 先断开监听，关闭系统窗口产生的迟到事件不再导航。
    if (_pipSource != null) {
      _pipSource!.removeListener(_syncAndroidPip);
      _pipSource = null;
      pipController.onEnterPip = null;
      pipController.onLeavePip = null;
      if (_pipCallId != null) {
        _pipCallId = null;
        unawaited(pipController.disable());
      }
    }
    _cancelDeviceOpen?.call();
    final presentation = _callOverlayEntry;
    if (presentation != null) {
      for (final alert in _permissionAlerts.toList()) {
        if (identical(alert.coveredCall, presentation)) alert.dismiss();
      }
    }
    _callOverlayEntry?.remove();
    _callOverlayEntry = null;
    _localPreviewKey = GlobalKey();
    _resetCallNavigator();
    _currentPageType = CallPageType.none;
    _updateHostBackAvailability();
  }

  /// 只重建通话内部路由，底层聊天及其返回栈继续保留。
  void _resetCallNavigator() {
    _callNavigatorKey = GlobalKey<NavigatorState>();
    _callRoutes = _CallTopRouteObserver(_updateHostBackAvailability);
    _callingRoute = null;
  }

  /// 帧末切页只操作发起切换的原浮层，避免旧场次的动画跳转覆盖新来电。
  void _navigateToPage(
      CallPageType pageType, GlobalKey<NavigatorState> navigatorKey) {
    if (navigatorKey != _callNavigatorKey || pageType != _currentPageType) {
      return;
    }
    final navigator = navigatorKey.currentState;
    if (navigator == null) return;

    final routeName = _getRouteName(pageType);

    if (pageType == CallPageType.invite) {
      navigator.pushNamed(routeName);
    } else {
      // 普通跳转会短暂保留旧页，分别持有预览键，避免两个页面同时挂载同一节点。
      _localPreviewKey = GlobalKey();
      if (!navigator.canPop()) {
        navigator.pushNamed(routeName);
      } else {
        navigator.pushReplacementNamed(routeName);
      }
    }
  }

  String _getRouteName(CallPageType pageType) {
    switch (pageType) {
      case CallPageType.calling:
        return '/calling';
      case CallPageType.floating:
        return '/floating';
      case CallPageType.pip:
        return '/pip';
      case CallPageType.invite:
        return '/invite';
      case CallPageType.banner:
        return '/banner';
      case CallPageType.none:
        return '/';
    }
  }

  /// 在通话主题内建立导航和小窗外壳，子路由及内嵌弹窗均继承同一配色。
  Widget _buildCallNavigator(BuildContext context) {
    final theme = Theme.of(context);
    return _CallOverlayLayout(
      // 同步丢弃被系统画中画打断的浮窗动画，即使目标矩形与还原动画的终点相同。
      key: ObjectKey(_callNavigatorKey),
      rectGetter: _getPageRect,
      borderRadiusGetter: _getPageBorderRadius,
      isAnimatingGetter: () => _shouldAnimateRect,
      showCompactSurface: _showsCompactCard,
      child: Theme(
        // 安卓子页保留普通转场，同一次系统手势由通话路由统一提交。
        data: theme.copyWith(
          pageTransitionsTheme: PageTransitionsTheme(
            builders: {
              ...theme.pageTransitionsTheme.builders,
              TargetPlatform.android: const FadeForwardsPageTransitionsBuilder(),
            },
          ),
        ),
        child: Navigator(
          key: _callNavigatorKey,
          initialRoute: _getRouteName(_currentPageType),
          observers: [_callRoutes],
          onGenerateRoute: _buildRoute,
        ),
      ),
    );
  }

  Rect _getPageRect(Size screenSize, EdgeInsets viewPadding) {
    switch (_currentPageType) {
      case CallPageType.floating:
        final left = screenSize.width - _floatViewRight - _floatWindowWidth;
        final top = _showsCompactCard
            ? viewPadding.top +
                CallCompactAudioContent.topGap +
                (_floatViewTop - _initialFloatViewTop)
            : _floatViewTop - 40;
        return Rect.fromLTWH(left, top, _floatWindowWidth, _floatWindowHeight);
      case CallPageType.banner:
        // 浮层只占横幅及状态栏所需的高度，底层消息页保留交互。
        final bannerHeight = viewPadding.top +
            IncomingBannerContent.topGap +
            IncomingBannerContent.height;
        return Rect.fromLTWH(0, 0, screenSize.width, bannerHeight);
      case CallPageType.calling:
      case CallPageType.invite:
      case CallPageType.pip:
      case CallPageType.none:
        return Rect.fromLTWH(0, 0, screenSize.width, screenSize.height);
    }
  }

  BorderRadius _getPageBorderRadius() {
    switch (_currentPageType) {
      case CallPageType.floating:
        return BorderRadius.circular(12.0);
      case CallPageType.banner:
        return BorderRadius.zero;
      default:
        return BorderRadius.zero;
    }
  }

  bool _isSmallWindow(CallPageType type) {
    return type == CallPageType.floating ||
        type == CallPageType.banner ||
        type == CallPageType.pip;
  }

  void updateFloatPosition(DragUpdateDetails details, Size screenSize) {
    _floatViewRight -= details.delta.dx;
    _floatViewTop += details.delta.dy;
    if (_floatViewTop < 100) {
      _floatViewTop = 100;
    }
    if (_floatViewTop > screenSize.height - 216) {
      _floatViewTop = screenSize.height - 216;
    }
    if (_floatViewRight < 0) {
      _floatViewRight = 0;
    }
    if (_floatViewRight > screenSize.width - 110) {
      _floatViewRight = screenSize.width - 110;
    }
    _callOverlayEntry?.markNeedsBuild();
  }

  /// 创建路由时固定本页预览键，后续重建不读取其他页面已切换的键。
  Widget _callPage(CallPageType type) {
    final full = type == CallPageType.calling;
    final page = CallMainWidget(
      callPageType: type,
      callbacks: _buildCallPageCallbacks(),
      onBackAvailabilityChanged: full ? _updateHostBackAvailability : null,
    );
    if (defaultTargetPlatform != TargetPlatform.android) return page;
    return AndroidCallPreview(
      previewKey: _localPreviewKey,
      child: full
          ? _AndroidCallViewport(
              canEnterPip: () => _eligiblePipCall() != null,
              child: page,
            )
          : page,
    );
  }

  /// 全屏页面负责通话返回，小窗通过各自的路由展示，不接管宿主返回。
  Route<dynamic>? _buildRoute(RouteSettings settings) {
    Widget page;
    bool fullscreenDialog = false;

    switch (settings.name) {
      case '/calling':
        page = _callPage(CallPageType.calling);
        return _callingRoute = CallFullScreenRoute(
          settings: settings,
          isExposed: () => _fullScreenExposed,
          onLocalHistoryChanged: _updateHostBackAvailability,
          builder: (_) => page,
        );
      case '/floating':
        page = _callPage(CallPageType.floating);
        break;
      case '/pip':
        page = _callPage(CallPageType.pip);
        break;
      case '/invite':
        fullscreenDialog = true;
        page = InviteUserWidget(
          callbacks: InviteUserCallbacks(
            onShowCalling: () {
              closeInvitePage();
            },
          ),
        );
        break;
      case '/banner':
        page = SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              IncomingBannerContent.horizontalInset,
              IncomingBannerContent.topGap,
              IncomingBannerContent.horizontalInset,
              0,
            ),
            child: IncomingBannerWidget(
              onShowCalling: () {
                showCallingPage();
              },
              onCloseAll: () => closeAllPage(),
            ),
          ),
        );
        break;
      default:
        page = const SizedBox.shrink();
    }

    final bool noAnimation = settings.name == '/pip';

    final bool isFloating = settings.name == '/floating';

    if (isFloating) {
      return PageRouteBuilder(
        settings: settings,
        // 状态卡片的外壳提供底色，停止绘制后面的全屏通话页。
        opaque: _showsCompactCard,
        pageBuilder: (context, animation, secondaryAnimation) => page,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      );
    }

    if (noAnimation) {
      return PageRouteBuilder(
        settings: settings,
        pageBuilder: (context, animation, secondaryAnimation) => page,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      );
    }

    if (settings.name == '/banner') {
      return PageRouteBuilder(
        settings: settings,
        opaque: false,
        pageBuilder: (context, animation, secondaryAnimation) => page,
        transitionDuration: const Duration(milliseconds: 200),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(opacity: animation, child: child);
        },
      );
    }

    return MaterialPageRoute(
      builder: (context) => page,
      settings: settings,
      fullscreenDialog: fullscreenDialog,
    );
  }

  CallPageCallbacks _buildCallPageCallbacks() {
    final presentation = _callOverlayEntry;
    return CallPageCallbacks(
      onShowCalling: () => showCallingPage(),
      onShowFloating: () => showFloatingPage(),
      onShowPip: () => showPipPage(),
      onShowInvitePage: () => showInvitePage(),
      onFloatDragUpdate: (details, screenSize) =>
          updateFloatPosition(details, screenSize),
      getOriginScreenSize: () => originScreenSize,
      setOriginScreenSize: (size) => setOriginScreenSize(size),
      isCurrentPresentation: () =>
          presentation != null && identical(_callOverlayEntry, presentation),
    );
  }

  /// 引导开启媒体权限，系统设置的跳转结果只决定是否需要展示手动操作指引。
  Future<void> showMediaPermissionAlert(PermissionType type) async {
    final overlay = _navigatorGetter()?.overlay;
    if (overlay == null || !overlay.mounted) return;
    final presentation = _callOverlayEntry;
    final camera = type == PermissionType.camera;
    final goSettings = await _showPermissionAlert(overlay, camera: camera);
    if (!goSettings || !overlay.mounted) return;

    // 呼叫前的提示属于宿主页；通话中弹出的提示仍须核对原场次的浮层。
    if (presentation == null
        ? !_hostPermissionExposed
        : !identical(presentation, _callOverlayEntry)) {
      return;
    }

    // 以点击时的浮层为准，设置跳转失败后不向新通话补弹指引。
    final current = _callOverlayEntry;
    if (!await Permission.openAppSettings() &&
        overlay.mounted &&
        identical(current, _callOverlayEntry)) {
      await _showPermissionAlert(overlay, camera: camera, settingsFailed: true);
    }
  }

  /// 使用公共基础弹窗保留权限类型及设置失败的独立文案，关闭后释放 OverlayEntry。
  Future<bool> _showPermissionAlert(OverlayState overlay,
      {required bool camera, bool settingsFailed = false}) {
    Widget buildAlert(BuildContext context, ValueChanged<bool> finish) {
      if (!settingsFailed) {
        return Material(
          color: context.appColors.scrim.withValues(alpha: .7),
          child: Permission.buildSettingsPrompt(
            context,
            camera ? PermissionType.camera : PermissionType.microphone,
            semanticsIdentifier: 'call.permission',
            onCancel: () => finish(false),
            onConfirm: () => finish(true),
          ),
        );
      }
      // 无法跳转设置时改为手动开启指引，且不再提供跳转按钮。
      final text = AppLocalization.of(context);
      final device = camera ? 'camera' : 'microphone';
      final guide = Platform.isIOS ? 'ios' : 'android';
      final content = text.resolve(
          'chat.uikit.callSettingsGuide.$device.$guide',
          camera
              ? '抱歉，系统未能自动为您打开设置页面。请手动前往系统设置，找到并允许本应用访问摄像头。\n\n操作指引：打开设置→应用管理，找到应用名称→权限，开启摄像头权限。'
              : '抱歉，系统未能自动为您打开设置页面。请手动前往系统设置，找到并允许本应用访问麦克风。\n\n操作指引：打开手机设置→应用管理，找到应用名称→权限，开启麦克风权限。');
      return Material(
        color: context.appColors.scrim.withValues(alpha: .7),
        child: AppAlertDialog(
            title: text.resolve('chat.uikit.callSettingsFailedTitle', '无法自动跳转'),
            content: content,
            semanticsIdentifier: 'call.permission',
            cancelText: text.resolve('chat.uikit.callPermissionLater', '暂不开启'),
            confirmText: text.resolve('chat.uikit.callUnderstood', '我知道了'),
            showCancelButton: false,
            onConfirm: () => finish(false)),
      );
    }

    final navigator = _usesCallBack ? callNavigator : null;
    if (navigator != null) {
      // 全屏和选人页共用弹窗路由，通话换场销毁导航栈时按取消结束。
      late final DialogRoute<bool> route;
      route = DialogRoute<bool>(
        context: navigator.context,
        barrierDismissible: false,
        barrierColor: Colors.transparent,
        useSafeArea: false,
        builder: (context) => buildAlert(context, (result) {
          if (route.isCurrent) navigator.pop(result);
        }),
      );
      return Future.any<bool?>([navigator.push(route), route.completed])
          .then((result) => result ?? false);
    }

    // 呼叫前及小窗仍在宿主上展示整屏提示，记录插入时实际覆盖的通话层。
    final completer = Completer<bool>();
    late final OverlayEntry entry;
    final coveredCall = _callOverlayEntry;
    late final VoidCallback dismiss;
    void finish(bool result) {
      if (completer.isCompleted) return;
      _permissionAlerts.removeWhere((alert) => identical(alert.dismiss, dismiss));
      entry.remove();
      entry.dispose();
      completer.complete(result);
      _updateHostBackAvailability();
    }

    dismiss = () => finish(false);
    // 遮罩阻止触摸，读屏也应只允许操作当前提示。
    entry = OverlayEntry(
      builder: (_) => BlockSemantics(
        child: CallPresentationTheme(
          builder: (context) => buildAlert(context, finish),
        ),
      ),
    );
    overlay.insert(entry);
    _permissionAlerts.add(
      (host: overlay, entry: entry, coveredCall: coveredCall, dismiss: dismiss),
    );
    _updateHostBackAvailability();
    return completer.future;
  }
}

/// 记录单个通话导航栈的顶层路由，浮层拆除后停止参与下一场返回。
final class _CallTopRouteObserver extends NavigatorObserver {
  _CallTopRouteObserver(this._onTopChanged);

  /// 顶层子页变化时，更新宿主页的预测性返回资格。
  final VoidCallback _onTopChanged;

  /// 预测性返回开始和提交时均使用实际顶层路由实例。
  Route<dynamic>? top;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    top = topRoute;
    _onTopChanged();
  }
}

/// 安卓窗口可能先缩小后通知进入，或先通知退出再放大。只保护此时仍在布局的全屏页。
class _AndroidCallViewport extends StatelessWidget {
  const _AndroidCallViewport({required this.canEnterPip, required this.child});

  /// 窗口尺寸变化时按当前场次复核，仅保护可进入系统画中画的全屏通话。
  final bool Function() canEnterPip;

  /// 全屏通话页，保留原有状态和原生视频视图。
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // 超小窗口仍需容纳标题、媒体区及两排操作。等比布局避免过渡帧露出底层聊天，
    // 尺寸足够或无画中画资格时保持原布局，是否切换画中画仍由系统事件决定。
    final window = media.size;
    var size = window;
    if (window.isEmpty) {
      size = const Size(320, 480);
    } else if ((window.width < 320 || window.height < 480) && canEnterPip()) {
      size = window * max(320 / window.width, 480 / window.height);
    }
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox.fromSize(
        size: size,
        child: MediaQuery(data: media.copyWith(size: size), child: child),
      ),
    );
  }
}

/// 用当前路由的几何裁剪通话浮层，保留必要的卡片阴影。
class _CallOverlayLayout extends StatelessWidget {
  /// 按当前窗口的实际尺寸和安全区定位，不使用原始全屏尺寸。
  final Rect Function(Size screenSize, EdgeInsets viewPadding) rectGetter;

  /// 只有应用内浮窗需要裁剪圆角。
  final BorderRadius Function() borderRadiusGetter;

  /// 系统画中画交接时由安卓控制动画。
  final bool Function() isAnimatingGetter;

  /// 状态小窗在导航层之外绘制底色和阴影，避免阴影被路由裁剪。
  final bool showCompactSurface;

  /// 独立于宿主聊天的通话导航栈。
  final Widget child;

  const _CallOverlayLayout({
    super.key,
    required this.rectGetter,
    required this.borderRadiusGetter,
    required this.isAnimatingGetter,
    required this.showCompactSurface,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final screenSize = mq.size;
    final rect = rectGetter(screenSize, mq.viewPadding);
    final borderRadius = borderRadiusGetter();
    final shouldAnimate = isAnimatingGetter();
    final duration =
        shouldAnimate ? const Duration(milliseconds: 250) : Duration.zero;

    return Stack(
      children: [
        AnimatedPositioned(
          duration: duration,
          curve: Curves.easeOutCubic,
          left: rect.left,
          top: rect.top,
          width: rect.width,
          height: rect.height,
          // 统一在导航层外绘制卡片，等待、接通和超时只更新卡片内容。
          child: showCompactSurface
              ? CallCompactAudioSurface(child: child)
              : ClipRRect(borderRadius: borderRadius, child: child),
        ),
      ],
    );
  }
}
