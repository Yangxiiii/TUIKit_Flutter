import 'package:app_ui/app_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../state/group_control_state.dart';
import 'callview/public/controls/call_audio_route_button.dart';
import 'callview/public/hint/timer_widget.dart';
import 'callview/public/multi/group_call_control_feedback.dart';
import 'callview/public/multi/group_call_controls.dart';
import 'callview/public/multi/group_call_member.dart';
import 'callview/public/multi/group_call_scene.dart';
import 'callview/public/multi/group_camera_capability.dart';

/// 原生 SDK 成员及宿主组织资料的只读快照，按值比较以免轮询重建宫格。
typedef HarmonyGroupMember = ({
  String id,
  String name,
  String avatarUrl,
  String organization,
  bool joined,
  bool microphone,
  bool camera,
  int volume,
});

/// 当前场次的多人展示数据。群来源只用于界面文案。
typedef HarmonyGroupCall = ({
  bool chatGroup,
  String inviterId,
  List<HarmonyGroupMember> members,
});

/// 将鸿蒙通道的多人数据转换为展示值，复用未变化的成员列表。
HarmonyGroupCall? decodeHarmonyGroup(
  Map<String, Object?> snapshot,
  HarmonyGroupCall? previous,
) {
  final raw = snapshot['members'];
  if (raw is! List) return null;
  final members = <HarmonyGroupMember>[
    for (final row in raw)
      if (row is Map)
        if (row['id'] case final String id when id.isNotEmpty)
          (
            id: id,
            name: row['name'] as String? ?? id,
            avatarUrl: row['avatar'] as String? ?? '',
            organization: row['organization'] as String? ?? '',
            joined: row['joined'] == true,
            microphone: row['microphone'] == true,
            camera: row['camera'] == true,
            volume: (row['volume'] as num?)?.clamp(0, 100).toInt() ?? 0,
          ),
  ];
  final before = previous?.members;
  return (
    chatGroup: snapshot['chatGroup'] == true,
    inviterId: snapshot['inviterId'] as String? ?? '',
    members: before != null && listEquals(before, members)
        ? before
        : List.unmodifiable(members),
  );
}

/// 将鸿蒙成员快照投影到宫格或管理列表；全屏宫格可直接使用本机设备快照。
List<GroupCallMember> projectHarmonyGroupMembers(
  BuildContext context,
  HarmonyGroupCall group, {
  required String? groupId,
  required String inviterOrganization,
  required bool incoming,
  required bool unanswered,
  ({String id, bool microphone, bool camera})? localMedia,
}) => [
  for (final member in group.members)
    GroupCallMember(
      id: member.id,
      name: AppUserAvatarScope.personName(
        context,
        member.id,
        groupId: groupId,
        fallback: member.name,
      ),
      avatarUrl: member.avatarUrl,
      subtitle: member.id == group.inviterId && incoming
          ? inviterOrganization
          : member.organization,
      // 宫格中的主叫可预览本机，管理列表仍以实际入会状态判断操作权限。
      status: unanswered
          ? member.id == group.inviterId
                ? GroupCallMemberStatus.unansweredCaller
                : GroupCallMemberStatus.noResponse
          : member.joined ||
                (!incoming &&
                    member.id == localMedia?.id &&
                    member.id == group.inviterId)
          ? GroupCallMemberStatus.joined
          : GroupCallMemberStatus.waiting,
      microphoneOn: member.id == localMedia?.id
          ? localMedia!.microphone
          : member.microphone,
      cameraOn: member.id == localMedia?.id
          ? localMedia!.camera
          : member.camera,
      volume: member.volume,
    ),
];

/// 复用多人宫格和控制区，设备操作交给鸿蒙通话层，录制交给宿主云端接口。
class HarmonyGroupCallView extends StatefulWidget {
  const HarmonyGroupCallView({
    super.key,
    required this.group,
    this.inviterOrganization = '',
    this.groupId,
    required this.selfId,
    required this.duration,
    required this.incoming,
    required this.accepted,
    required this.video,
    required this.microphone,
    required this.speaker,
    required this.camera,
    required this.videoBuilder,
    required this.onAction,
    required this.showRecording,
    this.control,
    this.unanswered = false,
    this.onRetry,
    this.onManage,
    this.onInvite,
    this.inviteEnabled = true,
    this.audioOutputActions,
    this.recording = false,
    this.recordingScheduled = false,
    this.recordingPending = false,
    this.onRecord,
  });

  /// 鸿蒙原生 SDK 提供的群来源和成员状态。
  final HarmonyGroupCall group;

  /// 鸿蒙通话快照中已经按场次校验的发起人组织岗位。
  final String inviterOrganization;

  /// 原生场次的来源群 ID，临时多人通话为空。
  final String? groupId;

  /// 用于标记当前账号的成员画面和设备状态。
  final String selfId;

  /// SDK 已接通的通话时长，单位为秒。
  final int duration;

  /// 接听状态和媒体类型来自当前有效场次。
  final bool incoming, accepted, video;

  /// 实际设备状态，不随按钮点击提前翻转。
  final bool microphone, speaker, camera;

  /// 同一个成员在布局切换时复用同一路纹理。
  final Widget Function(String) videoBuilder;

  /// 当前会控控制器提供的策略及命令结果，成员在收到明确限制前可自行开启设备。
  final GroupControlState? control;

  /// 由浮层统一校验场次并将操作交还 SDK。
  final ValueChanged<String> onAction;

  /// 原生确认本场无人接听，页面只显示结果及重呼入口。
  final bool unanswered;

  /// 使用原呼叫参数发起新场次，由外层重新校验登录状态。
  final VoidCallback? onRetry;

  /// 从当前群通话打开共享成员管理页。
  final VoidCallback? onManage;

  /// 选人由原生场次对应的浮层发起，接听前由共享页头隐藏。
  final VoidCallback? onInvite;

  /// 允许本场追加邀请或为未接通话选择重呼名单。
  final bool inviteEnabled;

  /// 浮层提供按当前展示场次执行的设备选择和菜单定位。
  final CallAudioOutputActions? audioOutputActions;

  /// 由浮层按当前场次和原发起人身份计算，上一段收尾时仍显示入口。
  final bool showRecording;

  /// 服务端已经确认本场片段开始。
  final bool recording;

  /// 等待远端入会的录制预约，展示固定零秒并提供取消按钮。
  final bool recordingScheduled;

  /// 云端录制请求未返回时锁定操作并显示进度。
  final bool recordingPending;

  /// 录制条件满足时由浮层提交，执行前重新校验当前场次和发起身份。
  final VoidCallback? onRecord;

  @override
  State<HarmonyGroupCallView> createState() => _HarmonyGroupCallViewState();
}

/// 只管理本机摄像头能力查询，其余状态来自实时通话快照。
class _HarmonyGroupCallViewState extends State<HarmonyGroupCallView> {
  /// 摄像头方向未知时先隐藏翻转入口。
  bool _canFlip = false;

  @override
  void initState() {
    super.initState();
    _loadCameraCapability();
  }

  /// 摄像头数量回包可能晚于退出通话，先确认视图仍在。
  Future<void> _loadCameraCapability() async {
    final count = await readGroupCameraCount();
    if (mounted && (count ?? 0) > 1) setState(() => _canFlip = true);
  }

  @override
  Widget build(BuildContext context) {
    final members = projectHarmonyGroupMembers(
      context,
      widget.group,
      groupId: widget.groupId,
      inviterOrganization: widget.inviterOrganization,
      incoming: widget.incoming,
      unanswered: widget.unanswered,
      // 本机宫格与按钮共用设备快照，不受成员侧画面状态迟到影响。
      localMedia: widget.unanswered
          ? null
          : (
              id: widget.selfId,
              microphone: widget.microphone,
              camera: widget.camera,
            ),
    );
    // 视频布局和设备按钮沿用共享组件，鸿蒙动作走原生场次通道。
    return GroupCallScene(
      title: widget.group.chatGroup ? '群通话' : '多人通话',
      status: Text(
        widget.unanswered
            ? '呼叫超时，无人接听'
            : widget.recordingScheduled
            ? const TimerWidget().formatDuration(0)
            : widget.accepted
            ? const TimerWidget().formatDuration(widget.duration)
            : '正在呼叫…',
        style: TextStyle(
          fontSize: 12,
          color: context.appColors.onScrimSecondary,
        ),
      ),
      members: members,
      inviterId: widget.group.inviterId,
      selfId: widget.selfId,
      incoming: widget.incoming,
      outgoingWaiting: !widget.accepted &&
          widget.group.inviterId == widget.selfId &&
          !widget.incoming,
      ended: widget.unanswered,
      onManage: widget.onManage,
      onInvite: widget.onInvite,
      inviteEnabled: widget.inviteEnabled,
      video: widget.video,
      // 本机允许主动开启等待预览，其他成员只按原生已入会状态挂载纹理。
      videoBuilder: (id) =>
          !widget.unanswered &&
              (id == widget.selfId
                  ? widget.camera
                  : widget.group.members.any(
                      (member) =>
                          member.id == id &&
                          member.joined &&
                          (widget.video || member.camera),
                    ))
          ? widget.videoBuilder(id)
          : const SizedBox.shrink(),
      controls: GroupCallControls(
        video: widget.video,
        incoming: widget.incoming,
        connected: widget.accepted,
        ended: widget.unanswered,
        retryable: widget.unanswered,
        showRecording: widget.showRecording,
        recording: widget.recording,
        recordingScheduled: widget.recordingScheduled,
        recordingPending: widget.recordingPending,
        onRecord: widget.onRecord,
        microphoneOn: !widget.unanswered && widget.microphone,
        canOpenMicrophone: widget.control?.canOpenMicrophone ?? true,
        // 等待页设备仅由本人操作，接通后遵守已同步的策略。
        canOpenCamera: widget.control?.canOpenCamera ?? true,
        microphonePending:
            widget.control?.isDevicePending(
              widget.selfId,
              GroupControlDevice.microphone,
            ) ==
            true,
        cameraPending:
            widget.control?.isDevicePending(
              widget.selfId,
              GroupControlDevice.camera,
            ) ==
            true,
        microphoneHint: widget.control == null
            ? null
            : groupDeviceHint(
                widget.control,
                widget.selfId,
                GroupControlDevice.microphone,
              ),
        cameraHint: groupDeviceHint(
          widget.control,
          widget.selfId,
          GroupControlDevice.camera,
        ),
        speakerOn: widget.speaker,
        cameraOn: !widget.unanswered && widget.camera,
        canFlip: _canFlip,
        onEnd: () => widget.onAction('end'),
        onAccept: () => widget.onAction('accept'),
        onMicrophone: () => widget.onAction('microphone'),
        onSpeaker: () => widget.onAction('speaker'),
        audioOutputActions: widget.audioOutputActions,
        onRetry: widget.onRetry,
        onCamera: () => widget.onAction('camera'),
        onFlip: () => widget.onAction('flip'),
      ),
    );
  }
}
