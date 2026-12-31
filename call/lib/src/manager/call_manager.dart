import 'dart:async';
import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform, kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show queryHasActiveGroupCall;
import '../bridge/bootloader/bootloader.dart';
import '../feature/calling_bell_feature.dart';
import '../common/utils/app_lifecycle.dart';
import '../common/widget/global.dart';
import '../common/utils/error_parser.dart';
import '../common/platform/call_audio_output.dart';
import '../common/platform/call_kit_platform_interface.dart';
import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import '../state/global_state.dart';
import '../state/group_call_metadata.dart';
import '../state/group_control_state.dart';
import 'call_peer_organization.dart';
import 'call_push_channel.dart';
import 'android_group_invite_check.dart';
import 'outgoing_call_status.dart';
import 'group_control_controller.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart'
    show TUIActionCallback, TUIAudioPlaybackDevice, TUICallEngine, TUIError;
import 'package:rtc_room_engine_impl/rtc_room_engine_impl.dart'
    show CallEngineNative, TUICallEngineImpl;

/// 统一校验通话入口、权限及设备操作，SDK 负责信令与通话状态。
class CallManager {
  CallManager._()
    : _switchCameraOverride = null,
      _setAudioRouteOverride = null,
      _androidSubmissionOverride = null;

  /// 测试通过显式依赖验证权限等待、账号切换及 SDK 失败，不连接真实媒体。
  @visibleForTesting
  CallManager.testing({
    required CallStore store,
    required String Function() accountId,
    Future<PermissionType?> Function(CallMediaType)? requestPermission,
    Future<String?> Function(String)? queryGroupTitle,
    Future<void> Function()? suspendGroupDevices,
    DeviceStore? ringingDevices,
    void Function(bool)? switchCamera,
    Future<TUIActionCallback> Function(int)? setBlurBackground,
    void Function(AudioRoute)? setAudioRoute,
    Future<void>? Function()? androidSubmission,
  }) : _storeOverride = store,
       _accountOverride = accountId,
       _permissionOverride = requestPermission,
       _groupTitleOverride = queryGroupTitle,
       _suspendGroupDevicesOverride = suspendGroupDevices ?? (() async {}),
       _ringingDevicesOverride = ringingDevices,
       _switchCameraOverride = switchCamera,
       _setBlurBackgroundOverride = setBlurBackground,
       _setAudioRouteOverride = setAudioRoute,
       _androidSubmissionOverride = androidSubmission;

  /// 当前真实入会的会控入口；无策略时仍允许关闭设备，但不得自行开启。
  GroupControlController? get groupControl =>
      GlobalState.instance.groupControlController;

  /// 群来源、独立多人展示标识或正在加入的场次都必须先同步当前媒体策略。
  bool get _groupPolicyRequired =>
      _joiningCallId != null ||
      GlobalState.instance.groupCall.value?.ended == false ||
      _store.state.activeCall.value.chatGroupId.isNotEmpty ||
      _store.state.activeCall.value.inviteeIds.length > 1;

  /// 在 SDK accept/join 前实际关闭设备；系统接通是否短暂自动采集仍需跨端实测。
  Future<void> _suspendGroupDevices() async {
    if (_suspendGroupDevicesOverride != null) {
      await _suspendGroupDevicesOverride!();
      return;
    }
    await Future.wait([
      // 单项同步抛错时仍须提交另一项关闭。
      Future<void>.sync(() => TUICallEngine.instance.closeMicrophone()),
      Future<void>.sync(() => TUICallEngine.instance.closeCamera()),
    ]);
  }

  static final CallManager _instance = CallManager._();
  static CallManager get instance => _instance;

  CallPageRouter? _pageManager;

  /// 单元测试替身；生产路径始终使用腾讯共享 Store。
  CallStore? _storeOverride;

  /// 测试可改变账号，以验证等待中的操作不会跨账号执行。
  String Function()? _accountOverride;

  /// 测试模拟系统权限弹窗的延迟与拒绝结果。
  Future<PermissionType?> Function(CallMediaType)? _permissionOverride;

  /// 群资料测试入口；正式环境读取腾讯公开 GroupStore。
  Future<String?> Function(String)? _groupTitleOverride;

  /// 测试注入真实关闭动作的延迟或失败，不跳过生产入会前的媒体关闭阶段。
  Future<void> Function()? _suspendGroupDevicesOverride;

  /// 测试记录等待页的采集动作，生产使用当前通话持有的设备。
  DeviceStore? _ringingDevicesOverride;

  /// 测试记录提交给 SDK 的镜头方向，不启动摄像头。
  final void Function(bool)? _switchCameraOverride;

  /// 测试注入腾讯引擎回执，生产使用当前已登录的通话引擎。
  Future<TUIActionCallback> Function(int)? _setBlurBackgroundOverride;

  /// 测试记录 SDK 收到的出音目标，模拟系统和引擎各自持有路由的场景。
  final void Function(AudioRoute)? _setAudioRouteOverride;

  /// 测试可独立阻塞安卓后台提交，模拟 SDK 已接收目标但没有返回的情况。
  final Future<void>? Function()? _androidSubmissionOverride;

  Future<void>? get _androidSubmission => _androidSubmissionOverride == null
      ? CallEngineNative.androidPlaybackSubmitted
      : _androidSubmissionOverride();

  CallStore get _store => _storeOverride ?? CallStore.shared;
  DeviceStore get _devices => _ringingDevicesOverride ?? DeviceStore.shared;

  /// 每次读取当前已登录身份，异步操作前后均以此核对账号。
  String get _accountId =>
      _accountOverride?.call() ??
      LoginStore.shared.loginState.loginUserInfo?.userID ??
      '';

  /// 本地选人与提交共用的总人数上限，含本人及等待接听的成员。
  static const maxParticipants = 9;

  /// SDK 已结束后，群聊或临时多人主叫可以重新发起的展示时长。
  static const _groupResultDuration = Duration(seconds: 10);

  /// 主叫发起有效群通话或独立多人后通知宿主，入会和追加邀请不经过此回调。
  GroupCallStartedHandler? onGroupCallStarted;

  /// 准备页、未接重呼及引擎接通事件共用同一份主叫绑定记录。
  final outgoingBinding = OutgoingCallBinding();

  /// 仅在本轮 SDK 发起尚未回包时接收主叫事件，成员邀请须匹配本次被叫。
  bool Function(String?)? _confirmDialing;

  /// 原生挂断先于本机清场提交。仅同一登录会话内的新呼叫需要等待它的结果。
  Future<bool>? _pendingHangup;

  /// 登出后不再等待旧账号的回执，迟到结果也不能释放新账号的挂断等待。
  void resetHangupWait() => _pendingHangup = null;

  /// 主叫事件可能先于提交回执。已取消时跳过页面、采集和接通绑定。
  bool confirmOutgoing({String? invitee}) =>
      _confirmDialing?.call(invitee) ?? false;

  /// 清理前复核本机 SDK，避免异步查询期间接到的来电被移出房间。
  Future<OutgoingCallDecision> prepareOutgoingStatus(
    String account,
    bool Function() isCurrent,
  ) async {
    final epoch = _deviceEpoch;
    // 本机已经空闲时，腾讯可能仍在撤销邀请。确认后再查询本人的最新占用状态。
    if (_pendingHangup case final pending?) {
      final confirmed = await pending;
      if (!isCurrent() || account != _accountId || epoch != _deviceEpoch) {
        return OutgoingCallDecision.stop;
      }
      if (!confirmed) throw StateError('上一通挂断未确认，请稍后重试');
    }
    final status = outgoingBinding.service;
    if (status == null) return OutgoingCallDecision.ready;
    return status.prepare(
      account,
      () => isCurrent() && epoch == _deviceEpoch && account == _accountId,
      () async => !_isBusy,
    );
  }

  /// 当前登录会话提供的结束群通话接口，退出会话时解绑。
  EndGroupCallIfLastConnected? onEndGroupCallIfLastConnected;

  /// 本人主动结束原群场次的在途确认，SDK 可能先于 HTTP 返回结束原因。
  ({String account, String callId, Future<bool> confirmation})? _groupEndRequest;

  /// 仅让当前账号对应的 SDK 结束事件消费本场请求确认。
  Future<bool>? takeGroupEndConfirmation(String callId) {
    final request = _groupEndRequest;
    if (request == null || request.callId != callId) return null;
    _groupEndRequest = null;
    return request.account == _accountId ? request.confirmation : null;
  }

  /// 重新发起的参数副本，超时后可补选受邀者；不保存已结束的 SDK callId。
  ({
    String accountId,
    List<String> ids,
    CallMediaType mediaType,
    CallParams params,
  })? _lastGroupRequest;

  /// 同场结果页和重呼请求共用截止时间，缩放或请求失败时沿用原计时器。
  ({String callId, Timer timer})? _groupResultExpiration;

  /// 跨发起和加入共用准入锁；不同入口不能把对方的成功结果误当作自己的成功。
  bool _admissionRunning = false;

  /// 同一登录及场次代次的邀请按保存顺序提交，新的选人流程无需等待。
  ({int epoch, Future<void> done})? _pendingInvite;

  /// join 先进入房间再获得媒体类型，仅为当前加入过程补齐设备准备。
  String? _joiningCallId;

  /// 供选人流程核对生命周期；结束、登出及新来电都会使旧代次失效。
  int get sessionEpoch => _deviceEpoch;

  /// 设备准备的异步代次；SDK 在主叫等待时尚未分配 callId，以代次阻止旧结果影响新通话。
  int _deviceEpoch = 0;

  /// 同一参与期间的重复来电事件沿用本轮，结束或退出后允许复用同一个通话标识。
  String? _incomingCallId;

  /// 仅真实安卓群邀请持有，重邀时重新开始复核窗口，避免复用旧名单证据。
  AndroidGroupInviteCheck? _inviteCheck;

  /// 拒接或超时使旧授权、设备准备和接听回包失效，主动重试持有新序号。
  int _answerRevision = 0;

  /// 拒接待回执期间不再接听同一邀请。重试和新一轮使用各自的操作序号。
  int? _rejectingRevision;

  /// 拒接与接通交叉时，以本机真实接通状态触发一次挂断。
  VoidCallback? _endAfterAnswer;

  /// 比原生回执上限多留两秒给平台交接，也保护未提供原生超时的旧实现。
  static const _responseLimit = Duration(seconds: 12);

  /// 接通只完成当前邀请的请求，不接受其他账号、空标识和已结束的状态。
  void confirmIncomingAnswer(String callId) {
    final state = _store.state;
    if (callId.isEmpty || state.activeCall.value.callId != callId ||
        state.selfInfo.value.status != CallParticipantStatus.accept ||
        state.selfInfo.value.id != _accountId ||
        state.activeCall.value.inviterId == _accountId) {
      return;
    }
    AppToast.clear('call.answering');
    _stopInviteCheck();
    if (_storeOverride == null) CallEngineNative.confirmLocalAnswer();
  }

  /// 宿主按当前登录注入的通话前网络自检；登出时清空，避免持有旧会话闭包。
  CallNetworkPrecheck? networkPrecheck;

  /// 执行通话前网络自检：明确断网立即阻断并提示，弱网仅提示不阻断。
  Future<bool> _passNetworkPrecheck({
    required String offlineMessage,
    bool showWeakToast = true,
  }) async {
    final check = networkPrecheck;
    if (check == null) return true;
    CallNetworkPrecheckResult result;
    try {
      result = await check().timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () => CallNetworkPrecheckResult.ok,
      );
    } on Object {
      return true;
    }
    if (result == CallNetworkPrecheckResult.offline) {
      AppToast.show(offlineMessage, semanticsIdentifier: 'tim.call.network');
      return false;
    }
    if (result == CallNetworkPrecheckResult.weak && showWeakToast) {
      AppToast.show(
        '当前网络较差，通话可能出现卡顿',
        semanticsIdentifier: 'tim.call.network',
      );
    }
    return true;
  }

  /// 仅清理本轮的临时监听，主动重试接听表示用户已改变意图。
  void _clearEndIntent() {
    final listener = _endAfterAnswer;
    if (listener != null) _store.state.selfInfo.removeListener(listener);
    _endAfterAnswer = null;
  }

  /// 接听和拒接回包可能都未抵达，监听本机状态并沿用正常离场流程。
  void _watchLateAnswer(String account, String callId, int epoch) {
    _clearEndIntent();
    void check() {
      final state = _store.state;
      if (epoch != _deviceEpoch || account != _accountId ||
          state.activeCall.value.callId != callId ||
          state.selfInfo.value.status == CallParticipantStatus.none) {
        _clearEndIntent();
        return;
      }
      if (state.selfInfo.value.status != CallParticipantStatus.accept) return;
      // 拒接仍可能在途，先释放其回调，防止晚到成功清空已经接通的通话。
      _clearEndIntent();
      if (_storeOverride == null) {
        CallEngineNative.discardCallActions(rejectionOnly: true);
      }
      // 接通通知还会写入成员名单并通知其他观察者，等本轮同步分发完成后再清空原场次。
      scheduleMicrotask(() {
        if (epoch == _deviceEpoch && account == _accountId &&
            state.activeCall.value.callId == callId &&
            state.selfInfo.value.status == CallParticipantStatus.accept) {
          unawaited(hangup());
        }
      });
    }
    _endAfterAnswer = check;
    _store.state.selfInfo.addListener(check);
  }

  /// 当前邀请的信令超时或抛错时允许手动重试，旧操作不向新页面报错。
  Future<bool> _waitForResponse(
    Future<bool> Function() operation, {
    required bool Function() current,
    required String failure,
    bool Function()? alreadyConnected,
    VoidCallback? onFailure,
  }) async {
    // 主动操作优先，旧操作的完成不能解锁新一轮正在接听的邀请。
    final check = _inviteCheck;
    check?.actionChanged(pending: true);
    var succeeded = false;
    try {
      succeeded = await operation().timeout(_responseLimit);
      return succeeded;
    } catch (error) {
      if (!current()) return false;
      if (alreadyConnected?.call() == true) return true;
      onFailure?.call();
      AppServiceLocator.maybeGet<AppLogger>()?.warning(failure, error: error);
      AppToast.show(error is TimeoutException ? '网络响应超时，请重试' : failure);
      return false;
    } finally {
      if (check != null && identical(check, _inviteCheck) && current()) {
        check.actionChanged(pending: false, succeeded: succeeded);
      }
    }
  }

  /// 同一展示中只准备一次，接听和会控可等待已提交的设备操作收尾。
  Future<void>? _ringingDevicePreparation;

  /// 等待操作带场次，换场后接通流程不会等待旧设备结果。
  String? _ringingDeviceCallId;

  /// 记录本场音频路由和接通后麦克风的主动操作，避免默认准备覆盖。
  final Set<String> _selectedDevices = {};

  /// 接通后手动选择立即撤销等待期回退，即使设备 Store 暂未变化也刷新界面。
  final _connectedCameraSelected = ValueNotifier(false);

  /// 接通交接期间保留等待页已经开启的画面，避免设备 Store 短暂回到关闭。
  final _observingConnectedCamera = ValueNotifier(false);

  /// 本机画面与按钮订阅接通交接及手动选择，交接结束后使用 SDK 状态。
  late final Listenable localCameraSelectionChanges = Listenable.merge([
    _connectedCameraSelected,
    _observingConnectedCamera,
  ]);

  /// 等待页只保留已执行成功的设备选择，接通后供单聊准备和多人会控使用。
  final Map<GroupControlDevice, bool> _ringingDeviceChoices = {};

  /// 同一设备操作完成前不重复翻转，接听和会控需要等已提交的采集动作收尾。
  final Map<GroupControlDevice, Future<void>> _ringingDeviceChanges = {};

  /// 接通事件和 Store 状态可能先后到达，同场只登记一次交接观察。
  Future<void>? _connectedCameraSetup;

  /// 手动关闭只等待已提交的镜头恢复，无须等完整观察窗口。
  Future<void>? _connectedCameraReconciliation;

  /// 结束、换场和手动操作时撤掉本次设备监听和计时。
  VoidCallback? _stopConnectedCameraObservation;

  /// 仅在接通后的两秒内处理设备状态乱序，之后由 SDK 和用户决定。
  static const _connectedCameraHandoff = Duration(seconds: 2);

  /// 限制单次系统路由查询耗时，也用于拨号音初始路由的回读间隔。
  static const _audioRouteProbeWindow = Duration(milliseconds: 100);

  /// 安卓系统回调实测可延迟约 670 毫秒，主叫拨号和接通后切换共用确认时限。
  static const _androidRouteConfirmation = CallEngineNative.androidPlaybackTimeout;

  /// 只跟踪本场最后一次手动选择，缩小通话窗口后仍能识别引擎迟到的反向切换。
  StreamSubscription<CallAudioOutput>? _androidRouteWatch;

  /// 安卓主叫的拨号音和等待页共用同一次初始路由，随场次代次失效。
  ({bool speaker, Future<bool> ready})? _androidOutgoingAudio;

  /// SDK 未及时生效时，原生接管的默认路由也需要在离场时归还。
  bool _ownsInitialAndroidAudio = false;

  /// 安卓离场清理排在旧 SDK 请求之后，下一场的出音选择等归还完成再提交。
  Future<void>? _androidAudioCleanup;

  /// 等待页首帧在系统回读前使用本场目标，避免展示上一通的扬声器状态。
  bool? get initialAndroidSpeaker => _androidOutgoingAudio?.speaker;

  /// 按钮和主叫拨号音使用同一份系统确认结果。
  Future<bool>? get initialAndroidAudioReady => _androidOutgoingAudio?.ready;

  /// 本场 iOS 主叫语音在 SDK 发起前选定默认设备，确认结果由按钮和拨号音共用。
  ({String? external, Future<bool>? ready})? _iosOutgoingVoice;

  /// 已调用系统通道兜底时，离场时归还本场持有的音频会话设置。
  bool _ownsInitialIosAudio = false;

  /// iOS 上一场归还系统路由期间，新呼叫要等归还后再查询外设。
  Future<void>? _iosAudioCleanup;

  /// 等系统确认前，语音主叫首帧显示本场默认的非外放状态。
  bool get hasIosOutgoingVoiceRoute => _iosOutgoingVoice != null;

  /// 系统接听成功后由现有音频激活流程恢复设备。
  String? _systemAudioCallId;

  /// 本机接听成功的多人语音场次，仅在 SDK 确认本机接通后消费一次。
  String? _pendingIncomingGroupVoiceRoute;

  /// SDK 的镜头状态可跨通话保留，本场的首次开启和后续重开使用自己的方向。
  bool _isFrontCamera = true;

  /// 单聊和会控均从前置开始，通话内沿用用户最后一次切换的方向。
  bool get isFrontCamera => _isFrontCamera;

  /// 虚化属于本场本机采集，切换画面和最小化时不随成员卡片销毁。
  final _backgroundBlur = ValueNotifier(false);

  /// 通话页立即展示本机选择，腾讯明确返回失败时恢复原状态。
  ValueListenable<bool> get backgroundBlur => _backgroundBlur;

  /// 同一场次可连续切换，只有最近一次操作的失败回执可以回滚按钮。
  int _blurRevision = 0;

  /// 开启后到关闭生效前，挂断时需补发关闭，防止本机效果带入下一场。
  bool _blurNeedsReset = false;

  /// 单聊首次选择虚化后监听本机镜头，通话结束时解除，避免旧选择影响下一场。
  VoidCallback? _stopBlurCameraWatch;

  /// 鸿蒙通话由原生通道持有，当前没有可调用的同等接口。
  bool get supportsBackgroundBlur =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  /// 部分设备先回到空闲，结束回调可能缺失。只结束已登记的来电轮次，避免误伤主叫准备。
  void observeIncomingIdle() {
    if (_incomingCallId != null &&
        _store.state.selfInfo.value.status == CallParticipantStatus.none) {
      invalidateDevicePreparation();
    }
  }

  /// 仅由已通过安卓邀请去重的真实群被叫启动，不改变接听、拒接及加入的准入条件。
  void watchAndroidGroupInvite(String callId, String groupId, String account) {
    final existing = _inviteCheck;
    if (existing != null && existing.callId == callId &&
        existing.groupId == groupId && existing.account == account) {
      existing.restartWindow();
      return;
    }
    _stopInviteCheck();
    final epoch = _deviceEpoch;
    bool stillWaiting() {
      final state = _store.state;
      final call = state.activeCall.value;
      final self = state.selfInfo.value;
      return epoch == _deviceEpoch && account == _accountId && self.id == account &&
          call.callId == callId && call.chatGroupId == groupId &&
          call.mediaType != null && call.inviterId.isNotEmpty && call.inviterId != account &&
          self.status == CallParticipantStatus.waiting;
    }
    if (!stillWaiting()) return;
    // 复用本机结束分发，未接听结果交给同一轮记录处理器。绝不向群里发送挂断或解散。
    _inviteCheck = AndroidGroupInviteCheck(
      groupId: groupId,
      callId: callId,
      account: account,
      stillWaiting: stillWaiting,
      expire: () => CallEngineNative.finishLocalCall(
        callId: callId,
        userId: account,
        groupId: groupId,
        video: _store.state.activeCall.value.mediaType == CallMediaType.video,
        caller: false,
        connected: false,
        duration: 0,
        expiredGroupInvite: true,
      ),
    );
  }

  /// 回前台或原群属性更新时撤销旧查询，未到复核窗口的邀请继续正常振铃。
  void refreshAndroidGroupInvite({String? groupId}) {
    final check = _inviteCheck;
    if (check != null && (groupId == null || groupId == check.groupId)) {
      check.refresh();
    }
  }

  /// 接通、清场和换轮都需作废尚未返回的群属性请求。
  void _stopInviteCheck() {
    _inviteCheck?.dispose();
    _inviteCheck = null;
  }

  /// 新来电、结束及登出使先前尚未完成的设备准备失效。
  void invalidateDevicePreparation({String? incomingCallId, bool newRound = false}) {
    // 只有明确的新批次取代了同场待接邀请，才提前作废上轮按钮。首次收邀保留已开始的设备准备。
    final replacing = newRound && _inviteCheck != null && _incomingCallId == incomingCallId;
    if (!replacing && incomingCallId != null && _incomingCallId == incomingCallId) return;
    _stopInviteCheck();
    _incomingCallId = incomingCallId;
    if (!replacing && incomingCallId != null && _ringingDeviceCallId == incomingCallId) return;
    _clearEndIntent();
    _rejectingRevision = null;
    _answerRevision++;
    GlobalState.instance.answeringCallId.value = null;
    AppToast.clear('call.answering');
    AppToast.clear('call.rejecting');
    if (_storeOverride == null) CallEngineNative.discardCallActions();
    _deviceEpoch++;
    _stopAndroidRouteWatch();
    _stopBlurCameraWatch?.call();
    _stopBlurCameraWatch = null;
    // 关镜头时可能只做过预选，未提交给引擎的选择也必须随场次清空。
    _backgroundBlur.value = false;
    // 已提交的开启即使尚未回执也要清理，避免下一场继续处理本机画面。
    if (_blurNeedsReset) {
      _blurNeedsReset = false;
      unawaited(_writeBackgroundBlur(false));
    }
    _ringingDevicePreparation = null;
    _ringingDeviceCallId = null;
    _androidOutgoingAudio = null;
    _iosOutgoingVoice = null;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final releaseSystemOutput =
        (_ownsInitialAndroidAudio ||
            _ownsInitialIosAudio ||
            _selectedDevices.contains('speaker')) &&
        CallAudioOutput.supported;
    if (android) {
      CallEngineNative.discardQueuedAndroidPlayback();
      final submitted = _androidSubmission;
      if (releaseSystemOutput || submitted != null) {
        final cleanup = _finishAndroidAudioOutput(submitted, releaseSystemOutput);
        _androidAudioCleanup = cleanup;
        unawaited(cleanup.whenComplete(() {
          if (identical(_androidAudioCleanup, cleanup)) {
            _androidAudioCleanup = null;
          }
        }));
      }
    } else if (releaseSystemOutput) {
      final cleanup = _releaseAudioOutput();
      _iosAudioCleanup = cleanup;
      unawaited(cleanup.whenComplete(() {
        if (identical(_iosAudioCleanup, cleanup)) _iosAudioCleanup = null;
      }));
    }
    _ownsInitialAndroidAudio = false;
    _ownsInitialIosAudio = false;
    _selectedDevices.clear();
    _ringingDeviceChoices.clear();
    _ringingDeviceChanges.clear();
    _stopConnectedCameraObservation?.call();
    _connectedCameraSelected.value = false;
    _connectedCameraSetup = null;
    _connectedCameraReconciliation = null;
    _systemAudioCallId = null;
    _pendingIncomingGroupVoiceRoute = null;
    _isFrontCamera = true;
    _joiningCallId = null;
  }

  /// 按顺序归还旧场次的设备，SDK 丢失回执也不能永久阻塞后续通话。
  Future<void> _finishAndroidAudioOutput(
    Future<void>? submitted,
    bool releaseSystemOutput,
  ) async {
    final previous = _androidAudioCleanup;
    if (previous != null) await previous;
    if (submitted != null) await _waitForAndroidSubmission(submitted);
    if (releaseSystemOutput) await _releaseAudioOutput();
  }

  /// 旧宿主没有设备通道时仍可完成 SDK 的离场流程。
  Future<void> _releaseAudioOutput() async {
    try {
      final release = CallAudioOutput.release();
      await (defaultTargetPlatform == TargetPlatform.android
          ? release.timeout(_androidRouteConfirmation)
          : release);
    } catch (error) {
      debugPrint('Call audio output cleanup: $error');
    }
  }

  /// 引擎观察者未就绪时仍由当前通话组件撤销页面、锁屏入口和前台服务。
  CallEventListener? _localEndListener;

  /// 仅在主动结束时暂时静音，复用原生引擎的下一通接通后恢复订阅。
  bool _remoteCallMuted = false;

  /// 路由与结束监听属于同一个组件实例，重新初始化时一起替换。
  void bindPageManager(CallPageRouter pageManager, {CallEventListener? listener}) {
    _pageManager = pageManager;
    _localEndListener = listener;
  }

  Future<CompletionHandler> setSelfInfo(UserProfile userInfo) {
    return LoginStore.shared.setSelfInfo(userInfo: userInfo);
  }

  /// 统一入口合并重复发起，群及临时多人同样使用 45 秒首次邀请。
  Future<CompletionHandler> calls(
    List<String> userIdList,
    CallMediaType callMediaType, [
    CallParams? params,
  ]) => _startCalls(userIdList, callMediaType, params, prepared: false);

  /// 交付主叫准备阶段已确认的权限和群占用结果，仍在信令入口复核账号、名单和本机忙线。
  Future<CompletionHandler> callsPrepared(
    List<String> ids,
    CallMediaType mediaType,
    CallParams params, {
    OutgoingCallCancellation? cancellation,
  }) => _startCalls(ids, mediaType, params,
      prepared: true, cancellation: cancellation);

  Future<CompletionHandler> _startCalls(
    List<String> ids,
    CallMediaType mediaType,
    CallParams? params, {
    required bool prepared,
    OutgoingCallCancellation? cancellation,
  }) => AppServiceLocator.get<ActionGuard>().singleFlight(
    // 重拨不能复用已取消请求的回执，仍由同一准入检查避免并行发起。
    ('tim.call.admission.start', _accountId, cancellation),
    () => _withAdmission(
      () => _calls(ids, mediaType, params,
          prepared: prepared, cancellation: cancellation),
    ),
  );

  /// 校验账号、权限与群占用，输入去重后按包含本人的容量提交。
  Future<CompletionHandler> _calls(
    List<String> userIdList,
    CallMediaType mediaType,
    CallParams? params, {
    required bool prepared,
    OutgoingCallCancellation? cancellation,
  }) async {
    final accountId = _accountId;
    if (accountId.isEmpty) return _failure(-1201, 'Not logged in');
    final ids = userIdList.toSet().toList();
    if (ids.isEmpty ||
        ids.any(
            (id) => id.trim().isEmpty || id != id.trim() || id == accountId)) {
      return _failure(101002, 'Invalid participants');
    }
    if (ids.length + 1 > maxParticipants) {
      return _failure(101010, 'Too many participants');
    }
    if (_isBusy) return _failure(-1203, 'Already in a call');
    // 在权限弹窗前冻结宿主参数，不能被弹窗期间的外部改写改变通话来源。
    final effectiveParams = _copyParams(params ?? CallParams())..timeout = 45;
    final groupId = effectiveParams.chatGroupId;
    final epoch = _deviceEpoch;
    // 重呼名单和结果页共用原有截止时间，权限等待期间也可能关闭。
    final previousRequest = _lastGroupRequest;
    final denied = prepared ? null : await _deniedMediaPermission(mediaType);
    // 权限弹窗期间的新来电、账号切换和结束不能被旧请求覆盖。
    if (accountId != _accountId) return _failure(-1201, 'Login changed');
    if (epoch != _deviceEpoch || _isBusy) {
      return _failure(-1203, 'Call changed');
    }
    if (denied != null) {
      if (denied.status == PermissionStatus.permanentlyDenied) {
        await showMediaPermissionAlert(denied.type);
      }
      return _failure(-1101, 'Media permission denied');
    }
    // 结果页重呼和旧直拨没有准备浮层，普通主叫已经检查过，不能再清理一次。
    if (!prepared && outgoingBinding.service != null) {
      final decision = await prepareOutgoingStatus(
        accountId,
        () => previousRequest == _lastGroupRequest,
      );
      if (decision == OutgoingCallDecision.stop) return SilentCallFailure();
      if (decision == OutgoingCallDecision.busy || _isBusy ||
          epoch != _deviceEpoch || accountId != _accountId) {
        return _failure(-1203, 'Already in a call');
      }
    }
    if (!prepared && groupId.isNotEmpty) {
      // 选人或授权期间其他成员可能已开通话，写入本次场次前查询同一群。
      final active = await queryHasActiveGroupCall(groupId);
      if (accountId != _accountId) return _failure(-1201, 'Login changed');
      if (epoch != _deviceEpoch || _isBusy) {
        return _failure(-1203, 'Call changed');
      }
      if (active == null) return _failure(-3301, 'Group call state unavailable');
      if (active) return _failure(-1203, 'Group already has an active call');
    }
    // 群占用查询也会跨越结果页过期，尚未提交时不能再发起。
    if (!prepared && previousRequest != _lastGroupRequest) {
      return SilentCallFailure();
    }
    // 只有通过准入才开启新代次，展示快照不改变 SDK 有效会话。
    invalidateDevicePreparation();
    final requestEpoch = _deviceEpoch;
    if (defaultTargetPlatform == TargetPlatform.iOS && CallAudioOutput.supported) {
      bool current() =>
          requestEpoch == _deviceEpoch && accountId == _accountId && !_isBusy;
      // 上一场归还音频会话后再发起，避免恢复设置覆盖新场次的语音或视频路由。
      final cleanup = _iosAudioCleanup;
      if (cleanup != null) await cleanup;
      if (!current()) return _failure(-1203, 'Call changed');
      if (mediaType == CallMediaType.audio) {
        // SDK 发起时可能立刻激活本机音频，先为本场选择听筒或保留正在出音的耳机。
        await _selectInitialIosVoiceOutput(current);
      }
      if (!current()) return _failure(-1203, 'Call changed');
    }
    // iOS 音频路由准备期间已退出时，不能再向 SDK 提交邀请。
    if (cancellation?.canceled == true) {
      invalidateDevicePreparation();
      return SilentCallFailure();
    }
    final temporary = GroupCallMetadata.isTemporaryMulti(effectiveParams.userData);
    final isGroup = effectiveParams.chatGroupId.isNotEmpty || ids.length > 1 || temporary;
    final onStarted = onGroupCallStarted;
    // 兼容原先显式接管记录的入口，聊天默认参数也可接入，其他业务的自定义透传保持原样。
    final oaRecords = effectiveParams.isEphemeralCall || effectiveParams.userData.isEmpty || temporary;
    final attemptId = onStarted != null && isGroup && oaRecords
        ? GroupCallMetadata.newAttemptId()
        : null;
    if (attemptId != null) {
      // 聊天入口和宿主选人入口均由 OA 发布多人记录，普通单聊保留 SDK 历史。
      effectiveParams.isEphemeralCall = true;
      effectiveParams.userData =
          GroupCallMetadata.withAttempt(effectiveParams.userData, attemptId);
    }
    final history = GlobalState.instance.groupCallSession;
    final previousResult = history.value;
    final previousExpiration = _groupResultExpiration;
    if (isGroup) {
      _lastGroupRequest = (
        accountId: accountId,
        ids: List.unmodifiable(ids),
        mediaType: mediaType,
        // 重呼时重新读取邀请人的资料，不复用本次即将生成的离线正文。
        params: _copyParams(effectiveParams)
      );
      history.begin(
          attemptId: attemptId,
          callId: '',
          groupId: groupId,
          groupName: GlobalState.instance.groupCallTitle(groupId),
          inviterId: accountId,
          mediaType: mediaType,
          memberIds: [accountId, ...ids]);
    } else {
      _lastGroupRequest = null;
      history.clear();
    }
    // 主叫事件和发起回执先到者确认本次提交。仅在仍属同一账号和设备代次时结束。
    bool current() => accountId == _accountId && requestEpoch == _deviceEpoch;
    var confirmed = false;
    Future<void>? ending;
    void endIfCanceled() {
      if (ending != null || !confirmed || cancellation?.canceled != true || !current()) return;
      outgoingBinding.end();
      // 等当前 SDK 回调写完 Store 再离场，防止回调后半段恢复已清空的状态。
      ending = Future<void>.microtask(() async {
        final active = _store.state.activeCall.value;
        if (!current() || (active.inviterId.isNotEmpty && active.inviterId != accountId)) return;
        await _leaveCurrentCall(confirmedOutgoing: true);
      });
    }
    bool confirm(String? invitee) {
      if (!current() || (invitee != null && !ids.contains(invitee))) return false;
      confirmed = true;
      endIfCanceled();
      return ending != null;
    }
    if (cancellation != null) {
      cancellation.onCancel = () async {
        endIfCanceled();
        await ending;
      };
      _confirmDialing = confirm;
    }
    // 引擎可能在发起回执之前通知接通，先登记请求，再按本次 SDK 结果放行绑定。
    final complete = outgoingBinding.begin(
      accountId,
      () => accountId == _accountId && requestEpoch == _deviceEpoch,
    );
    effectiveParams.offlinePushDescription = callPushDescription(
      accountId,
      mediaType,
      description: effectiveParams.offlinePushDescription,
    );
    final result =
        await _sdkResult(() => _store.calls(ids, mediaType, effectiveParams));
    _confirmDialing = null;
    if (result.errorCode == 0) confirm(null);
    complete(result.errorCode == 0 && ending == null);
    // 先取消后确认时，等待本机离场完成再释放准入，避免重拨读到旧场次。
    if (ending != null) {
      await ending;
      return SilentCallFailure();
    }
    if (accountId != _accountId || requestEpoch != _deviceEpoch) {
      return _failure(-1203, 'Call changed');
    }
    if (result.errorCode != 0) {
      cancellation?.onCancel = null;
      if (_iosOutgoingVoice != null) {
        // 失败的呼叫没有后续等待页，立即清理本场的拨号音和系统路由准备。
        _iosOutgoingVoice = null;
        if (_ownsInitialIosAudio) invalidateDevicePreparation();
      }
      if (isGroup) {
        // 重呼失败可以恢复原结果，已经越过原截止时间的结果不能重新出现。
        final resultExpired = previousExpiration != null &&
            previousExpiration.callId == previousResult?.callId &&
            !previousExpiration.timer.isActive;
        final restoredResult = previousResult?.ended == true && !resultExpired
            ? previousResult
            : null;
        history.value = restoredResult;
        _lastGroupRequest = restoredResult?.canRetry == true ? previousRequest : null;
        if (resultExpired) _pageManager?.closeAllPage();
      }
      if (cancellation?.canceled == true) return SilentCallFailure();
      if (result.errorCode == -1203) return result;
      // 本端空闲时也要识别 SDK 确认的账号占用，单聊没有可用于复核的群属性。
      if (ErrorParser.isAccountBusy(result.errorCode, result.errorMessage)) {
        return _failure(-1203, 'Call already in progress');
      }
      if (groupId.isNotEmpty) {
        // SDK 可能只返回信令失败，复核提交期间是否出现同群通话。
        final active = await queryHasActiveGroupCall(groupId);
        if (accountId != _accountId) return _failure(-1201, 'Login changed');
        if (requestEpoch != _deviceEpoch) {
          return _failure(-1203, 'Call changed');
        }
        if (active == true) {
          return _failure(-1203, 'Group already has an active call');
        }
      }
      return result;
    }
    // 新通话已发起，只释放此前的计时器，避免同步到达的新结束事件被误清理。
    if (previousExpiration != null &&
        identical(previousExpiration.timer, _groupResultExpiration?.timer)) {
      previousExpiration.timer.cancel();
      _groupResultExpiration = null;
    }
    if (attemptId != null && onStarted != null) {
      // 只有 SDK 接受首次呼叫后才生成气泡，IM 发送失败不影响通话生命周期。
      unawaited(
        Future.sync(
          () =>
              onStarted(groupId, accountId, mediaType, List.unmodifiable(ids), attemptId),
        ).catchError((Object error, StackTrace stack) {
          appLogger.error('群通话发起消息发送失败', error: error, stackTrace: stack);
        }),
      );
    }
    return result;
  }

  bool get _isBusy =>
      _store.state.activeCall.value.mediaType != null ||
      _store.state.selfInfo.value.status != CallParticipantStatus.none;

  /// 仅申请主叫所需的设备权限，不等待联网校验或创建场次。
  Future<bool> authorizeOutgoingMedia(CallMediaType mediaType) async {
    final denied = await _deniedMediaPermission(mediaType);
    if (denied == null) return true;
    if (denied.status == PermissionStatus.permanentlyDenied) {
      await showMediaPermissionAlert(denied.type);
    }
    return false;
  }

  /// SDK 尚未下发场次 ID 时，仅本场多人主叫可在等待接听阶段继续邀请。
  bool get canInviteInActiveCall {
    final call = _store.state.activeCall.value;
    final self = _store.state.selfInfo.value;
    final snapshot = GlobalState.instance.groupCall.value;
    if (call.mediaType == null ||
        self.id.isEmpty ||
        self.id != _accountId ||
        snapshot?.ended == true) {
      return false;
    }
    if (self.status == CallParticipantStatus.accept) {
      return call.callId.isNotEmpty;
    }
    return self.status == CallParticipantStatus.waiting &&
        call.inviterId == self.id &&
        (call.chatGroupId.isNotEmpty ||
            call.inviteeIds.length > 1 ||
            (snapshot != null && snapshot.callId == call.callId));
  }

  /// 返回包含本人的占位名单，已接通和仍在等待接听的成员各占一个名额。
  Set<String> get occupiedUserIds {
    final snapshot = GlobalState.instance.groupCall.value;
    final members = {
      if (snapshot != null &&
          !snapshot.ended &&
          snapshot.callId == _store.state.activeCall.value.callId)
        for (final member in snapshot.members) member.id: member.status,
    };
    // 资料回调可能落后于超时等终态事件，旧的等待记录不能恢复已释放的名额。
    return {
      if (_accountId.isNotEmpty) _accountId,
      for (final member in _store.state.allParticipants.value)
        if (member.id.isNotEmpty &&
            (member.status == CallParticipantStatus.accept ||
                (member.status == CallParticipantStatus.waiting &&
                    !members.containsKey(member.id))))
          member.id,
      for (final entry in members.entries)
        if (entry.value == GroupCallMemberStatus.waiting ||
            entry.value == GroupCallMemberStatus.joined)
          entry.key,
    };
  }

  /// 追加邀请只作用于原场次。空 ID 只用于 SDK 尚未分配标识的主叫等待期。
  Future<CompletionHandler> invite(List<String> userIds,
      {required String expectedCallId}) async {
    final accountId = _accountId;
    final epoch = _deviceEpoch;
    if (accountId.isEmpty) return _failure(-1201, 'Not logged in');
    if (_store.state.activeCall.value.callId != expectedCallId ||
        !canInviteInActiveCall) {
      return _failure(101002, 'Call is not active');
    }
    if (userIds.any((id) => id.trim().isEmpty || id != id.trim())) {
      return _failure(101002, 'Invalid participants');
    }
    final requestedIds = userIds.toSet();
    // 排队期间可能补齐初始信令 ID，空 ID 的请求继续由登录账号和场次代次约束。
    bool isCurrent() =>
        accountId == _accountId &&
        epoch == _deviceEpoch &&
        canInviteInActiveCall &&
        (expectedCallId.isEmpty ||
            _store.state.activeCall.value.callId == expectedCallId);
    final pending = _pendingInvite;
    final result = pending?.epoch == epoch
        ? pending!.done.then((_) => _submitInvite(requestedIds, isCurrent))
        : _submitInvite(requestedIds, isCurrent);
    final done = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _pendingInvite = (epoch: epoch, done: done);
    // 只清理本请求登记的尾部，后续批次仍需按顺序提交。
    unawaited(done.then((_) {
      if (identical(_pendingInvite?.done, done)) _pendingInvite = null;
    }));
    return result;
  }

  /// 按送达 SDK 时的占位与场次校验名单，真实成员状态由后续 SDK 事件更新。
  Future<CompletionHandler> _submitInvite(
    Set<String> requestedIds,
    bool Function() isCurrent,
  ) async {
    if (!isCurrent()) return _failure(-1203, 'Call changed');
    // 前一批邀请和其他端可能已占用名额，提交前按最新名单去重并检查上限。
    final occupied = occupiedUserIds;
    final ids = requestedIds.difference(occupied).toList();
    if (ids.isEmpty) return _failure(101002, 'No new participants');
    if (occupied.length + ids.length > maxParticipants) {
      return _failure(101010, 'Too many participants');
    }
    // 排队后真正提交时才生成轮次，同批成员共用一次透传。旧场次的标识不能带入新通话。
    final session = GlobalState.instance.groupCallSession;
    final call = _store.state.activeCall.value;
    final attempt =
        session.value?.callId == call.callId ? session.attemptId : null;
    // 追加邀请由当前操作人署名，媒体类型沿用原场次，不跟随摄像头开关。
    final params = CallParams(
      userData: GroupCallMetadata.newGroupInvite(attempt),
      offlinePushDescription: callPushDescription(_accountId, call.mediaType!),
    );
    final result = await _sdkResult(() => _store.invite(ids, params));
    return isCurrent() ? result : _failure(-1203, 'Call changed');
  }

  /// 加入已有场次。横幅提供跨端复核，权限和媒体等待期间出现新接听时不再提交。
  Future<CompletionHandler> join(String callId, {bool Function()? canJoin}) =>
      AppServiceLocator.get<ActionGuard>().singleFlight(
          ('tim.call.admission.join', _accountId),
          () => _withAdmission(() async {
                final accountId = _accountId;
                if (accountId.isEmpty) return _failure(-1201, 'Not logged in');
                if (callId.trim().isEmpty || callId != callId.trim()) {
                  return _failure(101002, 'Invalid callId');
                }
                // 已确认的占用在申请权限前拦截，保留当前通话的设备和会控。
                bool busy() => _isBusy || canJoin?.call() == false;
                if (busy()) return _failure(-1203, 'Already in a call');
                if (!await _passNetworkPrecheck(
                  offlineMessage: '网络已断开，无法加入通话',
                )) {
                  return _failure(-1101, 'Network offline');
                }
                if (accountId != _accountId) {
                  return _failure(-1201, 'Login changed');
                }
                if (busy()) return _failure(-1203, 'Already in a call');
                // 先申请音频权限；join 的真实媒体类型由后续 SDK 接通事件补齐。
                final epoch = _deviceEpoch;
                final denied = await _deniedMediaPermission(CallMediaType.audio);
                if (accountId != _accountId) {
                  return _failure(-1201, 'Login changed');
                }
                if (epoch != _deviceEpoch || busy()) {
                  return _failure(-1203, 'Call changed');
                }
                if (denied != null) {
                  if (denied.status == PermissionStatus.permanentlyDenied) {
                    await showMediaPermissionAlert(denied.type);
                  }
                  return _failure(-1101, 'Media permission denied');
                }
                // 新场次不携带旧重呼结果，迟到的 SDK 返回只能报告场次已变化。
                invalidateDevicePreparation();
                final requestEpoch = _deviceEpoch;
                _lastGroupRequest = null;
                GlobalState.instance.groupCallSession.clear();
                _joiningCallId = callId;
                final result = await _sdkResult(() async {
                  await _suspendGroupDevices();
                  // 关闭本端设备也跨越原生异步边界，不能让旧加入随后进入新场次。
                  if (accountId != _accountId ||
                      requestEpoch != _deviceEpoch ||
                      _joiningCallId != callId ||
                      busy()) {
                    return _failure(-1203, 'Call changed');
                  }
                  return _store.join(callId);
                });
                if (result.errorCode != 0 && _joiningCallId == callId) {
                  _joiningCallId = null;
                }
                if (accountId != _accountId || requestEpoch != _deviceEpoch) {
                  return _failure(-1203, 'Call changed');
                }
                return result;
              }));

  /// 读取被叫或加入场次的真实群名，迟到结果不能写入其他账号或新场次。
  Future<void> refreshGroupCallTitle() async {
    final call = _store.state.activeCall.value;
    final groupId = call.chatGroupId;
    final callId = call.callId;
    final accountId = _accountId;
    final epoch = _deviceEpoch;
    if (accountId.isEmpty ||
        groupId.isEmpty ||
        callId.isEmpty ||
        GlobalState.instance.groupCallTitle(groupId).isNotEmpty) {
      return;
    }
    await AppServiceLocator.get<ActionGuard>().singleFlight(
        ('tim.call.groupTitle', accountId, epoch, callId, groupId), () async {
      try {
        // 复用腾讯公开群资料查询，不用群 ID 或通话发起人伪造群名称。
        final String? title;
        if (_groupTitleOverride != null) {
          title = await _groupTitleOverride!(groupId);
        } else {
          final result = await GroupStore.shared.getGroupInfo(groupID: groupId);
          title = result.errorCode == 0 && result.groupInfo?.groupID == groupId
              ? result.groupInfo?.groupName
              : null;
        }
        // 查询期间可能结束、登出或进入同群的新通话，缓存和界面必须一起丢弃旧结果。
        if (title == null ||
            title.isEmpty ||
            accountId != _accountId ||
            epoch != _deviceEpoch ||
            _store.state.activeCall.value.callId != callId ||
            _store.state.activeCall.value.chatGroupId != groupId) {
          return;
        }
        GlobalState.instance.setGroupCallTitle(groupId, title);
      } catch (_) {
        // 群资料失败不影响已建立的通话，界面继续使用类型文案。
      }
    });
  }

  /// 返回当前超时结果下次重呼的只读占位名单，含主叫；结果已失效时返回空值。
  Set<String>? groupRetryParticipantIds(String resultCallId) {
    final request = _lastGroupRequest;
    final result = GlobalState.instance.groupCall.value;
    if (_admissionRunning ||
        result?.canRetry != true ||
        result?.callId != resultCallId ||
        request == null ||
        request.accountId != _accountId) {
      return null;
    }
    return Set.unmodifiable({request.accountId, ...request.ids});
  }

  /// 有新增时保存编辑后的重呼名单，原场次的历史结果继续保留。
  bool saveGroupRetryInvitees(String resultCallId, List<String> userIds) {
    final previousIds = groupRetryParticipantIds(resultCallId);
    final request = _lastGroupRequest;
    if (previousIds == null ||
        request == null ||
        userIds.any((id) => id.isEmpty || id != id.trim() || id == request.accountId)) {
      return false;
    }
    // 原来的人可以移出重呼草稿，最终名单仍要包含至少一位新增并为本人留位。
    final nextIds = userIds.toSet();
    if (nextIds.difference(previousIds).isEmpty ||
        nextIds.length + 1 > maxParticipants) {
      return false;
    }
    _lastGroupRequest = (
      accountId: request.accountId,
      ids: List.unmodifiable(nextIds),
      mediaType: request.mediaType,
      params: request.params,
    );
    return true;
  }

  /// 全员未接后的重呼重新创建通话，不能对已经结束的 callId 执行 invite。
  Future<CompletionHandler> retryGroupCall() async {
    final request = _lastGroupRequest;
    if (request == null ||
        request.accountId != _accountId ||
        GlobalState.instance.groupCall.value?.canRetry != true) {
      return _failure(101002, 'Nothing to retry');
    }
    return calls(request.ids, request.mediaType,
        _copyParams(request.params)..roomId = '');
  }

  /// 多人通话全员未接时开始结果页计时，重复结束事件不顺延同一场次。
  void retainGroupCallResult(String callId) {
    final result = GlobalState.instance.groupCall.value;
    if (result == null ||
        !result.canRetry ||
        result.callId != callId ||
        _groupResultExpiration?.callId == callId) {
      return;
    }
    _groupResultExpiration?.timer.cancel();
    final timer = Timer(_groupResultDuration, () {
      _groupResultExpiration = null;
      final current = GlobalState.instance.groupCall.value;
      // 计时期间可能已重呼或收到新邀请，只能关闭原账号的原结果。
      if (current?.canRetry == true &&
          current?.callId == callId &&
          current?.inviterId == result.inviterId &&
          _accountId == result.inviterId) {
        dismissGroupCallResult();
      }
    });
    _groupResultExpiration = (callId: callId, timer: timer);
  }

  /// 结果页关闭只清理展示快照，已经结束的 SDK 会话无需再次挂断。
  void dismissGroupCallResult() {
    if (GlobalState.instance.groupCall.value?.ended != true) return;
    clearGroupRequest();
    _pageManager?.closeAllPage();
  }

  /// 离开结果页、新账号或新来电都废弃原重呼参数及计时器。
  void clearGroupRequest() {
    _groupResultExpiration?.timer.cancel();
    _groupResultExpiration = null;
    _lastGroupRequest = null;
    GlobalState.instance.groupCallSession.clear();
  }

  /// 不改写调用方持有的可变参数，重呼只保留明确公开的 SDK 字段。
  CallParams _copyParams(CallParams params) => CallParams(
      roomId: params.roomId,
      timeout: params.timeout,
      userData: params.userData,
      chatGroupId: params.chatGroupId,
      isEphemeralCall: params.isEphemeralCall,
      cloudRecordPolicy: params.cloudRecordPolicy,
      offlinePushTitle: params.offlinePushTitle,
      offlinePushDescription: params.offlinePushDescription);

  /// 不同入口竞争时返回忙线；所有结束路径都释放锁，异常转换为可展示失败。
  Future<CompletionHandler> _withAdmission(
      Future<CompletionHandler> Function() action) async {
    if (_admissionRunning) return _failure(-1203, 'Call admission in progress');
    _admissionRunning = true;
    try {
      return await _sdkResult(action);
    } finally {
      _admissionRunning = false;
    }
  }

  /// SDK 抛出的异常也转为统一失败结果，调用方才能恢复按钮并展示错误。
  Future<CompletionHandler> _sdkResult(
      Future<CompletionHandler> Function() action) async {
    try {
      return await action();
    } catch (_) {
      return _failure(-3301, 'SDK operation failed');
    }
  }

  /// 本地边界错误沿用 SDK 完成结果契约，统一由调用方展示。
  CompletionHandler _failure(int code, String message) => CompletionHandler()
    ..errorCode = code
    ..errorMessage = message;

  /// 按邀请合并接听。只有从群横幅接听才传入跨端复核，系统来电沿用原接听流程。
  Future<bool> accept({
    bool fromSystem = false,
    bool Function()? canJoin,
    ({String callId, String userId})? lockedCall,
  }) {
    final callId = _store.state.activeCall.value.callId;
    if (lockedCall != null &&
        (lockedCall.callId != callId || lockedCall.userId != _accountId)) {
      return Future.value(false);
    }
    if (_rejectingRevision != null) {
      AppToast.show('正在拒接…', semanticsIdentifier: 'call.rejecting');
      return Future.value(false);
    }
    // 同一轮的在途操作共享结果。权限失败等明确结果会推进序号，允许立即重试。
    return AppServiceLocator.get<ActionGuard>().throttleAsync(
      ('tim.call.accept', _accountId, callId, _deviceEpoch, _answerRevision),
      () {
        final account = _accountId;
        final epoch = _deviceEpoch;
        final revision = _answerRevision;
        bool current() => account == _accountId && epoch == _deviceEpoch &&
            revision == _answerRevision && _activeCallMatching(callId) != null;
        if (!fromSystem && lockedCall == null && current()) {
          GlobalState.instance.answeringCallId.value = callId;
          AppToast.show('正在接听…', semanticsIdentifier: 'call.answering');
        }
        _clearEndIntent();
        return _waitForResponse(
          () => _accept(
            fromSystem: fromSystem,
            lockedCall: lockedCall,
            canJoin: canJoin,
            revision: revision,
            account: account,
          ),
          current: current,
          failure: '接听失败，请重试',
          alreadyConnected: () =>
              _store.state.selfInfo.value.status == CallParticipantStatus.accept,
          onFailure: () {
            if (_systemAudioCallId == callId) {
              _systemAudioCallId = null;
              TUICallKitPlatform.instance.failVoIPAnswer(callId);
            }
          },
        ).whenComplete(() {
          if (epoch == _deviceEpoch && revision == _answerRevision &&
              GlobalState.instance.answeringCallId.value == callId) {
            GlobalState.instance.answeringCallId.value = null;
          }
          if (revision == _answerRevision) _answerRevision++;
        });
      },
      window: _responseLimit,
    );
  }

  /// 校验对应邀请的接听权限，再按单聊或群通话的媒体顺序提交接听。
  Future<bool> _accept({
    required bool fromSystem,
    required bool Function()? canJoin,
    required int revision,
    required String account,
    required ({String callId, String userId})? lockedCall,
  }) async {
    final activeCall = _store.state.activeCall.value;
    final callId = activeCall.callId;
    final mediaType = activeCall.mediaType;
    final self = _store.state.selfInfo.value;
    final waitingEpoch = _deviceEpoch;
    // SDK 接听针对当前邀请，必须先确认本机是仍在等待的被叫。
    if (callId.isEmpty ||
        mediaType == null ||
        (lockedCall != null &&
            (lockedCall.callId != callId || lockedCall.userId != _accountId)) ||
        activeCall.inviterId == self.id ||
        self.status != CallParticipantStatus.waiting) {
      return false;
    }

    if (!await _passNetworkPrecheck(offlineMessage: '网络已断开，无法接听通话')) {
      return false;
    }
    if (waitingEpoch != _deviceEpoch ||
        revision != _answerRevision ||
        account != _accountId ||
        _activeCallMatching(callId) == null ||
        _store.state.selfInfo.value.status != CallParticipantStatus.waiting ||
        canJoin?.call() == false) {
      return false;
    }

    // 锁屏可先接通语音，摄像头授权等回到 App；群视频仍由接通后的会控管理摄像头。
    final deferCameraPermission =
        fromSystem &&
        mediaType == CallMediaType.video &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        !AppLifecycle.instance.isForeground;
    final permissionMediaType =
        fromSystem && (_groupPolicyRequired || deferCameraPermission)
            ? CallMediaType.audio
            : mediaType;
    final canProceed = await _runPermissionGate(
      callId: callId,
      mediaType: permissionMediaType,
      fromSystem: fromSystem,
      checkOnly: lockedCall != null,
      answerRevision: revision,
    );
    bool isStillWaiting() =>
        waitingEpoch == _deviceEpoch && revision == _answerRevision && account == _accountId &&
        _activeCallMatching(callId) != null &&
        _store.state.selfInfo.value.status == CallParticipantStatus.waiting &&
        canJoin?.call() != false;
    if (!canProceed || !isStillWaiting()) return false;

    // 已提交的本地预览必须先收尾，再进入接听的媒体准备阶段。
    await waitForRingingDevices(callId);
    if (!isStillWaiting()) return false;

    // 群通话仍需在接听前关闭已有采集，等会控下发本端策略。
    final isGroup = _groupPolicyRequired;
    final isGroupVoice = isGroup && mediaType == CallMediaType.audio;
    if (isGroup && !await _openDevices(mediaType, preserveSelections: true)) {
      return false;
    }
    if (!isStillWaiting()) return false;

    // 解锁并不会结束仍在响铃的系统会话。App 内接听也需先加入同一个系统 UUID。
    final platform = TUICallKitPlatform.instance;
    final joinedFromApp = !fromSystem && defaultTargetPlatform == TargetPlatform.iOS
        ? await platform.joinIncomingVoIP(callId)
        : null;
    // 同一通话重新受邀时不能通过旧系统动作撤下新一轮的系统窗口。
    if (waitingEpoch != _deviceEpoch || account != _accountId ||
        revision != _answerRevision) {
      return false;
    }
    if (joinedFromApp == false) {
      _showVoIPAnswerFailure(callId);
      return false;
    }
    final usesSystemAudio = fromSystem || joinedFromApp == true;
    if (!usesSystemAudio && !isStillWaiting()) return false;
    if (!usesSystemAudio &&
        !isGroup &&
        !await _openDevices(
          mediaType,
          preserveSelections: true,
          checkPermissionOnly: lockedCall != null,
        )) {
      return false;
    }
    // 原生动作或媒体准备返回时，邀请可能已经取消或由其他设备处理。
    if (!isStillWaiting()) {
      if (joinedFromApp == true) platform.failVoIPAnswer(callId);
      return false;
    }

    // 系统会话先确认信令，再等系统音频激活，单聊才能启动采集。
    final epoch = _deviceEpoch;
    if (usesSystemAudio) _systemAudioCallId = callId;
    // 只在准备完成、确实要提交本机接听时参与单聊归属判断。权限弹窗期间他端仍可正常接听。
    if (_storeOverride == null && !_groupPolicyRequired) {
      CallEngineNative.startDirectAnswer(callId);
    }
    final result = await _store.accept();
    // 挂断意图优先于迟到的接听成功，不能恢复媒体或再次展开界面。
    if (epoch != _deviceEpoch || account != _accountId ||
        revision != _answerRevision) {
      return false;
    }
    final activeId = _store.state.activeCall.value.callId;
    if (activeId != callId) return activeId.isEmpty && result.errorCode == 0;
    // 横幅复用接听时也可能收到账号占用，失败后仍需走下方系统音频清理。
    final busy = canJoin != null &&
        result.errorCode != 0 &&
        ErrorParser.isAccountBusy(result.errorCode, result.errorMessage);
    if (busy && canJoin()) AppToast.show(ErrorParser.joinBusyMessage);
    final accepted = !busy &&
        (usesSystemAudio
            ? _checkSystemAnswer(result, callId: callId)
            : _checkResult(result));
    if (!accepted && epoch == _deviceEpoch && _systemAudioCallId == callId) {
      _systemAudioCallId = null;
    }
    if (joinedFromApp == true && !accepted) platform.failVoIPAnswer(callId);
    if (accepted && !usesSystemAudio) {
      if (isGroupVoice &&
          epoch == _deviceEpoch &&
          _activeCallMatching(callId) != null) {
        _pendingIncomingGroupVoiceRoute = callId;
      }
      // 兼容没有系统接听入口的旧原生插件，接通后再按场次清理横幅。
      platform.dismissIncomingVoIP(callId);
      unawaited(prepareConnectedCallDevices(callId));
    }
    if (accepted && usesSystemAudio) {
      bool isCurrent() =>
          epoch == _deviceEpoch && _activeCallMatching(callId) != null;
      if (!isCurrent()) return accepted;
      // 每场接听成功都同步系统；多人语音的默认出音等系统激活后再设置。
      platform.confirmVoIPAnswer(callId);
      if (isGroup) {
        if (isGroupVoice) {
          unawaited(_prepareSystemGroupVoiceRoute(platform, callId, epoch));
        }
        return accepted;
      }
      final audioReady = await platform.waitForVoIPAudio(callId);
      if (revision != _answerRevision || account != _accountId) return false;
      if (isCurrent() && audioReady) {
        await _openDevices(
          mediaType,
          waitForCameraForeground: true,
          checkDeferredCameraPermission: deferCameraPermission,
        );
      } else if (isCurrent()) {
        AppServiceLocator.maybeGet<AppLogger>()?.warning('iOS 系统通话音频尚未激活');
      }
    }
    return accepted;
  }

  /// 系统音频激活和 SDK 接通可能先后到达，等同一邀请满足两项后再设置路由。
  Future<void> _prepareSystemGroupVoiceRoute(
    TUICallKitPlatform platform,
    String callId,
    int epoch,
  ) async {
    try {
      if (!await platform.waitForVoIPAudio(callId) ||
          epoch != _deviceEpoch ||
          _activeCallMatching(callId) == null) {
        return;
      }
      _pendingIncomingGroupVoiceRoute = callId;
      await prepareConnectedCallDevices(callId);
    } catch (error) {
      AppServiceLocator.maybeGet<AppLogger>()?.warning(
        '等待多人语音系统音频失败',
        error: error,
      );
    }
  }

  /// 仅 SDK 接听信令失败才显示接听错误，保留错误码供排查。
  bool _checkSystemAnswer(CompletionHandler result, {required String callId}) {
    if (result.errorCode == 0) return true;
    AppServiceLocator.maybeGet<AppLogger>()?.warning(
      'iOS VoIP 接听失败（SDK ${result.errorCode}）',
      error: result.errorMessage,
    );
    _showVoIPAnswerFailure(callId);
    return false;
  }

  /// 系统动作或信令失败时，仅在原邀请仍有效的界面上提示重试。
  void _showVoIPAnswerFailure(String callId) {
    final context = Bootloader.instance.navigator?.context;
    if (context != null && _activeCallMatching(callId) != null) {
      AppToast.show(
        AppLocalization.of(context).resolve(
          'chat.uikit.callFailedToAccept',
          '接听失败，请重试',
        ),
        context: context,
      );
    }
  }

  /// 每次离场都结束本地轮次；群内重新受邀即使复用通话标识也不复用旧请求。
  Object _endActionKey(String action) {
    final callId = _store.state.activeCall.value.callId;
    return (action, _accountId, callId, _deviceEpoch);
  }

  /// 红色按钮按实时状态选择拒接或挂断，接听准备未结束时也立即受理。
  Future<bool> reject() {
    final state = _store.state;
    if (state.selfInfo.value.status == CallParticipantStatus.accept) return hangup();
    final callId = state.activeCall.value.callId;
    if (callId.isEmpty || state.selfInfo.value.status != CallParticipantStatus.waiting ||
        state.activeCall.value.inviterId == state.selfInfo.value.id) {
      return Future.value(false);
    }
    // 先作废尚未完成的接听，后续同轮拒接共享这一次结果。
    final revision = _rejectingRevision ??= ++_answerRevision;
    if (GlobalState.instance.answeringCallId.value == callId) {
      GlobalState.instance.answeringCallId.value = null;
    }
    return AppServiceLocator.get<ActionGuard>().throttleAsync(
      (_endActionKey('tim.call.reject'), revision),
      () {
        final epoch = _deviceEpoch;
        final account = _accountId;
        bool current() => epoch == _deviceEpoch && account == _accountId &&
            revision == _answerRevision && state.activeCall.value.callId == callId;
        _watchLateAnswer(account, callId, epoch);
        if (_storeOverride == null) {
          CallingBellFeature.instance.silenceIncomingCall(callId);
        }
        AppToast.show('正在拒接…', semanticsIdentifier: 'call.rejecting');
        return _waitForResponse(() async {
          final result = await _store.reject();
          // 引擎可能先结束并撤销回调，已回到空闲的本机无需重复拒接。
          if (!current() || state.selfInfo.value.status == CallParticipantStatus.accept) {
            return result.errorCode == 0 ||
                (account == _accountId && state.selfInfo.value.status == CallParticipantStatus.none);
          }
          if (result.errorCode != 0) AppToast.show('拒接失败，请重试');
          return result.errorCode == 0;
        }, current: current, failure: '拒接失败，请重试').whenComplete(() {
          if (_rejectingRevision == revision) _rejectingRevision = null;
        });
      },
      window: _responseLimit,
    );
  }

  /// 接听系统电话后结束原生监听绑定的已接通场次，忽略旧场次的迟到事件。
  Future<void> endForSystemPhone(String callId) async {
    final active = _store.state.activeCall.value;
    // iOS 原生监听覆盖语音和视频，Android 继续只处理语音场次。
    final supportsMedia = active.mediaType == CallMediaType.audio ||
        (defaultTargetPlatform == TargetPlatform.iOS &&
            active.mediaType == CallMediaType.video);
    if (callId.isEmpty ||
        callId != active.callId ||
        !supportsMedia ||
        _store.state.selfInfo.value.status != CallParticipantStatus.accept) {
      return;
    }
    await hangup(transferHost: false);
  }

  /// SDK 只报告唯一对端离开时，结束仍接通的原单聊；返回是否应撤下本场界面。
  Future<bool> endIfPeerLeft(String userId) async {
    final state = _store.state;
    final callId = state.activeCall.value.callId;
    final account = _accountId;
    final epoch = _deviceEpoch;
    bool isSameDirectCall() {
      final call = state.activeCall.value;
      final self = state.selfInfo.value;
      return epoch == _deviceEpoch &&
          account == _accountId &&
          self.id == account &&
          self.status == CallParticipantStatus.accept &&
          call.callId == callId &&
          call.mediaType != null &&
          call.chatGroupId.isEmpty &&
          call.inviteeIds.length == 1 &&
          !_groupPolicyRequired &&
          CallPeerOrganization.peerId(call, self.id) == userId;
    }

    if (callId.isEmpty ||
        userId.isEmpty ||
        account.isEmpty ||
        userId == account ||
        !isSameDirectCall()) {
      return false;
    }
    // 优先让正常结束回调收尾；一秒后仍只有本人才补发挂断，不凭静音或断网推断离场。
    await Future<void>.delayed(const Duration(seconds: 1));
    if (!isSameDirectCall() ||
        state.allParticipants.value.any((member) => member.id != account)) {
      return false;
    }
    if (!await hangup()) return false;
    // SDK 成功回包可先清空场次；期间进入新通话或已收到结束回调时交给各自的路由。
    final current = state.activeCall.value;
    return epoch == _deviceEpoch &&
        account == _accountId &&
        (current.callId == callId || current.mediaType == null);
  }

  /// 本人确认离开后立即结束本机场次；到期和系统电话沿用独立的自动结束流程。
  Future<bool> hangup({bool transferHost = true}) {
    if (!transferHost) return _endAutomatically();
    return _leaveCurrentCall();
  }

  /// 准备页取消时引擎可能已确认呼出但尚无场次标识，此时也要提交一次挂断。
  Future<bool> _leaveCurrentCall({bool confirmedOutgoing = false}) {
    return AppServiceLocator.get<ActionGuard>().singleFlight(
      _endActionKey('tim.call.end'),
      () async {
        final state = _store.state;
        final call = state.activeCall.value;
        final self = state.selfInfo.value;
        final callId = call.callId;
        // 离场同步清空状态后，同帧残留的按钮事件不能再次向引擎提交挂断。
        if (!confirmedOutgoing && callId.isEmpty && call.mediaType == null &&
            self.status == CallParticipantStatus.none) {
          return true;
        }
        final account = _accountId;
        final epoch = _deviceEpoch;
        final connected = self.status == CallParticipantStatus.accept;
        _answerRevision++;
        GlobalState.instance.answeringCallId.value = null;
        _clearEndIntent();

        // 仍持有本场名单时投递交接、登记解散请求，交接与服务端裁决都不阻塞本人。
        _leaveStep('主持交接', () {
          final controller = groupControl;
          if (controller != null && controller.value.callId == callId &&
              controller.value.canManage) {
            controller.prepareImmediateLeave();
          }
        });
        _leaveStep('群通话结束请求', () => _endGroupIfLastConnected(account, callId));
        if (account != _accountId || epoch != _deviceEpoch ||
            callId != state.activeCall.value.callId) {
          return account == _accountId && state.activeCall.value.mediaType == null;
        }

        // 先登记回执再同步通知本机离场。关页和停采集不等待网络，只有重拨需要等。
        final pending = _pendingHangup = _submitHangup();
        unawaited(pending.then((_) {
          if (identical(_pendingHangup, pending)) _pendingHangup = null;
        }));
        _leaveStep('关闭本机采集', _suspendGroupDevices);
        if (_storeOverride == null) {
          // 取消呼出和对端接听可能交叉，本机尚未收到接通事件时也要停收远端流。
          _remoteCallMuted = true;
          _leaveStep('停止远端播放',
              () => TUICallKitPlatform.instance.setRemoteCallMuted(true));
          _leaveStep('本机离场通知', () {
            CallEngineNative.finishLocalCall(
              callId: callId,
              userId: account,
              groupId: call.chatGroupId,
              video: call.mediaType == CallMediaType.video,
              caller: call.inviterId == account,
              connected: connected,
              duration: call.duration.toInt(),
            );
          });
          // 正常派发会同步更新设备代次。只收到其他观察者通知时补走同一结束流程。
          if (epoch == _deviceEpoch && account == _accountId &&
              (state.activeCall.value.callId == callId ||
                  state.activeCall.value.mediaType == null)) {
            _leaveStep('本机页面清理', () {
              _localEndListener?.onCallEnded?.call(
                callId,
                call.mediaType ?? CallMediaType.audio,
                connected ? CallEndReason.hangup : CallEndReason.canceled,
                account,
              );
            });
          }
        }
        // 尚未绑定组件时也要收尾预约和录制，正常结束监听已经接管的场次不再重复处理。
        if (epoch == _deviceEpoch && account == _accountId) {
          final session = GlobalState.instance.groupCallSession;
          finishGroupRecording(callId, reservationKey: session.recordingReservationKey);
        }
        return true;
      },
    );
  }

  /// 下一通已接通后再恢复远端音视频，旧信令超时或失败不会改变播放状态。
  void restoreRemotePlayback() {
    if (!_remoteCallMuted) return;
    _remoteCallMuted = false;
    _leaveStep('恢复远端播放',
        () => TUICallKitPlatform.instance.setRemoteCallMuted(false));
  }

  /// 每项都立即启动，隔离同步异常和异步失败，日志不写入通话标识或成员资料。
  void _leaveStep(String name, FutureOr<void> Function() action) {
    unawaited(Future<void>.sync(action).catchError((Object error) {
      AppServiceLocator.maybeGet<AppLogger>()
          ?.warning('通话$name失败（${error.runtimeType}）');
    }));
  }

  /// 主动挂断只发一次，回包只供重拨判断，不经由可能清空新场次的通话状态对象。
  Future<bool> _submitHangup() async {
    try {
      if (_storeOverride != null) return (await _store.hangup()).errorCode == 0;
      final engine = TUICallEngine.instance;
      final result = await (engine is TUICallEngineImpl
          ? engine.hangupForLocalExit()
          : engine.hangup());
      if (result.code == TUIError.success) return true;
      AppServiceLocator.maybeGet<AppLogger>()
          ?.warning('本机已挂断，信令未确认（${result.code}）');
    } on Object catch (error) {
      AppServiceLocator.maybeGet<AppLogger>()
          ?.warning('挂断信令失败（${error.runtimeType}）');
    }
    return false;
  }

  /// 自动到期会按实际结果决定是否重试，不能阻塞用户主动离开。
  Future<bool> _endAutomatically() =>
      AppServiceLocator.get<ActionGuard>().singleFlight(
          _endActionKey('tim.call.deadline.end'), () async {
        final account = _accountId;
        final epoch = _deviceEpoch;
        final state = _store.state;
        final callId = state.activeCall.value.callId;
        bool isSameCall() =>
            account == _accountId &&
            epoch == _deviceEpoch &&
            callId == state.activeCall.value.callId;
        _answerRevision++;
        GlobalState.instance.answeringCallId.value = null;
        _clearEndIntent();
        final reservationKey =
            GlobalState.instance.groupCallSession.recordingReservationKey;
        _leaveStep('关闭本机采集', _suspendGroupDevices);
        if (!isSameCall()) return false;
        final success = await _waitForResponse(() async {
          final result = await _store.hangup();
          if (!isSameCall()) {
            return result.errorCode == 0 ||
                (account == _accountId && state.selfInfo.value.status == CallParticipantStatus.none);
          }
          return _checkResult(result);
        }, current: isSameCall, failure: '挂断失败，请重试');
        if (success && account == _accountId && epoch == _deviceEpoch) {
          finishGroupRecording(callId, reservationKey: reservationKey);
        }
        return success;
      });

  /// 本机只筛选还有待接邀请的真实群通话，是否结束由腾讯实时名单裁决。
  void _endGroupIfLastConnected(String account, String callId) {
    final end = onEndGroupCallIfLastConnected;
    final state = _store.state;
    final groupId = state.activeCall.value.chatGroupId;
    final self = state.selfInfo.value;
    if (end == null ||
        callId.isEmpty ||
        groupId.isEmpty ||
        account.isEmpty ||
        self.id != account ||
        self.status != CallParticipantStatus.accept) {
      return;
    }
    final others =
        state.allParticipants.value.where((member) => member.id != account);
    if (others.isEmpty ||
        others.any((member) => member.status != CallParticipantStatus.waiting)) {
      return;
    }
    final confirmation = Future<bool>.sync(() => end(groupId, callId))
        .timeout(const Duration(seconds: 5))
        .onError((Object error, StackTrace stack) {
      // 旧服务或请求超时时，仍交由原生 SDK 退出本机。
      AppServiceLocator.maybeGet<AppLogger>()
          ?.warning('群通话结束请求未确认（${error.runtimeType}）');
      return false;
    });
    _groupEndRequest = (
      account: account,
      callId: callId,
      confirmation: confirmation,
    );
    // 记录组件会在本机离场时取走本次确认；没有消费者时才在请求完成后释放。
    unawaited(confirmation.then((_) {
      if (_groupEndRequest?.confirmation == confirmation) {
        _groupEndRequest = null;
      }
    }));
  }

  /// 接通事件可从全屏或浮窗发起预约录制，失败提示只归仍存续的原场次。
  void startScheduledGroupRecording({
    required String callId,
    required String roomId,
    required int connectedAtMs,
    required String reservationKey,
    required bool Function() isCurrent,
  }) {
    final recording = GlobalState.instance.groupCallRecording;
    if (callId.isEmpty ||
        !recording.isScheduled(callId, reservationKey: reservationKey) ||
        !isCurrent()) {
      return;
    }
    unawaited(
      recording
          .startScheduled(
            callId: callId,
            roomId: roomId,
            connectedAtMs: connectedAtMs,
            reservationKey: reservationKey,
          )
          .catchError((Object error, StackTrace stack) {
            appLogger.error('接通后开始云端录制失败', error: error, stackTrace: stack);
            if (isCurrent()) AppToast.show('开始录制失败，请重试');
          }),
    );
  }

  /// 按 SDK 通话 ID 收尾；挂断尚未确认时允许原场次在停录失败后重试。
  void finishGroupRecording(
    String callId, {
    String? reservationKey,
    bool callEnded = true,
  }) {
    final account = _accountId;
    final epoch = _deviceEpoch;
    unawaited(GlobalState.instance.groupCallRecording
        .end(callId, reservationKey: reservationKey, callEnded: callEnded)
        .catchError((Object error, StackTrace stack) {
      appLogger.error('通话结束保存云端录制片段失败', error: error, stackTrace: stack);
      final activeId = _store.state.activeCall.value.callId;
      if (account.isNotEmpty &&
          account == _accountId &&
          epoch == _deviceEpoch &&
          (callEnded || activeId.isEmpty || activeId == callId)) {
        AppToast.show(callEnded ? '通话已结束，录制保存失败' : '结束录制失败');
      }
    }));
  }

  /// 有效权限及 SDK 回包共同确认麦克风开启。锁屏检查失败时由原生窗口提示。
  Future<bool> openLocalMicrophone({bool checkPermissionOnly = false}) async {
    if (_groupPolicyRequired) {
      final control = groupControl;
      if (control == null) return false;
      return (await control.setSelfDevice(GroupControlDevice.microphone, true))
          .success;
    }
    final epoch = _deviceEpoch;
    final callId = _store.state.activeCall.value.callId;
    final permission = checkPermissionOnly
        ? await Permission.check(PermissionType.microphone)
        : await Permission.authorize(PermissionType.microphone);
    if (epoch != _deviceEpoch || _activeCallMatching(callId) == null) {
      return false;
    }
    if (!permission.isUsable) {
      if (!checkPermissionOnly &&
          permission == PermissionStatus.permanentlyDenied) {
        await showMediaPermissionAlert(PermissionType.microphone);
      }
      return false;
    }
    return _checkResult(await DeviceStore.shared.openLocalMicrophone());
  }

  /// 来电等待期间的主动选择在接听时保留，避免默认准备重新开启已关闭设备。
  Future<void> toggleMicrophone({bool checkPermissionOnly = false}) async {
    if (_store.state.selfInfo.value.status == CallParticipantStatus.waiting) {
      await toggleRingingDevice(GroupControlDevice.microphone);
      return;
    }
    if (_groupPolicyRequired) {
      final control = groupControl;
      if (control != null) {
        await control.setSelfDevice(
            GroupControlDevice.microphone, !control.value.microphoneOn);
      } else {
        await closeUnmanagedGroupDevice(GroupControlDevice.microphone);
      }
      return;
    }
    _selectedDevices.add('microphone');
    if (DeviceStore.shared.state.microphoneStatus.value == DeviceStatus.on) {
      await closeLocalMicrophone();
    } else {
      await openLocalMicrophone(checkPermissionOnly: checkPermissionOnly);
    }
  }

  /// 单聊的本机预览、按钮和点按均读取此状态。
  bool get localCameraOn {
    if (_devices.state.cameraStatus.value == DeviceStatus.on) return true;
    final self = _store.state.selfInfo.value;
    final call = _store.state.activeCall.value;
    // 接通交接时保留已开启的本机画面，之后用本机视频回调补齐设备 Store。
    return call.callId.isNotEmpty &&
        call.mediaType == CallMediaType.audio &&
        self.id == _accountId &&
        self.status == CallParticipantStatus.accept &&
        (_observingConnectedCamera.value || self.isCameraOpened) &&
        _ringingDeviceChoices[GroupControlDevice.camera] == true &&
        !_connectedCameraSelected.value;
  }

  /// 按与本机预览相同的状态切换，接通复核不能覆盖此后的本人选择。
  Future<void> toggleCamera({bool checkPermissionOnly = false}) async {
    if (_store.state.selfInfo.value.status == CallParticipantStatus.waiting) {
      await toggleRingingDevice(GroupControlDevice.camera);
      return;
    }
    if (_groupPolicyRequired) {
      final control = groupControl;
      if (control != null) {
        await control.setSelfDevice(
          GroupControlDevice.camera,
          !control.value.cameraOn,
        );
      } else {
        await closeUnmanagedGroupDevice(GroupControlDevice.camera);
      }
      return;
    }
    final callId = _store.state.activeCall.value.callId;
    final epoch = _deviceEpoch;
    final wasOn = localCameraOn;
    _connectedCameraSelected.value = true;
    _stopConnectedCameraObservation?.call();
    await _connectedCameraReconciliation;
    if (epoch != _deviceEpoch || _activeCallMatching(callId) == null) return;
    if (wasOn) {
      await closeLocalCamera();
    } else {
      await _openLocalCamera(checkPermissionOnly: checkPermissionOnly);
    }
  }

  /// 保留等待期间主动选择的声音路由。
  Future<void> toggleSpeaker() async {
    await selectBuiltInAudioRoute(DeviceStore.shared.state.currentAudioRoute.value ==
            AudioRoute.speakerphone
        ? AudioRoute.earpiece
        : AudioRoute.speakerphone);
  }

  /// 选择器打开后由系统控制路由；默认设备准备须保留用户的主动选择。
  void preserveAudioRouteSelection() => _selectedDevices.add('speaker');

  /// 内置设备按调用方读取的实际路由切换，并沿用等待阶段的选择。
  Future<void> selectBuiltInAudioRoute(AudioRoute route) async {
    preserveAudioRouteSelection();
    await setAudioRoute(route);
  }

  /// 内置设备先提交 SDK，安卓接通后仅在实际路由未生效时请求系统切换。
  /// 等待阶段的拨号音和 SDK 枚举之外的外设仍由系统路由处理。
  /// 安卓调用方可撤销已被后续点按替换的目标，已交给系统的操作仍按原顺序结束。
  Future<void> selectMobileAudioOutput(
    String id, {
    required bool connected,
    bool Function()? isRequested,
  }) async {
    // 先撤销旧目标，包括正在等待系统回读的纠正，不能覆盖本次手动选择或外设。
    _stopAndroidRouteWatch();
    final epoch = _deviceEpoch;
    bool isCurrent() => epoch == _deviceEpoch && (isRequested?.call() ?? true);
    final cleanup = _androidAudioCleanup;
    if (cleanup != null) await cleanup;
    if (!isCurrent()) return;
    final route = switch (id) {
      'speaker' => AudioRoute.speakerphone,
      'earpiece' => AudioRoute.earpiece,
      _ => null,
    };
    final confirmSdkOutput =
        route != null &&
        defaultTargetPlatform == TargetPlatform.android &&
        connected;
    // 手动选择优先于等待中的默认路由，快速反转后不补交已经被替换的目标。
    preserveAudioRouteSelection();
    final submitted = route != null && await _submitAudioRoute(route, isCurrent);
    if (!isCurrent()) return;
    if (confirmSdkOutput) {
      // SDK 提交已用尽等待时间时只回读一次，避免再等一轮相同的确认窗口。
      final confirmed = submitted
          ? await _waitForAndroidAudioOutput((output) => output == id, isCurrent)
          : await _readCurrentAudioOutput() == id;
      if (!isCurrent()) return;
      // 系统兜底可能在方法返回前发出设备回执，先监听再提交。
      _watchAndroidRoute(id, route, confirmed: confirmed);
      if (confirmed) return;
    }
    if (!isCurrent()) return;

    // 同场仍未切到目标时保留原生降级，兼容设备接管和旧系统的路由差异。
    final selection = CallAudioOutput.select(id);
    await (defaultTargetPlatform == TargetPlatform.android
        ? selection.timeout(_androidRouteConfirmation)
        : selection);
  }

  /// 先解除本场所有权，尚未返回的系统查询和引擎提交即使晚到也不能继续切换。
  void _stopAndroidRouteWatch() {
    final watch = _androidRouteWatch;
    _androidRouteWatch = null;
    if (watch != null) unawaited(watch.cancel());
  }

  /// 安卓系统已确认手动选择后，通话引擎仍可能按旧目标重设内置设备。
  /// 仅跟踪当前账号的已接通场次，不依赖按钮存活或短按请求是否已出队。
  void _watchAndroidRoute(
    String id,
    AudioRoute route, {
    required bool confirmed,
  }) {
    final account = _accountId;
    // 没有登录身份时只保留系统切换，避免为监听路由额外初始化通话引擎。
    if (account.isEmpty) return;
    final callId = _store.state.activeCall.value.callId;
    if (callId.isEmpty) return;
    late final StreamSubscription<CallAudioOutput> watch;
    bool current() =>
        identical(watch, _androidRouteWatch) &&
        _accountId == account &&
        _store.state.activeCall.value.callId == callId &&
        _store.state.selfInfo.value.id == account &&
        _store.state.selfInfo.value.status == CallParticipantStatus.accept;

    // 同一批反向通知只恢复一次。原目标已恢复、新的手动选择或外设接管均使旧任务失效。
    var revision = 0;
    Future<void> restore(String opposite) async {
      confirmed = false;
      final change = ++revision;
      bool pending() => current() && change == revision;
      final restored = await _restoreAndroidRoute(id, route, opposite, pending);
      // 回读可能先于事件，旧系统也可能只回读成功。确认恢复后才能处理下一次真实回切。
      if (restored && pending()) confirmed = true;
    }

    // 首次切换尚未生效时不补交，防止持续失败的设备反复争夺音频路由。
    watch = CallAudioOutput.changes.listen((output) {
      if (!current()) return;
      final actual = output.current;
      if (_isExternalAudioOutput(actual)) {
        _stopAndroidRouteWatch();
      } else if (actual == id) {
        confirmed = true;
        revision++;
      } else if (actual != null && confirmed) {
        unawaited(restore(actual));
      }
    }, onError: (Object error) {
      // 旧宿主没有设备事件时保留手动切换和原有回读，不轮询抢占音频。
      if (identical(watch, _androidRouteWatch)) _stopAndroidRouteWatch();
    });
    _androidRouteWatch = watch;
  }

  /// 短暂抖动消失或设备已被耳机接管时退出。仍在反向出音才补交引擎，必要时让系统接管。
  Future<bool> _restoreAndroidRoute(
    String id,
    AudioRoute route,
    String opposite,
    bool Function() current,
  ) async {
    try {
      // 已经恢复的抖动无需提交。查询期间换场、换号或手动反选也不得操作新场次。
      await Future<void>.delayed(_audioRouteProbeWindow);
      if (!current()) return false;
      final actual = await _readCurrentAudioOutput();
      if (!current() || actual != opposite) return actual == id;
      if (kDebugMode) debugPrint('OA 安卓通话路由回切 $opposite，恢复手动选择 $id');
      final submitted = await _submitAudioRoute(route, current);
      if (!current()) return false;
      // 补交期间仍以系统事件为准。再次回读可避免最后一次等待期间插入的外设被覆盖。
      if (submitted &&
          await _waitForAndroidAudioOutput((value) => value == id, current)) {
        return true;
      }
      if (!current()) return false;
      final latest = await _readCurrentAudioOutput();
      if (!current() || latest != opposite) return latest == id;
      await CallAudioOutput.select(id).timeout(_androidRouteConfirmation);
      // 系统接受请求不代表音轨已经切换，继续等设备事件确认。
      return false;
    } catch (error) {
      // 后台恢复失败不冒充已切换，按钮继续显示实际出音，允许用户重新操作。
      if (current()) {
        AppServiceLocator.maybeGet<AppLogger>()?.warning(
          '恢复安卓通话音频输出失败',
          error: error,
        );
      }
      return false;
    }
  }

  /// 事件和回读遵循同一规则。手动切换只认指定设备，主叫初始化还允许正在出音的耳机。
  Future<bool> _waitForAndroidAudioOutput(
    bool Function(String?) matches,
    bool Function() isCurrent,
  ) async {
    final confirmed = Completer<bool>();
    Future<bool> waitForEvent(Duration duration) =>
        confirmed.future.timeout(duration, onTimeout: () => false);
    final subscription = CallAudioOutput.changes.listen(
      (output) {
        if (matches(output.current) && !confirmed.isCompleted) {
          confirmed.complete(true);
        }
      },
      onError: (Object _) {
        // 旧宿主无法订阅时仍可用回读确认路由。
      },
    );
    try {
      // 首次回读覆盖订阅前已经生效的切换，回执覆盖 SDK 与系统之间的延迟。
      if (matches(await _readCurrentAudioOutput())) return true;
      if (!isCurrent()) return false;
      if (await waitForEvent(_audioRouteProbeWindow)) return true;

      // 旧安卓没有通信设备切换回调，保留原有的短间隔回读，但回读不符时继续等待。
      if (!isCurrent()) return false;
      if (matches(await _readCurrentAudioOutput())) return true;
      if (!isCurrent()) return false;
      if (await waitForEvent(_androidRouteConfirmation - _audioRouteProbeWindow)) {
        return true;
      }
      return isCurrent() && matches(await _readCurrentAudioOutput());
    } finally {
      // 取消订阅不影响当前回执，避免等待原生事件通道退出后才提交最终目标。
      unawaited(subscription.cancel());
    }
  }

  /// 查询实际出音设备，旧插件或查询超时时由调用方沿用 SDK 路由。
  Future<String?> _readCurrentAudioOutput() async {
    try {
      final output = await CallAudioOutput.read().timeout(
        _audioRouteProbeWindow,
      );
      return output.current;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  /// iOS 在设备 Store 取得通话焦点前直接提交 SDK 路由，随后以系统回读确认结果。
  Future<void> _selectInitialIosVoiceOutput(bool Function() current) async {
    final output = await _readCurrentAudioOutput();
    if (!current()) return;
    final external = _isExternalAudioOutput(output) ? output : null;
    _iosOutgoingVoice = (external: external, ready: null);
    if (external != null) return;
    try {
      final override = _setAudioRouteOverride;
      if (override != null) {
        override(AudioRoute.earpiece);
      } else if (_storeOverride == null) {
        await TUICallEngine.instance.selectAudioPlaybackDevice(
          TUIAudioPlaybackDevice.earpiece,
        );
      }
    } catch (error) {
      // SDK 未接受初始路由时仍发起邀请，拨号音等待本场实际出音确认。
      AppServiceLocator.maybeGet<AppLogger>()?.warning(
        'iOS 主叫提交默认听筒失败', error: error,
      );
    }
  }

  /// 系统已在使用耳机或投送时保留该输出，内置设备仍按本场默认值处理。
  bool _isExternalAudioOutput(String? id) =>
      id != null && id != 'speaker' && id != 'earpiece';

  /// 当前 iOS 主叫语音共用一次实际出音确认，其余场景沿用原拨号音流程。
  Future<bool>? prepareIosOutgoingVoiceAudio() {
    final pending = _iosOutgoingVoice;
    if (pending == null) return null;
    final existing = pending.ready;
    if (existing != null) return existing;
    final epoch = _deviceEpoch;
    final ready = _confirmIosOutgoingVoiceOutput(pending.external, () =>
        epoch == _deviceEpoch &&
        _iosOutgoingVoice != null &&
        !_selectedDevices.contains('speaker'));
    _iosOutgoingVoice = (external: pending.external, ready: ready);
    return ready;
  }

  /// SDK 启动可能重配会话，等系统确认听筒或外设后才允许播放拨号音。
  Future<bool> _confirmIosOutgoingVoiceOutput(
    String? previousExternal,
    bool Function() current,
  ) async {
    bool ready(String? id) => id == 'earpiece' || _isExternalAudioOutput(id);
    try {
      if (!current()) return false;
      final output = await CallAudioOutput.read().timeout(_audioRouteProbeWindow);
      if (!current()) return false;
      // SDK 未保留原出音时优先恢复仍可选的耳机，其余情况交给系统选择听筒。
      final restoreExternal = previousExternal != null &&
          output.devices.any((device) => device.id == previousExternal);
      if (_isExternalAudioOutput(output.current) ||
          (!restoreExternal && output.current == 'earpiece')) {
        return true;
      }
      final target = restoreExternal ? previousExternal : 'earpiece';
      _ownsInitialIosAudio = true;
      await CallAudioOutput.select(target).timeout(_audioRouteProbeWindow);
      if (!current()) return false;
      if (ready(await _readCurrentAudioOutput())) return current();
      await Future<void>.delayed(_audioRouteProbeWindow);
      if (!current()) return false;
      final confirmed = await _readCurrentAudioOutput();
      return current() && ready(confirmed);
    } on Exception catch (error) {
      // 无法确认设备时跳过该次拨号音，呼叫信令和接通后的音频继续由 SDK 处理。
      AppServiceLocator.maybeGet<AppLogger>()?.warning(
        'iOS 主叫确认初始出音失败', error: error,
      );
      return false;
    }
  }

  /// 安卓主叫在播放拨号音前确认实际出音。本场等待页和快速接通共用准备结果。
  Future<bool> prepareAndroidOutgoingAudio() {
    final call = _store.state.activeCall.value;
    final self = _store.state.selfInfo.value;
    final epoch = _deviceEpoch;
    bool current() =>
        epoch == _deviceEpoch &&
        self.id == _accountId &&
        _store.state.selfInfo.value.id == self.id &&
        _store.state.selfInfo.value.status != CallParticipantStatus.none &&
        _activeCallMatching(call.callId)?.inviterId == self.id &&
        _store.state.activeCall.value.mediaType == call.mediaType;
    if (defaultTargetPlatform != TargetPlatform.android ||
        self.id.isEmpty ||
        call.mediaType == null ||
        !current()) {
      return Future.value(false);
    }
    final pending = _androidOutgoingAudio;
    if (pending != null) return pending.ready;
    final speaker = call.mediaType == CallMediaType.video;
    final ready = _confirmAndroidOutgoingAudio(speaker, current);
    _androidOutgoingAudio = (speaker: speaker, ready: ready);
    return ready;
  }

  /// 优先保留实际出音的耳机和手动选择，只在 SDK 未切换时调用系统兜底。
  Future<bool> _confirmAndroidOutgoingAudio(
    bool speaker,
    bool Function() current,
  ) async {
    final target = speaker ? 'speaker' : 'earpiece';
    bool selected() => _selectedDevices.contains('speaker');
    bool matches(String? output) =>
        output == target || (output?.startsWith('device_') ?? false);
    try {
      // 上一通归还路由后再确认当前外设，避免把上一通的出音作为拨号音目标。
      final cleanup = _androidAudioCleanup;
      if (cleanup != null) await cleanup;
      if (!current()) return false;
      final original = await _readCurrentAudioOutput();
      if (!current()) return false;
      if (selected() || (original?.startsWith('device_') ?? false)) return true;
      await setAudioRoute(
        speaker ? AudioRoute.speakerphone : AudioRoute.earpiece,
      );

      // SDK 的提交值不等同于 Android 当前出音，短暂等待实际设备确认。
      var output = await _readCurrentAudioOutput();
      if (!current()) return false;
      if (selected() || matches(output)) return true;
      await Future<void>.delayed(_audioRouteProbeWindow);
      if (!current()) return false;
      output = await _readCurrentAudioOutput();
      if (!current()) return false;
      if (selected() || matches(output)) return true;

      // 系统选择可能排在 SDK 切换之后。提交超时仍需核对实际设备，不能直接放弃本场拨号音。
      _ownsInitialAndroidAudio = true;
      try {
        await CallAudioOutput.select(target).timeout(_androidRouteConfirmation);
      } on TimeoutException {
        if (kDebugMode) debugPrint('OA 安卓初始路由提交超时，继续核对系统设备');
      }
      if (!current()) return false;
      if (selected()) return true;

      // 提交成功时可能仍在外放。收到确认后再校验场次，避免迟到回执启动上一通的铃声。
      final confirmed = await _waitForAndroidAudioOutput(
        matches,
        () => current() && !selected(),
      );
      return current() && (selected() || confirmed);
    } on Exception catch (error) {
      // 未确认路由时只跳过拨号音，呼叫信令和接通后的采集继续执行。
      AppServiceLocator.maybeGet<AppLogger>()?.warning(
        '安卓主叫准备音频路由失败',
        error: error,
      );
      return false;
    }
  }

  /// 关闭无需会控授权，未知策略阶段仍允许停止采集；原生失败由调用方处理。
  Future<void> closeLocalMicrophone() async {
    if (_groupPolicyRequired && _storeOverride == null) {
      await TUICallEngine.instance.closeMicrophone();
      return;
    }
    DeviceStore.shared.closeLocalMicrophone();
  }

  /// 摄像头权限结果只作用于触发操作的当前通话。
  Future<void> _openLocalCamera({bool checkPermissionOnly = false}) async {
    if (_groupPolicyRequired) {
      await groupControl?.setSelfDevice(GroupControlDevice.camera, true);
      return;
    }
    final epoch = _deviceEpoch;
    final callId = _store.state.activeCall.value.callId;
    final permission = checkPermissionOnly
        ? await Permission.check(PermissionType.camera)
        : await Permission.authorize(PermissionType.camera);
    if (epoch != _deviceEpoch || _activeCallMatching(callId) == null) return;
    if (!permission.isUsable) {
      if (!checkPermissionOnly &&
          permission == PermissionStatus.permanentlyDenied) {
        await showMediaPermissionAlert(PermissionType.camera);
      }
      return;
    }
    _checkResult(await _devices.openLocalCamera(isFrontCamera));
  }

  /// 关闭摄像头始终允许，不以权限开关或当前主持状态阻止资源释放。
  Future<void> closeLocalCamera() async {
    if (_groupPolicyRequired && _storeOverride == null) {
      await TUICallEngine.instance.closeCamera();
      return;
    }
    _devices.closeLocalCamera();
  }

  /// 会控尚未建立时始终允许停止采集。
  Future<void> closeUnmanagedGroupDevice(GroupControlDevice device) async {
    if (_store.state.selfInfo.value.status == CallParticipantStatus.waiting) {
      await _changeRingingDevice(device, enabled: false);
      return;
    }
    await (device == GroupControlDevice.microphone
        ? closeLocalMicrophone()
        : closeLocalCamera());
  }

  /// 等待页由本人操作本机设备，接通后由各通话入口应用相应权限。
  Future<void> toggleRingingDevice(GroupControlDevice device) =>
      _changeRingingDevice(device);

  /// 与默认准备顺序执行，采用实际设备值翻转并在授权后再次验证原邀请。
  Future<void> _changeRingingDevice(
    GroupControlDevice device, {
    bool? enabled,
  }) async {
    if (_ringingDeviceChanges.containsKey(device)) return;
    final call = _store.state.activeCall.value;
    final self = _store.state.selfInfo.value;
    final epoch = _deviceEpoch;
    bool current() =>
        epoch == _deviceEpoch &&
        _activeCallMatching(call.callId)?.inviterId == call.inviterId &&
        _store.state.selfInfo.value.id == self.id &&
        _store.state.selfInfo.value.status != CallParticipantStatus.none;
    bool waiting() =>
        current() &&
        AppLifecycle.instance.isForeground &&
        _store.state.selfInfo.value.status == CallParticipantStatus.waiting;
    if (!waiting() || self.id.isEmpty || _accountId != self.id) return;

    final devices = _ringingDevicesOverride ?? DeviceStore.shared;
    final camera = device == GroupControlDevice.camera;
    final status = camera
        ? devices.state.cameraStatus
        : devices.state.microphoneStatus;
    final target = enabled ?? (status.value != DeviceStatus.on);
    void close() =>
        camera ? devices.closeLocalCamera() : devices.closeLocalMicrophone();
    final operation =
        () async {
          // 先记录点按时的目标；默认采集先完成时只核对结果，避免反向切换。
          await _ringingDevicePreparation;
          if (!waiting()) return;
          if (!target) {
            close();
            _ringingDeviceChoices[device] = false;
            return;
          }
          if (status.value == DeviceStatus.on) {
            _ringingDeviceChoices[device] = true;
            return;
          }
          final kind = camera
              ? PermissionType.camera
              : PermissionType.microphone;
          // 权限确认期间仍可能换场，旧页面不能再申请授权或启动设备。
          final permission = await Permission.authorize(
            kind,
            beforeRequest: () async => waiting(),
          );
          if (!waiting()) return;
          if (!permission.isUsable) {
            if (permission == PermissionStatus.permanentlyDenied) {
              await showMediaPermissionAlert(kind);
            }
            return;
          }
          final result = await (camera
              ? devices.openLocalCamera(isFrontCamera)
              : devices.openLocalMicrophone());
          // 结束后的迟到成功仅回收空闲设备，避免关闭新一场已经接管的采集。
          if (_store.state.selfInfo.value.status ==
                  CallParticipantStatus.none &&
              result.isSuccess) {
            close();
          }
          if (current() &&
              _checkResult(result) &&
              status.value == DeviceStatus.on) {
            _ringingDeviceChoices[device] = true;
          }
        }().catchError((Object error, StackTrace stack) {
          AppServiceLocator.maybeGet<AppLogger>()?.warning(
            '等待页切换设备失败',
            error: error,
            stackTrace: stack,
          );
          if (current()) AppToast.show('设备切换失败，请重试');
        });
    _ringingDeviceChanges[device] = operation;
    try {
      await operation;
    } finally {
      if (identical(_ringingDeviceChanges[device], operation)) {
        _ringingDeviceChanges.remove(device);
      }
    }
  }

  /// 接通会控只读取同一场次已完成的等待页选择。
  Map<GroupControlDevice, bool> ringingDeviceChoices(String callId) =>
      callId.isNotEmpty && _store.state.activeCall.value.callId == callId
      ? Map.unmodifiable(_ringingDeviceChoices)
      : const {};

  /// 单聊视频允许关镜头时预选虚化，多人入口仍由本人画面的摄像头状态控制。
  Future<void> toggleBackgroundBlur(String callId, {bool singleVideo = false}) {
    final epoch = _deviceEpoch;
    final account = _accountId;
    bool current() {
      // 主叫等待时可能尚无通话标识，先核对设备代次，登出后不再读取引擎。
      if (!supportsBackgroundBlur || epoch != _deviceEpoch) return false;
      final self = _store.state.selfInfo.value;
      final call = _activeCallMatching(callId);
      // 区分两个入口，避免单聊语音误用多人通话开镜头后的虚化能力。
      return account.isNotEmpty &&
          account == _accountId &&
          account == self.id &&
          call != null &&
          (singleVideo
              ? !_groupPolicyRequired && call.mediaType == CallMediaType.video
              : _groupPolicyRequired &&
                  GlobalState.instance.groupCall.value?.ended != true) &&
          (self.status == CallParticipantStatus.accept ||
              (self.status == CallParticipantStatus.waiting &&
                  call.inviterId == self.id));
    }

    if (!current()) return Future.value();
    // 单聊关镜头时仅更新选择，不启动采集。采集中则按点击顺序逐次提交。
    _backgroundBlur.value = !_backgroundBlur.value;
    if (singleVideo) {
      _watchBlurCamera(current);
      if (!localCameraOn) return Future.value();
    }
    _applyBackgroundBlur(current);
    return Future.value();
  }

  /// 只跟随实际采集状态变更，覆盖主叫等待、接通和小窗期间的镜头重开。
  void _watchBlurCamera(bool Function() current) {
    if (_stopBlurCameraWatch != null) return;
    final camera = _devices.state.cameraStatus;
    void changed() {
      if (!current()) return;
      // 关闭镜头后，上一段采集的迟到回执不能回滚用户的新选择。
      if (camera.value != DeviceStatus.on) {
        _blurRevision++;
        return;
      }
      // 若关镜头期间取消了已提交的虚化，重开时仍需向引擎提交关闭。
      if (_backgroundBlur.value || _blurNeedsReset) {
        _applyBackgroundBlur(current);
      }
    }

    camera.addListener(changed);
    _stopBlurCameraWatch = () => camera.removeListener(changed);
  }

  /// 采集开启时立即提交最新选择，只有本场最后一次提交的回执可以回写。
  void _applyBackgroundBlur(bool Function() current) {
    final revision = ++_blurRevision;
    final enabled = _backgroundBlur.value;
    if (enabled) _blurNeedsReset = true;
    unawaited(_writeBackgroundBlur(
      enabled,
      current: () => revision == _blurRevision && current(),
    ));
  }

  /// 腾讯可能只在失败时回调。挂断清理不传场次校验，禁止它回写页面或弹出提示。
  Future<void> _writeBackgroundBlur(
    bool enabled, {
    bool Function()? current,
  }) async {
    try {
      // 腾讯等级 2 为中等虚化，0 为关闭。原生提交不依赖前一次回执。
      final setLevel = _setBlurBackgroundOverride ??
          TUICallEngine.instance.setBlurBackground;
      final result = await setLevel(enabled ? 2 : 0);
      if (result.code == TUIError.success) {
        if (current != null && current()) _blurNeedsReset = enabled;
        return;
      }
    } on TimeoutException {
      // 原生可能已经生效，回调窗口结束时保留用户选择。
      return;
    } catch (error) {
      debugPrint('背景虚化调用异常：$error');
    }

    // 只有当前场次最后一次明确失败的操作才需要回滚，允许立即重试。
    if (current == null || !current()) return;
    _blurNeedsReset = !enabled;
    _backgroundBlur.value = !enabled;
    AppToast.show(enabled ? '开启背景虚化失败，请重试' : '关闭背景虚化失败，请重试');
  }

  /// SDK 不返回切换结果，保留本场已提交的方向供重开使用。
  Future<void> flipCamera() async {
    final isFront = !isFrontCamera;
    try {
      (_switchCameraOverride ?? DeviceStore.shared.switchCamera)(isFront);
      _isFrontCamera = isFront;
    } catch (_) {
      _checkResult(_failure(-3301, 'Camera switch failed'));
    }
  }

  /// 将扬声器或听筒目标提交给当前通话的 SDK 设备管理器。
  Future<void> setAudioRoute(AudioRoute route) async {
    final manual = _selectedDevices.contains('speaker');
    await _submitAudioRoute(
      route,
      () => manual || !_selectedDevices.contains('speaker'),
    );
  }

  /// 返回后台提交是否及时结束。设备实际出音仍由系统回读和事件确认。
  Future<bool> _submitAudioRoute(
    AudioRoute route,
    bool Function() isRequested,
  ) async {
    final epoch = _deviceEpoch;
    bool current() => epoch == _deviceEpoch && isRequested();
    final cleanup = _androidAudioCleanup;
    if (cleanup != null) await cleanup;
    if (!current()) return false;
    final submit = _setAudioRouteOverride ?? DeviceStore.shared.setAudioRoute;
    submit(route);
    if (defaultTargetPlatform != TargetPlatform.android) return true;

    // 只切系统设备时，腾讯引擎会按内部保留的旧目标恢复外放。仅为同场最新请求补交一次。
    final submitted = _androidSubmission;
    if (submitted == null) return true;
    return _waitForAndroidSubmission(submitted, retry: () {
      if (!current()) return false;
      if (kDebugMode) debugPrint('OA 安卓路由提交超时，向通话引擎重试 $route');
      submit(route);
      return true;
    });
  }

  /// 仅队尾超时允许重试。重试及挂断清理均不再传入补交动作。
  Future<bool> _waitForAndroidSubmission(
    Future<void> submitted, {
    bool Function()? retry,
  }) async {
    try {
      await submitted.timeout(_androidRouteConfirmation);
      return true;
    } on TimeoutException {
      // 新请求可能已替换当前目标，旧等待者不能解除后续请求或重放旧选择。
      if (CallEngineNative.expireAndroidPlayback(submitted) && retry?.call() == true) {
        final next = _androidSubmission;
        return next == null || await _waitForAndroidSubmission(next);
      }
      if (kDebugMode) debugPrint('OA 安卓音频路由提交超时，继续核对系统设备');
      return false;
    }
  }

  /// 主动加入后按真实媒体类型补查权限，设备初始化由接通后的会控负责。
  Future<void> prepareJoinedCallDevices(String callId) async {
    final call = _activeCallMatching(callId);
    if (_joiningCallId != callId || call?.mediaType == null) return;
    _joiningCallId = null;
    await _runPermissionGate(callId: callId, mediaType: call!.mediaType!);
  }

  /// 主叫或被叫在前台全屏等待时，只使用已有权限初始化本地设备。
  Future<void> prepareRingingDevices({
    required bool Function() isVisible,
  }) async {
    final call = _store.state.activeCall.value;
    final self = _store.state.selfInfo.value;
    final mediaType = call.mediaType;
    final callId = call.callId;
    final caller = call.inviterId == self.id;
    // AtomicX 主叫等待期间可能一直没有 callId，须有发起人和受邀者才使用本场代次。
    if ((callId.isEmpty && (!caller || call.inviteeIds.isEmpty)) ||
        mediaType == null ||
        self.id.isEmpty ||
        call.inviterId.isEmpty ||
        _accountId != self.id) {
      return;
    }
    final epoch = _deviceEpoch;
    bool sameCall() =>
        epoch == _deviceEpoch &&
        _accountId == self.id &&
        _store.state.activeCall.value.inviterId == call.inviterId &&
        _activeCallMatching(callId)?.mediaType == mediaType &&
        _store.state.selfInfo.value.id == self.id;
    bool waiting() =>
        sameCall() &&
        isVisible() &&
        AppLifecycle.instance.isForeground &&
        _store.state.selfInfo.value.status == CallParticipantStatus.waiting;
    if (!waiting() || _hasRingingDevicesFor(callId)) return;

    // 媒体初始化与会控分开。没有系统授权时保持关闭，接听仍走原授权入口。
    final devices = _ringingDevicesOverride ?? DeviceStore.shared;
    if (mediaType == CallMediaType.audio &&
        _ringingDeviceChoices[GroupControlDevice.camera] != true &&
        !_ringingDeviceChanges.containsKey(GroupControlDevice.camera) &&
        devices.state.cameraStatus.value == DeviceStatus.on) {
      devices.closeLocalCamera();
    }
    final operation = Future.wait([
      _prepareRingingDevice(
        devices, PermissionType.microphone, waiting, sameCall,
      ),
      if (mediaType == CallMediaType.video)
        _prepareRingingDevice(
          devices, PermissionType.camera, waiting, sameCall,
        ),
    ]).then<void>((_) {});
    _ringingDeviceCallId = callId;
    _ringingDevicePreparation = operation;
    if (call.inviterId == self.id && !_selectedDevices.contains('speaker')) {
      try {
        if (defaultTargetPlatform == TargetPlatform.android) {
          await prepareAndroidOutgoingAudio();
        } else if (hasIosOutgoingVoiceRoute) {
          await prepareIosOutgoingVoiceAudio();
        } else {
          await setAudioRoute(
            mediaType == CallMediaType.audio
                ? AudioRoute.earpiece
                : AudioRoute.speakerphone,
          );
        }
      } catch (error) {
        AppServiceLocator.maybeGet<AppLogger>()?.warning(
          '等待页设置默认音频路由失败', error: error,
        );
      }
    }
    await operation;
  }

  /// 只等待同场已提交的准备，接通时不主动开启等待页设备。
  Future<void> waitForRingingDevices(String callId) async {
    if (_activeCallMatching(callId) == null) return;
    await Future.wait([
      if (_hasRingingDevicesFor(callId) && _ringingDevicePreparation != null)
        _ringingDevicePreparation!,
      ..._ringingDeviceChanges.values,
    ]);
  }

  /// SDK 补齐主叫 ID 后仍应复用原代次的设备操作。
  bool _hasRingingDevicesFor(String callId) =>
      _ringingDeviceCallId == callId ||
      (_ringingDeviceCallId == '' &&
          _store.state.activeCall.value.inviterId == _accountId &&
          _store.state.activeCall.value.callId == callId);

  /// 接通后完成多人语音出音交接或单聊设备准备，按当前场次消费。
  Future<void> prepareConnectedCallDevices(String callId) async {
    final call = _activeCallMatching(callId);
    final self = _store.state.selfInfo.value;
    if (call == null ||
        callId.isEmpty ||
        self.id.isEmpty ||
        self.status != CallParticipantStatus.accept) {
      return;
    }
    if (_pendingIncomingGroupVoiceRoute == callId) {
      // 多处 SDK 事件都可能进入本方法，查询实际输出前先消费本场标记。
      _pendingIncomingGroupVoiceRoute = null;
      await _applyIncomingGroupVoiceRoute(callId);
      return;
    }
    if (_groupPolicyRequired) return;
    if (call.inviterId == self.id && !_hasRingingDevicesFor(callId)) {
      _ringingDeviceCallId = callId;
      await _openDevices(call.mediaType!);
      return;
    }
    if (call.mediaType != CallMediaType.audio || _systemAudioCallId == callId) {
      return;
    }
    await (_connectedCameraSetup ??= _observeConnectedCamera(callId));
    await _connectedCameraReconciliation;
  }

  /// 多人语音被叫默认使用听筒，保留当前耳机和接通后已完成的手动选择。
  Future<void> _applyIncomingGroupVoiceRoute(String callId) async {
    final epoch = _deviceEpoch;
    final selfId = _store.state.selfInfo.value.id;
    bool canApply() =>
        epoch == _deviceEpoch &&
        _accountId == selfId &&
        _activeCallMatching(callId)?.mediaType == CallMediaType.audio &&
        _store.state.selfInfo.value.id == selfId &&
        _store.state.selfInfo.value.status == CallParticipantStatus.accept &&
        !_selectedDevices.contains('speaker');
    if (!canApply()) return;
    try {
      final current = CallAudioOutput.supported
          ? await _readCurrentAudioOutput()
          : null;
      // 外设继续由系统管理；回读期间手动开扬声器或换场时不得写回默认值。
      if (!canApply() ||
          (current != null && current != 'speaker' && current != 'earpiece')) {
        return;
      }
      await setAudioRoute(AudioRoute.earpiece);
    } catch (error) {
      AppServiceLocator.maybeGet<AppLogger>()?.warning(
        '设置多人语音默认听筒失败',
        error: error,
      );
    }
  }

  /// 接通首个快照可能仍显示开启，继续观察随后到达的本机设备状态。
  Future<void> _observeConnectedCamera(String callId) async {
    final epoch = _deviceEpoch;
    final account = _accountId;
    bool current() =>
        epoch == _deviceEpoch &&
        account.isNotEmpty &&
        _accountId == account &&
        _store.state.selfInfo.value.id == account &&
        _activeCallMatching(callId)?.mediaType == CallMediaType.audio &&
        _store.state.selfInfo.value.status == CallParticipantStatus.accept &&
        !_groupPolicyRequired &&
        !_connectedCameraSelected.value;
    // 等待页的权限结果可能晚于接通，只接续已经成功打开的摄像头。
    await waitForRingingDevices(callId);
    if (!current() || _ringingDeviceChoices[GroupControlDevice.camera] != true) {
      return;
    }

    final camera = _devices.state.cameraStatus;
    final state = _store.state;
    late final Timer timer;
    late final VoidCallback refresh;
    var attempts = 0;
    void stop() {
      timer.cancel();
      camera.removeListener(refresh);
      state.activeCall.removeListener(refresh);
      state.selfInfo.removeListener(refresh);
      AppLifecycle.instance.currentState.removeListener(refresh);
      GlobalState.instance.groupCall.removeListener(refresh);
      _stopConnectedCameraObservation = null;
      _observingConnectedCamera.value = false;
    }

    refresh = () {
      if (!current()) {
        stop();
        return;
      }
      // 防止 SDK 的重复关闭回包形成循环，只在前台、同场内有限恢复。
      if (camera.value == DeviceStatus.on ||
          !AppLifecycle.instance.isForeground ||
          _connectedCameraReconciliation != null ||
          attempts >= 2) {
        return;
      }
      attempts++;
      late final Future<void> operation;
      operation = _reconcileConnectedCamera(
        () => current() && _observingConnectedCamera.value,
      ).whenComplete(() {
        if (identical(_connectedCameraReconciliation, operation)) {
          _connectedCameraReconciliation = null;
        }
      });
      _connectedCameraReconciliation = operation;
    };

    timer = Timer(_connectedCameraHandoff, stop);
    _stopConnectedCameraObservation = stop;
    camera.addListener(refresh);
    state.activeCall.addListener(refresh);
    state.selfInfo.addListener(refresh);
    AppLifecycle.instance.currentState.addListener(refresh);
    GlobalState.instance.groupCall.addListener(refresh);
    _observingConnectedCamera.value = true;
    refresh();
  }

  /// 授权返回后再次核对原场次，防止迟到的恢复盖过用户关闭。
  Future<void> _reconcileConnectedCamera(bool Function() current) async {
    try {
      final permission = await Permission.check(PermissionType.camera);
      if (!permission.isUsable ||
          !current() ||
          !AppLifecycle.instance.isForeground ||
          _devices.state.cameraStatus.value == DeviceStatus.on) {
        return;
      }

      // 新页面的纹理沿用设备 Store 的开启状态，换场后丢弃旧结果。
      final result = await _devices.openLocalCamera(isFrontCamera);
      if (result.isSuccess &&
          _store.state.selfInfo.value.status == CallParticipantStatus.none) {
        _devices.closeLocalCamera();
      } else if (current() && !result.isSuccess) {
        AppServiceLocator.maybeGet<AppLogger>()?.warning(
          '接通后恢复摄像头失败（SDK ${result.errorCode}）',
        );
      }
    } catch (error, stack) {
      AppServiceLocator.maybeGet<AppLogger>()?.warning(
        '接通后复核摄像头失败',
        error: error,
        stackTrace: stack,
      );
    }
  }

  /// 两种设备独立检查授权。晚到的开启回包只能回收本机空闲时的旧采集。
  Future<void> _prepareRingingDevice(
    DeviceStore devices,
    PermissionType type,
    bool Function() waiting,
    bool Function() sameCall,
  ) async {
    final isCamera = type == PermissionType.camera;
    final device = isCamera
        ? GroupControlDevice.camera
        : GroupControlDevice.microphone;
    final status = isCamera
        ? devices.state.cameraStatus
        : devices.state.microphoneStatus;
    try {
      final permission = await Permission.check(type);
      if (!waiting() ||
          !permission.isUsable ||
          _ringingDeviceChoices.containsKey(device) ||
          _ringingDeviceChanges.containsKey(device) ||
          status.value == DeviceStatus.on) {
        return;
      }
      final result = await (isCamera
          ? devices.openLocalCamera(isFrontCamera)
          : devices.openLocalMicrophone());
      if (result.errorCode != 0) {
        AppServiceLocator.maybeGet<AppLogger>()?.warning(
          '等待页开启设备失败（SDK ${result.errorCode}）',
        );
        return;
      }
      final ended =
          _store.state.selfInfo.value.status == CallParticipantStatus.none;
      if (ended || (sameCall() && _ringingDeviceChoices[device] == false)) {
        if (isCamera) {
          devices.closeLocalCamera();
        } else {
          devices.closeLocalMicrophone();
        }
      }
    } catch (error, stack) {
      AppServiceLocator.maybeGet<AppLogger>()?.warning(
        '等待页准备设备失败', error: error, stackTrace: stack,
      );
    }
  }

  CallInfo? _activeCallMatching(String expectedCallId) {
    final activeCall = _store.state.activeCall.value;
    if (activeCall.mediaType == null ||
        (expectedCallId.isNotEmpty && activeCall.callId != expectedCallId)) {
      return null;
    }
    return activeCall;
  }

  /// 权限回包仅作用于原场次；缺失权限时保留来电，用户可在授权后重新接听。
  Future<bool> _runPermissionGate({
    required String callId,
    required CallMediaType mediaType,
    bool fromSystem = false,
    bool checkOnly = false,
    int? answerRevision,
  }) async {
    final epoch = _deviceEpoch;
    bool stillWaiting() =>
        (answerRevision == null || answerRevision == _answerRevision) &&
        epoch == _deviceEpoch &&
        _activeCallMatching(callId) != null &&
        _store.state.selfInfo.value.status == CallParticipantStatus.waiting;

    final deniedPermission = await _deniedMediaPermission(
      mediaType,
      fromSystem: fromSystem,
      checkOnly: checkOnly,
      beforeRequest: fromSystem
          ? () => _waitForCallForeground(stillWaiting)
          : null,
    );
    if (epoch != _deviceEpoch ||
        (answerRevision != null && answerRevision != _answerRevision) ||
        _activeCallMatching(callId) == null ||
        ((fromSystem || checkOnly) && !stillWaiting())) {
      return false;
    }
    if (deniedPermission == null) return true;

    // 关闭设置提示只结束这次接听尝试，SDK 继续管理原邀请的等待和超时。
    if (!checkOnly &&
        deniedPermission.status == PermissionStatus.permanentlyDenied) {
      await showMediaPermissionAlert(deniedPermission.type);
    }
    return false;
  }

  /// 在场次有效时等待 App 恢复活跃，供系统权限弹窗和摄像头使用。
  Future<bool> _waitForCallForeground(bool Function() isCurrent) async {
    final lifecycle = AppLifecycle.instance;
    if (!isCurrent() || lifecycle.isForeground) return isCurrent();

    final state = _store.state;
    final ready = Completer<bool>();
    void check() {
      final current = isCurrent();
      if (!ready.isCompleted && (!current || lifecycle.isForeground)) {
        ready.complete(current);
      }
    }

    // 结束或切换场次时立即释放监听，无需等到下一次解锁。
    lifecycle.currentState.addListener(check);
    state.activeCall.addListener(check);
    state.selfInfo.addListener(check);
    try {
      // 系统接听长时间未回前台时也要移除监听，避免稍后恢复时重复申请权限。
      return await ready.future.timeout(_responseLimit, onTimeout: () => false);
    } finally {
      lifecycle.currentState.removeListener(check);
      state.activeCall.removeListener(check);
      state.selfInfo.removeListener(check);
    }
  }

  /// 设备准备跟随当前通话代次和 callId，保留等待期间的主动选择，拒绝旧权限结果。
  Future<bool> _openDevices(
    CallMediaType mediaType, {
    bool preserveSelections = true,
    bool waitForCameraForeground = false,
    bool checkDeferredCameraPermission = false,
    bool checkPermissionOnly = false,
  }) async {
    if (_groupPolicyRequired) {
      // 快速接通时，迟到的准备任务不能关闭已由会控初始化的设备。
      final controller = groupControl;
      if (controller != null &&
          controller.callId == _store.state.activeCall.value.callId &&
          _store.state.selfInfo.value.status == CallParticipantStatus.accept) {
        return true;
      }
      final epoch = _deviceEpoch;
      final result = await _sdkResult(() async {
        await _suspendGroupDevices();
        return CompletionHandler();
      });
      return epoch == _deviceEpoch && _checkResult(result);
    }
    final epoch = _deviceEpoch;
    final callId = _store.state.activeCall.value.callId;
    // 系统音频激活后恢复 SDK 采集，App 内接听复用同场已准备的设备。
    final reuseRingingMedia =
        !waitForCameraForeground && _hasRingingDevicesFor(callId);
    if (!(preserveSelections &&
            (_selectedDevices.contains('microphone') ||
                _ringingDeviceChoices[GroupControlDevice.microphone] ==
                    false)) &&
        !(reuseRingingMedia &&
            DeviceStore.shared.state.microphoneStatus.value == DeviceStatus.on) &&
        !await openLocalMicrophone(checkPermissionOnly: checkPermissionOnly)) {
      return false;
    }
    bool isCurrent() =>
        epoch == _deviceEpoch && _activeCallMatching(callId) != null;
    if (!isCurrent()) return false;
    if (!(preserveSelections && _selectedDevices.contains('speaker'))) {
      final self = _store.state.selfInfo.value;
      if (defaultTargetPlatform == TargetPlatform.android &&
          _store.state.activeCall.value.inviterId == self.id) {
        await prepareAndroidOutgoingAudio();
      } else if (hasIosOutgoingVoiceRoute) {
        await prepareIosOutgoingVoiceAudio();
      } else {
        await setAudioRoute(
          mediaType == CallMediaType.audio
              ? AudioRoute.earpiece
              : AudioRoute.speakerphone,
        );
      }
    }
    final cameraChoice = preserveSelections
        ? _ringingDeviceChoices[GroupControlDevice.camera]
        : null;
    if (mediaType == CallMediaType.video || cameraChoice == true) {
      // 系统接听已提交，摄像头等到前台再开，并保留等待期间用户的开关选择。
      if (waitForCameraForeground &&
          !await _waitForCallForeground(() =>
              isCurrent() &&
              _store.state.selfInfo.value.status !=
                  CallParticipantStatus.none)) {
        return false;
      }
      if (!isCurrent()) return false;
      if (preserveSelections &&
          (_connectedCameraSelected.value || cameraChoice == false)) {
        return true;
      }
      if (reuseRingingMedia &&
          DeviceStore.shared.state.cameraStatus.value == DeviceStatus.on) {
        return true;
      }
      if (checkDeferredCameraPermission) {
        // 锁屏已接通的通话保持语音，用户可在通话页主动打开尚未授权的摄像头。
        final status = await Permission.check(PermissionType.camera);
        if (!isCurrent()) return false;
        if (!status.isUsable || _connectedCameraSelected.value) return true;
      }
      return _checkResult(
        await DeviceStore.shared.openLocalCamera(isFrontCamera),
      );
    }
    await closeLocalCamera();
    return true;
  }

  /// 设备和接听结果不能静默丢弃；已知错误使用项目文案，其他错误提供可重试提示。
  bool _checkResult(CompletionHandler result) {
    if (result.errorCode == 0) return true;
    final context = Global.appContext();
    final text = AppLocalization.of(context);
    if (result.errorCode == -1319) {
      AppDialog.showAlert(
        title: text.resolve('chat.uikit.callMicrophoneOccupiedTitle', '麦克风被占用'),
        content: text.resolve('chat.uikit.callMicrophoneOccupiedContent',
            '麦克风正被其他应用占用，无法发起通话，请关闭占用麦克风的程序后重试。'),
        confirmText: text.resolve('chat.uikit.callUnderstood', '我知道了'),
        showCancelButton: false,
        theme: Theme.of(context),
        semanticsIdentifier: 'call.microphoneOccupied',
      );
    } else {
      AppToast.show(
          ErrorParser.getErrorMessage(result.errorCode, text) ??
              text.callFailedToInitiateOrJoinCall,
          duration: const Duration(seconds: 3));
    }
    return false;
  }

  /// 已确认系统无法再次询问时，群控和单聊共用通话浮层上的设置引导。
  Future<void> showMediaPermissionAlert(PermissionType type) async {
    await _pageManager?.showMediaPermissionAlert(type);
  }

  /// 按麦克风、摄像头顺序检查，保留首个拒绝能否重新询问的状态。
  Future<({PermissionType type, PermissionStatus status})?> _deniedMediaPermission(
    CallMediaType mediaType, {
    Future<bool> Function()? beforeRequest,
    bool fromSystem = false,
    bool checkOnly = false,
  }) async {
    if (_permissionOverride case final override?) {
      final denied = await override(mediaType);
      return denied == null ? null : (type: denied, status: PermissionStatus.denied);
    }
    // 系统接听已有权限时可继续锁屏流程，缺少权限才等待界面回到前台。
    for (final type in [
      PermissionType.microphone,
      if (mediaType == CallMediaType.video) PermissionType.camera,
    ]) {
      // 原生锁屏页没有 Flutter 权限界面。期间授权被撤销时保留邀请供用户重试。
      final status = checkOnly
          ? await Permission.check(type)
          : await Permission.authorize(
              type,
              beforeRequest: beforeRequest,
              retryBlockedOnAndroid: !fromSystem,
            );
      if (!status.isUsable) return (type: type, status: status);
    }
    return null;
  }
}
