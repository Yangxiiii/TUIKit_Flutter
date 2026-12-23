import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import 'group_call_dots.dart';
import 'group_call_member.dart';

/// 成员画面显示实际视频或同源头像，并用真实音量和邀请状态覆盖轻量标记。
class GroupCallMemberTile extends StatelessWidget {
  const GroupCallMemberTile({
    super.key,
    required this.member,
    required this.video,
    this.onTap,
    this.selected = false,
    this.thumbnail = false,
    this.mainView = false,
    this.showVideo = true,
    this.showOrganization = false,
    this.backgroundBlur,
  });

  /// 从当前场次事实映射的成员资料。
  final GroupCallMember member;

  /// 每个用户只允许一个真实视频视图，缩略选中项不重复挂载。
  final Widget video;

  /// 切换大画面或回到宫格。
  final VoidCallback? onTap;

  /// 当前大画面对应的缩略卡使用绿色边框。
  final bool selected;

  /// 缩略条使用独立可访问标识，不改变实际成员状态。
  final bool thumbnail;

  /// 大画面的麦克风与姓名并排；宫格和缩略图仍使用右上角状态。
  final bool mainView;

  /// 大画面的同人缩略卡只绘头像，避免争抢同一原生纹理。
  final bool showVideo;

  /// 大画面可在姓名下加一行任职资料，空资料不占位。
  final bool showOrganization;

  /// 本人视频专属操作，选中状态跟随本场最新的虚化选择。
  final ({bool selected, VoidCallback onTap})? backgroundBlur;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final speaking = member.joined && member.microphoneOn && member.volume > 0;
    // 准备中的名单和超时结果中的主叫均无待处理邀请，不显示未加入蒙层或等待动画。
    final showInvitationStatus = !member.joined &&
        member.status != GroupCallMemberStatus.preparing &&
        member.status != GroupCallMemberStatus.unansweredCaller;
    return Semantics(
      identifier:
          '${thumbnail ? 'call.group.thumbnail' : 'call.group.member'}.${member.id}',
      label: member.statusLabel.isEmpty
          ? member.name
          : '${member.name}，${member.statusLabel}',
      selected: selected,
      button: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Stack(fit: StackFit.expand, children: [
          // 视频保持绑定；摄像头关闭时只切换覆盖内容，避免开关触发纹理重建。
          Visibility(
            visible: showVideo && member.cameraOn && member.joined,
            maintainState: true,
            child: video,
          ),
          if (!showVideo || !member.cameraOn || !member.joined)
            // 宫格头像随方形卡片显示，主动放大后按大画面尺寸绘制。
            LayoutBuilder(
                builder: (context, constraints) => AppUserAvatar(
                      userId: member.id,
                      name: member.name,
                      url: member.avatarUrl,
                      size: constraints.maxWidth,
                      height: constraints.maxHeight,
                      borderRadius: BorderRadius.zero,
                    )),
          if (showInvitationStatus)
            ColoredBox(color: colors.scrim.withValues(alpha: .55)),
          if (showInvitationStatus)
            Positioned(
                left: 4,
                top: 4,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(
                      color: colors.scrim.withValues(alpha: .4),
                      borderRadius: BorderRadius.circular(3)),
                  child: Text('未加入',
                      style: TextStyle(color: colors.onScrim, fontSize: 10)),
                )),
          if (member.joined && !mainView)
            Positioned(right: 5, top: 5, child: _microphone(context)),
          // 操作与视频共用显示条件，独立响应点击，避免同时放大或收起成员卡。
          if (showVideo && member.joined && member.cameraOn && !thumbnail)
            if (backgroundBlur case final action?)
              Positioned(
                left: 4,
                top: 4,
                child: _blurButton(context, action),
              ),
          if (showInvitationStatus)
            Center(
                child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: member.status == GroupCallMemberStatus.waiting
                  ? const GroupCallDots(key: ValueKey('waiting'))
                  : Text(
                      member.statusLabel,
                      key: ValueKey(member.status),
                      style: TextStyle(color: colors.onScrim, fontSize: 12),
                    ),
            )),
          Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Align(
                  alignment: Alignment.centerLeft, child: _nameStrip(context))),
          if (selected || speaking)
            IgnorePointer(
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        border: Border.all(color: colors.success, width: 2)))),
        ]),
      ),
    );
  }

  /// 两态沿用同一虚化字形，独立的语义节点保留卡片自身的放大操作。
  Widget _blurButton(
    BuildContext context,
    ({bool selected, VoidCallback onTap}) action,
  ) {
    final colors = context.appColors;
    return Semantics(
      container: true,
      identifier: 'call.group.backgroundBlur',
      label: '背景虚化',
      button: true,
      toggled: action.selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: action.onTap,
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: action.selected
                ? colors.onScrim
                : colors.scrim.withValues(alpha: .5),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            AppIcons.blur,
            size: 24,
            color: action.selected ? colors.callHintBackground : colors.onScrim,
          ),
        ),
      ),
    );
  }

  /// 左下角蒙层随资料宽度收缩，姓名与组织分别只占一行。
  Widget _nameStrip(BuildContext context) => Container(
        color: context.appColors.scrim.withValues(alpha: .5),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                  child: Text(member.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: context.appColors.onScrim,
                          fontSize: 12,
                          height: 16 / 12))),
              if (mainView && member.joined) ...[
                const SizedBox(width: 8),
                _microphone(context),
              ],
            ]),
            if (showOrganization && member.subtitle.isNotEmpty)
              Text(member.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: context.appColors.callStatusText,
                      fontSize: 10,
                      height: 14 / 10)),
          ],
        ),
      );

  /// 麦克风绿色填充以50%为起点，只有实际采集音量大于0时才运动。
  Widget _microphone(BuildContext context) {
    final colors = context.appColors;
    if (!member.microphoneOn) {
      return Icon(AppIcons.micOff, size: 18, color: colors.danger);
    }
    final level = member.volume.clamp(0, 100) / 100;
    return Stack(children: [
      Icon(AppIcons.mic, size: 18, color: colors.onScrim),
      Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 18 * (.5 + level * .5),
          child: ClipRect(
              child: OverflowBox(
                  alignment: Alignment.bottomCenter,
                  minHeight: 18,
                  maxHeight: 18,
                  child: Icon(AppIcons.mic, size: 18, color: colors.success)))),
    ]);
  }
}
