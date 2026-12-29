import 'conversation_notice.dart';
import 'group_call_control_message.dart';
import 'oa_announcement_message.dart';
import 'sticky_message_event.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:tencent_chat_uikit/src/common/utils/uikit_util.dart';
import 'package:flutter/cupertino.dart';

import '../../conversation_list/conversation_preview.dart';
import '../../chat_display_name.dart';
import '../message_recall_config.dart';
import 'calling_message_data_provider.dart';
import 'rich_content_message.dart';
import 'rich_content_markdown_parser.dart';
import 'oa_sticker_message.dart';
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

    final olderSender = avatarSender(older, context);
    return olderSender.userId.isNotEmpty &&
        olderSender == avatarSender(current, context);
  }

  /// 头像、资料入口和气泡分组共用展示身份，本机个人记录沿用报告者身份。
  static ({bool isSelf, String userId}) avatarSender(
      MessageInfo message, BuildContext context,
      {CallingMessageDataProvider? call}) {
    if (message.messageType == MessageType.custom) {
      final provider = call ?? CallingMessageDataProvider(message, context);
      final isOutgoing = provider.isOutgoingCall;
      if (isOutgoing != null &&
          provider.personalRecord?.isLocalOnly != true &&
          (provider.personalRecord != null ||
              isOutgoing != message.isSentBySelf)) {
        // 拒绝或挂断方可以发送 SDK 信令，来电头像仍应指向单聊对端。
        return (
          isSelf: isOutgoing,
          userId: provider.personalRecord != null ||
                  isOutgoing ||
                  message.to.isEmpty
              ? provider.callerId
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
    if (ConversationNotice.isHiddenInConversationTip(groupTipsInfo)) return '';
    return switch (groupTipsInfo) {
      ChangeGroupName() =>
        getChangeGroupNameDisplayString(groupTipsInfo, context),
      ChangeGroupAvatar() =>
        getChangeGroupAvatarDisplayString(groupTipsInfo, context),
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

  /// 公告使用固定撤回文案，普通群聊和单聊继续按撤回人展示。
  static String getRevokeDisplayString(
      MessageInfo messageInfo, BuildContext context) {
    if (OaAnnouncementMessage.isRecalled(messageInfo)) {
      return OaAnnouncementMessage.recalledText;
    }
    if (messageInfo.conversationType == ConversationType.group) {
      return chatMessageRecallText(messageInfo, context: context);
    }
    final localizations = AppLocalization.of(context);
    final revokerId = messageInfo.revokerInfo?.userID;
    final loginUserId = LoginStore.shared.loginState.loginUserInfo?.userID;
    // 旧撤回消息缺少操作者时，单聊沿用原消息方向。
    final revokedBySelf =
        loginUserId?.isNotEmpty == true && revokerId?.isNotEmpty == true
            ? revokerId == loginUserId
            : messageInfo.isSentBySelf;
    final content = revokedBySelf
        ? localizations.messageRevokedBySelf
        : localizations.messageRevokedByOther;
    final reason = messageInfo.revokeReason;
    return reason == null || reason.isEmpty ? content : '$content: $reason';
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
          ChangeGroupName systemMessage, BuildContext context) =>
      groupNameChangeText(systemMessage, context: context);

  /// 缓存保留原生群名变更摘要，离线恢复时仍显示操作人与变更后的群名。
  static String groupNameChangeText(ChangeGroupName tip,
      {BuildContext? context}) {
    final action = context == null
        ? '将群名称修改为'
        : AppLocalization.of(context).groupNameChangedTo;
    final name = UIKitUtil.memberDisplayName(tip.opUser, context: context);
    return '$name $action “${tip.groupName}”';
  }

  static String getChangeGroupAvatarDisplayString(
      ChangeGroupAvatar systemMessage, BuildContext context) {
    AppLocalizedText localizations = AppLocalization.of(context);
    return '${UIKitUtil.memberDisplayName(systemMessage.opUser, context: context)} ${localizations.groupAvatarChanged}';
  }

  /// 仅用于辨认早期版本缓存为纯文本的腾讯群描述变更。
  static String legacyGroupDescriptionChangeText(ChangeGroupIntroduction tip) =>
      ConversationNotice.groupDescriptionText(
        UIKitUtil.memberDisplayName(tip.opUser),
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

  /// 摘要与消息正文共用转让文案，摘要只保留文字。
  static String getChangeGroupOwnerDisplayString(
    ChangeGroupOwner systemMessage,
    BuildContext context,
  ) =>
      groupOwnerTransferParts(systemMessage, context)
          .map((part) => part.text)
          .join();

  /// 转让提示只为可见姓名保留名片入口，资料到达前可显示成员快照。
  static List<({String text, String? userId})> groupOwnerTransferParts(
    ChangeGroupOwner tip,
    BuildContext context, {
    MessageInfo? message,
  }) {
    final actor = tip.opUser;
    final targetId = tip.groupOwner;
    // AtomicX 变更模型只保留新群主 ID，原始提示还可能带有成员快照。
    // ignore: invalid_use_of_internal_member
    final snapshot = message?.rawMessage?.groupTipsElem?.memberList
        ?.where((member) => member?.userID == targetId)
        .firstOrNull;
    final groupId = message?.conversationType == ConversationType.group
        ? message?.to
        : null;
    return [
      // 只按原生变更记录的操作人账号判断，其他账号仍按群署名策略展示。
      if (ConversationNotice.isSystemAdministrator(actor.userID))
        (
          text: '${AppLocalization.of(context).groupOwnerAssignedTo} ',
          userId: null
        )
      else ...[
        (
          text: UIKitUtil.memberDisplayName(actor,
              context: context, groupId: groupId),
          userId: actor.userID.isEmpty ? null : actor.userID,
        ),
        (
          text: ' ${AppLocalization.of(context).groupOwnerTransferredTo} ',
          userId: null
        ),
      ],
      (
        text: ChatGroupNoticeNameScope.personName(
          context,
          targetId,
          groupId: groupId,
          nickname: snapshot?.nickName,
          groupNickname: snapshot?.nameCard,
          fallback: '群成员',
        ),
        userId: targetId.isEmpty ? null : targetId,
      ),
    ];
  }

  /// 从群改名提示提取操作人和摘要，混合消息保留其他可见变更。
  static ({String id, String name, String text})? groupInfoNotice(
      MessageInfo? message, BuildContext context) {
    if (message == null ||
        message.status == MessageStatus.revoked ||
        message.status == MessageStatus.deleted) {
      return null;
    }
    final payload = message.messagePayload;
    if (payload is! TipsMessagePayload) return null;
    final tips = payload.groupTips
        ?.where((item) => !ConversationNotice.isHiddenInChatWindowTip(item))
        .toList();
    final first = tips?.firstOrNull;
    if (first is! ChangeGroupName || first.opUser.userID.isEmpty) return null;
    final operator = first.opUser;
    return (
      id: operator.userID,
      name: UIKitUtil.memberDisplayName(operator, context: context),
      text: getSystemInfoDisplayString(tips!, context),
    );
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

  /// 按展示入口生成消息摘要，文件名和群通话类型默认隐藏，保留引用栏等入口的原有文案。
  static String getMessageAbstract(
      MessageInfo? messageInfo, BuildContext context,
      {bool showMergedTitle = false,
      bool showFileName = false,
      bool showGroupCallType = false}) {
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
        return voicePayloadPreview(
            localizations.messageTypeVoice, messageInfo.messagePayload);

      case MessageType.file:
        final file = messageInfo.messagePayload;
        return showFileName && file is FileMessagePayload
            ? fileConversationPreview(
                localizations.messageTypeFile, file.fileName)
            : localizations.messageTypeFile;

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
        if (OaStickerMessage.fromMessage(messageInfo) != null) {
          return OaStickerMessage.summary;
        }
        final notice = ConversationNotice.fromMessage(messageInfo);
        if (notice?.multipartPreview case final preview?) return preview;
        if (notice?.groupWelcomeMemberId case final memberId?) {
          // 离线时优先使用宿主账号；身份未知时只提示有成员入群。
          final scope = AppUserAvatarScope.maybeOf(context);
          final accountId = scope == null
              ? LoginStore.shared.loginState.loginUserInfo?.userID
              : scope.accountId;
          return accountId == memberId
              ? localizations.groupJoinedBySelf
              : localizations.groupJoinedByAnother;
        }
        if (notice?.isWindowShake == true) {
          return windowShakeText(context, notice!);
        }
        if (notice != null) return conversationNoticeText(notice);
        final announcement = OaAnnouncementMessage.fromMessage(messageInfo);
        if (announcement != null) return announcement.preview;

        final provider = CallingMessageDataProvider(messageInfo, context);
        if (provider.isCallingSignal) {
          // 聊天记录复用会话列表的类型和本人状态，避免从发送者描述推断音视频类型。
          return showGroupCallType
              ? provider.conversationListPreview()
              : provider.conversationPreview();
        }

        final event = StickyMessageEvent.fromMessage(messageInfo);
        if (event != null) return event.isControl ? '' : event.preview;
        final customInfo =
            ChatUtil.jsonData2Dictionary(customPayload.customData);
        final bigFile = BigFileMessage.tryParse(customPayload.customData);
        if (bigFile != null) {
          return showFileName
              ? fileConversationPreview(
                  localizations.messageTypeFile, bigFile.name)
              : localizations.messageTypeFile;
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
                if (showFileName && !block.mimeType.startsWith('video/')) {
                  return fileConversationPreview(
                      localizations.messageTypeFile, block.name);
                }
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
        return localizations.appChatPreviewMerged;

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

  /// 单聊正文、搜索和会话摘要共用个人资料，缺少账号或资料时保留各自的姓名快照。
  static String windowShakeText(
          BuildContext context, ConversationNotice notice) =>
      conversationNoticeText(notice,
          displayName: (id, snapshot) => chatPersonDisplayName(context, id,
              fallback: snapshot, snapshot: snapshot));

  /// 撤回由原消息状态展示。消息正文可传入群名称规则，摘要保留事件快照。
  static String conversationNoticeText(
    ConversationNotice notice, {
    String Function(String userId, String snapshot)? displayName,
  }) =>
      notice.usesOriginalMessage || notice.isGroupDescriptionChange
          ? ''
          : notice.textFor(
              LoginStore.shared.loginState.loginUserInfo?.userID,
              displayName: displayName,
            );
}
