import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import '../participant/call_participant_pane.dart';
import 'call_grid_waiting_widget.dart';
import 'group_call_header_actions.dart';
import 'group_call_media.dart';
import 'group_call_member.dart';

/// 群通话纯展示骨架，生产 SDK 适配页与离线视觉验证共用同一布局。
class GroupCallScene extends StatelessWidget {
  const GroupCallScene(
      {super.key,
      required this.title,
      required this.status,
      required this.members,
      required this.inviterId,
      required this.selfId,
      required this.incoming,
      this.outgoingWaiting = false,
      this.connecting = false,
      this.ended = false,
      required this.video,
      required this.controls,
      required this.videoBuilder,
      this.backgroundBlur,
      this.initialFocusedId,
      this.onManage,
      this.onInvite,
      this.inviteEnabled = true});

  /// 群名由宿主提供，临时多人使用明确的通话形态名称。
  final String title;

  /// 真实等待状态、结束状态或 SDK 已接通时长。
  final Widget status;

  /// 当前场次的只读成员投影，包含结束结果所需的历史状态。
  final List<GroupCallMember> members;

  /// 用于来电资料与成员预览过滤，不推导主持权限。
  final String inviterId, selfId;

  /// 被叫未接听时使用邀请资料布局。
  final bool incoming;

  /// 保留主叫等待阶段的调用参数，单个邀请的可见性由成员自己的状态决定。
  final bool outgoingWaiting;

  /// 系统接听后在原邀请布局中显示接通过渡。
  final bool connecting;

  /// 已结束场次继续展示历史邀请结果，供用户查看本次呼叫结果。
  final bool ended;

  /// 邀请显示语音或视频类型。
  final bool video;

  /// 按生命周期展示的设备、接听和结束操作。
  final Widget controls;

  /// 每个成员只挂载一个视频视图。
  final Widget Function(String id) videoBuilder;

  /// 本人虚化开关，未接入对应引擎的平台不传此操作。
  final ({bool selected, VoidCallback onTap})? backgroundBlur;

  /// 仅恢复展示选择，未提供时从宫格开始。
  final String? initialFocusedId;

  /// 展开当前真实成员管理面板。
  final VoidCallback? onManage;

  /// 宿主提供当前场次的选人入口，准备页和不可重呼的结果页不传。
  final VoidCallback? onInvite;

  /// 场次暂不可邀请时保留按钮位置并禁用点击。
  final bool inviteEnabled;

  @override
  Widget build(BuildContext context) {
    // 首人接听只改变通话阶段，其他邀请仍可响铃。结束页保留全部邀请结果。
    final visibleMembers = ended
        ? members
        : members
            .where((member) =>
                member.status == GroupCallMemberStatus.preparing ||
                member.joined ||
                member.status == GroupCallMemberStatus.waiting)
            .toList(growable: false);
    final inviter =
        visibleMembers.where((member) => member.id == inviterId).firstOrNull;
    final background = inviter ?? visibleMembers.firstOrNull;
    final self = visibleMembers
        .where((member) => member.id == selfId)
        .firstOrNull;
    final localPreview = incoming && self?.cameraOn == true;
    // 背景铺满屏幕，内容单独遵循安全区；来电与接通共用底部操作位置。
    return Stack(fit: StackFit.expand, children: [
      if (incoming)
        CallParticipantPane(
            userId: background?.id ?? '',
            name: background?.name ?? '',
            avatarUrl: background?.avatarUrl ?? '',
            hasVideo: localPreview,
            showAvatar: false,
            video: localPreview
                ? videoBuilder(selfId)
                : const SizedBox.shrink(),
          )
        else
          ColoredBox(color: context.appColors.groupCallBackground),
        SafeArea(
          // 源稿底部安全区为34像素；设备需要更大留白时继续采用实际系统边距。
          minimum: const EdgeInsets.only(bottom: 34),
          child: Column(children: [
            // 被叫来电将邀请资料放在媒体区，主叫及接通页在顶部保留通话状态。
            if (incoming) const SizedBox(height: 48) else _header(context),
            // 媒体区吸收屏幕余高，底部操作区保持设计尺寸。
            Expanded(
                child: incoming && inviter != null
                    ? CallGridWaitingWidget(
                        inviter: inviter,
                        video: video,
                        connecting: connecting,
                        members: visibleMembers
                            .where((member) => member.id != selfId)
                            .toList())
                    : Padding(
                        padding: const EdgeInsets.only(top: 16, bottom: 20),
                        child: GroupCallMedia(
                            initialFocusedId: initialFocusedId,
                            selfId: selfId,
                            // 语音邀请也能开启摄像头，成员卡片按本人采集状态显示开关。
                            backgroundBlur: !ended && !incoming
                                ? backgroundBlur
                                : null,
                            members: visibleMembers,
                            ended: ended,
                            videoBuilder: videoBuilder,
                            // 任职资料仅供当前通话中其他成员的大画面使用。
                            showOrganizationFor:
                                ended ? null : (id) => id != selfId))),
            // 操作区随通话阶段切换，成员退出后仍维持底部操作位置。
            Padding(
                padding: EdgeInsets.only(top: 12, bottom: incoming ? 50 : 16),
                child: controls),
          ])),
    ]);
  }

  /// 邀请图标中心距安全区右边缘 32 个逻辑像素。
  static const double _actionInset = 8;

  /// 标题先给两侧动作预留空间，大字号时由媒体区让出计时所需的额外高度。
  Widget _header(BuildContext context) => Container(
      width: double.infinity,
      constraints:
          const BoxConstraints(minHeight: GroupCallHeaderActions.buttonSize),
      child: Stack(alignment: Alignment.center, children: [
        // 准备页保留原有标题宽度，显示按钮时两侧对称避让完整点击区。
        Padding(
            padding: EdgeInsets.symmetric(
                horizontal: onManage == null && onInvite == null
                    ? 96
                    : _actionInset + 2 * GroupCallHeaderActions.buttonSize),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 16, color: context.appColors.onScrim)),
              status,
            ])),
        // 待接听页不构建标题栏。结束时邀请按钮消失，管理入口仍保留在原位。
        if (onManage != null || onInvite != null)
          Positioned(
              right: onInvite == null
                  ? _actionInset + GroupCallHeaderActions.buttonSize
                  : _actionInset,
              child: GroupCallHeaderActions(
                  onManage: onManage,
                  onInvite: onInvite,
                  inviteEnabled: inviteEnabled)),
      ]));
}
