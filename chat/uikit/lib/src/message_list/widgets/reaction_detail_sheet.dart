import 'package:app_ui/app_ui.dart' show AppUserAvatarScope;
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_manager.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/recent_emoji_manager.dart';

import '../../chat_display_name.dart';

/// 展示表情明细与回应者名单，群中使用各自的群名片。
class ReactionDetailSheet extends StatefulWidget {
  /// 消息的表情快照，切换标签时沿用提供的回应汇总。
  final List<MessageReaction> reactionList;

  /// 表情来自群消息时使用的群 ID。
  final String? groupId;
  final String? currentUserID;
  final void Function(String reactionID) onFetchUsers;
  final void Function(String reactionID) onRemoveReaction;
  final ScrollController? scrollController;

  /// Whether to allow removing reactions (default: true)
  /// Set to false in merged message detail view
  ///
  /// 是否允许移除表情（默认：true），在合并消息详情视图中设置为 false
  final bool allowRemove;

  const ReactionDetailSheet({
    super.key,
    required this.reactionList,
    this.groupId,
    this.currentUserID,
    required this.onFetchUsers,
    required this.onRemoveReaction,
    this.scrollController,
    this.allowRemove = true,
  });

  @override
  State<ReactionDetailSheet> createState() => _ReactionDetailSheetState();

  /// Show the reaction detail sheet
  ///
  /// 显示表情详情面板
  static Future<void> show({
    required BuildContext context,
    required List<MessageReaction> reactionList,
    String? groupId,
    String? currentUserID,
    required void Function(String reactionID) onFetchUsers,
    required void Function(String reactionID) onRemoveReaction,
    bool allowRemove = true,
  }) {
    // Unfocus and clear primary focus to prevent keyboard from popping up when sheet closes
    //
    // 取消焦点并清除主焦点，以防面板关闭时键盘弹出
    final currentFocus = FocusScope.of(context);
    if (!currentFocus.hasPrimaryFocus && currentFocus.focusedChild != null) {
      FocusManager.instance.primaryFocus?.unfocus();
    }

    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => GestureDetector(
        onTap: () {
          // Ensure focus is cleared before closing
          //
          // 在关闭前确保焦点已清除
          FocusManager.instance.primaryFocus?.unfocus();
          Navigator.of(sheetContext).pop();
        },
        behavior: HitTestBehavior.opaque,
        child: GestureDetector(
          onTap: () {},
          child: DraggableScrollableSheet(
            initialChildSize: 0.4,
            minChildSize: 0.3,
            maxChildSize: 0.8,
            builder: (context, scrollController) =>
                AppUserAvatarScope.withGroupNames(
                    context,
                    groupId,
                    ReactionDetailSheet(
                      reactionList: reactionList,
                      groupId: groupId,
                      currentUserID: currentUserID,
                      onFetchUsers: onFetchUsers,
                      onRemoveReaction: onRemoveReaction,
                      scrollController: scrollController,
                      allowRemove: allowRemove,
                    )),
          ),
        ),
      ),
    );
  }
}

/// 维护当前表情选项，切换时向外层请求对应的名单。
class _ReactionDetailSheetState extends State<ReactionDetailSheet> {
  String _selectedReactionID = '';

  @override
  void initState() {
    super.initState();
    if (widget.reactionList.isNotEmpty) {
      _selectedReactionID = widget.reactionList.first.reactionID;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onFetchUsers(_selectedReactionID);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);

    return Container(
      decoration: BoxDecoration(
        color: colors.bgColorOperate,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      ),
      child: Column(
        children: [
          // Drag handle
          //
          // 拖拽手柄
          Container(
            margin: const EdgeInsets.only(top: 8),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: colors.strokeColorPrimary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          // Reaction tabs
          //
          // 表情标签页
          if (widget.reactionList.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: _ReactionTabRow(
                  reactionList: widget.reactionList,
                  selectedReactionID: _selectedReactionID,
                  onTabSelected: (reactionID) {
                    setState(() {
                      _selectedReactionID = reactionID;
                    });
                    widget.onFetchUsers(reactionID);
                  },
                ),
              ),
            ),
          // User list
          //
          // 用户列表
          Expanded(
            child: _buildUserList(),
          ),
        ],
      ),
    );
  }

  Widget _buildUserList() {
    final selectedReaction = widget.reactionList.firstWhere(
      (r) => r.reactionID == _selectedReactionID,
      orElse: () => MessageReaction(
        reactionID: '',
        totalUserCount: 0,
        partialUserList: [],
        reactedByMyself: false,
      ),
    );

    if (selectedReaction.reactionID.isEmpty) {
      return const SizedBox.shrink();
    }

    return _ReactionUserList(
      reaction: selectedReaction,
      groupId: widget.groupId,
      currentUserID: widget.currentUserID,
      onRemoveReaction: () => widget.onRemoveReaction(_selectedReactionID),
      scrollController: widget.scrollController,
      allowRemove: widget.allowRemove,
    );
  }
}

class _ReactionTabRow extends StatelessWidget {
  final List<MessageReaction> reactionList;
  final String selectedReactionID;
  final void Function(String reactionID) onTabSelected;

  const _ReactionTabRow({
    required this.reactionList,
    required this.selectedReactionID,
    required this.onTabSelected,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: reactionList.map((reaction) {
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _ReactionTab(
              reaction: reaction,
              isSelected: reaction.reactionID == selectedReactionID,
              onTap: () => onTabSelected(reaction.reactionID),
            ),
          );
        }).toList(),
      ),
    );
  }
}

/// 显示当前目录的回应分组图标，切换后由详情页加载对应用户。
class _ReactionTab extends StatelessWidget {
  final MessageReaction reaction;
  final bool isSelected;
  final VoidCallback onTap;

  const _ReactionTab({
    required this.reaction,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final emoji =
        RecentEmojiManager.getEmojiByReactionID(context, reaction.reactionID);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? colors.buttonColorPrimaryDefault.withValues(alpha: 0.1)
              : colors.bgColorInput,
          borderRadius: BorderRadius.circular(16),
          border: isSelected
              ? Border.all(color: colors.buttonColorPrimaryDefault, width: 1)
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (emoji != null)
              Image.asset(
                emoji.path,
                package: EmojiManager.assetPackage,
                width: 18,
                height: 18,
                errorBuilder: (context, error, stackTrace) {
                  return Icon(
                    Icons.sentiment_satisfied_alt,
                    size: 18,
                    color: colors.textColorSecondary,
                  );
                },
              )
            else
              Icon(
                Icons.sentiment_satisfied_alt,
                size: 18,
                color: colors.textColorSecondary,
              ),
            const SizedBox(width: 4),
            Text(
              '${reaction.totalUserCount}',
              style: FontScheme.caption2Regular.copyWith(
                color: isSelected
                    ? colors.buttonColorPrimaryDefault
                    : colors.textColorSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 按原回应顺序展示用户，本人可移除时置于列表首位。
class _ReactionUserList extends StatelessWidget {
  /// 传给回应者姓名解析的会话范围。
  final String? groupId;

  final MessageReaction reaction;
  final String? currentUserID;
  final VoidCallback onRemoveReaction;
  final ScrollController? scrollController;
  final bool allowRemove;

  const _ReactionUserList({
    required this.reaction,
    this.groupId,
    this.currentUserID,
    required this.onRemoveReaction,
    this.scrollController,
    this.allowRemove = true,
  });

  @override
  Widget build(BuildContext context) {
    final sortedUsers = _getSortedUsers();

    return ListView.builder(
      controller: scrollController,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: sortedUsers.length,
      itemBuilder: (context, index) {
        final user = sortedUsers[index];
        final isSelf = user.userID == currentUserID && reaction.reactedByMyself;
        // Only allow tap to remove if allowRemove is true
        //
        // 仅当 allowRemove 为 true 时才能点击移除
        final canRemove = isSelf && allowRemove;

        return _ReactionUserItem(
          user: user,
          groupId: groupId,
          isSelf: canRemove,
          onTap: canRemove ? onRemoveReaction : null,
        );
      },
    );
  }

  List<UserProfile> _getSortedUsers() {
    final users = List<UserProfile>.from(reaction.partialUserList);

    // Move current user to the front if they reacted
    //
    // 如果当前用户有反应，将其移动到最前面
    if (reaction.reactedByMyself && currentUserID != null) {
      final selfIndex = users.indexWhere((u) => u.userID == currentUserID);
      if (selfIndex > 0) {
        final selfUser = users.removeAt(selfIndex);
        users.insert(0, selfUser);
      }
    }

    return users;
  }
}

/// 展示单个表情回应者的头像和资料，点击动作仍交给外层处理。
class _ReactionUserItem extends StatelessWidget {
  final UserProfile user;

  /// 群消息采用该群名片，单聊为空。
  final String? groupId;
  final bool isSelf;
  final VoidCallback? onTap;

  const _ReactionUserItem({
    required this.user,
    this.groupId,
    required this.isSelf,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final atomicLocal = AppLocalization.of(context);
    final displayName = AppUserAvatarScope.personName(
      context,
      user.userID,
      groupId: groupId,
      nickname: user.nickname,
    );

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Avatar(
              userID: user.userID,
              content: AvatarImageContent(
                url: user.avatarURL,
                name: displayName,
              ),
              size: AvatarSize.s,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    formatChatDisplayLabel(displayName),
                    style: FontScheme.caption2Medium.copyWith(
                      color: colors.textColorPrimary,
                    ),
                  ),
                  if (isSelf)
                    Text(
                      atomicLocal.tapToRemove,
                      style: FontScheme.caption3Regular.copyWith(
                        color: colors.textColorTertiary,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
