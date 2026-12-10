import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'group_call_member.dart';
import 'group_call_member_tile.dart';

/// 按当前可见人数摆放通话画面，放大选择只在当前视图内有效。
class GroupCallMedia extends StatefulWidget {
  const GroupCallMedia({
    super.key,
    required this.members,
    required this.videoBuilder,
    this.ended = false,
    this.showOrganizationFor,
    this.initialFocusedId,
  });

  /// 按当前场次顺序排列的成员，最多显示9人。
  final List<GroupCallMember> members;

  /// 结束结果沿用邀请结果卡片的布局。
  final bool ended;

  /// 恢复展示或离线审阅时指定初始大画面，不改变 SDK 媒体选择。
  final String? initialFocusedId;

  /// 外层为每个用户持有稳定视频Key，移动画面不会创建第二路订阅。
  final Widget Function(String userId) videoBuilder;

  /// 上层限定哪些成员的大画面可展示任职资料，宫格和缩略图不占用副标题行。
  final bool Function(String userId)? showOrganizationFor;

  @override
  State<GroupCallMedia> createState() => _GroupCallMediaState();
}

/// 仅保存选中的大画面，不复制成员和设备业务状态。
class _GroupCallMediaState extends State<GroupCallMedia> {
  /// 双人分屏、宫格和缩略条使用相同的卡片间距。
  static const _gap = 4.0;

  /// 本地大画面选择，在成员离开可见列表后自动回到宫格。
  String? _focusedId;

  @override
  void initState() {
    super.initState();
    if (widget.ended || widget.members.length > 1) {
      _focusedId = widget.initialFocusedId;
    }
  }

  @override
  void didUpdateWidget(covariant GroupCallMedia oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 选中成员离开或通话只剩一人时立即退出放大，重入后需重新选择。
    if (_focusedId != null &&
        ((!widget.ended && widget.members.length < 2) ||
            !widget.members.take(9).any((member) => member.id == _focusedId))) {
      _focusedId = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final members = widget.members.take(9).toList(growable: false);
    if (members.isEmpty) return const SizedBox.shrink();
    if (!widget.ended && members.length == 1) {
      return SizedBox.expand(
        child: _tile(members.single, mainView: true, canFocus: false),
      );
    }
    final focused = members.where((m) => m.id == _focusedId).firstOrNull;
    if (focused != null) return _focused(members, focused);
    if (!widget.ended && members.length == 2) return _split(members);
    return _grid(members);
  }

  /// 两个成员等宽占满媒体区，切换到宫格时沿用相同间距。
  Widget _split(List<GroupCallMember> members) => Padding(
        padding: const EdgeInsets.all(_gap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _tile(members.first)),
            const SizedBox(width: _gap),
            Expanded(child: _tile(members.last)),
          ],
        ),
      );

  /// 宫格同时按宽高限制方形卡片，较矮的窗口也能容纳全部可见成员。
  Widget _grid(List<GroupCallMember> members) => LayoutBuilder(
        builder: (context, constraints) {
          final columns = members.length <= 4 ? 2 : 3;
          final gap = widget.ended && columns == 2 ? 0.0 : _gap;
          final rows = (members.length / columns).ceil();
          final horizontalGaps = gap * (columns + 1);
          final verticalGaps = gap * (rows + 1);
          final side = math.min(
            (constraints.maxWidth - horizontalGaps) / columns,
            (constraints.maxHeight - verticalGaps) / rows,
          );
          if (side <= 0) return const SizedBox.shrink();
          // 结束结果保留低人数时的卡片位置，避免误作仍在通话的分屏。
          final top = widget.ended && members.length <= 2
              ? math.min(110.0, math.max(0.0, constraints.maxHeight - side))
              : 0.0;
          return Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.only(top: top),
              child: SizedBox(
                width: side * columns + horizontalGaps,
                height: side * rows + verticalGaps,
                child: GridView.builder(
                  padding: EdgeInsets.all(gap),
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: members.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisExtent: side,
                    mainAxisSpacing: gap,
                    crossAxisSpacing: gap,
                  ),
                  itemBuilder: (context, index) => _tile(members[index]),
                ),
              ),
            ),
          );
        },
      );

  /// 主图和缩略条使用设计的 340/94 像素高度，额外屏高留在媒体区下方。
  Widget _focused(List<GroupCallMember> members, GroupCallMember focused) =>
      LayoutBuilder(builder: (context, constraints) {
        final stripHeight = math.min(94.0, constraints.maxHeight);
        final mainHeight =
            math.min(340.0, math.max(0.0, constraints.maxHeight - stripHeight));
        return Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              height: mainHeight + stripHeight,
              child: Column(children: [
                // 主画面和其缩略图不会同时绑定同一视频纹理。
                SizedBox(
                    height: mainHeight,
                    child: _tile(focused,
                        mainView: true,
                        onTap: () => setState(() => _focusedId = null))),
                SizedBox(
                    height: stripHeight,
                    // 双人大图只显示另一人的缩略；多人保留选中缩略与绿色边框。
                    child: _thumbnails(
                        members.length == 2
                            ? members
                                .where((member) => member.id != focused.id)
                                .toList()
                            : members,
                        focused.id)),
              ]),
            ));
      });

  Widget _thumbnails(List<GroupCallMember> members, String focusedId) =>
      ListView.separated(
        scrollDirection: Axis.horizontal,
        // 最多九人，保留视口外本端纹理，避免切大画面时无法确认本地开摄像头。
        cacheExtent: 9 * 98,
        itemCount: members.length,
        separatorBuilder: (_, _) => const SizedBox(width: _gap),
        itemBuilder: (context, index) {
          final member = members[index];
          final selected = member.id == focusedId;
          return SizedBox(
              width: 94,
              child: GroupCallMemberTile(
                member: member,
                thumbnail: true,
                selected: selected,
                showVideo: !selected,
                video: selected
                    ? const SizedBox.shrink()
                    : widget.videoBuilder(member.id),
                onTap: () => setState(() => _focusedId = member.id),
              ));
        },
      );

  /// 大画面切换时按当前成员取任职资料，宫格只保留姓名和状态。
  Widget _tile(
    GroupCallMember member, {
    VoidCallback? onTap,
    bool mainView = false,
    bool canFocus = true,
  }) =>
      GroupCallMemberTile(
        key: ValueKey(member.id),
        member: member,
        showOrganization:
            mainView && widget.showOrganizationFor?.call(member.id) == true,
        mainView: mainView,
        video: widget.videoBuilder(member.id),
        // 单人画面已经占满媒体区，全员未接时的主叫卡只用于展示结果。
        onTap: onTap ??
            (!canFocus ||
                    member.status == GroupCallMemberStatus.unansweredCaller
                ? null
                : () => setState(() => _focusedId = member.id)),
      );
}
