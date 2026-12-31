import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueListenable,
        ValueNotifier,
        debugPrint,
        defaultTargetPlatform,
        kDebugMode;
import 'package:flutter/services.dart' show PlatformException;
import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:app_ui/app_ui.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show CallMessageDeviceState, DirectCallHandoff, queryHasActiveGroupCall;
import 'manager/call_duration_limit.dart';
import 'manager/call_message_device_tracker.dart';
import 'manager/outgoing_call_status.dart';
import 'manager/call_push_channel.dart';
import 'manager/group_call_participation_store.dart';
import 'manager/call_peer_organization.dart';
import 'manager/group_member_subtitle_cache.dart';
import 'manager/group_control_lifecycle.dart';
import 'control/group_control_transport.dart';
import 'manager/group_call_result_tracker.dart';
import 'manager/harmony_group_call_records.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimGroupListener.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'manager/group_call_attendance_tracker.dart';
import 'state/group_call_metadata.dart';
import 'state/group_control_state.dart';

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
import 'package:rtc_room_engine/rtc_room_engine.dart' hide CallEndReason, DeviceStatus;
import 'package:rtc_room_engine_impl/rtc_room_engine_impl.dart'
    show CallEngineNative;
import 'bridge/voip/fcm_data_sync_handler.dart';
import 'bridge/voip/voip_data_sync_handler.dart';
import 'common/platform/harmony_call_bridge.dart';
import 'common/platform/call_kit_platform_interface.dart';
import 'common/utils/error_parser.dart';
import 'feature/ios_pip_feature.dart';
import 'view/callview/public/hint/call_hint_messages.dart';
import 'view/outgoing_call_preparation.dart';

/// 协调通话界面与 IM 登录状态，并向上层传递 SDK 操作结果。
class TUICallKitImpl implements TUICallKit {
  static final TUICallKitImpl _instance = TUICallKitImpl();
  static TUICallKitImpl get instance => _instance;
  late final CallPageRouter pageRouter;
  IosPipFeature? pictureInPictureFeature;
  late final VoIPDataSyncHandler voIPDataSyncHandler;
  late final FcmDataSyncHandler fcmDataSyncHandler;

  /// 解锁恢复中只允许原场次确认首帧，防止旧路由回调关闭下一场锁屏窗口。
  AndroidCallIdentity? _lockedPageHandoff;

  /// 最初启动视频媒体服务的场次，锁屏期间只有它可以开启相机。
  AndroidCallIdentity? _androidLockedCameraCall;

  /// 重开摄像头时恢复锁屏纹理，交接后由 OA 通话页使用自己的视图。
  ({AndroidCallIdentity identity, int view})? _androidLockedLocalView;

  /// 仅在 Flutter 通话侧加载联系人，初始化鸿蒙桥时无需访问此 Store。
  late final contactStore = ContactStore.shared;

  /// 只有完成通话监听绑定的登录账号才能重提端口，注销开始时立即清空。
  String? _callbackAccount;

  /// 仅重提原端口，测试可替换该操作并保留完整的会话校验。
  final void Function() _registerCallbackPort;

  /// 安卓离线通知只由已完成通话初始化的安卓宿主发布。
  bool get _androidIncomingCallReady =>
      Platform.isAndroid && _callbackAccount != null;

  /// 鸿蒙实例由原生桥持有通话状态，其余平台初始化 Flutter 通话引擎。
  final HarmonyCallBridge? _harmonyBridge;

  /// Android、iOS 和鸿蒙共用的主叫准备状态，SDK 场次不从这里创建。
  final _outgoing = OutgoingCallPreparation();

  /// 鸿蒙复用主叫准备状态，由原生快照接管后恢复正常通话展示。
  OutgoingCallPreparation get outgoingPreparation => _outgoing;

  /// 宿主机构岗位资料只缓存当前账号和当前群场次，登出时清理待返回查询。
  late final GroupMemberSubtitleCache _memberSubtitleCache;

  /// 以真实 SDK 接通、成员及结束事件管理本次入会的控制 session。
  late final GroupControlLifecycle _groupControlLifecycle;

  /// 本人真实参与区间独立于房间计时，结束后通过宿主发布个人结果。
  late final GroupCallResultTracker _groupCallResultTracker;

  /// 鸿蒙原生回调适配到共享个人结果逻辑，无需初始化 Flutter 通话引擎。
  late final HarmonyGroupCallRecords? _harmonyRecords;

  /// Flutter 引擎和鸿蒙原生快照共用的主叫参会计时，登出时作废。
  final groupCallAttendance = GroupCallAttendanceTracker(
    onError: (error, stack) =>
        appLogger.error('中途参会记录更新失败', error: error, stackTrace: stack),
  );

  /// 仅记录本端实际接通的呼叫标识，退出场次或登录时清除。
  final _acceptedCallAttempt = ValueNotifier<String?>(null);

  /// 原生与 Flutter SDK 事件共用的本机聊天状态，退出账号时作废。
  final _callMessageDeviceTracker = CallMessageDeviceTracker();

  /// 加入失败后给同场结束事件留出的反馈窗口，成功加入无需等待。
  static const _joinResultGracePeriod = Duration(milliseconds: 750);

  /// 登录失效或登出时作废待展示的加入失败，即使随后重新登录同一个账号。
  int _callSessionEpoch = 0;

  /// 最多等待结束信令回包三秒，SDK 无回包时仍须注销。
  static const _sessionEndTimeout = Duration(seconds: 3);

  /// SDK 会先清空通话 Store 再通知登录失效，保留清空前的场次和结束动作。
  ({String callId, bool reject})? _sessionCall;

  /// 登录失效和宿主登出合并为同一次通话清理，新登录后才重新开放。
  Future<void>? _sessionCallEnd;

  /// 监听当前通话登录所属的 IM 会话，退出时取消仍在队列中的通知。
  StreamSubscription<LoginEvent>? _callLoginEvents;

  /// iOS 从后台收到的 VoIP 来电 ID，用于在 SDK 接通前准备对应的完整来电页。
  String? _systemIncomingCallId;

  /// 已要求 iOS 或 Android 观察系统电话的场次，重复的 SDK 状态更新无需再注册。
  String? _phoneObservedCallId;

  /// Android 主任务移除同时覆盖语音和视频，独立于仅监听语音的系统电话检测。
  String? _taskRemovalCallId;

  /// 已发给宿主窗口的常亮请求，切换通话布局或刷新成员时无需重复设置。
  bool _callScreenOn = false;

  @override
  ValueListenable<String?> get acceptedCallAttempt => _acceptedCallAttempt;

  @override
  ValueListenable<CallMessageDeviceState> get callMessageDeviceState =>
      _callMessageDeviceTracker;

  /// 鸿蒙 SDK 事件须属于当前 IM 账号，再进入与 Flutter 引擎相同的聊天状态流程。
  void handleHarmonyCallMessageState({
    required String account,
    required String callId,
    required String status,
    required String userData,
    Map? details,
  }) {
    if (_harmonyBridge == null ||
        account.isEmpty ||
        account != _harmonyBridge.accountId) {
      return;
    }
    if (status == 'groupBanner') {
      // 原生主叫振铃可能尚未取得场次标识，此时只允许只读的本群横幅。
      final group = details?['group'];
      final caller = details?['caller'];
      final video = details?['video'];
      final joined = details?['joined'];
      if (group is String &&
          group.isNotEmpty &&
          caller is String &&
          caller.isNotEmpty &&
          video is bool &&
          joined is bool &&
          (callId.isNotEmpty || caller == account)) {
        _callMessageDeviceTracker.setLocalGroupBanner((
          groupId: group,
          callId: callId,
          accountId: account,
          callerId: caller,
          mediaType: video ? CallMediaType.video : CallMediaType.audio,
          joined: joined,
        ));
      }
      return;
    }
    if (status == 'groupBannerIdle') {
      if (_callMessageDeviceTracker.value.localGroupBanner?.callId == callId) {
        _callMessageDeviceTracker.setLocalGroupBanner(null);
      }
      return;
    }
    if (status == 'directRinging') {
      // 鸿蒙主叫早于 SDK 场次标识就绪，方向和媒体仍取原生已确认的单聊事件。
      final peerId = details?['peerId'];
      final caller = details?['caller'];
      final video = details?['video'];
      if (peerId is String && caller is bool && video is bool) {
        _callMessageDeviceTracker.ringDirect(
          callId: callId,
          accountId: account,
          peerId: peerId,
          isCaller: caller,
          isVideo: video,
        );
      }
      return;
    }
    if (callId.isEmpty) return;
    if (details != null && status != 'acceptedElsewhere' && status != 'connected') {
      // 原生结束回调与窗口收起分开处理，写入失败不阻断来电清理。
      final write = _harmonyRecords!.handle(account, callId, status, userData, details);
      unawaited(write.catchError(
        (Object error, StackTrace stack) {
          appLogger.error('鸿蒙通话结果记录失败', error: error, stackTrace: stack);
          if (_harmonyBridge.accountId == account) {
            AppToast.show('通话已结束，结果记录保存失败');
          }
        },
      ));
    }
    switch (status) {
      case 'invited':
        _harmonyBridge.outgoingBinding.end();
        _outgoing.invalidate();
        _callMessageDeviceTracker.invited(
          callId,
          GroupCallMetadata.attemptId(userData),
          account: account,
        );
      case 'connected':
        _callMessageDeviceTracker.connected(callId);
        // 旧原生事件缺少主叫身份时仍保留聊天状态，但不以被叫或重入身份绑定。
        final roomId = details?['roomId'];
        if (details?['caller'] == true && roomId is String) {
          _harmonyBridge.outgoingBinding.connected(account, callId, roomId);
        }
      case 'ended':
      case 'groupResult':
        _harmonyBridge.outgoingBinding.end(callId);
        _callMessageDeviceTracker.ended(callId);
      case 'acceptedElsewhere':
        final revision = details?['acceptanceRevision'];
        _callMessageDeviceTracker.handledElsewhere(
          callId,
          DirectCallHandoff.accepted,
          account: account,
          nativeRevision: revision is int && revision > 0 ? revision : 0,
        );
      case 'rejectedElsewhere':
        _callMessageDeviceTracker.handledElsewhere(
          callId, DirectCallHandoff.rejected,
        );
    }
  }

  /// 时长限制独立于页面；群场次消费可信统一截止，SDK 时长仅作补充。
  late final _durationLimit = CallDurationLimit(
    onLimit: () async {
      if (!await CallManager.instance.hangup(transferHost: false)) {
        throw StateError('Call duration limit hangup failed');
      }
      showCallDurationLimitToast(Global.appContext());
    },
  );

  /// 用引擎回调补齐群成员结果，并处理安卓单聊仅收到对端离场的情况。
  late final TUICallObserver _groupObserver = TUICallObserver(
    onUserInviting: (id) {
      if (CallManager.instance.confirmOutgoing(invitee: id)) return;
      _onGroupMember(id, GroupCallMemberStatus.waiting);
    },
    onUserJoin: (id) => _onGroupMember(id, GroupCallMemberStatus.joined),
    onUserReject: (id) => _onGroupMember(id, GroupCallMemberStatus.rejected),
    onUserNoResponse: (id) =>
        _onGroupMember(id, GroupCallMemberStatus.noResponse),
    onUserLineBusy: (id) => _onGroupMember(id, GroupCallMemberStatus.busy),
    onUserLeave: (id) {
      _onGroupMember(id, GroupCallMemberStatus.left);
      if (Platform.isAndroid) unawaited(_finishCallIfPeerLeft(id));
    },
    onCallBegin: (callId, mediaType, info) {
      // 取消和接通交叉时只结束原主叫，不再开启采集或绑定房间。
      if (info.role == TUICallRole.caller &&
          CallManager.instance.confirmOutgoing()) {
        return;
      }
      // 接通回调提供真实媒体房号，数字房间不要使用空的字符串房号。
      final account = LoginStore.shared.loginState.loginUserInfo?.userID;
      final room = info.roomId;
      if (info.role == TUICallRole.caller && account != null) {
        CallManager.instance.outgoingBinding.connected(
          account,
          callId,
          room.strRoomId.isNotEmpty
              ? room.strRoomId
              : room.intRoomId > 0 ? room.intRoomId.toString() : '',
        );
      }
      unawaited(CallManager.instance.prepareConnectedCallDevices(callId));
      _callMessageDeviceTracker.connected(callId);
      _syncGroupCall();
      _resumeAndroidGroupCall(callId, info.chatGroupId);
      final session = GlobalState.instance.groupCallSession;
      if (session.value?.callId == callId && session.value?.ended == false) {
        final selfId = CallStore.shared.state.selfInfo.value.id;
        session.updateMember(selfId, GroupCallMemberStatus.joined);
        // 引擎回调可能晚于 Store 接通状态，透传补齐后再尝试刷新同场气泡。
        session.completeAttempt(
          GroupCallMetadata.attemptId(info.userData) ??
              _callMessageDeviceTracker.value.connectedAttempt ??
              _groupCallResultTracker.attemptForCall(callId),
        );
        if (session.value?.inviterId == selfId) {
          _syncOutgoingGroupAcceptance();
        } else {
          _acceptedCallAttempt.value = session.attemptId;
        }
      }
      _trackGroupAttendance();
      unawaited(CallManager.instance.refreshGroupCallTitle());
      // join 的早期 Store 事件尚无准确媒体类型，真实接通后补齐本端设备准备。
      unawaited(CallManager.instance.prepareJoinedCallDevices(callId));
    },
  );

  /// 主动重入没有新邀请，群资料缺失时用本账号之前的参会记录核对接通事件。
  void _resumeAndroidGroupCall(String callId, String groupId) {
    final identity = _androidCallIdentity(callId);
    if (identity == null || !fcmDataSyncHandler.hasEnded(identity)) return;
    final state = CallStore.shared.state;
    final active = state.activeCall.value;
    final self = state.selfInfo.value;
    // 引擎可能先于 Store 写入场次，但换号、换场后不能再消费上一场的接通回调。
    if (self.id != identity.userId ||
        (active.callId.isNotEmpty && active.callId != callId)) {
      return;
    }
    final previous = _callMessageDeviceTracker.value.joinedGroupCalls[callId];
    if (groupId.isEmpty &&
        !(active.callId == callId && active.chatGroupId.isNotEmpty) &&
        previous?.accountId != identity.userId) {
      return;
    }
    if (!fcmDataSyncHandler.resumeGroupCall(identity)) return;

    // Store 若已先接通，首次展示被旧记录拦下，需要补一次。反向时序由本人状态监听展示。
    if (active.callId == callId && self.status == CallParticipantStatus.accept) {
      _showPage();
    }
  }

  /// 与聊天横幅使用相同的腾讯群通话属性，不写入群资料。
  static const _groupRosterKey = 'inner_attr_kit_info';

  /// 安卓加入事件只有用户标识，用同场群属性区分重入与迟到的媒体回调。
  late final _groupRosterListener = V2TimGroupListener(
    onGroupAttributeChanged: _onGroupRoster,
  );

  /// 每次有效推送或回查都作废之前的请求，防止同秒迟到结果覆盖新名单。
  int _rosterRevision = 0;

  /// 群属性仅用于校正安卓在席状态，监听失败不能中断通话登录或退出。
  Future<void> _setGroupRosterListener({required bool enabled}) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    _rosterRevision++;
    try {
      final manager = TencentImSDKPlugin.v2TIMManager;
      if (enabled) {
        await manager.addGroupListener(listener: _groupRosterListener);
      } else {
        // 只移除通话组件自己的监听，群聊页面仍可独立接收属性变化。
        await manager.removeGroupListener(listener: _groupRosterListener);
      }
    } on Object catch (error) {
      appLogger.warning('群通话名单监听切换失败（${error.runtimeType}）');
    }
  }

  /// 被叫等待时仅触发主动复核，已接通时才允许名单参与在席状态校正。
  void _onGroupRoster(String groupId, Map<String, String> attributes) {
    final raw = attributes[_groupRosterKey];
    if (raw == null || _sessionCallEnd != null) return;
    CallManager.instance.refreshAndroidGroupInvite(groupId: groupId);
    final state = CallStore.shared.state;
    final call = state.activeCall.value;
    final self = state.selfInfo.value;
    final session = GlobalState.instance.groupCallSession;
    if (call.chatGroupId != groupId ||
        call.callId != session.value?.callId ||
        self.status != CallParticipantStatus.accept ||
        self.id != LoginStore.shared.loginState.loginUserInfo?.userID) {
      return;
    }

    // 只在有效成员改变时更新参会区间，名单刷新本身不能记为一次加入。
    _rosterRevision++;
    if (session.applyGroupRoster(groupId, self.id, raw)) {
      _syncOutgoingGroupAcceptance();
      _startScheduledRecording();
      _trackGroupAttendance();
    }
  }

  /// 进房与已确认的离场名单冲突时单次回查，补偿后台错过的群属性变更。
  Future<void> _refreshPendingRejoins() async {
    final session = GlobalState.instance.groupCallSession;
    final call = session.value;
    if (!session.hasPendingRejoin ||
        call == null ||
        call.ended ||
        call.groupId.isEmpty ||
        _sessionCallEnd != null) {
      return;
    }
    final generation = session.generation;
    final revision = ++_rosterRevision;
    try {
      final result = await TencentImSDKPlugin.v2TIMManager
          .getGroupManager()
          .getGroupAttributes(
            groupID: call.groupId,
            keys: const [_groupRosterKey],
          )
          .timeout(const Duration(seconds: 5));
      // 群属性查询失败或换场后保留原状态，后续推送仍能确认真实重入。
      if (revision != _rosterRevision ||
          generation != session.generation ||
          !session.hasPendingRejoin ||
          result.code != 0) {
        return;
      }
      _onGroupRoster(call.groupId, result.data ?? const {});
    } on Object catch (error) {
      appLogger.warning('群通话重入名单回查失败（${error.runtimeType}）');
    }
  }

  /// 应用层仅保留本场成员展示；底层事件未提供 callId 时以当前有效场次为边界。
  void _onGroupMember(String userId, GroupCallMemberStatus status) {
    _syncGroupCall();
    final session = GlobalState.instance.groupCallSession;
    session.updateMember(userId, status);
    if (status == GroupCallMemberStatus.joined) {
      // 只有本次进房被暂缓才回查，其他成员加入不重复发起查询。
      if (session.isPendingRejoin(userId)) {
        unawaited(_refreshPendingRejoins());
        return;
      }
      // 引擎成员回调可能先于异步资料刷新，已确认的远端加入可立即更新气泡。
      _syncOutgoingGroupAcceptance();
      _startScheduledRecording();
    }
    _trackGroupAttendance();
  }

  /// 仅采用当前群场次的真实加入和离开事件；资料列表补齐不启动参会计时。
  void _trackGroupAttendance() {
    final session = GlobalState.instance.groupCallSession;
    final call = session.value;
    final state = CallStore.shared.state;
    final active = state.activeCall.value;
    if (call == null ||
        call.ended ||
        !call.hasConnected ||
        call.inviterId != state.selfInfo.value.id ||
        call.callId != active.callId) {
      return;
    }
    groupCallAttendance.observe(
      callId: call.callId,
      groupId: call.groupId,
      callerId: call.inviterId,
      mediaType: call.mediaType,
      inviteeIds: active.inviteeIds,
      joinedIds: session.joinedIdsFromSdkEvents(call.callId),
    );
  }

  /// 唯一对端离场后补挂，若本机结束事件尚未撤页则释放原场次界面和前台服务。
  Future<void> _finishCallIfPeerLeft(String userId) async {
    if (await CallManager.instance.endIfPeerLeft(userId)) {
      _closePage();
      ForegroundService.stop();
    }
  }

  /// 从 SDK 补齐单聊对端或群成员资料，已结束的旧场次不再进入展示流程。
  void _syncGroupCall() {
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
    // 重入快照可能丢失初始邀请名单，原发起人可按同一 SDK 场次恢复多人展示。
    final participants = state.allParticipants.value;
    final self = state.selfInfo.value;
    final recording = global.groupCallRecording;
    final group =
        call.chatGroupId.isNotEmpty ||
        call.inviteeIds.length > 1 ||
        participants.length > 2 ||
        recording.isInitiator(call.callId, self.id);
    // 多人名单已批量读取资料，单聊只查询邀请人或唯一受邀人。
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
    // 只用当前多人快照的 SDK 发起人身份记账，主持交接和普通成员重入不会登记。
    final currentGroup = session.value;
    if (self.id == LoginStore.shared.loginState.loginUserInfo?.userID &&
        currentGroup != null &&
        !currentGroup.ended &&
        (currentGroup.callId.isEmpty || currentGroup.callId == call.callId)) {
      recording.rememberInitiator(
        call.callId,
        self.id,
        call.inviterId,
        connectedAtMs: call.startTime,
      );
    }
    // 资料补齐不会删除已拒绝或超时成员，也不会重新激活已结束的场次。
    session.sync(call, participants);
    // 被叫的 Store 与引擎通知可先后到达；同场本人的接听状态足以恢复原气泡。
    if (call.callId.isNotEmpty &&
        session.value?.callId == call.callId &&
        self.status == CallParticipantStatus.accept &&
        self.id.isNotEmpty &&
        self.id != call.inviterId &&
        _callMessageDeviceTracker.value.invitedAccounts[call.callId] ==
            self.id) {
      _callMessageDeviceTracker.connected(call.callId);
      session.completeAttempt(_callMessageDeviceTracker.value.connectedAttempt);
      _acceptedCallAttempt.value = session.attemptId;
    }
    _syncOutgoingGroupAcceptance();
    _startScheduledRecording();
  }

  /// 以同场已接通成员刷新主叫气泡，临时多人单聊还需匹配接听者账号。
  void _syncOutgoingGroupAcceptance() {
    final state = CallStore.shared.state;
    final self = state.selfInfo.value;
    final callId = state.activeCall.value.callId;
    final session = GlobalState.instance.groupCallSession;
    final call = session.value;
    // 主叫可能先入房；当前账号、场次和远端接通状态齐全时才更新原邀请。
    if (_sessionCallEnd != null ||
        self.id.isEmpty ||
        self.id != LoginStore.shared.loginState.loginUserInfo?.userID ||
        self.status != CallParticipantStatus.accept ||
        callId.isEmpty ||
        call == null ||
        call.ended ||
        call.callId != callId ||
        call.inviterId != self.id) {
      return;
    }
    final peers = {
      for (final member in call.members)
        if (member.id != self.id &&
            member.status == GroupCallMemberStatus.joined)
          member.id,
    };
    if (peers.isEmpty) return;
    final attempt = session.attemptId;
    _callMessageDeviceTracker.connected(
      callId,
      outgoingMulti: call.groupId.isEmpty && attempt != null
          ? (accountId: self.id, attemptId: attempt, peerIds: peers)
          : null,
    );
    _acceptedCallAttempt.value = attempt;
  }

  /// 接通与成员状态到达顺序可能不同，任一更新都可推动本场预约录制。
  void _startScheduledRecording() {
    final global = GlobalState.instance;
    final state = CallStore.shared.state;
    final call = state.activeCall.value;
    final recording = global.groupCallRecording;
    final reservationKey = global.groupCallSession.recordingReservationKey;
    if (reservationKey == null ||
        !recording.isScheduled(call.callId, reservationKey: reservationKey)) {
      return;
    }
    final selfId = state.selfInfo.value.id;
    final epoch = CallManager.instance.sessionEpoch;
    bool isCurrent() =>
        epoch == CallManager.instance.sessionEpoch &&
        state.activeCall.value.callId == call.callId &&
        recording.isInitiator(
          call.callId,
          selfId,
          state.activeCall.value.inviterId,
        ) &&
        state.selfInfo.value.id == selfId &&
        state.selfInfo.value.status == CallParticipantStatus.accept &&
        global.groupCall.value?.callId == call.callId &&
        global.groupCallSession.recordingReservationKey == reservationKey;

    // 主叫本地入房和受邀名册都不能触发录制，至少要确认一位远端已入会。
    final remoteJoined =
        global.groupCallSession
            .joinedIdsFromSdkEvents(call.callId)
            .any((id) => id != selfId) ||
        state.allParticipants.value.any(
          (participant) =>
              participant.id.isNotEmpty &&
              participant.id != selfId &&
              participant.status == CallParticipantStatus.accept,
        );
    if (selfId.isEmpty || !remoteJoined) return;
    final control = global.groupControl.value;
    final controlConnectedAtMs = control?.callId == call.callId
        ? control?.connectedAtMs
        : null;
    CallManager.instance.startScheduledGroupRecording(
      callId: call.callId,
      roomId: call.roomId,
      connectedAtMs:
          recording.firstConnectedAtMs(call.callId, selfId) ??
          (call.startTime > 0 ? call.startTime : controlConnectedAtMs) ??
          DateTime.now().millisecondsSinceEpoch,
      reservationKey: reservationKey,
      isCurrent: isCurrent,
    );
  }

  /// 离场后立即允许下一轮加入，前一轮尚未返回的占线结果不再提示。
  int _endedCallRevision = 0;

  /// 记录本轮是否请求过转写，通话中途关闭开关也需要收尾。
  bool _transcriberRequested = false;

  /// 共享 Store 的场次回调，负责界面路由、设备准备及结束后的展示清理。
  late CallEventListener callEventListener = CallEventListener(
    onCallStarted: (callId, mediaType) async {
      // 发起或加入失败也会收到开始通知，已退出或换场时不得再次启动设备和转写。
      final active = CallStore.shared.state.activeCall;
      if (active.value.mediaType == null ||
          (callId.isNotEmpty && callId != active.value.callId)) {
        return;
      }
      final epoch = CallManager.instance.sessionEpoch;
      if (active.value.inviterId == CallStore.shared.state.selfInfo.value.id &&
          CallManager.instance.confirmOutgoing()) {
        return;
      }
      pageRouter.prepareVisibleWaitingMedia();
      await CallManager.instance.prepareConnectedCallDevices(callId);
      if (epoch != CallManager.instance.sessionEpoch) return;
      if (GlobalState.instance.enableAITranscriber) {
        _transcriberRequested = true;
        aiTranscriberConfigManager.start();
      }
    },
    onCallReceived:
        (String callId, CallMediaType mediaType, String userData) {
          _traceIncomingState('Store 来电事件');
          final attemptId = GroupCallMetadata.attemptId(userData);
          final call = CallStore.shared.state.activeCall.value;
          String? waitingAccount;
          var freshBatch = false;
          if (_androidCallIdentity(callId) case final identity?) {
            final wasEnded = fcmDataSyncHandler.hasEnded(identity);
            // SDK 先写入本次邀请的群资料，再通知来电。不同场次的快照不能用于放行。
            final self = CallStore.shared.state.selfInfo.value;
            final waitingHere = call.callId == callId &&
                self.id == identity.userId &&
                self.status == CallParticipantStatus.waiting;
            // 群聊与临时多人都可携带轮次，仅在本人是本场被叫时登记，避免旧事件抢占新轮次。
            final canReadInviteAttempt = waitingHere &&
                call.inviterId.isNotEmpty &&
                call.inviterId != self.id;
            final batch = canReadInviteAttempt
                ? GroupCallMetadata.groupInviteAttempt(userData)
                : null;
            final accepted = fcmDataSyncHandler.recordInvitation(
              identity,
              attemptId,
              isGroupInvitation: waitingHere && call.chatGroupId.isNotEmpty,
              inviteAttempt: batch,
            );
            if (!accepted) return;
            if (canReadInviteAttempt && call.chatGroupId.isNotEmpty) {
              waitingAccount = identity.userId;
              freshBatch = batch != null;
            }
            if (freshBatch) {
              // 新批次到达时可能没有上轮结束通知，不能继承旧通知操作的静音。
              CallingBellFeature.instance.clearSilencedIncomingCall(callId);
            }
            if (wasEnded || freshBatch) {
              CallingBellFeature.instance.refreshAndroidIncomingCall();
              _syncAndroidIncomingCall();
            }
          }
          // 来电事件可能先于可见状态，立即阻止旧请求继续发邀请。
          _outgoing.invalidate();
          final manager = CallManager.instance;
          manager.invalidateDevicePreparation(
            incomingCallId: callId,
            newRound: freshBatch,
          );
          if (waitingAccount != null) {
            manager.watchAndroidGroupInvite(callId, call.chatGroupId, waitingAccount);
          }
          // 来电事件先到时也要清掉旧超时界面，等新场次资料驱动展示。
          if (GlobalState.instance.groupCall.value?.ended == true) {
            CallManager.instance.dismissGroupCallResult();
          } else {
            CallManager.instance.clearGroupRequest();
          }
          if (_callMessageDeviceTracker.value.connectedCallId != callId) {
            _acceptedCallAttempt.value = null;
          }
          // 腾讯真实群来源优先；展示标识只能补充独立多人，不能改写群关系或权限。
          _callMessageDeviceTracker.invited(
            callId,
            attemptId,
            account: LoginStore.shared.loginState.loginUserInfo?.userID ?? '',
          );
          if (call.chatGroupId.isEmpty &&
              GlobalState.instance.groupCallSession.value?.callId != callId &&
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
          _syncGroupCall();
          final session = GlobalState.instance.groupCallSession;
          // iOS 的场次快照可能先于带请求标识的来电事件。只补齐同场邀请。
          if (session.value?.callId == callId &&
              session.value?.ended == false) {
            session.completeAttempt(attemptId);
          }
          unawaited(CallManager.instance.refreshGroupCallTitle());
          // SDK 先通知待接听状态，再补充多人元数据；补齐资料不能把来电横幅强制展开。
          _showPage();
          KeyMetrics.instance.countUV(EventId.received);
        },
    onCallEnded: (callId, mediaType, reason, userId) {
      CallManager.instance.outgoingBinding.end(callId);
      _endedCallRevision++;
      // SDK 调用监听器后才清空 Store。先使 Android 旧场次失效，避免清理期间再触发展示。
      if (_androidCallIdentity(callId) case final identity?) {
        fcmDataSyncHandler.endCall(identity);
        CallingBellFeature.instance.stopEndedAndroidCall(callId);
      }
      if (_sessionCall?.callId == callId) {
        _sessionCall = null;
        _syncCallScreen();
      }
      final groupEndConfirmation = CallManager.instance.takeGroupEndConfirmation(
        callId,
      );
      // 同场 SDK 原因区分其它设备操作和对端的一般接听或拒绝。
      final handoff = switch (reason) {
        CallEndReason.otherDeviceAccepted => DirectCallHandoff.accepted,
        CallEndReason.otherDeviceReject => DirectCallHandoff.rejected,
        _ => null,
      };
      final reporter = LoginStore.shared.loginState.loginUserInfo?.userID;
      if (handoff != null) {
        _callMessageDeviceTracker.handledElsewhere(
          callId,
          handoff,
          account: reporter,
        );
      }
      // Android 和 iOS 在结束通知后清空 Store。仅本账号收到的同场来电可补判未接，
      // 本机已接通或主动从横幅加入时不能借用其他成员的接通状态。
      final device = _callMessageDeviceTracker.value;
      final pendingInvite = reporter != null &&
          device.invitedAccounts[callId] == reporter &&
          device.connectedCallId != callId;
      _callMessageDeviceTracker.ended(callId);
      if (_systemIncomingCallId == callId) _systemIncomingCallId = null;
      voIPDataSyncHandler.handleCallEnded(callId);
      CallingBellFeature.instance.clearSilencedIncomingCall(callId);
      if (CallStore.shared.state.activeCall.value.callId == callId) {
        GlobalState.instance.callPeerOrganization.clear();
      }
      final session = GlobalState.instance.groupCallSession;
      final previous = session.value;
      // 未接通的场次可能还没有 SDK 通话 ID，结束时仍需撤销同一展示代次的预约。
      CallManager.instance.finishGroupRecording(
        callId,
        reservationKey:
            previous != null &&
                (previous.callId.isEmpty || previous.callId == callId)
            ? session.recordingReservationKey
            : null,
      );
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
      // 未启用转写时避免在离场期间首次创建组件并为下一场绑定额外的房间监听。
      if (_transcriberRequested || GlobalState.instance.enableAITranscriber) {
        _transcriberRequested = false;
        aiTranscriberConfigManager.reset(preserveSettings: false);
      }
      if (session.value?.callId == callId) _acceptedCallAttempt.value = null;
      groupCallAttendance.finish(callId, reason: reason);
      session.end(
        callId,
        reason,
        isCaller:
            session.value?.inviterId ==
            LoginStore.shared.loginState.loginUserInfo?.userID,
      );
      // 个人记录发送失败不能阻断 SDK 清理；迟到异常不显示到另一个登录账号。
      unawaited(
        _groupCallResultTracker.onEnded(
          callId,
          reason,
          allowPendingInvite: pendingInvite,
          groupEndConfirmation: groupEndConfirmation,
        ).catchError((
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
        _closePage();
        _showOtherDeviceAcceptance();
        AppServiceLocator.maybeGet<AppLogger>()?.info(
          '通话 SDK 已收到其他设备接听事件并清理本端来电',
        );
      } else if (_sessionCallEnd == null && session.value?.canRetry == true) {
        // 结果页可以限时重呼，原场次仍由 SDK 执行结束和设备回收。
        CallManager.instance.retainGroupCallResult(callId);
        pageRouter.showCallingPage();
      } else {
        _closePage();
      }
      ForegroundService.stop();
      if (_durationLimit.isEnding(callId)) return;
      final call = CallStore.shared.state.activeCall.value;
      if (call.inviteeIds.length > 1 || call.chatGroupId.isNotEmpty) return;
      final local = CallStore.shared.state.selfInfo.value.id == userId;
      // FCM 可在没有 OA 页面时完成整通来电，提示文案不能阻断 SDK 重置 Store。
      final context = Bootloader.instance.navigator?.context;
      if (context == null || !context.mounted ||
          (Platform.isAndroid && !AppLifecycle.instance.isForeground)) {
        return;
      }
      final text = AppLocalization.of(context);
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
        AppToast.show(message, context: context, duration: const Duration(seconds: 3));
      }
    },
  );

  TUICallKitImpl({
    HarmonyCallBridge? harmonyBridge,
    void Function() registerCallbackPort = CallEngineNative.restoreCallbackPort,
  }) : _registerCallbackPort = registerCallbackPort,
       _harmonyBridge =
          harmonyBridge ??
          (TUICallKit.usesNativeHarmonyCallKit
              ? HarmonyCallBridge(
                  appLogger,
                  guard: AppServiceLocator.get<ActionGuard>(),
                )
              : null) {
    // 鸿蒙仍使用 Flutter 聊天，但不得初始化 Android 和 iOS 的通话引擎及监听。
    final harmony = _harmonyBridge;
    if (harmony != null) {
      harmony.onOutgoingCall = (ids, media, params) =>
          startOutgoingCall(ids, media, params: params);
      // 鸿蒙直接订阅聊天加入事件，提交原生通道前也要复核异端占用。
      harmony.blocksOtherCall = (account, target) =>
          _callMessageDeviceTracker.value.blocksOtherCall(account, target);
      final records = HarmonyGroupCallRecords(
        () => harmony.accountId ?? '',
        _acceptedCallAttempt,
        groupCallAttendance,
        _callMessageDeviceTracker,
      );
      _harmonyRecords = records;
      _groupCallResultTracker = records.results;
      _groupControlLifecycle = GroupControlLifecycle.harmony();
      return;
    }
    _harmonyRecords = null;
    CallStore.shared;
    _groupCallResultTracker = GroupCallResultTracker(
      session: GlobalState.instance.groupCallSession,
      accountId: () => LoginStore.shared.loginState.loginUserInfo?.userID ?? '',
      measureGroupOverlap: true,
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
        // 受邀名单可能缺失，系统按钮与来电页共用由主叫和本机身份判定的通话方向。
        return (
          id: call.callId,
          status: self.status,
          incoming:
              call.mediaType != null &&
              self.id.isNotEmpty &&
              call.inviterId.isNotEmpty &&
              call.inviterId != self.id,
        );
      },
      accept: () => CallManager.instance.accept(fromSystem: true),
      reject: CallManager.instance.reject,
      hangup: CallManager.instance.hangup,
      silenceIncomingRing: CallingBellFeature.instance.silenceIncomingCall,
    );
    fcmDataSyncHandler = FcmDataSyncHandler(
      readCall: _readAndroidIncomingCall,
      loadCaller: (inviterId) async {
        final result = await contactStore.getContactInfo(
          userIDList: [inviterId],
        );
        if (!result.isSuccess || result.contactInfoList.isEmpty) return null;
        final caller = result.contactInfoList.first;
        return (name: caller.nickname ?? '', avatar: caller.avatarURL ?? '');
      },
      openCallPage: prepareSystemIncomingPage,
      accept: CallManager.instance.accept,
      reject: CallManager.instance.reject,
      acceptLocked: _acceptAndroidLockedCall,
      hangup: CallManager.instance.hangup,
      bindVideo: _bindAndroidLockedVideo,
      changeDevice: _changeAndroidLockedDevice,
      silenceIncomingRing: CallingBellFeature.instance.silenceIncomingCall,
    );
    pageRouter = CallPageRouter(
      outgoing: _outgoing,
      navigatorGetter: () => Bootloader.instance.navigator,
      setHostCallHandlesBack: (handlesBack) =>
          Bootloader.instance.setCallHandlesBack(handlesBack),
    );
    _groupControlLifecycle = GroupControlLifecycle(
      confirmDeviceOpen: pageRouter.confirmGroupDeviceOpen,
    );
    CallManager.instance.bindPageManager(pageRouter, listener: callEventListener);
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
      // 重新绑定时先撤销旧快照，原账号落盘的参会记录留到鉴权后再读取。
      _clearHarmonyCallRecords(forgetParticipation: false);
      try {
        final result = await harmony.login(
          sdkAppId: sdkAppId,
          userId: userId,
          userSig: userSig,
        );
        if (result.isSuccess && harmony.accountId == userId) {
          _restoreGroupParticipation(sdkAppId, userId);
        }
        return result;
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
      _clearHarmonyCallRecords(forgetParticipation: false);
      try {
        final result = await harmony.login(
          sdkAppId: sdkAppId,
          userId: userId,
          userSig: userSig,
          includeChat: false,
        );
        // 宿主已登录聊天，仍需原生通话确认同一账号才能恢复参会资格。
        if (result.isSuccess && harmony.accountId == userId) {
          _restoreGroupParticipation(sdkAppId, userId);
        }
        return result;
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

  /// Android 推送唤醒必须仍属于当前通话账号，不能触发其他平台的恢复。
  @override
  void restoreAndroidCallCallbacks(String userId) {
    if (_androidIncomingCallReady && userId == _callbackAccount) {
      _restoreCurrentCallCallbacks();
    }
  }

  /// 原生播放和生命周期变化后复用同一端口，登录和通话身份不一致时跳过。
  void _restoreCurrentCallCallbacks() {
    final userId = _callbackAccount;
    if (userId == null || userId.isEmpty || _sessionCallEnd != null) return;
    // 切号时 IM 和通话状态可能先后更新，必须同时匹配本次通话登录。
    final login = LoginStore.shared.loginState;
    if (login.loginStatus == LoginStatus.logined &&
        login.loginUserInfo?.userID == userId &&
        CallStore.shared.state.selfInfo.value.id == userId) {
      _registerCallbackPort();
    }
  }

  /// 先结束当前通话再释放通话资源，Flutter 聊天的退出由宿主负责。
  @override
  Future<void> logoutCallOnly() async {
    if (_harmonyBridge case final harmony?) {
      _clearHarmonyCallRecords();
      _groupControlLifecycle.setTransport(null);
      _groupControlLifecycle.clear(clearAuthority: true);
      await harmony.logout(includeChat: false);
      return;
    }
    await _detachCallSession();
  }

  /// 登录代次变化时清空设备提示和计时，只有明确登出才删除本机参会缓存。
  void _clearHarmonyCallRecords({bool forgetParticipation = true}) {
    _outgoing.resetSession();
    _callMessageDeviceTracker.clear(forgetParticipation: forgetParticipation);
    _harmonyRecords?.clear();
  }

  /// 登出当前平台使用的通话和 IM 会话。
  @override
  Future<void> logout() {
    final harmony = _harmonyBridge;
    if (harmony == null) return logoutIm();
    _clearHarmonyCallRecords();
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

  /// 设备授权后先展示呼叫浮层，首帧之后清理本人状态，再验证群业务权限和占用状态。
  @override
  Future<void> startOutgoingCall(
    List<String> ids,
    CallMediaType mediaType, {
    CallParams? params,
    Future<void> Function()? validate,
  }) async {
    final navigator = TUICallKit.navigatorObserver.navigator;
    if (navigator == null || !navigator.mounted) return;
    final harmony = _harmonyBridge;
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    final epoch = harmony?.sessionEpoch ?? _callSessionEpoch;
    final request = params ?? CallParams();
    final invitees = List<String>.of(ids);
    final text = AppLocalization.of(navigator.context);
    final cancellation = OutgoingCallCancellation();
    await _outgoing.start(
      toastContext: navigator.context,
      cancelSubmission: cancellation.cancel,
      target: (
        selfId: account ?? '',
        invitees: List.unmodifiable(invitees),
        groupId: request.chatGroupId,
        video: mediaType == CallMediaType.video,
      ),
      isCurrent: () =>
          navigator.mounted &&
          epoch == (harmony?.sessionEpoch ?? _callSessionEpoch) &&
          account == LoginStore.shared.loginState.loginUserInfo?.userID,
      authorize: () async {
        if (harmony == null) {
          return CallManager.instance.authorizeOutgoingMedia(mediaType);
        }
        if (await harmony.authorizeOutgoingMedia(mediaType)) return true;
        throw StateError('未获得通话所需权限');
      },
      prepareAccount: (isCurrent) async {
        if (account == null || account.isEmpty) {
          throw StateError(text.callFailedToInitiateCallCheckLoginStatus);
        }
        final decision = await (harmony != null
            ? harmony.prepareOutgoingStatus(account, isCurrent)
            : CallManager.instance.prepareOutgoingStatus(account, isCurrent));
        if (decision == OutgoingCallDecision.busy) {
          throw StateError(text.callCurrentlyOnCallCannotInitiateAnother);
        }
        return decision == OutgoingCallDecision.ready;
      },
      validate: () async {
        if (validate != null) await validate();
        // 仅在提交前查询一次群占用；结果不明时不能发邀请。
        final groupId = request.chatGroupId;
        if (groupId.isEmpty) return;
        final active = await queryHasActiveGroupCall(groupId);
        if (active == null) throw StateError('无法确认群通话状态，请稍后重试');
        if (active) {
          throw StateError(text.callCurrentlyOnCallCannotInitiateAnother);
        }
      },
      submit: () async {
        if (harmony != null) {
          await harmony.callsPrepared(
            invitees, mediaType, request, cancellation: cancellation,
          );
          return;
        }
        // 只取 SDK 结果，避免原发起入口提前弹窗或与宿主重复提示。
        final result = await CallManager.instance.callsPrepared(
          invitees,
          mediaType,
          request,
          cancellation: cancellation,
        );
        if (result.errorCode != 0) {
          // 与鸿蒙桥接回包保持一致，准备页按原始错误码区分进房超时，其他错误沿用原文案。
          throw PlatformException(
            code: result.errorCode.toString(),
            message: _admissionErrorText(result.errorCode, text),
          );
        }
      },
      onFailure: (error) {
        final message = switch (error) {
          StateError(:final message) => message,
          PlatformException(:final message)
              when message != null && message.trim().isNotEmpty =>
            message,
          _ => text.callFailedToInitiateOrJoinCall,
        };
        AppToast.show(
          message,
          context: navigator.context,
          semanticsIdentifier: 'tim.call.result',
          duration: const Duration(seconds: 3),
        );
      },
    );
  }

  /// 鸿蒙追加邀请复用本账号的整场标识。正式场次已确定后不能回退到其他呼叫的发起参数。
  String? harmonyInviteAttempt({
    required String account,
    required String callId,
    required String groupId,
    required CallMediaType media,
    required bool pendingCaller,
  }) {
    final bridge = _harmonyBridge;
    if (bridge == null || account.isEmpty || account != bridge.accountId) {
      return null;
    }
    final attempt = _groupCallResultTracker.attemptForCall(callId);
    return attempt ?? (pendingCaller ? bridge.waitingAttempt(groupId, media) : null);
  }

  /// 原生确认无人接听后，使用原参数和保存的名单发起新的鸿蒙场次。
  Future<void> retryHarmonyGroupCall(
    String groupId,
    CallMediaType mediaType, {
    List<String>? selectedUserIds,
    bool Function()? isCurrent,
  }) {
    final harmony = _harmonyBridge;
    if (harmony == null) throw StateError('鸿蒙通话未初始化');
    return harmony.retryGroupCall(
      groupId,
      mediaType,
      selectedUserIds: selectedUserIds,
      isCurrent: isCurrent,
    );
  }

  /// 加入群场次或接听本机邀请，成功接听后切换到全屏通话页。
  @override
  Future<void> join(
    String callId, {
    CallMediaType? mediaType,
    String? activeParticipantAccount,
    ({String account, int revision})? confirmedDeparture,
  }) {
    if (_harmonyBridge case final harmony?) {
      return harmony.join(
        callId,
        mediaType,
        activeParticipantAccount: activeParticipantAccount,
        confirmedDeparture: confirmedDeparture,
      );
    }
    final revision = _endedCallRevision;
    return AppServiceLocator.get<ActionGuard>().singleFlight(
      ('tim.call.join', revision),
      () async {
        final account = LoginStore.shared.loginState.loginUserInfo?.userID;
        final state = CallStore.shared.state;
        final self = state.selfInfo.value;
        // 先确认本机已接通，群属性也会列出本机的账号，直接恢复当前通话页。
        if (callId.isNotEmpty &&
            state.activeCall.value.callId == callId &&
            self.id == account &&
            self.status == CallParticipantStatus.accept) {
          pageRouter.showCallingPage();
          return;
        }
        final epoch = _callSessionEpoch;
        // 只接受当前账号本轮接听后的离场确认。等待加入回包时仍须识别新跨端事件。
        bool blockedByRemote() {
          final remote = _callMessageDeviceTracker.value.remoteAcceptance;
          return remote != null &&
              remote.account == account &&
              remote.callId == callId &&
              confirmedDeparture !=
                  (account: remote.account, revision: remote.revision);
        }

        if (confirmedDeparture != null) {
          final remote = _callMessageDeviceTracker.value.remoteAcceptance;
          // 旧横幅发出的重入请求不能替用户接听后来到达的新邀请。
          if (confirmedDeparture.account != account ||
              remote?.callId != callId ||
              remote?.account != account) {
            return;
          }
        }
        // 主叫的另一台设备可能没收到接听回调；群属性已确认参会时无需再发加入请求。
        if (blockedByRemote() ||
            (callId.isNotEmpty &&
                account?.isNotEmpty == true &&
                activeParticipantAccount == account)) {
          _showOtherDeviceAcceptance();
          return;
        }
        // 横幅发布后仍可能刚收到异端接听，本机撤铃恢复空闲也不能提交加入或接听。
        if (_callMessageDeviceTracker.value.blocksOtherCall(account, callId)) {
          AppToast.show(ErrorParser.joinBusyMessage);
          return;
        }
        // 权限和媒体准备期间发生新的跨端接听时，沿用接听回调的提示并撤销提交。
        final initialRemote = _callMessageDeviceTracker.value.remoteAcceptance;
        bool canJoin() {
          final remote = _callMessageDeviceTracker.value.remoteAcceptance;
          return epoch == _callSessionEpoch &&
              account == LoginStore.shared.loginState.loginUserInfo?.userID &&
              (remote == null ||
                  remote.account != account ||
                  remote == initialRemote);
        }

        // 本机正在响铃时使用现有接听流程，SDK 的 join 接口只用于没有本机邀请的场次。
        if (confirmedDeparture == null &&
            callId.isNotEmpty &&
            state.activeCall.value.callId == callId &&
            state.activeCall.value.chatGroupId.isNotEmpty &&
            state.activeCall.value.inviterId.isNotEmpty &&
            state.activeCall.value.inviterId != account &&
            self.id == account &&
            self.status == CallParticipantStatus.waiting) {
          final manager = CallManager.instance;
          final incomingEpoch = manager.sessionEpoch;
          if (!await manager.accept(canJoin: canJoin)) return;
          final current = state.selfInfo.value;
          // 成功回包可能先于 SDK 状态更新；原邀请仍有效时直接替换悬浮来电横幅。
          if (_callSessionEpoch == epoch &&
              manager.sessionEpoch == incomingEpoch &&
              LoginStore.shared.loginState.loginUserInfo?.userID == account &&
              state.activeCall.value.callId == callId &&
              current.id == account &&
              current.status != CallParticipantStatus.none) {
            pageRouter.showCallingPage(replaceIncomingBanner: true);
          }
          return;
        }
        final handler = await CallManager.instance.join(callId, canJoin: canJoin);
        // 引擎可先接通再回传加入结果，期间本人已经离场时不能误报忙线。
        if (revision != _endedCallRevision ||
            handler.errorCode == 0 || handler.errorCode == -1101) {
          return;
        }
        // 加入拒绝可能先于跨端结束事件，后者已经确认时只保留它展示的提示。
        if (!blockedByRemote()) {
          await Future<void>.delayed(_joinResultGracePeriod);
        }
        if (revision != _endedCallRevision || !canJoin() || blockedByRemote()) return;
        AppServiceLocator.maybeGet<AppLogger>()?.warning(
          '加入群通话失败（${handler.errorCode}）',
        );
        // 旧离场凭据撞上同场新邀请时只提示重试，不能把原邀请误报为另一场通话。
        final staleInvitation = confirmedDeparture != null &&
            state.activeCall.value.callId == callId &&
            state.selfInfo.value.status == CallParticipantStatus.waiting;
        // 本机空闲时服务端仍可能拒绝同账号入会。人数已满、网络异常各走原提示。
        if (!staleInvitation &&
            ErrorParser.isAccountBusy(handler.errorCode, handler.errorMessage)) {
          AppToast.show(ErrorParser.joinBusyMessage);
          return;
        }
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
    if (handler is SilentCallFailure) return;
    if (handler.errorCode == 0 || handler.errorCode == -1101) return;
    final text = AppLocalization.of(Global.appContext());
    AppToast.show(
      _admissionErrorText(handler.errorCode, text),
      duration: const Duration(seconds: 3),
    );
  }

  /// 新旧主叫入口共用既有的 SDK 错误映射和回退文案。
  String _admissionErrorText(int code, AppLocalizedText text) =>
      ErrorParser.getErrorMessage(code, text) ??
      text.callFailedToInitiateOrJoinCall;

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
    final records = _harmonyRecords;
    if (records == null) return;
    final signals = TencentImSDKPlugin.v2TIMManager.getSignalingManager();
    // 每个宿主账号仅监听自己的 IM 结果，解绑时保留其他业务的信令监听。
    if (handler == null) {
      unawaited(signals.removeSignalingListener(listener: records.signals));
      records.clear();
    } else {
      unawaited(signals.addSignalingListener(listener: records.signals));
    }
  }

  @override
  void setGroupCallAttendanceHandler(GroupCallAttendanceHandler? handler) {
    groupCallAttendance.setHandler(handler);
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

  /// 鸿蒙只注册原生桥对应的主叫状态，避免初始化另一套通话引擎。
  @override
  void setOutgoingCallStatus(OutgoingCallStatus? status) {
    final binding = _harmonyBridge?.outgoingBinding ?? CallManager.instance.outgoingBinding;
    binding.service = status;
  }

  @override
  void setEndGroupCallIfLastConnected(EndGroupCallIfLastConnected? handler) {
    if (_harmonyBridge == null) {
      CallManager.instance.onEndGroupCallIfLastConnected = handler;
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

  /// 三端鉴权成功后绑定当前账号，异步恢复通过设备状态刷新已打开的群聊。
  void _restoreGroupParticipation(int sdkAppId, String userId) {
    if (sdkAppId <= 0 || userId.isEmpty) return;
    // 不等待磁盘读取，避免推迟来电监听或首个接通事件。
    unawaited(_callMessageDeviceTracker.restoreGroupCalls(
      GroupCallParticipationStore(sdkAppId, userId),
      signals: TencentImSDKPlugin.v2TIMManager.getSignalingManager(),
      messages: TencentImSDKPlugin.v2TIMManager.getMessageManager(),
    ));
  }

  /// 两种登录入口都等通话鉴权成功后才注册监听及开启多端能力。
  Future<TUIActionCallback> _initializeCallEngine(
    int sdkAppId,
    String userId,
    String userSig,
  ) async {
    final epoch = _callSessionEpoch;
    final result = await TUICallEngine.instance.init(sdkAppId, userId, userSig);
    // 登出后迟到的成功回包不能重新绑定旧账号的存储和监听。
    if (result.code == TUIError.success && epoch == _callSessionEpoch) {
      _restoreGroupParticipation(sdkAppId, userId);
      await _attachCallSession(userId, epoch);
    }
    return result;
  }

  /// 通话引擎就绪后绑定监听并启用平台能力。
  Future<void> _attachCallSession(String userId, int epoch) async {
    final state = CallStore.shared.state;
    _sessionCall = null;
    _sessionCallEnd = null;
    // 登录成功后只保留当前会话的监听，避免重复初始化订阅两次。
    unawaited(_callLoginEvents?.cancel());
    _callLoginEvents = LoginStore.shared.loginEventStream.listen((event) {
      switch (event) {
        case LoginEvent.kickedOffline:
        case LoginEvent.loginExpired:
          unawaited(_endSessionCall());
      }
    });
    state.activeCall.removeListener(_rememberSessionCall);
    state.selfInfo.removeListener(_rememberSessionCall);
    state.activeCall.addListener(_rememberSessionCall);
    state.selfInfo.addListener(_rememberSessionCall);
    _rememberSessionCall();

    CallStore.shared.removeListener(callEventListener);
    CallStore.shared.addListener(callEventListener);
    // 先撤销旧观察者，避免同一会话重复收到群通话回调。
    await TUICallEngine.instance.removeObserver(_groupObserver);
    await TUICallEngine.instance.addObserver(_groupObserver);
    await _setGroupRosterListener(enabled: true);
    // 绑定原生监听期间可能已经登出，旧任务不能再接管铃声、生命周期和播放回执。
    if (epoch != _callSessionEpoch) return;
    CallingBellFeature.instance.init(
      hasAndroidCallEnded: defaultTargetPlatform == TargetPlatform.android
          ? _hasAndroidCallEnded
          : null,
    );
    CallStore.shared.state.activeCall.removeListener(_checkDurationLimit);
    CallStore.shared.state.activeCall.addListener(_checkDurationLimit);
    GlobalState.instance.groupControl.removeListener(_checkDurationLimit);
    GlobalState.instance.groupControl.addListener(_checkDurationLimit);
    AppLifecycle.instance.currentState.removeListener(_onCallLifecycleChanged);
    AppLifecycle.instance.currentState.addListener(_onCallLifecycleChanged);
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      _callbackAccount = userId;
      // 正常挂断只结束场次。同账号重新登录也必须丢弃旧代次的播放回执。
      TUICallKitPlatform.instance.onRemotePlaybackChanged = () {
        if (epoch == _callSessionEpoch && userId == _callbackAccount) {
          _restoreCurrentCallCallbacks();
        }
      };
    }
    if (Platform.isAndroid) {
      state.activeCall.removeListener(_syncForegroundNotification);
      _callMessageDeviceTracker.removeListener(_syncForegroundNotification);
      state.activeCall.addListener(_syncForegroundNotification);
      _callMessageDeviceTracker.addListener(_syncForegroundNotification);
      _syncForegroundNotification();
    }
    // 先恢复现有监听，再消费安卓待处理的来电，避免唤醒和即时邀请交错。
    _restoreCurrentCallCallbacks();
    if (Platform.isAndroid) _syncAndroidIncomingCall();
    if (Platform.isAndroid || Platform.isIOS) {
      state.activeCall.removeListener(_updatePhoneObservation);
      state.selfInfo.removeListener(_updatePhoneObservation);
      state.activeCall.addListener(_updatePhoneObservation);
      state.selfInfo.addListener(_updatePhoneObservation);
      _updatePhoneObservation();
    }
    if (Platform.isIOS) {
      pictureInPictureFeature = IosPipFeature();
    }

    // 原生登录完成后统一配置，呼叫、重试和追加邀请都使用同一个通话 Store。
    if (xiaomiCallChannelId.isNotEmpty) {
      await configureCallPushChannel(CallStore.shared);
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

  /// 本机接通事件和通话类型可能先后到达，任一侧更新都重新核对场次。
  void _syncForegroundNotification() {
    if (_sessionCallEnd != null) return;
    final call = CallStore.shared.state.activeCall.value;
    ForegroundService.syncCall(
      callId: call.callId,
      connectedCallId: _callMessageDeviceTracker.value.connectedCallId,
      mediaType: call.mediaType,
    );
  }

  /// 保存会话退出所需的最后一场，并以当前 SDK 状态更新群聊横幅。
  void _rememberSessionCall() {
    final login = LoginStore.shared.loginState;
    if (_sessionCallEnd != null || login.loginStatus != LoginStatus.logined) {
      return;
    }
    final state = CallStore.shared.state;
    final self = state.selfInfo.value;
    final call = state.activeCall.value;
    final account = login.loginUserInfo?.userID;
    final media = call.mediaType;
    // 挂断时静音的引擎可能被下一通复用，仅本人再次接通才恢复播放。
    if (media != null && self.id == account &&
        self.status == CallParticipantStatus.accept) {
      CallManager.instance.restoreRemotePlayback();
    }
    // 群属性要等参会名单同步，振铃期从同账号的本机 SDK 状态提供最早的横幅。
    _callMessageDeviceTracker.setLocalGroupBanner(
      account != null &&
              account.isNotEmpty &&
              self.id == account &&
              self.status != CallParticipantStatus.none &&
              call.chatGroupId.isNotEmpty &&
              call.inviterId.isNotEmpty &&
              media != null &&
              (call.callId.isNotEmpty || call.inviterId == account)
          ? (
              groupId: call.chatGroupId,
              callId: call.callId,
              accountId: account,
              callerId: call.inviterId,
              mediaType: media,
              joined: self.status == CallParticipantStatus.accept,
            )
          : null,
    );
    if (self.status == CallParticipantStatus.waiting) {
      // 来电资料与回调在同一轮到达，等独立多人标识绑定后再检查是否为单聊。
      scheduleMicrotask(_syncDirectCallRinging);
    } else if (self.status == CallParticipantStatus.accept &&
        self.id == account &&
        call.chatGroupId.isEmpty &&
        call.inviteeIds.length <= 1) {
      // Android、iOS 的本人状态和引擎接通通知顺序不固定，沿用已确认的单聊身份。
      _callMessageDeviceTracker.acceptDirect(call.callId);
    } else {
      _callMessageDeviceTracker.clearDirectRinging();
    }
    _sessionCall = self.status == CallParticipantStatus.none || media == null
        ? null
        : (
            callId: call.callId,
            reject: self.status == CallParticipantStatus.waiting &&
                call.inviterId.isNotEmpty &&
                call.inviterId != self.id,
          );
    _syncCallScreen();
  }

  /// 等待和接通期间按本机前台状态常亮，通话缩成应用内小窗时仍保留。
  void _syncCallScreen() {
    final enabled = _sessionCall != null && AppLifecycle.instance.isForeground;
    if (_callScreenOn == enabled) return;
    _callScreenOn = enabled;
    TUICallKitPlatform.instance.setCallScreenOn(enabled);
  }

  /// Android 和 iOS 只从当前 SDK 等待状态投影单聊，不要求主叫已拿到场次 ID。
  void _syncDirectCallRinging() {
    final login = LoginStore.shared.loginState;
    final account = login.loginUserInfo?.userID ?? '';
    final state = CallStore.shared.state;
    final call = state.activeCall.value;
    final group = GlobalState.instance.groupCallSession.value;
    if (_sessionCallEnd != null ||
        login.loginStatus != LoginStatus.logined ||
        state.selfInfo.value.id != account ||
        state.selfInfo.value.status != CallParticipantStatus.waiting ||
        call.mediaType == null ||
        call.inviterId.isEmpty ||
        call.chatGroupId.isNotEmpty ||
        call.inviteeIds.length > 1 ||
        (group?.ended == false &&
            (group!.callId.isEmpty || group.callId == call.callId))) {
      _callMessageDeviceTracker.clearDirectRinging();
      return;
    }
    final caller = call.inviterId == account;
    // 旧来电可能缺少名单，入站用原主叫；出站仍需要实际受邀者才能定位会话。
    final invitee = call.inviteeIds.firstOrNull;
    if (!caller && invitee != null && invitee != account) {
      _callMessageDeviceTracker.clearDirectRinging();
      return;
    }
    _callMessageDeviceTracker.ringDirect(
      callId: call.callId,
      accountId: account,
      peerId: caller ? invitee ?? '' : call.inviterId,
      isCaller: caller,
      isVideo: call.mediaType == CallMediaType.video,
    );
  }

  /// 先发结束信令，同时撤下本机界面并停止采集，失败也允许继续登出。
  Future<void> _endSessionCall() {
    if (_sessionCallEnd case final ending?) return ending;
    final call = _sessionCall;
    final callId = call?.callId ?? _systemIncomingCallId;
    final engine = TUICallEngine.instance;
    // 先释放旧通话回调，不能撤销随后提交的登出结束信令。
    CallManager.instance.resetHangupWait();
    CallManager.instance.invalidateDevicePreparation();
    final signal = _sessionCallEnd = call == null
        ? Future<void>.value()
        : _sendSessionEndSignal(engine, reject: call.reject);

    // 先作废在途接听与权限回调，防止失效后重新开麦或恢复通话页面。
    _callSessionEpoch++;
    if (_callbackAccount != null) {
      _callbackAccount = null;
      TUICallKitPlatform.instance.onRemotePlaybackChanged = null;
    }
    _outgoing.resetSession();
    _sessionCall = null;
    _updatePhoneObservation();
    _syncCallScreen();
    _callMessageDeviceTracker.clearDirectRinging();
    _callMessageDeviceTracker.setLocalGroupBanner(null);
    _systemIncomingCallId = null;
    voIPDataSyncHandler.clear();
    fcmDataSyncHandler.clear();
    _clearAndroidLockedVideo();
    _durationLimit.reset();
    CallingBellFeature.instance.dispose();
    ForegroundService.stop();
    if (callId != null && callId.isNotEmpty) {
      voIPDataSyncHandler.handleCallEnded(callId);
    }
    _closePage();
    if (call != null) {
      // 结束信令依赖网络，本端采集与回包分开关闭。
      unawaited(
        Future.wait<void>([engine.closeMicrophone(), engine.closeCamera()])
            .then<void>((_) {}, onError: (Object error) {
          AppServiceLocator.maybeGet<AppLogger>()?.warning(
            '退出会话前关闭采集设备失败（${error.runtimeType}）',
          );
        }),
      );
    }
    return signal;
  }

  /// 调用底层引擎，避免迟到的 Store 成功回包清空重登后的通话快照。
  Future<void> _sendSessionEndSignal(
    TUICallEngine engine, {
    required bool reject,
  }) async {
    final logger = AppServiceLocator.maybeGet<AppLogger>();
    try {
      final result = await (reject ? engine.reject() : engine.hangup())
          .timeout(_sessionEndTimeout);
      if (result.code != TUIError.success) {
        logger?.warning('退出会话前结束通话失败（${result.code.rawValue}）');
      }
    } catch (error) {
      logger?.warning('退出会话前结束通话失败（${error.runtimeType}）');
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

  /// 先结束通话并清理本机会话，再发起原生引擎注销。
  Future<void> _detachCallSession() async {
    final ending = _endSessionCall();
    await _setGroupRosterListener(enabled: false);
    final state = CallStore.shared.state;
    state.activeCall.removeListener(_rememberSessionCall);
    state.selfInfo.removeListener(_rememberSessionCall);
    state.activeCall.removeListener(_syncForegroundNotification);
    _callMessageDeviceTracker.removeListener(_syncForegroundNotification);
    // 取消登录失效订阅，后续只能由新会话处理 SDK 登录事件。
    unawaited(_callLoginEvents?.cancel());
    _callLoginEvents = null;

    // 清理当前场次的业务缓存，防止下一次登录继承旧记录和主持权限。
    _acceptedCallAttempt.value = null;
    _callMessageDeviceTracker.clear();
    setGroupCallRecordingHandler(null);
    setEndGroupCallIfLastConnected(null);
    _groupControlLifecycle.clear(clearAuthority: true);
    _groupCallResultTracker.clear();
    groupCallAttendance.clear();
    CallManager.instance.clearGroupRequest();
    _memberSubtitleCache.clear();
    GlobalState.instance.callPeerOrganization.clear();
    GlobalState.instance.clearGroupCall();
    if (Platform.isAndroid || Platform.isIOS) {
      state.activeCall.removeListener(_updatePhoneObservation);
      state.selfInfo.removeListener(_updatePhoneObservation);
      _phoneObservedCallId = null;
      TUICallKitPlatform.instance.observeSystemPhoneDuring(null);
    }
    state.activeCall.removeListener(_checkDurationLimit);
    GlobalState.instance.groupControl.removeListener(_checkDurationLimit);
    AppLifecycle.instance.currentState.removeListener(_onCallLifecycleChanged);
    CallStore.shared.removeListener(callEventListener);
    if (Platform.isIOS && pictureInPictureFeature != null) {
      pictureInPictureFeature!.dispose();
      pictureInPictureFeature = null;
    }
    // 即使平台监听移除失败，也要发出通话引擎注销请求。
    try {
      await ending;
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
    // 登录失效已提交结束信令，时长监听无需再次挂断。
    if (_sessionCallEnd != null) return;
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

  /// 按本机实际接通状态绑定退出和系统电话监听，注销开始就撤销旧场次。
  void _updatePhoneObservation() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    final state = CallStore.shared.state;
    final active = state.activeCall.value;
    final connected = _sessionCallEnd == null &&
            active.callId.isNotEmpty &&
            (active.mediaType == CallMediaType.audio ||
                active.mediaType == CallMediaType.video) &&
            state.selfInfo.value.status == CallParticipantStatus.accept
        ? active.callId
        : null;
    // 锁屏和小窗都保留接通状态，不能按窗口的创建和销毁判断退出。
    if (Platform.isAndroid && _taskRemovalCallId != connected) {
      _taskRemovalCallId = connected;
      TUICallKitPlatform.instance.observeTaskRemovalDuring(connected);
    }
    final callId = Platform.isIOS || active.mediaType == CallMediaType.audio
        ? connected
        : null;
    if (callId == _phoneObservedCallId) return;
    _phoneObservedCallId = callId;
    TUICallKitPlatform.instance.observeSystemPhoneDuring(callId);
  }

  /// 将生命周期转换绑定到原回调端口，再恢复来电展示和通话时限检查。
  void _onCallLifecycleChanged() {
    _syncCallScreen();
    final state = AppLifecycle.instance.currentState.value;
    // 退后台时实时信令可能早于推送，回到前台时系统通话界面也可能刚释放引擎。
    if (state == AppLifecycleState.resumed || state == AppLifecycleState.paused) {
      _restoreCurrentCallCallbacks();
    }
    _syncAndroidIncomingCall();
    if (!AppLifecycle.instance.isForeground) return;
    if (state == AppLifecycleState.resumed) {
      CallManager.instance.refreshAndroidGroupInvite();
      unawaited(_refreshPendingRejoins());
    }
    pageRouter.prepareVisibleWaitingMedia();
    _checkDurationLimit();
    if (!Platform.isAndroid && defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    final callState = CallStore.shared.state;
    if ((Platform.isAndroid && _readAndroidIncomingCall() != null) ||
        callState.selfInfo.value.status == CallParticipantStatus.accept ||
        _systemIncomingCallId == callState.activeCall.value.callId) {
      _showPage();
    }
  }

  /// 生命周期和宿主导航就绪时都可恢复已接通的锁屏场次，等待原通话页首帧再交接。
  void restoreAndroidLockedCallPresentation() {
    if (!_androidIncomingCallReady || !AppLifecycle.instance.isForeground) {
      return;
    }
    final identity = fcmDataSyncHandler.connectedLockedCall;
    if (identity == null ||
        identity == _lockedPageHandoff ||
        _readAndroidIncomingCall()?.identity != identity) {
      return;
    }
    _lockedPageHandoff = identity;
    final requested = pageRouter.restoreLockedCallPage((presented) {
      if (_lockedPageHandoff != identity) return;
      _lockedPageHandoff = null;
      if (presented &&
          AppLifecycle.instance.isForeground &&
          fcmDataSyncHandler.completeLockedHandoff(identity)) {
        _clearAndroidLockedVideo();
        Logger.info('Android 锁屏通话已交回 OA 首帧');
      }
    });
    if (!requested) _lockedPageHandoff = null;
  }

  /// 从已登录账号和 SDK 场次共同确认来电，旧账号或本机发起的邀请不参与通知。
  AndroidIncomingCall? _readAndroidIncomingCall() {
    if (!_androidIncomingCallReady || _sessionCallEnd != null) return null;
    final state = CallStore.shared.state;
    final active = state.activeCall.value;
    final self = state.selfInfo.value;
    final userId = LoginStore.shared.loginState.loginUserInfo?.userID;
    final mediaType = active.mediaType;
    if (userId == null ||
        userId.isEmpty ||
        self.id != userId ||
        self.status == CallParticipantStatus.none ||
        active.callId.isEmpty ||
        active.inviterId.isEmpty ||
        active.inviterId == userId ||
        mediaType == null ||
        _hasAndroidCallEnded(active.callId)) {
      return null;
    }
    // 采用 OA 顶部来电横幅的多人判定。锁屏只携带已到达 SDK 的少量成员头像。
    final group = GlobalState.instance.groupCall.value;
    final kind = AndroidCallKind.fromInvitation(
      chatGroupId: active.chatGroupId,
      inviteeCount: active.inviteeIds.length,
      hasGroupSnapshot:
          group != null && !group.ended && group.callId == active.callId,
    );
    final multi = kind != AndroidCallKind.single;
    final members = {
      if (multi)
        for (final participant in state.allParticipants.value)
          if (participant.id.isNotEmpty && participant.id != self.id)
            participant.id: participant,
    }.values;
    final context = Bootloader.instance.navigator?.context;
    final text = context != null && context.mounted
        ? AppLocalization.of(context)
        : null;
    // Android 为两种多人来源提供独立文案，单聊继续沿用 OA 的来电横幅。
    final subtitle = multi
        ? null
        : mediaType == CallMediaType.video
            ? text?.callInvitedToVideoCall
            : text?.callInvitedToAudioCall;
    return (
      identity: (callId: active.callId, userId: userId),
      inviterId: active.inviterId,
      mediaType: mediaType,
      waiting: self.status == CallParticipantStatus.waiting,
      kind: kind,
      subtitle: subtitle,
      memberAvatars: [for (final member in members.take(3)) member.avatarURL],
      memberCount: members.length,
    );
  }

  /// 通话 ID 只在当前 SDK 已登录的账号内参与 Android 来电结束处理。
  AndroidCallIdentity? _androidCallIdentity(String callId) {
    if (defaultTargetPlatform != TargetPlatform.android || callId.isEmpty) {
      return null;
    }
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    if (account == null || account.isEmpty) return null;
    return (callId: callId, userId: account);
  }

  /// 后台和前台都忽略同账号已结束场次在 Store 残留的状态。
  bool _hasAndroidCallEnded(String callId) {
    final identity = _androidCallIdentity(callId);
    return identity != null && fcmDataSyncHandler.hasEnded(identity);
  }

  /// SDK 分步写入场次和本人状态，等当轮同步完成再决定是否发布或撤销通知。
  void _syncAndroidIncomingCall() {
    if (!_androidIncomingCallReady) return;
    scheduleMicrotask(() {
      if (!_androidIncomingCallReady) return;
      if (kDebugMode &&
          Platform.isAndroid &&
          CallStore.shared.state.selfInfo.value.status ==
              CallParticipantStatus.waiting) {
        _traceIncomingState('同步待接听状态');
      }
      fcmDataSyncHandler.sync(foreground: AppLifecycle.instance.isForeground);
      _syncAndroidLockedControls();
    });
  }

  /// 只记录来电判断所需的状态和字段是否齐备，便于对照原生回调与界面入口。
  void _traceIncomingState(String stage) {
    if (!kDebugMode || (!Platform.isAndroid && !Platform.isIOS)) return;
    final state = CallStore.shared.state;
    final active = state.activeCall.value;
    final self = state.selfInfo.value;
    final loginId = LoginStore.shared.loginState.loginUserInfo?.userID;
    debugPrint(
      'OA来电诊断 $stage '
      '通话就绪=${_callbackAccount != null} 退出中=${_sessionCallEnd != null} '
      '前台=${AppLifecycle.instance.isForeground} 本人状态=${self.status.name} '
      '有场次=${active.callId.isNotEmpty} 有媒体=${active.mediaType != null} '
      '有主叫=${active.inviterId.isNotEmpty} 本机发起=${active.inviterId == self.id} '
      '登录匹配=${loginId != null && loginId.isNotEmpty && loginId == self.id}',
    );
  }

  /// 锁屏页只接收同一已接通场次的设备事实和本人会控权限。
  void _syncAndroidLockedControls() {
    final identity = fcmDataSyncHandler.connectedLockedCall;
    if (identity == null) {
      if (!fcmDataSyncHandler.hasLockedCall) _clearAndroidLockedVideo();
      return;
    }
    final call = _readAndroidIncomingCall();
    if (call == null || call.identity != identity) return;
    final devices = DeviceStore.shared.state;
    final multi = call.kind != AndroidCallKind.single;
    // 群设备以匹配的本人会控为准，策略尚未到达时仍允许关闭已开启的设备。
    final policy = GlobalState.instance.groupControl.value;
    final group = multi &&
            policy?.callId == identity.callId &&
            policy?.selfId == identity.userId
        ? policy
        : null;
    final microphoneOn =
        group?.microphoneOn ?? devices.microphoneStatus.value == DeviceStatus.on;
    final cameraOn = group?.cameraOn ?? CallManager.instance.localCameraOn;
    final participants = CallStore.shared.state.allParticipants.value;
    TUICallKitPlatform.instance.updateAndroidLockedControls({
      'callId': identity.callId,
      'userId': identity.userId,
      'callKind': call.kind.name,
      'memberAvatars': call.memberAvatars,
      'memberCount': call.memberCount,
      'microphoneOn': microphoneOn,
      'microphoneEnabled': group?.isDevicePending(
                identity.userId,
                GroupControlDevice.microphone,
              ) != true &&
          (microphoneOn || !multi || group?.canOpenMicrophone == true),
      'speakerOn': devices.currentAudioRoute.value == AudioRoute.speakerphone,
      'cameraOn': cameraOn,
      'cameraEnabled': group?.isDevicePending(
                identity.userId,
                GroupControlDevice.camera,
              ) != true &&
          (cameraOn ||
              (_androidLockedCameraCall == identity &&
                  (!multi || group?.canOpenCamera == true))),
      'remoteCameraOn': participants.any(
        (item) => item.id == call.inviterId && item.isCameraOpened,
      ),
    });
  }

  /// 使用已有设备入口。权限复核或系统路由回读后，旧窗口不能再操作别的场次。
  Future<bool> _changeAndroidLockedDevice(
    AndroidIncomingCall call,
    AndroidLockedDevice device,
  ) async {
    final identity = call.identity;
    bool isCurrent() =>
        fcmDataSyncHandler.connectedLockedCall == identity &&
        _readAndroidIncomingCall()?.identity == identity;
    if (!isCurrent()) return false;
    final manager = CallManager.instance;
    final devices = DeviceStore.shared.state;
    final multi = call.kind != AndroidCallKind.single;
    final controller = manager.groupControl;
    final group = multi &&
            controller?.callId == identity.callId &&
            controller?.selfId == identity.userId
        ? controller
        : null;
    final cameraVisible = multi || call.mediaType == CallMediaType.video;
    switch (device) {
      case AndroidLockedDevice.speaker:
        // SDK 路由与系统出音由 OA 的同一入口确认，解锁后继续沿用本次选择。
        await manager.selectMobileAudioOutput(
          devices.currentAudioRoute.value == AudioRoute.speakerphone
              ? 'earpiece'
              : 'speaker',
          connected: true,
          isRequested: isCurrent,
        );
      case AndroidLockedDevice.flip:
        if (!cameraVisible || !(group?.value.cameraOn ?? manager.localCameraOn)) {
          return false;
        }
        await manager.flipCamera();
      case AndroidLockedDevice.microphone:
      case AndroidLockedDevice.camera:
        final camera = device == AndroidLockedDevice.camera;
        if (camera && !cameraVisible) return false;
        final groupDevice = camera
            ? GroupControlDevice.camera
            : GroupControlDevice.microphone;
        final isOn = camera
            ? group?.value.cameraOn ?? manager.localCameraOn
            : group?.value.microphoneOn ??
                devices.microphoneStatus.value == DeviceStatus.on;
        if (!isOn) {
          // 锁屏只使用现有授权和已启动的媒体服务，拒绝授权的设备保持关闭。
          if (camera && _androidLockedCameraCall != identity) return false;
          final permission = await Permission.check(
            camera ? PermissionType.camera : PermissionType.microphone,
          );
          if (!permission.isUsable || !isCurrent()) return false;
        }
        if (multi) {
          if (group != null && manager.groupControl == group) {
            return (await group.setSelfDevice(groupDevice, !isOn)).success;
          }
          if (!isOn) return false;
          if (camera) {
            await manager.closeLocalCamera();
          } else {
            await manager.closeLocalMicrophone();
          }
        } else if (camera) {
          final local = _androidLockedLocalView;
          // SDK 关相机后可能释放本端绑定，重开前恢复当前锁屏纹理。
          if (!isOn && local != null && local.identity == identity) {
            await TUICallEngine.instance.callExperimentalAPI({
              'api': 'setLocalView',
              'params': {'videoView': local.view},
            });
            if (!isCurrent()) return false;
          }
          await manager.toggleCamera(checkPermissionOnly: true);
        } else {
          await manager.toggleMicrophone(checkPermissionOnly: true);
        }
    }
    return isCurrent();
  }

  /// 通知按钮进入原有页面和 CallManager，接听仍需等待 Android 可展示权限界面。
  void handleAndroidIncomingCallAction(
    String action,
    String callId,
    String userId,
  ) {
    fcmDataSyncHandler.handleAction(
      action,
      (callId: callId, userId: userId),
      foreground: AppLifecycle.instance.isForeground,
    );
  }

  /// 执行原生来电窗口请求。OA 在等待接听时恢复前台也可接管最终接通的场次。
  Future<bool> handleAndroidLockedCallAction(
    String action,
    AndroidCallIdentity identity,
    AndroidLockedVideo? video,
  ) async {
    final success = await fcmDataSyncHandler.handleLockedAction(
      action,
      identity,
      video,
    );
    if (action == 'accept' && success) {
      Logger.info('Android 锁屏来电已接听');
      _onCallLifecycleChanged();
    }
    if (fcmDataSyncHandler.connectedLockedCall == identity) {
      _syncAndroidLockedControls();
    }
    return success;
  }

  /// 在可见窗口启动系统媒体服务，随后沿用 Android 的通话权限和媒体准备顺序。
  Future<bool> _acceptAndroidLockedCall(AndroidIncomingCall call) async {
    final owner = Object();
    // 复用通话标识再次受邀时，上一轮的权限或前台服务回执也不能接听新邀请。
    final epoch = CallManager.instance.sessionEpoch;
    final attempt = fcmDataSyncHandler.lockedAttempt;
    bool currentAttempt() => epoch == CallManager.instance.sessionEpoch &&
        attempt != null && attempt == fcmDataSyncHandler.lockedAttempt;
    // OA 群语音允许成员按会控开启镜头，已授权时先为本场准备相机服务。
    final cameraService = call.mediaType == CallMediaType.video ||
        (call.kind != AndroidCallKind.single &&
            (await Permission.check(PermissionType.camera)).isUsable);
    final waiting = _readAndroidIncomingCall();
    if (!currentAttempt() || waiting?.identity != call.identity || waiting?.waiting != true) {
      return false;
    }
    if (!await ForegroundService.startForLockedCall(
      owner,
      video: cameraService,
    )) {
      return false;
    }
    var accepted = false;
    try {
      // 前台服务回执可能晚于换场，只有当前邀请仍在振铃才提交接听。
      final current = _readAndroidIncomingCall();
      if (!currentAttempt() || current?.identity != call.identity || current?.waiting != true) {
        return false;
      }
      _androidLockedCameraCall = cameraService ? call.identity : null;
      accepted = await CallManager.instance.accept(lockedCall: call.identity);
      return accepted;
    } finally {
      if (!accepted) {
        if (epoch == CallManager.instance.sessionEpoch &&
            (currentAttempt() || !fcmDataSyncHandler.hasLockedCall) &&
            _androidLockedCameraCall == call.identity) {
          _androidLockedCameraCall = null;
        }
        ForegroundService.stop(owner: owner);
      }
    }
  }

  /// 锁屏页只渲染本端和邀请人画面，沿用会控决定本地设备是否开启。
  void _bindAndroidLockedVideo(
    AndroidIncomingCall call,
    AndroidLockedVideo video,
  ) {
    if (call.mediaType != CallMediaType.video &&
        call.kind == AndroidCallKind.single) {
      return;
    }
    _androidLockedLocalView = (identity: call.identity, view: video.local);
    if (call.kind != AndroidCallKind.single) {
      GlobalState.instance.groupLocalVideoView.value = (
        callId: call.identity.callId,
        userId: call.identity.userId,
        viewId: video.local,
      );
    }
    final engine = TUICallEngine.instance;
    engine.callExperimentalAPI({
      'api': 'setLocalView',
      'params': {'videoView': video.local},
    }).ignore();
    engine.startRemoteView(call.inviterId, video.remote).ignore();
  }

  /// 仅清理原生纹理的投影，避免覆盖已由 OA 通话页绑定的新控件。
  void _clearAndroidLockedVideo() {
    _androidLockedCameraCall = null;
    final previous = _androidLockedLocalView;
    _androidLockedLocalView = null;
    final view = GlobalState.instance.groupLocalVideoView;
    if (previous != null &&
        view.value?.callId == previous.identity.callId &&
        view.value?.viewId == previous.view) {
      view.value = null;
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
    state.activeCall.addListener(pageRouter.prepareVisibleWaitingMedia);
    state.allParticipants.addListener(_syncGroupCall);
    // 后台唤醒时来电事件可能早于通话监听注册，直接观察 SDK 已写入的场次与本人状态。
    state.activeCall.addListener(voIPDataSyncHandler.handleCallStateChanged);
    state.selfInfo.addListener(voIPDataSyncHandler.handleCallStateChanged);
    state.activeCall.addListener(_syncAndroidIncomingCall);
    state.selfInfo.addListener(_syncAndroidIncomingCall);
    state.allParticipants.addListener(_syncAndroidIncomingCall);
    if (Platform.isAndroid) {
      final deviceState = DeviceStore.shared.state;
      deviceState.microphoneStatus.addListener(_syncAndroidIncomingCall);
      deviceState.cameraStatus.addListener(_syncAndroidIncomingCall);
      deviceState.currentAudioRoute.addListener(_syncAndroidIncomingCall);
      GlobalState.instance.groupControl.addListener(_syncAndroidIncomingCall);
      GlobalState.instance.groupCall.addListener(_syncAndroidIncomingCall);
    }
    state.selfInfo.addListener(() async {
      _syncGroupCall();
      final activeCall = state.activeCall.value;
      final callStatus = state.selfInfo.value.status;
      if (callStatus != CallParticipantStatus.none &&
          activeCall.inviterId.isNotEmpty &&
          activeCall.inviterId == state.selfInfo.value.id &&
          CallManager.instance.confirmOutgoing()) {
        return;
      }
      // SDK 可能先清空媒体类型再通知本人空闲；此时仍须撤下旧页面。
      if (callStatus == CallParticipantStatus.none) {
        CallManager.instance.observeIncomingIdle();
        if (defaultTargetPlatform == TargetPlatform.android) {
          fcmDataSyncHandler.observeIdle();
        }
        if (GlobalState.instance.groupCall.value?.canRetry != true) _closePage();
      } else if (activeCall.mediaType == null) {
        return;
      } else if (callStatus == CallParticipantStatus.waiting) {
        if (Platform.isIOS) _traceIncomingState('同步待接听状态');
        _showPage();
      } else if (callStatus == CallParticipantStatus.accept) {
        CallManager.instance.confirmIncomingAnswer(activeCall.callId);
        voIPDataSyncHandler.clearConnectingCall(activeCall.callId);
        // 引擎接通事件可能先于 Store，确认本人接通后再补登记设备交接。
        unawaited(CallManager.instance.prepareConnectedCallDevices(activeCall.callId));
        _showPage();
      }
    });
  }

  /// 前台复用来电横幅和通话页，预热中的 Android 引擎只发布系统通知。
  void _showPage() {
    if (_sessionCallEnd != null) return;
    final activeCall = CallStore.shared.state.activeCall.value;
    final self = CallStore.shared.state.selfInfo.value;
    if (activeCall.mediaType == null ||
        self.status == CallParticipantStatus.none ||
        _hasAndroidCallEnded(activeCall.callId)) {
      return;
    }
    final currentRoute = pageRouter.getCurrentPageRoute();
    if (currentRoute == CallPageType.calling) {
      pageRouter.prepareVisibleWaitingMedia();
    }
    final incoming =
        activeCall.inviterId != self.id &&
        self.status == CallParticipantStatus.waiting;
    // 来电状态可能早于邀请事件，确认对端身份后立即作废尚在校验的主叫。
    if (incoming && activeCall.inviterId.isNotEmpty) _outgoing.invalidate();
    if (Platform.isAndroid) {
      if (fcmDataSyncHandler.hasLockedCall) {
        restoreAndroidLockedCallPresentation();
        return;
      }
      if (incoming && !AppLifecycle.instance.isForeground) return;
    }
    if (incoming &&
        activeCall.callId == _systemIncomingCallId &&
        (currentRoute == CallPageType.none ||
            currentRoute == CallPageType.banner)) {
      // 页面沿用 SDK 的待接听状态，权限、媒体准备和接通回包各自继续执行。
      pageRouter.showCallingPage(replaceIncomingBanner: true);
      if (pageRouter.getCurrentPageRoute() == CallPageType.calling) {
        Logger.info('系统来电已准备完整通话页');
      }
      return;
    }
    // 安卓群来电的接通通知可能早于按钮回执。仅替换前台仍在显示的横幅，
    // 不依赖原横幅继续挂载，也不展开用户已经缩小的通话。
    if (defaultTargetPlatform == TargetPlatform.android &&
        currentRoute == CallPageType.banner &&
        AppLifecycle.instance.isForeground &&
        activeCall.callId.isNotEmpty &&
        activeCall.chatGroupId.isNotEmpty &&
        self.status == CallParticipantStatus.accept &&
        self.id == LoginStore.shared.loginState.loginUserInfo?.userID &&
        self.id != activeCall.inviterId) {
      pageRouter.showCallingPage(replaceIncomingBanner: true);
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

    // 群与临时多人共用已有来电横幅，已展开的界面沿用原通话页。
    if (GlobalState.instance.enableIncomingBanner &&
        incoming &&
        CallStore.shared.state.selfInfo.value.status ==
            CallParticipantStatus.waiting) {
      pageRouter.showIncomingBanner();
      if (kDebugMode && (Platform.isAndroid || Platform.isIOS)) {
        debugPrint('OA来电诊断 前台横幅路由 ${pageRouter.getCurrentPageRoute().name}');
      }
    } else {
      pageRouter.showCallingPage();
      // 先让真实呼叫接管同一个浮层，再清除准备状态，避免中间露出聊天界面。
      if (activeCall.inviterId == self.id) _outgoing.handOff();
    }
  }

  void _closePage() async {
    if (pageRouter.getCurrentPageRoute() == CallPageType.none) return;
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
