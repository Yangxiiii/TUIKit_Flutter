import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/manager/outgoing_call_status.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart'
    hide GroupCallMember, GroupCallMemberStatus;

import '../hint/timer_widget.dart';
import '../participant/call_video_view.dart';
import 'group_camera_capability.dart';
import 'group_call_controls.dart';
import 'group_call_hangup_dialog.dart';
import 'group_call_recording_action.dart';
import 'group_call_scene.dart';
import 'group_call_member.dart';
import 'group_call_management_flow.dart';
import 'group_call_control_feedback.dart';
import 'package:tencent_calls_uikit/src/state/group_control_state.dart';
import 'group_call_projection.dart';

/// 群和临时多人通话的 SDK 适配页，媒体状态与邀请结果都来自当前场次。
class CallGridWidget extends StatefulWidget {
  const CallGridWidget({
    super.key,
    required this.controller,
    this.enableAITranscriber = false,
    this.isCurrentPresentation,
    this.onInvite,
  });

  /// 上层统一持有 SDK 控制器，群画面使用独立成员视频视图。
  final CallCoreController controller;

  /// 保留公共配置兼容，当前群通话设计未展示转写入口。
  final bool enableAITranscriber;

  /// 原路由浮层的身份检查，SDK 尚未分配通话 ID 时仍能隔离旧页面。
  final bool Function()? isCurrentPresentation;

  /// 由当前全屏路由打开选人页，重呼名单沿用同一入口。
  final VoidCallback? onInvite;

  @override
  State<CallGridWidget> createState() => _CallGridWidgetState();
}

/// 页面仅保存视图纹理、设备能力和弹层忙碌态，不推导远端主持权限。
class _CallGridWidgetState extends State<CallGridWidget> {
  /// 同一成员只绑定一个视频纹理，切换大画面时移动原节点。
  final Map<String, GlobalKey> _videoKeys = {};

  /// 真实原生能力未返回前隐藏翻转入口，不把移动设备默认为双摄像头。
  int? _cameraCount;

  /// 仅合并同一轮的结束确认及请求，旧回执不能挡住下一轮邀请的按钮。
  int? _endingEpoch;

  /// 同一成员的一次邀请完成前不重复点击；场次校验仍由 manager 执行。
  final Set<String> _inviting = {};

  Listenable get _updates => Listenable.merge([
    CallStore.shared.state.activeCall,
    CallStore.shared.state.selfInfo,
    CallStore.shared.state.allParticipants,
    CallStore.shared.state.speakerVolumes,
    DeviceStore.shared.state.microphoneStatus,
    DeviceStore.shared.state.cameraStatus,
    DeviceStore.shared.state.currentAudioRoute,
    GlobalState.instance.groupCall,
    GlobalState.instance.systemConnectingCallId,
    GlobalState.instance.answeringCallId,
    GlobalState.instance.groupControl,
    GlobalState.instance.groupCallRecording,
    CallManager.instance.backgroundBlur,
  ]);

  @override
  void initState() {
    super.initState();
    _loadCameraCapability();
  }

  /// 异步读取真实摄像头方向数量，页面销毁后不再更新入口可见性。
  Future<void> _loadCameraCapability() async {
    final count = await readGroupCameraCount();
    if (mounted) setState(() => _cameraCount = count);
  }

  /// 会控通知与 SDK 换场通知可能分帧到达，只消费当前场次的真实设备和权限。
  GroupControlState? get _control {
    final state = GlobalState.instance.groupControl.value;
    return state?.callId == CallStore.shared.state.activeCall.value.callId
        ? state
        : null;
  }

  /// 等待页以本地采集状态绘制，接通后使用会控或已加入成员的状态。
  (bool, bool) _localDeviceStates(CallParticipantInfo self) {
    final control = _control;
    if (control != null) return (control.microphoneOn, control.cameraOn);
    if (self.status == CallParticipantStatus.waiting) {
      final devices = DeviceStore.shared.state;
      return (devices.microphoneStatus.value == DeviceStatus.on,
          devices.cameraStatus.value == DeviceStatus.on);
    }
    return (self.isMicrophoneOpened, self.isCameraOpened);
  }

  /// 为本场成员按来源群解析姓名；临时多人通话只使用个人资料。
  List<GroupCallMember> _members(BuildContext context) {
    final self = CallStore.shared.state.selfInfo.value;
    final (microphoneOn, cameraOn) = _localDeviceStates(self);
    return projectGroupCallMembers(
        snapshot: GlobalState.instance.groupCall.value,
        call: CallStore.shared.state.activeCall.value,
        self: self,
        participants: CallStore.shared.state.allParticipants.value,
        microphoneOn: microphoneOn,
        cameraOn: cameraOn,
        volumes: CallStore.shared.state.speakerVolumes.value,
        resolveName: (id, nickname, fallback) => AppUserAvatarScope.personName(
          context,
          id,
          nickname: nickname,
          fallback: fallback,
          groupId: CallStore.shared.state.activeCall.value.chatGroupId.isNotEmpty
              ? CallStore.shared.state.activeCall.value.chatGroupId
              : GlobalState.instance.groupCall.value?.groupId,
        ),
      );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _updates,
    builder: (context, _) {
      final self = CallStore.shared.state.selfInfo.value;
      final call = CallStore.shared.state.activeCall.value;
      final snapshot = GlobalState.instance.groupCall.value;
      final control = _control;
      final (microphoneOn, cameraOn) = _localDeviceStates(self);
      final ended = snapshot?.ended ?? false;
      final connected = !ended && self.status == CallParticipantStatus.accept;
      final waiting = !ended && self.status == CallParticipantStatus.waiting;
      // 发起人重入后仍按原场次显示录制；主持权交接不会转移录制入口。
      final recording = GlobalState.instance.groupCallRecording;
      final isInitiator = recording.isInitiator(
        call.callId,
        self.id,
        call.inviterId,
      );
      final reservationKey =
          GlobalState.instance.groupCallSession.recordingReservationKey;
      final recordingStart = _recordingStart(call, self);
      final recordingScheduled = recording.isScheduled(
        call.callId,
        reservationKey: reservationKey,
      );
      final canRecord =
          isInitiator &&
          !ended &&
          recording.canToggle(
            call.callId,
            call.roomId,
            recordingStart,
            reservationKey: reservationKey,
          );
      final incoming =
          !ended &&
          call.inviterId != self.id &&
          self.status == CallParticipantStatus.waiting;
      final systemConnecting = incoming &&
          call.callId.isNotEmpty &&
          GlobalState.instance.systemConnectingCallId.value == call.callId;
      final answering = incoming &&
          !systemConnecting &&
          call.callId.isNotEmpty &&
          GlobalState.instance.answeringCallId.value == call.callId;
      final connecting = systemConnecting || answering;
      final inviterId = snapshot?.inviterId ?? call.inviterId;
      final members = _members(context);
      final manager = CallManager.instance;
      final epoch = manager.sessionEpoch;
      final title = snapshot?.groupName.isNotEmpty == true
          ? snapshot!.groupName
          : snapshot?.groupId.isNotEmpty == true
          ? '群通话'
          : '多人通话';
      return GroupCallScene(
        key: ValueKey(snapshot?.callId ?? call.callId),
        title: title,
        status: connected && !recordingScheduled
            ? const TimerWidget(fontSize: 12)
            : Text(
                ended
                    ? snapshot?.canRetry == true
                          ? '呼叫超时，无人接听'
                          : '通话已结束'
                    : recordingScheduled
                    ? const TimerWidget().formatDuration(0)
                    : incoming
                    ? '等待接听'
                    : '正在呼叫…',
                style: TextStyle(
                  fontSize: 12,
                  color: context.appColors.onScrimSecondary,
                ),
              ),
        members: members,
        inviterId: inviterId,
        selfId: self.id,
        incoming: incoming,
        outgoingWaiting: waiting && call.inviterId == self.id,
        connecting: connecting,
        ended: ended,
        video: call.mediaType == CallMediaType.video,
        // 仅本机可操作，旧路由或摄像头刚被会控关闭时不再提交。
        backgroundBlur: manager.supportsBackgroundBlur &&
                cameraOn &&
                (connected || (waiting && call.inviterId == self.id))
            ? (
                selected: manager.backgroundBlur.value,
                onTap: () async {
                  final current = CallStore.shared.state.selfInfo.value;
                  if (!mounted ||
                      epoch != manager.sessionEpoch ||
                      !(widget.isCurrentPresentation?.call() ?? true) ||
                      !_localDeviceStates(current).$2) {
                    return;
                  }
                  await manager.toggleBackgroundBlur(call.callId);
                },
              )
            : null,
        onManage: () => _management().open(),
        // 无人接听时仍可选人准备重呼，其他已结束场次隐藏邀请入口。
        onInvite: !ended || snapshot?.canRetry == true ? widget.onInvite : null,
        inviteEnabled:
            manager.canInviteInActiveCall || snapshot?.canRetry == true,
        videoBuilder: (id) =>
            !ended &&
                self.id.isNotEmpty &&
                (waiting && id == self.id ||
                    members.any((member) => member.id == id && member.joined))
            ? CallVideoView(
                key: _videoKeys.putIfAbsent(id, GlobalKey.new),
                userId: id,
                local: id == self.id,
                groupCallId: id == self.id ? call.callId : null,
              )
            : const SizedBox.shrink(),
        controls: GroupCallControls(
          video: call.mediaType == CallMediaType.video,
          incoming: incoming,
          connected: connected,
          ended: ended,
          retryable: snapshot?.canRetry ?? false,
          microphoneOn: !ended && microphoneOn,
          cameraOn: !ended && cameraOn,
          speakerOn:
              DeviceStore.shared.state.currentAudioRoute.value ==
              AudioRoute.speakerphone,
          canOpenMicrophone: waiting || control?.canOpenMicrophone == true,
          canOpenCamera: waiting || control?.canOpenCamera == true,
          microphonePending:
              control?.isDevicePending(
                self.id,
                GroupControlDevice.microphone,
              ) ==
              true,
          cameraPending:
              control?.isDevicePending(self.id, GroupControlDevice.camera) ==
              true,
          microphoneHint: groupDeviceHint(
            control,
            self.id,
            GroupControlDevice.microphone,
          ),
          cameraHint: groupDeviceHint(
            control,
            self.id,
            GroupControlDevice.camera,
          ),
          showRecording: isInitiator,
          recording: recording.isRecording(call.callId),
          recordingScheduled: recordingScheduled,
          recordingPending: recording.isPending(call.callId),
          onRecord: canRecord
              ? () => _toggleRecording(call.callId, reservationKey)
              : null,
          canFlip: connected && cameraOn && (_cameraCount ?? 0) > 1,
          accepting: answering,
          onEnd: () => _end(incoming: incoming, connected: connected),
          onAccept: systemConnecting ? null : CallManager.instance.accept,
          // 本地等待页与入会后会控使用同一组按钮，按当前阶段分发。
          onMicrophone: () => waiting
              ? CallManager.instance.toggleRingingDevice(
                  GroupControlDevice.microphone,
                )
              : _management().setDevice(
                  self.id,
                  GroupControlDevice.microphone,
                  !microphoneOn,
                ),
          onCamera: () => waiting
              ? CallManager.instance.toggleRingingDevice(
                  GroupControlDevice.camera,
                )
              : _management().setDevice(
                  self.id,
                  GroupControlDevice.camera,
                  !cameraOn,
                ),
          onSpeaker: CallManager.instance.toggleSpeaker,
          onFlip: CallManager.instance.flipCamera,
          onRetry: _retry,
        ),
      );
    },
  );

  /// 等待阶段只允许预约，接通后沿用整场首次接通时间计算片段偏移。
  int? _recordingStart(CallInfo call, CallParticipantInfo self) =>
      self.status != CallParticipantStatus.accept
      ? null
      : GlobalState.instance.groupCallRecording.firstConnectedAtMs(
              call.callId,
              self.id,
            ) ??
            _control?.connectedAtMs ??
            (call.startTime > 0 ? call.startTime : null);

  /// 同一展示代次允许 SDK 补齐通话 ID，点击时读取最新通话及房间信息。
  Future<void> _toggleRecording(String expectedCallId, String? reservationKey) {
    final epoch = CallManager.instance.sessionEpoch;
    final state = CallStore.shared.state;
    final active = state.activeCall.value;
    return toggleGroupCallRecording(
      callId: active.callId,
      roomId: active.roomId,
      connectedAtMs: _recordingStart(active, state.selfInfo.value),
      reservationKey: reservationKey,
      isCurrentInitiator: () {
        final call = state.activeCall.value;
        final self = state.selfInfo.value;
        return mounted &&
            epoch == CallManager.instance.sessionEpoch &&
            (widget.isCurrentPresentation?.call() ?? true) &&
            GlobalState.instance.groupCall.value?.ended != true &&
            GlobalState.instance.groupCallSession.recordingReservationKey ==
                reservationKey &&
            (expectedCallId.isEmpty || expectedCallId == call.callId) &&
            call.callId == active.callId &&
            call.roomId == active.roomId &&
            self.status != CallParticipantStatus.none &&
            GlobalState.instance.groupCallRecording.isInitiator(
              call.callId,
              self.id,
              call.inviterId,
            );
      },
    );
  }

  /// 导航和会控交互统一绑定当前浮层，确认返回后仍由编排层复核代次与策略。
  GroupCallManagementFlow _management() => GroupCallManagementFlow.flutter(
    context: context,
    updates: _updates,
    readMembers: () => _members(context),
    onRetry: _invite,
    isCurrentPresentation: widget.isCurrentPresentation,
  );

  /// 弹框之后复核场次，不能把旧页面的结束动作应用到新来电。
  Future<void> _end({required bool incoming, required bool connected}) async {
    final epoch = CallManager.instance.sessionEpoch;
    if (_endingEpoch == epoch) return;
    if (GlobalState.instance.groupCall.value?.ended == true) {
      CallManager.instance.dismissGroupCallResult();
      return;
    }
    _endingEpoch = epoch;
    final call = CallStore.shared.state.activeCall.value;
    try {
      if (connected) {
        // 群聊使用统一的退出提示，临时多人仍使用原确认文案。
        final chatGroup = call.chatGroupId.isNotEmpty ||
            GlobalState.instance.groupCall.value?.groupId.isNotEmpty == true;
        final confirmation = chatGroup
            ? confirmGroupCallHangup(context)
            : AppDialog.showAlert(
                title: '是否挂断当前通话？',
                content: '挂断后，仍在进行中的通话可以重新加入；已结束的通话需重新发起。',
                confirmText: '挂断',
                cancelText: '取消',
                semanticsIdentifier: 'call.group.hangupConfirm',
                theme: Theme.of(context),
              );
        if (await confirmation != true) return;
      }
      if (!mounted || epoch != CallManager.instance.sessionEpoch ||
          CallStore.shared.state.activeCall.value.callId != call.callId ||
          GlobalState.instance.groupCall.value?.ended == true) {
        return;
      }
      // 在原场次中执行既有拒接或离开操作，主持交接由 CallManager 处理。
      if (incoming) {
        await CallManager.instance.reject();
      } else {
        await CallManager.instance.hangup();
      }
    } finally {
      if (_endingEpoch == epoch) _endingEpoch = null;
    }
  }

  /// 当前场次重新邀请只调用公开 invite，失败保留原邀请状态。
  Future<void> _invite(String id) async {
    if (!_inviting.add(id)) return;
    final callId = CallStore.shared.state.activeCall.value.callId;
    try {
      final result = await CallManager.instance.invite([
        id,
      ], expectedCallId: callId);
      if (mounted && result.errorCode != 0) {
        AppToast.show('重新呼叫失败（${result.errorCode}），请重试');
      }
    } finally {
      _inviting.remove(id);
    }
  }

  /// 按已保存的发起参数创建新场次，失败留在结果页而不恢复旧 callId。
  Future<void> _retry() async {
    final result = await CallManager.instance.retryGroupCall();
    // 状态查询或清理失败只保留结果页，用户仍可在原时限内重试。
    if (result is SilentCallFailure) return;
    if (mounted && result.errorCode != 0) {
      final text = AppLocalization.of(context);
      AppToast.show(
        result.errorCode == -1203
            ? text.callCurrentlyOnCallCannotInitiateAnother
            : '发起通话失败（${result.errorCode}），请重试',
      );
    }
  }
}
