import 'package:app_api/app_api_models.dart' show GroupCallStartData;
import 'package:atomic_x_core/atomicxcore.dart';

import 'calling_message_data_provider.dart';
import 'conversation_notice.dart';
import 'group_call_control_message.dart';
import 'group_call_record_message.dart';
import 'window_shake_groups.dart';

/// 聊天正文与历史搜索共用的可见性规则。输入消息按最新到最旧排列。
abstract final class ChatMessageVisibility {
  /// 在合并占位或通话记录前移除会控以及宿主已确认删除的消息。
  static bool acceptsSource(
    MessageInfo message, {
    Set<String> hiddenMessageIds = const {},
    bool hideDeleted = false,
  }) =>
      !GroupCallControlMessage.isMessage(message) &&
      !hiddenMessageIds.contains(message.msgID) &&
      (!hideDeleted || message.status != MessageStatus.deleted);

  /// 把已按会话归属校验的窗口投影为聊天正文保留的消息。
  /// 正文可以在合并通话及通知之前恢复上传占位的原始位置。
  static List<MessageInfo> visibleMessages(
    Iterable<MessageInfo> newestFirst, {
    required String viewerId,
    List<MessageInfo> Function(List<MessageInfo>)? orderUploads,
    Set<String> hiddenMessageIds = const {},
  }) {
    final accepted = newestFirst
        .where((message) =>
            acceptsSource(message, hiddenMessageIds: hiddenMessageIds))
        .toList();
    final sdkVisible =
        CallingMessageDataProvider.visibleSdkCallHistory(accepted);
    return ConversationNotice.visibleMessages(
        GroupCallRecordMessage.visibleMessages(
            orderUploads?.call(sdkVisible) ?? sdkVisible, viewerId));
  }

  /// 未投递的抖动既不占行，也不能抢占成功回流的消息 ID。
  static bool isUndeliveredShake(MessageInfo message) =>
      (message.status != MessageStatus.sendSuccess || message.msgID.isEmpty) &&
      ConversationNotice.fromMessage(message)?.isWindowShake == true;

  /// 估算连续单聊本机窗口的正文行数。入场未读线未确定时按合并后的最少行数预读。
  static int directEntryRowCount(List<MessageInfo> visible) {
    final rows =
        visible.where((message) => !isUndeliveredShake(message)).toList();
    final groups = WindowShakeGroups.build(rows, unreadDivider: -1);
    return rows.length - groups.hiddenCount;
  }

  /// 搜索命中可能只包含被同场结果取代的记录，遇到此类消息须核对原窗口。
  static bool needsCallContext(MessageInfo message) {
    final payload = message.messagePayload;
    return payload is CustomMessagePayload &&
        (GroupCallRecordMessage.isMessage(message) ||
            GroupCallStartData.isStart(payload.customData) ||
            CallingMessageDataProvider.canMergeSdkCallInHistory(message));
  }
}
