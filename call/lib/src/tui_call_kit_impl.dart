import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, ValueNotifier, defaultTargetPlatform;
import 'package:flutter/services.dart' show PlatformException;
import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'manager/call_duration_limit.dart';
import 'manager/call_peer_organization.dart';
import 'manager/group_member_subtitle_cache.dart';
import 'manager/group_control_lifecycle.dart';
import 'control/group_control_transport.dart';
import 'manager/group_call_result_tracker.dart';
import 'state/group_call_metadata.dart';

import 'package:tencent_calls_uikit/src/common/metrics/key_metrics.dart';
import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:tencent_calls_uikit/src/common/widget/global.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/common/utils/foreground_service.dart';
import 'package:tencent_calls_uikit/src/common/utils/logger.dart';
import 'package:tencent_calls_uikit/src/feature/calling_bell_feature.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit.dart';
import 'package:tencent_cloud_uikit_core/tencent_cloud_uikit_core.dart';
import 'package:tencent_calls_uikit/src/manager/call_page_router.dart';
import 'bridge/bootloader/bootloader.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart' hide CallEndReason;
import 'bridge/voip/fcm_data_sync_handler.dart';
import 'bridge/voip/voip_data_sync_handler.dart';
import 'common/platform/harmony_call_bridge.dart';
import 'common/platform/call_kit_platform_interface.dart';
import 'common/utils/error_parser.dart';
import 'feature/ios_pip_feature.dart';
import 'view/callview/public/hint/call_hint_messages.dart';

/// 协调通话界面与 IM 登录状态，并向上层传递 SDK 操作结果。
class TUICallKitImpl implements TUICallKit {
  static final TUICallKitImpl _instance = TUICallKitImpl();
  static TUICallKitImpl get instance => _instance;
  late final CallPageRouter pageRouter;
  IosPipFeature? pictureInPictureFeature;
  late final VoIPDataSyncHandler voIPDataSyncHandler;
  late final FcmDataSyncHandler fcmDataSyncHandler;

  /// 仅在 Flutter 通话侧加载联系人，初始化鸿蒙桥时无需访问此 Store。
  late final contactStore = ContactStore.shared;
  bool isNotificationPreparing = false;

  /// 鸿蒙实例由原生桥持有通话状态，其余平台初始化 Flutter 通话引擎。
  final HarmonyCallBridge? _harmonyBridge;

  /// 宿主机构岗位资料只缓存当前账号和当前群场次，登出时清理待返回查询。
  late final GroupMemberSubtitleCache _memberSubtitleCache;

  /// 以真实 SDK 接通、成员及结束事件管理本次入会的控制 session。
  late final GroupControlLifecycle _groupControlLifecycle;

  /// 本人真实参与区间独立于房间计时，结束后通过宿主发布个人结果。
  late final GroupCallResultTracker _groupCallResultTracker;

  /// 仅记录本端实际接通的呼叫标识，退出场次或登录时清除。
  final _acceptedCallAttempt = ValueNotifier<String?>(null);

  /// 只记当前账号最近一次 SDK 确认的跨设备接听，用于同场横幅再次点击。
  ({String account, String callId})? _otherDeviceAcceptance;

  /// 加入失败后给同场结束事件留出的反馈窗口，成功加入无需等待。
  static const _joinResultGracePeriod = Duration(milliseconds: 750);

  /// 登出时作废待展示的加入失败，即使随后重新登录同一个账号。
  int _callSessionEpoch = 0;

  /// iOS 从后台收到的 VoIP 来电 ID，用于在 SDK 接通前准备对应的完整来电页。
  String? _systemIncomingCallId;

  /// Android 正在观察系统电话的语音场次；忽略时长等不改变场次的 SDK 状态更新。
  String? _phoneObservedCallId;

  @override
  ValueListenable<String?> get acceptedCallAttempt => _acceptedCallAttempt;

  /// 时长限制独立于页面；群场次消费可信统一截止，SDK 时长仅作补充。
  late final _durationLimit = CallDurationLimit(
    onLimit: () async {
      if (!await CallManager.instance.hangup(transferHost: false)) {
        throw StateError('Call duration limit hangup failed');
      }
      showCallDurationLimitToast(Global.appContext());
    },
  );

  /// 成员回调补齐 Store 会移除的邀请结果，不传输自定义会控协议。
  late final TUICallObserver _groupObserver = TUICallObserver(
    onUserInviting: (id) => _onGroupMember(id, GroupCallMemberStatus.waiting),
    onUserJoin: (id) => _onGroupMember(id, GroupCallMemberStatus.joined),
    onUserReject: (id) => _onGroupMember(id, GroupCallMemberStatus.rejected),
    onUserNoResponse: (id) =>
        _onGroupMember(id, GroupCallMemberStatus.noResponse),
    onUserLineBusy: (id) => _onGroupMember(id, GroupCallMemberStatus.busy),
    onUserLeave: (id) => _onGroupMember(id, GroupCallMemberStatus.left),
    onCallBegin: (callId, mediaType, info) {
      if (_otherDeviceAcceptance?.callId == callId) {
        _otherDeviceAcceptance = null;
      }
      _syncGroupCall();
      final session = GlobalState.instance.groupCallSession;
      session.updateMember(
        CallStore.shared.state.selfInfo.value.id,
        GroupCallMemberStatus.joined,
      );
      if (session.value?.callId == callId && session.value?.ended == false) {
        session.completeAttempt(
          GroupCallMetadata.attemptId(info.userData) ??
              _groupCallResultTracker.attemptForCall(callId),
        );
        _acceptedCallAttempt.value = session.attemptId;
      }
      unawaited(CallManager.instance.refreshGroupCallTitle());
      // join 的早期 Store 事件尚无准确媒体类型，真实接通后补齐本端设备准备。
      unawaited(CallManager.instance.prepareJoinedCallDevices(callId));
    },
  );

  /// 应用层仅保留本场成员展示；底层事件未提供 callId 时以当前有效场次为边界。
  void _onGroupMember(String userId, GroupCallMemberStatus status) {
    _syncGroupCall();
    GlobalState.instance.groupCallSession.updateMember(userId, status);
  }

  /// 从 SDK 补齐单聊对端或群成员资料，已结束的旧场次不再进入展示流程。
  void _syncGroupCall({String? attemptId}) {
    final state = CallStore.shared.state;
    final call = state.activeCall.value;
    final global = GlobalState.instance;
    if (call.mediaType == null) {
      global.callPeerOrganization.clear();
      return;
    }
    final session = global.groupCallSession;
    final previous = session.value;
    if (previous case final result? when result.ended) {
      if (call.callId.isEmpty || result.callId == call.callId) return;
      // 新场次资料可能先于来电事件到达，替换快照前要先关闭旧的超时界面。
      CallManager.instance.dismissGroupCallResult();
    }
    // 只在 SDK 已给出群或多人事实时创建快照；两人临时多人由明确展示元数据创建。
    final participants = state.allParticipants.value;
    final group =
        call.chatGroupId.isNotEmpty ||
        call.inviteeIds.length > 1 ||
        participants.length > 2;
    // 多人名单已批量读取资料，单聊只查询邀请人或唯一受邀人。
    final self = state.selfInfo.value;
    if (group ||
        (previous?.callId == call.callId && call.callId.isNotEmpty) ||
        self.status == CallParticipantStatus.none ||
        (call.callId.isEmpty && call.inviterId != self.id)) {
      global.callPeerOrganization.clear();
    } else {
      global.callPeerOrganization.refresh(
        self.id,
        call.callId,
        CallPeerOrganization.peerId(call, self.id),
      );
    }
    if (session.value == null) {
      if (!group) return;
      session.begin(
        attemptId: attemptId,
        callId: call.callId,
        groupId: call.chatGroupId,
        groupName: GlobalState.instance.groupCallTitle(call.chatGroupId),
        inviterId: call.inviterId,
        mediaType: call.mediaType!,
        memberIds: {
          call.inviterId,
          ...call.inviteeIds,
          CallStore.shared.state.selfInfo.value.id,
          ...participants.map((member) => member.id),
        },
      );
    }
    // 资料补齐不会删除已拒绝或超时成员，也不会重新激活已结束的场次。
    session.sync(call, participants);
  }

  /// 共享 Store 的场次回调，负责界面路由、设备准备及结束后的展示清理。
  late CallEventListener callEventListener = CallEventListener(
    onCallStarted: (callId, mediaType) async {
      await CallManager.instance.prepareCallDevices(
        callId: callId,
        mediaType: mediaType,
        isCalled: false,
      );
      if (GlobalState.instance.enableAITranscriber) {
        aiTranscriberConfigManager.start();
      }
    },
    onCallReceived:
        (String callId, CallMediaType mediaType, String userData) async {
          // 同场重新邀请表示新的接听机会，清除上一次邀请的跨端结果。
          if (_otherDeviceAcceptance?.callId == callId) {
            _otherDeviceAcceptance = null;
          }
          CallManager.instance.invalidateDevicePreparation();
          // 来电事件先到时也要清掉旧超时界面，等新场次资料驱动展示。
          if (GlobalState.instance.groupCall.value?.ended == true) {
            CallManager.instance.dismissGroupCallResult();
          } else {
            CallManager.instance.clearGroupRequest();
          }
          _acceptedCallAttempt.value = null;
          // 腾讯真实群来源优先；展示标识只能补充独立多人，不能改写群关系或权限。
          final call = CallStore.shared.state.activeCall.value;
          final attemptId = GroupCallMetadata.attemptId(userData);
          if (call.chatGroupId.isEmpty &&
              GroupCallMetadata.isTemporaryMulti(userData)) {
            GlobalState.instance.groupCallSession.begin(
              attemptId: attemptId,
              callId: callId,
              groupId: '',
              groupName: '',
              inviterId: call.inviterId,
              mediaType: mediaType,
              memberIds: {
                call.inviterId,
                ...call.inviteeIds,
                CallStore.shared.state.selfInfo.value.id,
              },
            );
          }
          _syncGroupCall(attemptId: attemptId);
          unawaited(CallManager.instance.refreshGroupCallTitle());
          // SDK 先通知待接听状态，再补充多人元数据；补齐资料不能把来电横幅强制展开。
          _showPage();
          KeyMetrics.instance.countUV(EventId.received);
          if (mediaType == CallMediaType.video) {
            await CallManager.instance.openLocalCameraIfPermitted();
          }
        },
    onCallEnded: (callId, mediaType, reason, userId) {
      if (_systemIncomingCallId == callId) _systemIncomingCallId = null;
      voIPDataSyncHandler.handleCallEnded(callId);
      CallingBellFeature.instance.clearSilencedIncomingCall(callId);
      if (CallStore.shared.state.activeCall.value.callId == callId) {
        GlobalState.instance.callPeerOrganization.clear();
      }
      CallManager.instance.finishGroupRecording(callId);
      _groupControlLifecycle.clear();
      CallManager.instance.invalidateDevicePreparation();
      unawaited(
        CallManager.instance.closeLocalMicrophone().catchError((
          Object error,
          StackTrace stack,
        ) {
          // SDK 结束仍继续原生资源回收，补充关闭失败不能中断结果记录与界面清理。
          appLogger.error('通话结束补充关闭麦克风失败', error: error, stackTrace: stack);
        }),
      );
      aiTranscriberConfigManager.reset(preserveSettings: false);
      final session = GlobalState.instance.groupCallSession;
      if (session.value?.callId == callId) _acceptedCallAttempt.value = null;
      session.end(
        callId,
        reason,
        isCaller:
            session.value?.inviterId ==
            LoginStore.shared.loginState.loginUserInfo?.userID,
      );
      // 个人记录发送失败不能阻断 SDK 清理；迟到异常不显示到另一个登录账号。
      final reporter = LoginStore.shared.loginState.loginUserInfo?.userID;
      unawaited(
        _groupCallResultTracker.onEnded(callId, reason).catchError((
          Object error,
          StackTrace stack,
        ) {
          appLogger.error('通话结果记录失败', error: error, stackTrace: stack);
          if (reporter == LoginStore.shared.loginState.loginUserInfo?.userID) {
            AppToast.show('通话已结束，结果记录保存失败');
          }
        }),
      );
      if (reason == CallEndReason.otherDeviceAccepted) {
        // 只缓存 SDK 已确认的场次，忙线或其他失败继续使用各自的提示。
        if (reporter != null && reporter.isNotEmpty && callId.isNotEmpty) {
          _otherDeviceAcceptance = (account: reporter, callId: callId);
        }
        _closePage();
        _showOtherDeviceAcceptance();
        AppServiceLocator.maybeGet<AppLogger>()?.info(
          '通话 SDK 已收到其他设备接听事件并清理本端来电',
        );
      } else if (session.value?.canRetry == true) {
        // 只留下结果页；SDK 继续执行结束及设备回收，重呼会生成新场次。
        pageRouter.showCallingPage();
      } else {
        _closePage();
      }
      ForegroundService.stop();
      if (_durationLimit.isEnding(callId)) return;
      final call = CallStore.shared.state.activeCall.value;
      if (call.inviteeIds.length > 1 || call.chatGroupId.isNotEmpty) return;
      final local = CallStore.shared.state.selfInfo.value.id == userId;
      final text = AppLocalization.of(Global.appContext());
      final String? message = switch (reason) {
        CallEndReason.hangup => text.resolve(
          'chat.uikit.callEndedToast',
          '通话结束',
        ),
        CallEndReason.canceled =>
          local ? text.resolve('chat.uikit.callCancelledToast', '呼叫已取消') : null,
        CallEndReason.reject =>
          local ? null : text.callOtherPartyDeclinedCallRequest,
        CallEndReason.noResponse || CallEndReason.offline =>
          local
              ? null
              : text.resolve(
                  'chat.uikit.callUnavailableToast',
                  '暂时无法接通，建议稍后尝试',
                ),
        CallEndReason.lineBusy => text.callOtherPartyBusy,
        _ => null,
      };
      if (message != null) {
        AppToast.show(message, duration: const Duration(seconds: 3));
      }
    },
  );

  TUICallKitImpl({HarmonyCallBridge? harmonyBridge})
    : _harmonyBridge =
          harmonyBridge ??
          (TUICallKit.usesNativeHarmonyCallKit
              ? HarmonyCallBridge(
                  appLogger,
                  guard: AppServiceLocator.get<ActionGuard>(),
                )
              : null) {
    // 鸿蒙仍使用 Flutter 聊天，但不得初始化 Android 和 iOS 的通话引擎及监听。
    if (_harmonyBridge != null) {
      _groupControlLifecycle = GroupControlLifecycle.harmony();
      return;
    }
    CallStore.shared;
    _groupCallResultTracker = GroupCallResultTracker(
      session: GlobalState.instance.groupCallSession,
      accountId: () => LoginStore.shared.loginState.loginUserInfo?.userID ?? '',
    );
    _memberSubtitleCache = GroupMemberSubtitleCache(
      session: GlobalState.instance.groupCallSession,
      accountId: () => LoginStore.shared.loginState.loginUserInfo?.userID ?? '',
    );
    voIPDataSyncHandler = VoIPDataSyncHandler(
      readCall: () {
        final state = CallStore.shared.state;
        final call = state.activeCall.value;
        final self = state.selfInfo.value;
        return (
          id: call.callId,
          status: self.status,
          incoming:
              call.mediaType != null &&
              self.id.isNotEmpty &&
              call.inviteeIds.contains(self.id),
        );
      },
      accept: () => CallManager.instance.accept(fromSystem: true),
      reject: CallManager.instance.reject,
      hangup: CallManager.instance.hangup,
      silenceIncomingRing: CallingBellFeature.instance.silenceIncomingCall,
    );
    fcmDataSyncHandler = FcmDataSyncHandler();
    pageRouter = CallPageRouter(
      navigatorGetter: () => Bootloader.instance.navigator,
    );
    _groupControlLifecycle = GroupControlLifecycle(
      confirmDeviceOpen: pageRouter.confirmGroupDeviceOpen,
    );
    CallManager.instance.bindPageManager(pageRouter);
    _subscribeState();
  }

  /// 登录当前平台的通话组件，并同步聊天所需的 IM 登录态。
  @override
  Future<CompletionHandler> login(
    int sdkAppId,
    String userId,
    String userSig,
  ) async {
    if (_harmonyBridge case final harmony?) {
      try {
        return await harmony.login(
          sdkAppId: sdkAppId,
          userId: userId,
          userSig: userSig,
        );
      } on PlatformException catch (error) {
        final handler = _harmonyFailure(error);
        if (handler.errorCode == -1203) _showAdmissionError(handler);
        return handler;
      }
    }
    final completer = Completer<CompletionHandler>();
    TUILogin.instance.login(
      sdkAppId,
      userId,
      userSig,
      TUICallback(
        onSuccess: () {
          CompletionHandler handler = CompletionHandler();
          handler.errorCode = 0;
          handler.errorMessage = "success";
          completer.complete(handler);
        },
        onError: (code, message) {
          handleErrorCode(code);
          CompletionHandler handler = CompletionHandler();
          handler.errorCode = code;
          handler.errorMessage = message;
          completer.complete(handler);
        },
      ),
    );
    return completer.future;
  }

  /// 复用宿主已有 IM 会话，仅初始化本平台通话并回传错误码。
  @override
  Future<CompletionHandler> loginCallOnly(
    int sdkAppId,
    String userId,
    String userSig,
  ) async {
    if (_harmonyBridge case final harmony?) {
      try {
        return await harmony.login(
          sdkAppId: sdkAppId,
          userId: userId,
          userSig: userSig,
          includeChat: false,
        );
      } on PlatformException catch (error) {
        return _harmonyFailure(error);
      }
    }

    // 宿主已通过 LoginStore 登录 IM，补发原生初始化通知和 iOS VoIP 所需的账号事件。
    TUICallKitPlatform.instance.imSDKInitSuccess();
    TUICallKitPlatform.instance.imLoginSuccess(userId);
    final result = await _initializeCallEngine(sdkAppId, userId, userSig);
    return CompletionHandler()
      ..errorCode = result.code.rawValue
      ..errorMessage = result.message;
  }

  /// 仅释放通话资源，联合登录模式仍由原有登出事件清理聊天。
  @override
  Future<void> logoutCallOnly() async {
    if (_harmonyBridge case final harmony?) {
      _groupControlLifecycle.setTransport(null);
      _groupControlLifecycle.clear(clearAuthority: true);
      await harmony.logout(includeChat: false);
      return;
    }
    await _detachCallSession();
  }

  /// 登出当前平台使用的通话和 IM 会话。
  @override
  Future<void> logout() {
    final harmony = _harmonyBridge;
    if (harmony == null) return logoutIm();
    _groupControlLifecycle.setTransport(null);
    _groupControlLifecycle.clear(clearAuthority: true);
    return harmony.logout();
  }

  /// 等待 IM SDK 登出完成；失败时把错误交给会话清理调用方。
  static Future<void> logoutIm() async {
    await TUILogin.instance.logout(
      TUICallback(
        onSuccess: () {},
        onError: (code, message) =>
            throw StateError('腾讯云 IM 登出失败：$code $message'),
      ),
    );
  }

  @override
  Future<CompletionHandler> setSelfInfo(String nickname, String avatar) async {
    UserProfile userInfo = UserProfile(
      userID: LoginStore.shared.loginState.loginUserInfo!.userID,
      nickname: nickname,
      avatarURL: avatar,
      selfSignature: LoginStore.shared.loginState.loginUserInfo!.selfSignature,
      gender: LoginStore.shared.loginState.loginUserInfo!.gender,
      role: LoginStore.shared.loginState.loginUserInfo!.role,
      level: LoginStore.shared.loginState.loginUserInfo!.level,
      birthday: LoginStore.shared.loginState.loginUserInfo!.birthday,
      allowType: LoginStore.shared.loginState.loginUserInfo!.allowType,
      customInfo: LoginStore.shared.loginState.loginUserInfo!.customInfo,
    );
    return CallManager.instance.setSelfInfo(userInfo);
  }

  /// 按平台发起通话，鸿蒙通过原生 CallKit 处理权限、群归属和通话窗口。
  @override
  Future<CompletionHandler> calls(
    List<String> userIdList,
    CallMediaType callMediaType, [
    CallParams? params,
  ]) async {
    if (_harmonyBridge case final harmony?) {
      try {
        await harmony.calls(userIdList, callMediaType, params);
        return CompletionHandler();
      } on PlatformException catch (error) {
        return _harmonyFailure(error);
      }
    }
    // 普通入口与消息回拨共享宿主守卫，错误提示也留在同一 action 内只执行一次。
    return AppServiceLocator.get<ActionGuard>().singleFlight(
      'tim.call.start',
      () async {
        final handler = await CallManager.instance.calls(
          userIdList,
          callMediaType,
          params,
        );
        _showAdmissionError(handler);
        return handler;
      },
    );
  }

  /// 加入群场次或恢复本机通话；跨设备接听时展示 SDK 确认的结果。
  @override
  Future<void> join(String callId, {CallMediaType? mediaType}) {
    if (_harmonyBridge case final harmony?) {
      return harmony.join(callId, mediaType);
    }
    return AppServiceLocator.get<ActionGuard>().singleFlight(
      'tim.call.join',
      () async {
        // 同场已接通只恢复；提示与路由必须留在防重过程内，避免多个调用者重复提示。
        if (callId.isNotEmpty &&
            CallStore.shared.state.activeCall.value.callId == callId &&
            CallStore.shared.state.selfInfo.value.status ==
                CallParticipantStatus.accept) {
          pageRouter.showCallingPage();
          return;
        }
        final account = LoginStore.shared.loginState.loginUserInfo?.userID;
        final epoch = _callSessionEpoch;
        final target = (account: account, callId: callId);
        if (_otherDeviceAcceptance == target) {
          _showOtherDeviceAcceptance();
          return;
        }
        final handler = await CallManager.instance.join(callId);
        if (handler.errorCode == 0 || handler.errorCode == -1101) return;
        // 加入拒绝可能先于跨端结束事件，后者已经确认时只保留它展示的提示。
        if (_otherDeviceAcceptance != target) {
          await Future<void>.delayed(_joinResultGracePeriod);
        }
        if (_otherDeviceAcceptance == target ||
            LoginStore.shared.loginState.loginUserInfo?.userID != account ||
            _callSessionEpoch != epoch) {
          return;
        }
        AppServiceLocator.maybeGet<AppLogger>()?.warning(
          '加入群通话失败（${handler.errorCode}）',
        );
        // 人数已满是可解释的确定结果，其他加入失败使用简短反馈。
        if (handler.errorCode == 101010) {
          _showAdmissionError(handler);
          return;
        }
        AppToast.show(
          '加入通话失败，请稍后重试',
          duration: const Duration(seconds: 3),
        );
      },
    );
  }

  /// 横幅和 SDK 接听回调使用同一文案及无障碍定位。
  void _showOtherDeviceAcceptance() {
    AppToast.show(
      '已在其它设备接听',
      semanticsIdentifier: 'tim.call.result',
      duration: const Duration(seconds: 3),
    );
  }

  /// 转回公开接口的结果类型，保留原生消息和可解析的非零错误码。
  CompletionHandler _harmonyFailure(PlatformException error) {
    final code = int.tryParse(error.code);
    return CompletionHandler()
      ..errorCode = code == null || code == 0 ? -1 : code
      ..errorMessage = error.message ?? error.code;
  }

  /// 将通话准入的已知失败映射为产品文案。
  void _showAdmissionError(CompletionHandler handler) {
    if (handler.errorCode == 0 || handler.errorCode == -1101) return;
    final text = AppLocalization.of(Global.appContext());
    AppToast.show(
      ErrorParser.getErrorMessage(handler.errorCode, text) ??
          text.callFailedToInitiateOrJoinCall,
      duration: const Duration(seconds: 3),
    );
  }

  @override
  Future<void> enableFloatWindow(bool enable) async {
    GlobalState.instance.setEnableFloatWindow(enable);
  }

  @override
  void enableIncomingBanner(bool enable) {
    GlobalState.instance.setEnableIncomingBanner(enable);
  }

  @override
  void setGroupMemberPicker(GroupMemberPicker? picker) {
    GlobalState.instance.groupMemberPicker = picker;
  }

  @override
  void setGroupMemberSubtitleLoader(GroupMemberSubtitleLoader? loader) {
    if (_harmonyBridge case final harmony?) {
      harmony.setOrganizationLoader(loader);
      return;
    }
    _memberSubtitleCache.setLoader(loader);
    GlobalState.instance.callPeerOrganization.setLoader(loader);
    _syncGroupCall();
  }

  /// 鸿蒙展示层以原生接通快照驱动同一会控生命周期。
  GroupControlLifecycle get harmonyGroupControl => _groupControlLifecycle;

  @override
  void setGroupControlTransport(GroupControlTransport? transport) {
    _groupControlLifecycle.setTransport(transport);
  }

  @override
  void syncGroupControlPolicy() => _groupControlLifecycle.syncPolicy();

  @override
  void setGroupCallResultHandler(GroupCallResultHandler? handler) {
    _groupCallResultTracker.setHandler(handler);
  }

  /// 由当前平台在 SDK 接受多人呼叫后通知宿主发布起始消息。
  @override
  void setGroupCallStartedHandler(GroupCallStartedHandler? handler) {
    if (_harmonyBridge case final harmony?) {
      harmony.onGroupCallStarted = handler;
    } else {
      CallManager.instance.onGroupCallStarted = handler;
    }
  }

  @override
  void setGroupCallRecordingHandler(GroupCallRecordingHandler? handler) {
    GlobalState.instance.groupCallRecording.setHandler(handler);
  }

  @override
  void setGroupCallTitle(String groupId, String title) {
    GlobalState.instance.setGroupCallTitle(groupId, title);
  }

  @override
  Future<void> enableMuteMode(bool enable) async {
    GlobalState.instance.setEnableMuteMode(enable);
  }

  @override
  Future<void> enableVirtualBackground(bool enable) async {
    GlobalState.instance.setEnableBlurBackground(enable);
  }

  @override
  Future<void> enableAITranscriber(bool enable) async {
    GlobalState.instance.setEnableAITranscriber(enable);
  }

  @override
  Future<void> setCallingBell(String assetName) {
    GlobalState.instance.setCallingBellAssetName(assetName);
    return Future.value();
  }

  @override
  Future<void> callExperimentalAPI(String json) {
    return Future.value();
  }

  /// 登录后绑定本端通话和成员观察者，重复登录先移除旧注册以避免重复通知。
  void handleLoginSuccess(int sdkAppID, String userId, String userSig) {
    unawaited(_initializeCallEngine(sdkAppID, userId, userSig));
    LoginStore.shared.login(
      sdkAppID: sdkAppID,
      userID: userId,
      userSig: userSig,
    );
  }

  /// 两种登录入口都等通话鉴权成功后才注册监听及开启多端能力。
  Future<TUIActionCallback> _initializeCallEngine(
    int sdkAppId,
    String userId,
    String userSig,
  ) async {
    final result = await TUICallEngine.instance.init(sdkAppId, userId, userSig);
    if (result.code == TUIError.success) {
      await _attachCallSession();
    }
    return result;
  }

  /// 通话引擎就绪后绑定监听并启用平台能力。
  Future<void> _attachCallSession() async {
    CallStore.shared.removeListener(callEventListener);
    CallStore.shared.addListener(callEventListener);
    // 先撤销旧观察者，避免同一会话重复收到群通话回调。
    await TUICallEngine.instance.removeObserver(_groupObserver);
    await TUICallEngine.instance.addObserver(_groupObserver);
    CallingBellFeature.instance.init();
    CallStore.shared.state.activeCall.removeListener(_checkDurationLimit);
    CallStore.shared.state.activeCall.addListener(_checkDurationLimit);
    GlobalState.instance.groupControl.removeListener(_checkDurationLimit);
    GlobalState.instance.groupControl.addListener(_checkDurationLimit);
    AppLifecycle.instance.currentState.removeListener(_onCallLifecycleChanged);
    AppLifecycle.instance.currentState.addListener(_onCallLifecycleChanged);
    if (Platform.isAndroid) {
      final state = CallStore.shared.state;
      state.activeCall.removeListener(_updatePhoneObservation);
      state.selfInfo.removeListener(_updatePhoneObservation);
      state.activeCall.addListener(_updatePhoneObservation);
      state.selfInfo.addListener(_updatePhoneObservation);
      _updatePhoneObservation();
    }
    if (Platform.isIOS) {
      pictureInPictureFeature = IosPipFeature();
    }

    // 先注册结束监听，再开启跨端信令，确保其他设备接听时本端能收尾。
    final logger = AppServiceLocator.maybeGet<AppLogger>();
    try {
      final result = await TUICallEngine.instance.enableMultiDeviceAbility(
        true,
      );
      if (result.code == TUIError.success) {
        logger?.info('通话 SDK 已启用多端接听');
      } else {
        logger?.warning('通话 SDK 未启用多端接听（${result.code.rawValue}）');
      }
    } on Exception catch (error) {
      // 配置失败只影响跨端联动，保留已完成的通话登录。
      logger?.warning('通话 SDK 多端接听配置失败（${error.runtimeType}）');
    }
  }

  /// 兼容 TUILogin 联合登出事件，聊天退出仍由原通话入口发起。
  void handleLogoutSuccess() async {
    try {
      await _detachCallSession();
    } finally {
      await LoginStore.shared.logout();
    }
  }

  /// 先使异步操作失效并清理通话状态，再发起原生引擎注销。
  Future<void> _detachCallSession() async {
    // 清理页面及待处理动作，防止其在下一次登录中重新进入旧通话。
    _systemIncomingCallId = null;
    voIPDataSyncHandler.clear();
    _acceptedCallAttempt.value = null;
    _callSessionEpoch++;
    _otherDeviceAcceptance = null;
    setGroupCallRecordingHandler(null);
    _groupControlLifecycle.clear(clearAuthority: true);
    _groupCallResultTracker.clear();
    CallManager.instance.invalidateDevicePreparation();
    CallManager.instance.clearGroupRequest();
    _memberSubtitleCache.clear();
    GlobalState.instance.callPeerOrganization.clear();
    GlobalState.instance.clearGroupCall();
    _closePage();
    if (Platform.isAndroid) {
      final state = CallStore.shared.state;
      state.activeCall.removeListener(_updatePhoneObservation);
      state.selfInfo.removeListener(_updatePhoneObservation);
      _phoneObservedCallId = null;
      TUICallKitPlatform.instance.observeSystemPhoneDuring(null);
    }
    CallStore.shared.state.activeCall.removeListener(_checkDurationLimit);
    GlobalState.instance.groupControl.removeListener(_checkDurationLimit);
    AppLifecycle.instance.currentState.removeListener(_onCallLifecycleChanged);
    _durationLimit.reset();
    CallStore.shared.removeListener(callEventListener);
    CallingBellFeature.instance.dispose();
    if (Platform.isIOS && pictureInPictureFeature != null) {
      pictureInPictureFeature!.dispose();
      pictureInPictureFeature = null;
    }
    // 即使平台监听移除失败，也要发出通话引擎注销请求。
    try {
      await TUICallEngine.instance.removeObserver(_groupObserver);
    } finally {
      // 原生引擎可能已注销却未返回回调，发出请求后继续清理会话。
      unawaited(
        TUICallEngine.instance.unInit().then<void>(
          (_) {},
          onError: (Object error) {
            appLogger.warning('通话引擎注销失败（${error.runtimeType}）');
          },
        ),
      );
    }
  }

  /// SDK 每次更新时长时检查限制，挂断失败记录日志并等待下一次状态更新重试。
  void _checkDurationLimit() {
    final call = CallStore.shared.state.activeCall.value;
    final control = GlobalState.instance.groupControl.value;
    unawaited(
      _durationLimit
          .update(
            callId: call.callId,
            seconds: call.duration.toInt(),
            connected:
                CallStore.shared.state.selfInfo.value.status ==
                CallParticipantStatus.accept,
            deadlineMs: control?.callId == call.callId
                ? control?.deadlineMs
                : null,
            sessionId: control?.callId == call.callId
                ? control?.sessionId
                : null,
          )
          .catchError((Object error, StackTrace stack) {
            appLogger.error('达到通话时长上限后结束失败', error: error, stackTrace: stack);
          }),
    );
  }

  /// 系统电话监听跟随 SDK 已接通的语音场次，后台来电和小窗均无需依赖通话页面。
  void _updatePhoneObservation() {
    final state = CallStore.shared.state;
    final active = state.activeCall.value;
    final callId = active.callId.isNotEmpty &&
            active.mediaType == CallMediaType.audio &&
            state.selfInfo.value.status == CallParticipantStatus.accept
        ? active.callId
        : null;
    if (callId == _phoneObservedCallId) return;
    _phoneObservedCallId = callId;
    TUICallKitPlatform.instance.observeSystemPhoneDuring(callId);
  }

  /// 回到前台时复核通话截止，并补齐系统来电尚未展示的通话页。
  void _onCallLifecycleChanged() {
    if (!AppLifecycle.instance.isForeground) return;
    _checkDurationLimit();
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    final state = CallStore.shared.state;
    if (state.selfInfo.value.status == CallParticipantStatus.accept ||
        _systemIncomingCallId == state.activeCall.value.callId) {
      _showPage();
    }
  }

  /// 系统确认收到后台来电后，为匹配的 SDK 邀请提前准备完整通话页。
  void prepareSystemIncomingPage(String callId) {
    if (callId.isEmpty) return;
    _systemIncomingCallId = callId;
    _showPage();
  }

  /// 随共享 Store 恢复系统操作并更新界面，SDK 清理状态时仅保留允许重呼的独立结果页。
  void _subscribeState() {
    final state = CallStore.shared.state;
    state.activeCall.addListener(_syncGroupCall);
    state.allParticipants.addListener(_syncGroupCall);
    // 后台唤醒时来电事件可能早于通话监听注册，直接观察 SDK 已写入的场次与本人状态。
    state.activeCall.addListener(voIPDataSyncHandler.handleCallStateChanged);
    state.selfInfo.addListener(voIPDataSyncHandler.handleCallStateChanged);
    state.selfInfo.addListener(() async {
      _syncGroupCall();
      final activeCall = state.activeCall.value;
      if (activeCall.mediaType == null) {
        return;
      }

      final callStatus = state.selfInfo.value.status;

      if (callStatus == CallParticipantStatus.waiting) {
        _showPage();
      } else if (callStatus == CallParticipantStatus.accept) {
        voIPDataSyncHandler.clearConnectingCall(activeCall.callId);
        _showPage();
      } else if (callStatus == CallParticipantStatus.none &&
          GlobalState.instance.groupCall.value?.canRetry != true) {
        _closePage();
      }
    });
  }

  /// 复用来电横幅和通话页路由，异步资料迟到不能恢复已经结束的来电。
  void _showPage() async {
    final activeCall = CallStore.shared.state.activeCall.value;
    final self = CallStore.shared.state.selfInfo.value;
    if (activeCall.mediaType == null ||
        self.status == CallParticipantStatus.none) {
      return;
    }
    final currentRoute = pageRouter.getCurrentPageRoute();
    final incoming =
        activeCall.inviterId != self.id &&
        self.status == CallParticipantStatus.waiting;
    if (incoming &&
        activeCall.callId == _systemIncomingCallId &&
        (currentRoute == CallPageType.none ||
            currentRoute == CallPageType.banner)) {
      // 页面沿用 SDK 的待接听状态，权限、媒体准备和接通回包各自继续执行。
      pageRouter.showCallingPage(replaceIncomingBanner: true);
      if (pageRouter.getCurrentPageRoute() == CallPageType.calling) {
        Logger.info('iOS 系统来电已准备完整通话页');
      }
      return;
    }
    // 系统接听没有点击 App 横幅的回调，SDK 确认接通时走同一个通话页入口。
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        currentRoute == CallPageType.banner &&
        self.status == CallParticipantStatus.accept) {
      pageRouter.showCallingPage();
      Logger.info('iOS 接通后展开通话页');
      return;
    }
    if (currentRoute != CallPageType.none) return;
    final epoch = CallManager.instance.sessionEpoch;
    bool isCurrent() =>
        epoch == CallManager.instance.sessionEpoch &&
        CallStore.shared.state.activeCall.value.callId == activeCall.callId &&
        CallStore.shared.state.selfInfo.value.id == self.id &&
        CallStore.shared.state.selfInfo.value.status !=
            CallParticipantStatus.none;

    // Android 后台通知需要查询联系人；iOS 系统界面使用推送随附的资料。
    if (Platform.isAndroid &&
        AppLifecycle.instance.isBackground &&
        incoming &&
        activeCall.inviterId.isNotEmpty) {
      final handler = await contactStore.getContactInfo(
        userIDList: [activeCall.inviterId],
      );
      if (!isCurrent() ||
          CallStore.shared.state.selfInfo.value.status !=
              CallParticipantStatus.waiting) {
        return;
      }
      if (handler.isSuccess && handler.contactInfoList.isNotEmpty) {
        final selfInfo = CallStore.shared.state.selfInfo.value;
        final contactInfo = handler.contactInfoList.first;
        if (activeCall.inviterId != selfInfo.id &&
            activeCall.mediaType != null) {
          fcmDataSyncHandler.openNotificationView(
            contactInfo.nickname ?? "",
            contactInfo.avatarURL ?? "",
            activeCall.mediaType!,
          );
        }
      }
      isNotificationPreparing = true;
    }

    // 群与临时多人共用 G21 横幅；已由用户展开的界面不会被资料更新覆盖。
    if (!isCurrent() || pageRouter.getCurrentPageRoute() != CallPageType.none) {
      return;
    }
    if (GlobalState.instance.enableIncomingBanner &&
        incoming &&
        CallStore.shared.state.selfInfo.value.status ==
            CallParticipantStatus.waiting) {
      pageRouter.showIncomingBanner();
    } else {
      pageRouter.showCallingPage();
    }
  }

  void _closePage() async {
    if (pageRouter.getCurrentPageRoute() == CallPageType.none) return;

    isNotificationPreparing = false;
    fcmDataSyncHandler.closeNotificationView();
    pageRouter.closeAllPage();
  }

  void handleErrorCode(int errorCode) {
    final errorMessage = ErrorParser.getErrorMessage(
      errorCode,
      AppLocalization.of(Global.appContext()),
    );
    if (errorMessage != null) {
      TUIToast.show(content: errorMessage);
    }
  }
}
