import '../../chat_display_name.dart';
import '../../message_list/utils/conversation_notice.dart';
import '../../message_list/utils/group_announcement_message.dart';
import '../../widgets/message_send_failure_icon.dart';
import 'package:app_ui/app_ui.dart'
    show AppColorBuildContext, AppUserAvatarScope;
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tuikit_atomic_x/base_component/utils/time_util.dart';
import 'package:tencent_chat_uikit/src/conversation_list/conversation_list.dart';
import 'package:tencent_chat_uikit/src/conversation_list/conversation_preview.dart';
import 'package:tencent_chat_uikit/src/conversation_list/rich_content_preview.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_manager.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_utils.dart';

/// 展示单条会话及摘要，仅通过点击和长按向宿主交接交互。
class ConversationItem extends StatefulWidget {
  final ConversationInfo conversation;

  /// 会话行背景；为空时沿用 TUIKit 默认列表颜色。
  final Color? backgroundColor;

  /// 自定义行布局并复用SDK摘要，点击及长按继续由UIKit管理。
  final Widget Function(BuildContext context, Widget subtitle)? contentBuilder;

  /// 宿主传入的未读提及原消息。已指定但消息暂缺时，提醒后沿用常规会话摘要。
  final ({MessageInfo? message})? mentionPreview;

  /// 宿主提供群通话摘要及发起人，仍由列表统一处理草稿、提及和省略。
  final ({String sender, String content})? Function(MessageInfo message)?
      groupCallPreview;

  /// 宿主提供业务卡片的摘要及发送者，仍由列表决定草稿和提及的显示优先级。
  final ({String sender, String content})? Function(
      BuildContext context, MessageInfo message)? messagePreviewBuilder;

  /// 宿主按群内规则解析摘要发送者，默认沿用 UIKit 的姓名显示。
  final String Function(BuildContext, MessageInfo)? groupSenderNameBuilder;

  /// 业务传入的精确未读前缀，仅在接收但不通知时使用；空值保留SDK默认格式。
  final String? mutedUnreadPrefix;

  /// 仅在有效草稿的摘要中替换文字标记，未设置时使用默认的本地化标签。
  final Widget? draftIndicator;

  final VoidCallback? onTap;

  final VoidCallback? onLongPress;

  final VoidCallback? onPinToggle;

  final VoidCallback? onDelete;

  final VoidCallback? onClearHistory;

  final VoidCallback? onMarkAsRead;

  final VoidCallback? onMarkAsUnread;

  final List<ConversationCustomAction> customActions;

  final ConversationActionConfigProtocol config;

  const ConversationItem({
    super.key,
    required this.conversation,
    this.backgroundColor,
    this.contentBuilder,
    this.mentionPreview,
    this.groupCallPreview,
    this.messagePreviewBuilder,
    this.groupSenderNameBuilder,
    this.mutedUnreadPrefix,
    this.draftIndicator,
    this.onTap,
    this.onLongPress,
    this.onPinToggle,
    this.onDelete,
    this.onClearHistory,
    this.onMarkAsRead,
    this.onMarkAsUnread,
    this.customActions = const [],
    required this.config,
  });

  @override
  State<StatefulWidget> createState() => _ConversationItemState();
}

/// 维护会话摘要解析和按压交互，可见布局允许业务按设计替换。
class _ConversationItemState extends State<ConversationItem> {
  late AppLocalizedText atomicLocale;

  /// 会话行销毁时释放摘要节点，转场重建复用当前消息的语法解析。
  final _richPreviewCache = RichContentConversationPreviewCache();

  @override
  void initState() {
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    final colorsTheme = SemanticColorScheme.of(context);
    atomicLocale = AppLocalization.of(context);
    final backgroundColor =
        widget.backgroundColor ?? colorsTheme.listColorDefault;

    return _buildConversationContent(context, backgroundColor);
  }

  Widget _buildConversationContent(
      BuildContext context, Color backgroundColor) {
    final colorsTheme = SemanticColorScheme.of(context);
    String formatTime = TimeUtil.convertToFormatTime(
        widget.conversation.lastMessage?.timestamp ?? 0, context);

    final primary = Theme.of(context).colorScheme.primary;
    return Material(
      color: backgroundColor,
      child: InkWell(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        splashColor: primary.withValues(alpha: 0.12),
        highlightColor: primary.withValues(alpha: 0.08),
        // 整行保留点击和长按入口，可见内容由业务替换。
        child: widget.contentBuilder
                ?.call(context, _buildSubtitle(context, colorsTheme)) ??
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              child: Row(
                children: [
                  _buildAvatar(context),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                chatConversationDisplayName(
                                    context, widget.conversation),
                                style: FontScheme.caption1Medium.copyWith(
                                  color: colorsTheme.textColorPrimary,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            _buildUnreadOrMuteIcon(),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: _buildSubtitle(context, colorsTheme),
                            ),
                            const SizedBox(width: 8),
                            _buildErrorStatusIcon(),
                            Text(
                              formatTime,
                              style: FontScheme.caption3Regular.copyWith(
                                color: colorsTheme.textColorTertiary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ),
    );
  }

  /// 优先展示有效草稿，空草稿回退到末条消息摘要。
  Widget _buildSubtitle(BuildContext context, SemanticColorScheme colorsTheme) {
    final draft = widget.conversation.draft;

    // Build @ mention prefix
    //
    // 构建 @ 提及前缀。
    String atPrefix = _buildAtMentionPrefix();
    // 宿主的未读提及指向真实消息，不能用草稿占据提醒后的摘要位置。
    if (atPrefix.isNotEmpty && widget.mentionPreview != null) {
      return _buildLastMessageSubtitle(context, colorsTheme);
    }

    // 仅有效草稿占用摘要位置，空白文本和无内容的富文本仍显示末条消息。
    if (draft != null && draft.isNotEmpty) {
      final richDraft = RichContentDraft.tryParsePersisted(draft);
      final hasDraft = richDraft?.hasContent ??
          (!RichContentDraft.isPersistedString(draft) &&
              draft.trim().isNotEmpty);
      if (!hasDraft) return _buildLastMessageSubtitle(context, colorsTheme);
      final draftPreview = richDraft?.plainTextPreview ??
          (RichContentDraft.isPersistedString(draft) ? '' : draft);
      // 按摘要中实际出现的令牌查找名称，避免每个会话行遍历整份表情目录。
      final localizedDraft = EmojiManager.createLocalizedStringFromEmojiCodes(
          context, draftPreview);

      // 草稿和末条消息共用换行规则，CRLF不会产生两个空格。
      final singleLineDraft = singleLineConversationPreview(localizedDraft);

      // 复用业务精确计数，草稿和@提醒仍由原有摘要解析处理。
      final unreadPrefix = _unreadPrefix();
      final draftIndicator = widget.draftIndicator;

      return RichText(
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        text: TextSpan(
          children: [
            ..._mentionSpans(context, atPrefix),
            if (unreadPrefix.isNotEmpty)
              TextSpan(
                text: unreadPrefix,
                style: FontScheme.caption2Regular.copyWith(
                  color: colorsTheme.textColorSecondary,
                ),
              ),
            // 草稿标记和摘要共用单行省略，避免挤占免打扰图标的位置。
            if (draftIndicator != null)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: draftIndicator,
              )
            else
              TextSpan(
                text: atomicLocale.draft,
                style: FontScheme.caption2Regular.copyWith(
                  color: colorsTheme.textColorError,
                ),
              ),
            TextSpan(
              text: draftIndicator == null
                  ? ' $singleLineDraft'
                  : singleLineDraft,
              style: FontScheme.caption2Regular.copyWith(
                color: colorsTheme.textColorSecondary,
              ),
            ),
          ],
        ),
      );
    }

    return _buildLastMessageSubtitle(context, colorsTheme);
  }

  /// 显式前缀只扩展业务调用方，其他UIKit列表保持原有阈值和缩略格式。
  String _unreadPrefix() {
    if (widget.conversation.receiveOption != ReceiveMessageOption.notNotify) {
      return '';
    }
    if (widget.mutedUnreadPrefix != null) return widget.mutedUnreadPrefix!;
    return widget.conversation.unreadCount >= 2
        ? '[${_formatUnreadCount(widget.conversation.unreadCount)} ${atomicLocale.messageNum}]'
        : '';
  }

  /// 优先展示提及原消息的摘要，与富文本及提醒共用单行省略。
  Widget _buildLastMessageSubtitle(
    BuildContext context,
    SemanticColorScheme colorsTheme,
  ) {
    final atPrefix = _buildAtMentionPrefix();
    final mention = atPrefix.isNotEmpty ? widget.mentionPreview : null;
    // 提及详情加载中、失败或离线缺失时，仍保留可用的常规摘要。
    final lastMessage = mention?.message ?? widget.conversation.lastMessage;
    final customPreview = lastMessage == null
        ? null
        : widget.messagePreviewBuilder?.call(context, lastMessage);
    final messagePreview = customPreview ??
        (lastMessage == null
            ? null
            : widget.groupCallPreview?.call(lastMessage));
    final style = FontScheme.caption2Regular.copyWith(
      color: colorsTheme.textColorSecondary,
    );
    final richPreview = customPreview == null
        ? richContentConversationPreview(
            context,
            lastMessage,
            style,
            cache: _richPreviewCache,
          )
        : null;
    // 以会话归属核对自定义公告，在线消息和离线缓存使用相同的摘要。
    final announcement = GroupAnnouncementMessage.fromConversation(
      lastMessage,
      widget.conversation.conversationID,
    );
    final notice = lastMessage == null
        ? null
        : ConversationNotice.fromMessage(lastMessage);
    final groupInfo = mention == null
        ? MessageUtil.groupInfoNotice(lastMessage, context)
        : null;
    final adminNotice = notice?.isGroupAdminChange == true
        ? _adminNoticeText(context, notice!)
        : null;
    // 欢迎语中的群名是纯文本快照，保留原样供会话摘要展示。
    final welcomeText =
        notice?.groupWelcomeParts == null ? null : notice!.textFor(null);
    String replaceText = messagePreview?.content ??
        announcement?.preview ??
        welcomeText ??
        groupInfo?.text ??
        adminNotice ??
        (richPreview != null
            ? ''
            : EmojiManager.createLocalizedStringFromEmojiCodes(
                context,
                MessageUtil.getMessageAbstract(lastMessage, context),
              ));

    replaceText = singleLineConversationPreview(replaceText);
    // 在线SDK与离线还原都从同一个音频载荷取秒数；草稿和撤回摘要继续优先。
    final audio = lastMessage?.messagePayload;
    if (widget.conversation.type == ConversationType.c2c &&
        lastMessage?.status != MessageStatus.revoked &&
        lastMessage?.messageType == MessageType.audio &&
        audio is AudioMessagePayload) {
      replaceText = voiceConversationPreview(replaceText, audio.audioDuration);
    }
    final unreadPrefix = _unreadPrefix();
    // 回退的摘要可能来自其他人，只有原消息能提供提及操作者。
    final senderMessage = mention == null ? lastMessage : mention.message;
    // 通知正文自带主体时省略 IM 投递账号，抖一抖只显示一次发送人的姓名。
    final omitSender = welcomeText != null ||
        groupInfo != null ||
        notice?.isGroupAdminChange == true ||
        notice?.isWindowShake == true;
    final sender = omitSender || senderMessage?.status == MessageStatus.revoked
        ? null
        : senderMessage?.from;
    // 群摘要和宿主卡片可以显示发送者，通知与撤回消息维持自己的署名。
    final isGroupMessage = widget.conversation.type == ConversationType.group &&
        lastMessage?.messageType != MessageType.tips;
    final showSender = atPrefix.isNotEmpty ||
        announcement != null ||
        isGroupMessage ||
        customPreview != null;
    // 缺少发送者标识的旧消息保留已有昵称；其余群摘要按实际消息交给宿主取名。
    final groupSenderNameBuilder =
        widget.conversation.type == ConversationType.group &&
                sender?.userID.isNotEmpty == true
            ? widget.groupSenderNameBuilder
            : null;
    final senderName = messagePreview?.sender ??
        (sender == null || senderMessage == null || !showSender
            ? ''
            : groupSenderNameBuilder?.call(context, senderMessage) ??
                chatSenderDisplayName(
                  context,
                  senderMessage,
                  showUserId: false,
                  groupId:
                      widget.conversation.conversationID.startsWith('group_')
                          ? widget.conversation.conversationID.substring(6)
                          : null,
                ));
    final senderPrefix = senderName.isNotEmpty &&
            showSender &&
            (richPreview != null || replaceText.isNotEmpty)
        ? '$senderName：'
        : '';

    // 富文本与提醒前缀合并到同一个文字段落，统一按剩余宽度省略。
    if (atPrefix.isNotEmpty || richPreview != null) {
      return RichText(
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        text: TextSpan(
          children: [
            ..._mentionSpans(context, atPrefix.trimRight()),
            if (unreadPrefix.isNotEmpty)
              TextSpan(
                text: unreadPrefix,
                style: FontScheme.caption2Regular.copyWith(
                  color: colorsTheme.textColorSecondary,
                ),
              ),
            if (senderPrefix.isNotEmpty)
              TextSpan(text: senderPrefix, style: style),
            richPreview ??
                TextSpan(
                  text: replaceText,
                  style: FontScheme.caption2Regular.copyWith(
                    color: colorsTheme.textColorSecondary,
                  ),
                ),
          ],
        ),
      );
    }

    final displayText = '$unreadPrefix$senderPrefix$replaceText';

    return Text(
      displayText,
      style: FontScheme.caption2Regular.copyWith(
        color: colorsTheme.textColorSecondary,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// 管理员通知优先补齐实名及昵称；旧事件缺少资料时保留消息给出的姓名快照。
  String _adminNoticeText(BuildContext context, ConversationNotice notice) {
    final conversationId = widget.conversation.conversationID;
    final groupId = conversationId.startsWith('group_')
        ? conversationId.substring(6)
        : null;
    return notice
        .groupMemberParts()
        .map((part) => part.userId == null
            ? part.text
            : AppUserAvatarScope.personName(
                context,
                part.userId,
                groupId: groupId,
                fallback: part.text,
              ))
        .join();
  }

  /// 只给定向提及着色，和「@所有人」同时出现时仍保持独立颜色。
  List<TextSpan> _mentionSpans(BuildContext context, String prefix) {
    if (prefix.isEmpty) return const [];
    final colors = context.appColors;
    final atMeStart = prefix.lastIndexOf(atomicLocale.conversationListAtMe);
    final atAll = atMeStart < 0 ? prefix : prefix.substring(0, atMeStart);
    return [
      if (atAll.isNotEmpty)
        TextSpan(
          text: atAll,
          style: FontScheme.caption2Regular.copyWith(color: colors.chatMention),
        ),
      if (atMeStart >= 0)
        TextSpan(
          text: prefix.substring(atMeStart),
          style: FontScheme.caption2Regular.copyWith(color: colors.danger),
        ),
    ];
  }

  /// 根据 groupAtInfoList 构建 @ 提及前缀。
  String _buildAtMentionPrefix() {
    // Only show @ tag when unreadCount > 0 and is group chat
    //
    // 仅当 unreadCount > 0 且为群聊时显示 @ 标签。
    if (widget.conversation.unreadCount <= 0) {
      return '';
    }

    // Check if it's a group chat
    //
    // 检查是否是群聊
    if (!widget.conversation.conversationID.startsWith('group_')) {
      return '';
    }

    final atInfoList = widget.conversation.groupAtInfoList;
    if (atInfoList == null || atInfoList.isEmpty) {
      return '';
    }

    // Check for different @ types
    //
    // 检查不同类型的@提醒
    bool hasAtAll = false;
    bool hasAtMe = false;

    for (final atInfo in atInfoList) {
      switch (atInfo.atType) {
        case GroupAtType.atAll:
          hasAtAll = true;
          break;
        case GroupAtType.atMe:
          hasAtMe = true;
          break;
        case GroupAtType.atAllAtMe:
          hasAtAll = true;
          hasAtMe = true;
          break;
      }
    }

    // Build prefix based on @ types
    // Priority: @All + @Me shows both tags, @Me shows [@Me], @All shows [@All]
    //
    // 根据@类型构建前缀 优先级：@All + @Me显示两个标签，@Me显示[@Me]，@All显示[@All]
    if (hasAtAll && hasAtMe) {
      return '${atomicLocale.conversationListAtAll} ${atomicLocale.conversationListAtMe} ';
    } else if (hasAtMe) {
      return '${atomicLocale.conversationListAtMe} ';
    } else if (hasAtAll) {
      return '${atomicLocale.conversationListAtAll} ';
    }

    return '';
  }

  Widget _buildAvatar(BuildContext context) {
    // Show red dot for muted conversations with unread status
    //
    // 对已静音但有未读状态的对话显示红点
    bool hasDot = false;
    if (widget.conversation.receiveOption == ReceiveMessageOption.notNotify) {
      // Check both unreadCount and markList for unread status
      //
      // 检查unreadCount和markList是否有未读状态
      hasDot = widget.conversation.unreadCount > 0 ||
          widget.conversation.conversationMarkList
              .any((mark) => mark == ConversationMarkType.unread);
    }

    return Avatar.image(
      userID: widget.conversation.conversationID.startsWith('c2c_')
          ? widget.conversation.conversationID.substring(4)
          : null,
      name: chatConversationDisplayName(context, widget.conversation),
      url: widget.conversation.avatarURL,
      badge: hasDot ? DotBadge() : NoBadge(),
      size: AvatarSize.l,
    );
  }

  String _formatUnreadCount(int count) {
    if (count > 99) {
      return '99+';
    }
    return count.toString();
  }

  Widget _buildUnreadOrMuteIcon() {
    final colorsTheme = SemanticColorScheme.of(context);

    // For muted conversations (except meeting groups), show mute icon
    if (widget.conversation.receiveOption == ReceiveMessageOption.notNotify &&
        widget.conversation.groupType != GroupType.meeting) {
      return Padding(
        padding: const EdgeInsets.only(left: 8.0),
        child: SvgPicture.asset(
          'chat_assets/icon/ic_mute.svg',
          width: 18,
          height: 18,
          colorFilter:
              ColorFilter.mode(colorsTheme.textColorTertiary, BlendMode.srcIn),
          package: 'tencent_chat_uikit',
        ),
      );
    }

    // Check for unread status: unreadCount > 0 OR marked as unread
    //
    // 检查未读状态：unreadCount > 0 或标记为未读
    final bool hasUnreadMark = widget.conversation.conversationMarkList
        .any((mark) => mark == ConversationMarkType.unread);

    if (widget.conversation.unreadCount > 0) {
      // Show real unread count
      //
      // 显示真实未读数
      return _buildUnreadBadge(
        _formatUnreadCount(widget.conversation.unreadCount),
        colorsTheme,
      );
    } else if (hasUnreadMark) {
      // Show virtual badge with "1" when marked as unread but unreadCount is 0
      //
      // 当标记为未读但unreadCount为0时显示虚拟徽章“1”
      return _buildUnreadBadge('1', colorsTheme);
    } else {
      return const SizedBox.shrink();
    }
  }

  Widget _buildUnreadBadge(String text, SemanticColorScheme colorsTheme) {
    final bool isSingleDigit = text.length == 1;
    return Container(
      alignment: Alignment.center,
      padding: isSingleDigit
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      constraints: isSingleDigit
          ? const BoxConstraints.tightFor(width: 18, height: 18)
          : const BoxConstraints(minWidth: 16, minHeight: 16),
      decoration: BoxDecoration(
        color: colorsTheme.textColorError,
        shape: isSingleDigit ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: isSingleDigit ? null : BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: FontScheme.caption3Medium.copyWith(
          color: colorsTheme.textColorButton,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  /// 最新消息发送失败或违规时，在时间左侧显示同款叹号。
  Widget _buildErrorStatusIcon() {
    final lastMessage = widget.conversation.lastMessage;
    if (lastMessage != null &&
        (lastMessage.status == MessageStatus.sendFail ||
            lastMessage.status == MessageStatus.violation)) {
      return const Padding(
        padding: EdgeInsets.only(right: 4),
        child: MessageSendFailureIcon(size: 16),
      );
    }
    return const SizedBox.shrink();
  }
}
