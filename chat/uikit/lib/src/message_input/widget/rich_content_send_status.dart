import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';

import '../../message_list/utils/message_resender.dart';
import '../../message_list/widgets/message_confirmation.dart';
import '../../message_list/widgets/message_status_mixin.dart';
import '../pending_rich_content_message.dart';

/// 在回复详情的回执位置复用聊天气泡的发送进度、失败图标和重发确认。
final class RichContentSendStatus extends StatelessWidget
    with MessageStatusMixin {
  const RichContentSendStatus(
      {super.key, required this.message, required this.canRetry});

  /// 只接收当前原文的本地发送气泡，正式回执由详情行自行展示。
  final MessageInfo message;

  /// 会话只读、断连或禁言时仍展示状态，不允许再次投递。
  final bool canRetry;

  @override
  Widget build(BuildContext context) {
    final task = message.messagePayload;
    // 确认框返回时列表可能已经换行或进入只读状态，必须重新取当前行。
    bool eligible() {
      if (!context.mounted) return false;
      final current = context.widget as RichContentSendStatus;
      return current.canRetry &&
          identical(current.message, message) &&
          message.status == MessageStatus.sendFail &&
          task is PendingRichContentMessage;
    }

    return buildOutsideBubbleStatusIndicator(
          message: message,
          colorsTheme: SemanticColorScheme.of(context),
          onResendTap: !eligible()
              ? null
              : () => confirmMessageAction(
                    context,
                    messageId: message.msgID,
                    isDelete: false,
                    isEligible: eligible,
                    execute: () {
                      final pending = task as PendingRichContentMessage;
                      return MessageResender.resend(
                        message: pending.sdkMessage ?? message,
                        conversationID: pending.conversationID,
                      );
                    },
                  ),
        ) ??
        const SizedBox.shrink();
  }
}
