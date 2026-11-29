import 'conversation_notice.dart';
import 'group_call_control_message.dart';
import 'oa_announcement_message.dart';
import 'sticky_message_event.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:tencent_chat_uikit/src/common/utils/uikit_util.dart';
import 'package:flutter/cupertino.dart';

import 'calling_message_data_provider.dart';
import 'rich_content_message.dart';
import 'rich_content_markdown_parser.dart';
import 'big_file_message.dart';

/// 汇总消息的展示文案，并为会话列表提供统一的消息摘要。
class MessageUtil {
  /// 聊天和合并详情共用按本地自然日显示的消息时间。
  static String formatMessageTime(int timestamp, BuildContext context) =>
      AppLocalization.of(context).appChatMessageTime(timestamp, DateTime.now());

  /// 聚合同一自然日0～60秒内相邻且展示者相同的气泡，撤回和未知时间断组。
  /// 上传消息可传入占位时间，使正式消息接管时继续使用原气泡的分组。
  static bool isAvatarContinuation(
      MessageInfo older, MessageInfo current, BuildContext context,
      {int? olderDisplayTimestamp, int? currentDisplayTimestamp}) {
    final before = olderDisplayTimestamp ?? older.timestamp;
    final after = currentDisplayTimestamp ?? current.timestamp;
    if (before == null ||
        after == null ||
        before <= 0 ||
        after <= 0 ||
        after < before ||
        after - before > 60) {
      return false;
    }
    // 系统提示没有普通消息的头像列，不能把两侧消息接成同一组。
    for (final message in [older, current]) {
      if (message.status == MessageStatus.revoked ||
          message.status == MessageStatus.deleted ||
          message.messageType == MessageType.tips ||
          StickyMessageEvent.fromMessage(message) != null ||
          ConversationNotice.fromMessage(message) != null) {
        return false;
      }
    }
    final a = DateTime.fromMillisecondsSinceEpoch(before * 1000);
    final b = DateTime.fromMillisecondsSinceEpoch(after * 1000);
    if (a.year != b.year || a.month != b.month || a.day != b.day) return false;

    final olderSender = _avatarGroupSender(older, context);
    return olderSender.userId.isNotEmpty &&
        olderSender == _avatarGroupSender(current, context);
  }

  /// 通话信令的发送者可能是挂断方，头像身份以气泡展示方向为准。
  static ({bool isSelf, String userId}) _avatarGroupSender(
      MessageInfo message, BuildContext context) {
    if (message.messageType == MessageType.custom) {
      final call = CallingMessageDataProvider(message, context);
      final isOutgoing = call.isOutgoingCall;
      if (isOutgoing != null && isOutgoing != message.isSentBySelf) {
        // 单聊的 to 始终记录会话对端，己方发起的通话从信令取发起人。
        return (
          isSelf: isOutgoing,
          userId: call.personalRecord != null || isOutgoing
              ? call.callerId
              : message.to
        );
      }
    }
    return (isSelf: message.isSentBySelf, userId: message.from.userID);
  }

  static String getSystemInfoDisplayString(
      List<GroupTipsInfo> groupTipsInfo, BuildContext context) {
    if (groupTipsInfo.isEmpty) {
      return '';
    }

    List<String> displayStrings = [];
    for (GroupTipsInfo groupTipsInfo in groupTipsInfo) {
      String displayString =
          getSingleSystemInfoDisplayString(groupTipsInfo, context);
      if (displayString.isNotEmpty) {
        displayStrings.add(displayString);
      }
    }

    return displayStrings.join(',');
  }

  static String getSingleSystemInfoDisplayString(
      GroupTipsInfo groupTipsInfo, BuildContext context) {
    // 混合消息中的改名、公告等原生事件仍需显示。
    if (ConversationNotice.isBackendOwnedTip(groupTipsInfo)) return '';
    return switch (groupTipsInfo) {
      ChangeGroupName() =>
        getChangeGroupNameDisplayString(groupTipsInfo, context),
      ChangeGroupAvatar() =>
        getChangeGroupAvatarDisplayString(groupTipsInfo, context),
      ChangeGroupIntroduction() =>
        groupDescriptionChangeText(groupTipsInfo, context: context),
      ChangeGroupNotification() =>
        getChangeGroupNotificationDisplayString(groupTipsInfo, context),
      ChangeGroupOwner() =>
        getChangeGroupOwnerDisplayString(groupTipsInfo, context),
      ChangeGroupMuteAll() =>
        getChangeGroupMuteAllDisplayString(groupTipsInfo, context),
      ChangeJoinGroupApproval() =>
        getChangeJoinGroupApprovalDisplayString(groupTipsInfo, context),
      ChangeInviteToGroupApproval() =>
        getChangeInviteToGroupApprovalDisplayString(groupTipsInfo, context),
      MuteGroupMember() =>
        getMuteGroupMemberDisplayString(groupTipsInfo, context),
      _ => AppLocalization.of(context).unknown,
    };
  }

  /// Build revoke display string from MessageInfo's revokerInfo and revokeReason.
  ///
  /// "self" must be determined by comparing against the **currently logged-in
  /// user**, not the message's sender. Comparing against `messageInfo.from`
  /// is wrong because the common case is `revokerInfo.userID == from.userID`
  /// (a user revoking their own message) — for the receiving side that
  /// should display "对方撤回了一条消息", not "你撤回了一条消息".
  ///
  /// 根据 MessageInfo 的 revokerInfo 和 revokeReason 构建撤回显示字符串。
  ///
  /// “自己”必须通过与**当前登录用户**比较来确定，而不是消息的发送者。不要只比对 `messageInfo.from`。
  ///
  /// （用户撤回自己的消息）——针对接收方
  static String getRevokeDisplayString(
      MessageInfo messageInfo, BuildContext context) {
    AppLocalizedText? localizations = AppLocalization.of(context);
    String content = '';

    final revokerInfo = messageInfo.revokerInfo;
    final reason = messageInfo.revokeReason ?? '';
    final loginUserID = LoginStore.shared.loginState.loginUserInfo?.userID;

    final bool revokedBySelf;
    if (loginUserID != null &&
        loginUserID.isNotEmpty &&
        revokerInfo != null &&
        revokerInfo.userID.isNotEmpty) {
      revokedBySelf = revokerInfo.userID == loginUserID;
    } else {
      // Fallback: when revoker info is unavailable, fall back to the message
      // sender — for self-sent messages the original sender is the only one
      // typically allowed to revoke, so this still gives a sensible result.
      //
      // 备用方案：当撤回者信息不可用时，退而求其次使用消息发送者——对于自己发送的消息，原发送者通常是唯一被允许撤回的人，所以仍然可以得到合理的结果。
      revokedBySelf = messageInfo.isSentBySelf;
    }

    if (revokedBySelf) {
      content = localizations.messageRevokedBySelf;
    } else {
      if (messageInfo.conversationType == ConversationType.group) {
        final revokerId = revokerInfo?.userID;
        final revokerName = AppUserAvatarScope.personName(
          context,
          revokerId,
          nickname: revokerInfo?.nickname,
          groupId: messageInfo.to,
          groupNickname: revokerId == messageInfo.from.userID
              ? messageInfo.from.nameCard
              : null,
        );
        if (revokerName.isEmpty) {
          content = localizations.messageRevokedByOther;
        } else {
          content = localizations.messageRevokedByUser(revokerName);
        }
      } else {
        content = localizations.messageRevokedByOther;
      }
    }

    if (reason.isNotEmpty) {
      content = '$content: $reason';
    }

    return content;
  }

  static String getMuteGroupMemberDisplayString(
      MuteGroupMember systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    int muteTime = systemMessage.muteTime;
    String memberShowName = systemMessage.mutedGroupMembers
        .map((m) => UIKitUtil.memberDisplayName(m, context: context))
        .join('、');
    bool isSelfMuted = systemMessage.isSelfMuted;
    String actualShowName = isSelfMuted ? localizations.you : memberShowName;

    if (muteTime == 0) {
      final action = localizations.unmuted;
      return "$actualShowName $action";
    } else {
      final action = localizations.muted;
      final duration = formatMuteTime(muteTime, context);
      return "$actualShowName $action$duration";
    }
  }

  static String getChangeGroupNameDisplayString(
      ChangeGroupName systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    return '${UIKitUtil.memberDisplayName(systemMessage.opUser, context: context)} ${localizations.groupNameChangedTo} “${systemMessage.groupName}”';
  }

  static String getChangeGroupAvatarDisplayString(
      ChangeGroupAvatar systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    return '${UIKitUtil.memberDisplayName(systemMessage.opUser, context: context)} ${localizations.groupAvatarChanged}';
  }

  /// 沿用群名变更的操作人显示规则，由群聊和缓存摘要共用。
  static String groupDescriptionChangeText(ChangeGroupIntroduction tip,
          {BuildContext? context}) =>
      ConversationNotice.groupDescriptionText(
        UIKitUtil.memberDisplayName(tip.opUser, context: context),
        tip.groupIntroduction,
      );

  static String getChangeGroupNotificationDisplayString(
      ChangeGroupNotification systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    String operator =
        UIKitUtil.memberDisplayName(systemMessage.opUser, context: context);
    String groupNotice = systemMessage.groupNotification;
    if (groupNotice.isNotEmpty) {
      return '$operator ${localizations.groupNoticeChangedTo} $groupNotice';
    } else {
      return '$operator ${localizations.groupNoticeDeleted}';
    }
  }

  static String getChangeGroupOwnerDisplayString(
      ChangeGroupOwner systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    // SDK 群事件只有新群主 ID，沿用宿主资料缓存并在资料到达后重绘。
    final id = systemMessage.groupOwner;
    final profile = AppUserAvatarScope.maybeOf(context)?.personalProfile(id);
    final nickname = profile?.nickname?.trim();
    final name = nickname?.isNotEmpty == true
        ? nickname!
        : AppUserAvatarScope.personName(context, id);
    return '${UIKitUtil.memberDisplayName(systemMessage.opUser, context: context)} ${localizations.groupOwnerTransferredTo} $name';
  }

  static String getChangeGroupMuteAllDisplayString(
      ChangeGroupMuteAll systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    String operator =
        UIKitUtil.memberDisplayName(systemMessage.opUser, context: context);
    bool isMuteAll = systemMessage.isMuteAll;
    return '$operator ${isMuteAll ? localizations.groupMuteAllEnabled : localizations.groupMuteAllDisabled}';
  }

  static String getChangeJoinGroupApprovalDisplayString(
      ChangeJoinGroupApproval systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    String operator =
        UIKitUtil.memberDisplayName(systemMessage.opUser, context: context);
    String approvalDesc;
    switch (systemMessage.groupJoinOption) {
      case GroupJoinOption.forbid:
        approvalDesc = localizations.groupJoinForbidden;
        break;
      case GroupJoinOption.auth:
        approvalDesc = localizations.groupJoinApproval;
        break;
      case GroupJoinOption.any:
        approvalDesc = localizations.groupJoinFree;
        break;
    }
    return '$operator ${localizations.groupJoinMethodChangedTo} $approvalDesc';
  }

  static String getChangeInviteToGroupApprovalDisplayString(
      ChangeInviteToGroupApproval systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    String operator =
        UIKitUtil.memberDisplayName(systemMessage.opUser, context: context);
    String approvalDesc;
    switch (systemMessage.groupInviteOption) {
      case GroupInviteOption.forbid:
        approvalDesc = localizations.groupInviteForbidden;
        break;
      case GroupInviteOption.auth:
        approvalDesc = localizations.groupInviteApproval;
        break;
      case GroupInviteOption.any:
        approvalDesc = localizations.groupInviteFree;
        break;
    }
    return '$operator ${localizations.groupInviteMethodChangedTo} $approvalDesc';
  }

  /// 从消息内容生成会话摘要；无法识别的自定义消息保留通用提示。
  static String getMessageAbstract(
      MessageInfo? messageInfo, BuildContext context,
      {bool showMergedTitle = false}) {
    if (messageInfo == null) return '';
    // 通话控制由专用接收链处理，不能变成会话摘要或通知正文。
    if (GroupCallControlMessage.isMessage(messageInfo)) return '';

    if (!context.mounted) {
      return '';
    }

    AppLocalizedText? localizations = AppLocalization.of(context);

    // Revoked messages show revoke info directly
    //
    // 被撤回的消息会直接显示撤回信息
    if (messageInfo.status == MessageStatus.revoked) {
      return getRevokeDisplayString(messageInfo, context);
    }

    switch (messageInfo.messageType) {
      case MessageType.text:
        final textPayload = messageInfo.messagePayload as TextMessagePayload?;
        return textPayload?.text ?? '';

      case MessageType.image:
        return localizations.messageTypeImage;

      case MessageType.audio:
        return localizations.messageTypeVoice;

      case MessageType.file:
        return localizations.messageTypeFile;

      case MessageType.video:
        return localizations.messageTypeVideo;

      case MessageType.face:
        // 表情包保留腾讯消息类型；有文本载荷时按与普通文本相同的方式生成摘要。
        final data =
            (messageInfo.messagePayload as FaceMessagePayload?)?.faceData;
        return data == null || data.trim().isEmpty
            ? localizations.messageTypeSticker
            : data;

      case MessageType.custom:
        final customPayload =
            messageInfo.messagePayload as CustomMessagePayload?;
        if (customPayload == null) {
          return localizations.messageTypeCustom;
        }
        final notice = ConversationNotice.fromMessage(messageInfo);
        if (notice != null) return conversationNoticeText(notice);
        final announcement = OaAnnouncementMessage.fromMessage(messageInfo);
        if (announcement != null) return announcement.preview;

        CallingMessageDataProvider provider =
            CallingMessageDataProvider(messageInfo, context);
        if (provider.isCallingSignal) {
          if (provider.content.isEmpty) return '';
          if (provider.participantType != CallParticipantType.c2c) {
            return provider.content;
          }
          final video = provider.streamMediaType == CallStreamMediaType.video;
          final label = localizations.resolve(
              video
                  ? 'chat.uikit.callVideoPrefix'
                  : 'chat.uikit.callAudioPrefix',
              video ? '[视频通话]' : '[语音通话]');
          return '$label ${provider.content}';
        }

        final event = StickyMessageEvent.fromMessage(messageInfo);
        if (event != null) return event.isControl ? '' : event.preview;
        final customInfo =
            ChatUtil.jsonData2Dictionary(customPayload.customData);
        if (BigFileMessage.tryParse(customPayload.customData) != null) {
          return localizations.messageTypeFile;
        }
        if (customInfo?['businessID'] == RichContentMessage.businessID) {
          final richContent =
              RichContentMessage.tryParse(customPayload.customData);
          if (richContent != null) {
            // 摘要与气泡共用 Markdown 语法，首段没有可见文字时继续查找文字或附件。
            for (final block in richContent.blocks) {
              if (block is RichTextBlock) {
                final text = richContentMarkdownPlainText(block.text);
                if (text.isNotEmpty) return text;
              }
            }
            for (final block in richContent.blocks) {
              if (block is RichImageBlock) {
                return localizations.messageTypeImage;
              }
              if (block is RichFileBlock) {
                return block.name;
              }
            }
          }
        }
        if (customInfo?['businessID'] ==
            ConversationNotice.legacyGroupCreationBusinessId) {
          return '';
        }

        return localizations.messageTypeCustom;

      case MessageType.tips:
        final tipsPayload = messageInfo.messagePayload as TipsMessagePayload?;
        return getSystemInfoDisplayString(
            tipsPayload?.groupTips ?? [], context);

      case MessageType.merged:
        if (showMergedTitle) {
          final mergedPayload =
              messageInfo.messagePayload as MergedMessagePayload?;
          final title = mergedPayload?.title;
          if (title != null && title.isNotEmpty) {
            return title;
          }
        }
        return '[${localizations.chatHistory}]';

      default:
        return '';
    }
  }

  static String formatMuteTime(int seconds, BuildContext context) {
    if (seconds <= 0) return '';

    if (!context.mounted) {
      return '';
    }

    AppLocalizedText localizations = AppLocalization.of(context);

    String timeStr = '$seconds${localizations.second}';

    if (seconds > 60) {
      int second = seconds % 60;
      int min = seconds ~/ 60;
      timeStr = '$min${localizations.min}$second${localizations.second}';

      if (min > 60) {
        min = (seconds ~/ 60) % 60;
        int hour = (seconds ~/ 60) ~/ 60;
        timeStr =
            '$hour${localizations.hour}$min${localizations.min}$second${localizations.second}';

        if (hour % 24 == 0) {
          int day = ((seconds ~/ 60) ~/ 60) ~/ 24;
          timeStr = '$day${localizations.day}';
        } else if (hour > 24) {
          hour = ((seconds ~/ 60) ~/ 60) % 24;
          int day = ((seconds ~/ 60) ~/ 60) ~/ 24;
          timeStr =
              '$day${localizations.day}$hour${localizations.hour}$min${localizations.min}$second${localizations.second}';
        }
      }
    }

    return timeStr;
  }

  /// 系统业务事件采用独立提示行，避免附加普通消息头像与气泡。
  static bool isSystemStyleCustomMessagePayload(
      MessageInfo message, BuildContext context) {
    if (StickyMessageEvent.fromMessage(message) != null ||
        ConversationNotice.fromMessage(message) != null) {
      return true;
    }
    if (message.messageType == MessageType.custom) {
      try {
        final customPayloadData =
            (message.messagePayload as CustomMessagePayload?)?.customData;
        final customInfo = ChatUtil.jsonData2Dictionary(customPayloadData);
        if (customInfo != null) {
          if (customInfo['businessID'] ==
              ConversationNotice.legacyGroupCreationBusinessId) {
            return true;
          }

          final callingProvider = CallingMessageDataProvider(message, context);
          if (callingProvider.isCallingSignal &&
              callingProvider.personalRecord == null &&
              !callingProvider.isCallStart &&
              callingProvider.participantType == CallParticipantType.group) {
            return true;
          }
        }
      } catch (e) {
        debugPrint('isSystemStyleCustomMessagePayload error: $e');
      }
    }

    return false;
  }

  /// 撤回由原消息状态展示，其他后端事件用同一文本生成正文和摘要。
  static String conversationNoticeText(ConversationNotice notice) =>
      notice.usesOriginalMessage
          ? ''
          : notice.textFor(LoginStore.shared.loginState.loginUserInfo?.userID);
}
