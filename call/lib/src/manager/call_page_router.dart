import 'dart:async';
import 'dart:math';
import 'dart:io';
import 'package:app_ui/app_ui.dart';
import '../state/global_state.dart';
import '../state/group_control_state.dart';
import '../tui_call_kit.dart' show GroupCallPickerContact;
import '../common/utils/error_parser.dart';
import 'call_manager.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import '../common/metrics/key_metrics.dart';
import '../view/call_main_widget.dart';
import '../view/call_presentation_theme.dart';
import '../view/callview/public/float/call_compact_widget.dart';
import '../view/callview/public/multi/group_device_open_dialog.dart';
import '../view/component/incoming_banner/incoming_banner_widget.dart';
import '../view/component/inviter/invite_user_widget.dart';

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
  /// 每次浮层关闭后换键，防止同一帧的新浮层继承上一场的导航栈。
  GlobalKey<NavigatorState> _callNavigatorKey = GlobalKey<NavigatorState>();
  final NavigatorState? Function() _navigatorGetter;
  final AndroidPipFeature pipController = AndroidPipFeature();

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

  CallPageRouter({required NavigatorState? Function() navigatorGetter})
      : _navigatorGetter = navigatorGetter;

  /// 只在可操作的通话页获取本人同意，到期只关闭该指令自己的弹窗。
  Future<bool> confirmGroupDeviceOpen(
      GroupControlDevice device, Duration remaining) async {
    final navigator = callNavigator;
    if (_currentPageType != CallPageType.calling ||
        navigator == null ||
        _cancelDeviceOpen != null) {
      return false;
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
    final expiration = Timer(remaining, cancel);
    try {
      return await navigator.push(route) == true &&
          _currentPageType == CallPageType.calling;
    } finally {
      expiration.cancel();
      _cancelDeviceOpen = null;
    }
  }

  /// 可直接替换来电横幅，使群聊接听或系统唤回后的首帧展示完整通话页。
  void showCallingPage({bool replaceIncomingBanner = false}) {
    pipController.onEnterPip = () {
      if (_currentPageType != CallPageType.none) {
        _showPage(CallPageType.pip, isManualSwitch: true);
      }
    };

    pipController.onLeavePip = () {
      if (_currentPageType != CallPageType.none) {
        _showPage(CallPageType.calling, isManualSwitch: true);
      }
    };

    pipController.enable();
    _showPage(
      CallPageType.calling,
      isManualSwitch: true,
      replaceIncomingBanner: replaceIncomingBanner,
    );
    // 等首帧才准备本机设备，系统来电预建的页面须等 App 真正回到前台。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => prepareVisibleWaitingMedia(),
    );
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

  void closeAllPage() {
    pipController.onEnterPip = null;
    pipController.onLeavePip = null;

    if (pipController.isInPipMode) {
      pipController.closePictureInPicture();
    }

    pipController.disable();
    _removeCallOverlay();
    _hasManuallyShownCalling = false;
    _originScreenSize = Size.zero;
  }

  void dispose() {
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
    if (replaceIncomingBanner && _currentPageType == CallPageType.banner) {
      // 横幅由内层导航管理，换键后首帧直接使用完整通话路由。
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
      _callOverlayEntry = OverlayEntry(
        builder: (_) => CallPresentationTheme(builder: _buildCallNavigator),
      );
      overlay.insert(_callOverlayEntry!);
      return;
    }

    final previousPageType = _currentPageType;
    final targetPageType = pageType;
    final navigatorKey = _callNavigatorKey;
    final isFromSmallToFull =
        _isSmallWindow(previousPageType) && !_isSmallWindow(targetPageType);

    if (isFromSmallToFull) {
      // Small window → Fullscreen:
      // Immediately update page type and rebuild overlay, then navigate route.
      //
      // 小窗口 → 全屏：立即更新页面类型并重建覆盖层，然后导航路由。
      _shouldAnimateRect = true;
      _currentPageType = targetPageType;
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
        return;
      }
    }

    _removeCallOverlay();
  }

  void _removeCallOverlay() {
    _cancelDeviceOpen?.call();
    _callOverlayEntry?.remove();
    _callOverlayEntry = null;
    _callNavigatorKey = GlobalKey<NavigatorState>();
    _currentPageType = CallPageType.none;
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
  Widget _buildCallNavigator(BuildContext _) {
    return _CallOverlayLayout(
      rectGetter: _getPageRect,
      borderRadiusGetter: _getPageBorderRadius,
      isAnimatingGetter: () => _shouldAnimateRect,
      showCompactSurface: _showsCompactCard,
      child: Navigator(
        key: _callNavigatorKey,
        initialRoute: _getRouteName(_currentPageType),
        onGenerateRoute: (settings) {
          return _buildRoute(settings);
        },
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

  Route<dynamic>? _buildRoute(RouteSettings settings) {
    Widget page;
    bool fullscreenDialog = false;

    switch (settings.name) {
      case '/calling':
        page = CallMainWidget(
          callPageType: CallPageType.calling,
          callbacks: _buildCallPageCallbacks(),
        );
        break;
      case '/floating':
        page = CallMainWidget(
          callPageType: CallPageType.floating,
          callbacks: _buildCallPageCallbacks(),
        );
        break;
      case '/pip':
        page = CallMainWidget(
          callPageType: CallPageType.pip,
          callbacks: _buildCallPageCallbacks(),
        );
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

    final bool noAnimation =
        settings.name == '/calling' || settings.name == '/pip';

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
    final camera = type == PermissionType.camera;
    final goSettings = await _showPermissionAlert(overlay, camera: camera);
    if (goSettings && !await Permission.openAppSettings() && overlay.mounted) {
      await _showPermissionAlert(overlay, camera: camera, settingsFailed: true);
    }
  }

  /// 使用公共基础弹窗保留权限类型及设置失败的独立文案，关闭后释放 OverlayEntry。
  Future<bool> _showPermissionAlert(OverlayState overlay,
      {required bool camera, bool settingsFailed = false}) {
    final completer = Completer<bool>();
    late OverlayEntry entry;
    void finish(bool result) {
      entry.remove();
      entry.dispose();
      if (!completer.isCompleted) completer.complete(result);
    }

    // 权限提示单独插入宿主浮层，需在同样的通话主题下读取颜色。
    Widget buildAlert(BuildContext context) {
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

    entry = OverlayEntry(
      builder: (_) => CallPresentationTheme(builder: buildAlert),
    );
    overlay.insert(entry);
    return completer.future;
  }
}

/// 用当前路由的几何裁剪通话浮层，保留必要的卡片阴影。
class _CallOverlayLayout extends StatelessWidget {
  final Rect Function(Size screenSize, EdgeInsets viewPadding) rectGetter;
  final BorderRadius Function() borderRadiusGetter;
  final bool Function() isAnimatingGetter;

  /// 状态小窗在导航层之外绘制底色和阴影，避免阴影被路由裁剪。
  final bool showCompactSurface;
  final Widget child;

  const _CallOverlayLayout({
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
