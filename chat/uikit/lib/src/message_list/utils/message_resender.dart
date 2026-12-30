import 'package:atomic_x_core/atomicxcore.dart';
import 'package:atomic_x_core/impl/message/message_action_store_impl.dart'
    show MessageActionNotifyKey;
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart'
    show MessageEditEventData;
import 'package:tencent_cloud_chat_sdk/enum/message_status.dart' as sdk_status;
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import '../../message_input/chat_media_sender.dart';
import '../../message_input/chat_send_timeout.dart';
import '../../message_input/pending_rich_content_message.dart';
import 'oa_sticker_message.dart';
import 'big_file_message.dart';

/// 重试失败消息，转发文件复用 SDK 副本，普通媒体校验后再替换旧行。
class MessageResender {
  /// 普通媒体仅在新发送具备执行条件后移除旧行，引用按原负载能力恢复。
  static Future<void> resend({
    required MessageInfo message,
    required String conversationID,
    ChatMediaSender? mediaSender,
  }) async {
    // 排队媒体在 SDK 创建前失败时，重试原任务，无需删除尚未存在的 SDK 消息。
    if (message is QueuedMediaMessage) {
      await message.retry();
      return;
    }
    // 本地富文本尚未取得远端资源，只能重试原任务，不能把空 customData 发给 SDK。
    if (message.messagePayload case final PendingRichContentMessage pending) {
      await pending.send();
      return;
    }
    // 有原始对象的表情和已登记文件沿用 SDK 身份，避免超时后重新创建导致重复投递。
    // ignore: invalid_use_of_internal_member
    final rawMessage = message.rawMessage;
    Future<bool> canRetry() async =>
        !ChatSendTimeout.wasConfirmed(rawMessage) &&
        (!ChatSendTimeout.needsReconciliation(rawMessage) ||
            await _canRetryAfterTimeout(message.msgID, rawMessage!));
    // 图文可能在上传成功后才由 SDK 返回失败。复用已有超时对账，再用原任务的引用和远端地址重发。
    final task = RichContentOutbox.submittedTask(conversationID, message.msgID);
    if (task != null) {
      await task.retrySubmitted(message.msgID, () async {
        if (!await canRetry()) {
          if (ChatSendTimeout.wasConfirmed(rawMessage)) {
            task.confirmSubmitted(message.msgID);
          }
          return false;
        }
        final result = await MessageActionStore.create(message).delete();
        if (!result.isSuccess) throw StateError('重发前删除失败消息失败');
        return true;
      });
      return;
    }
    if (rawMessage != null &&
        (OaStickerMessage.fromMessage(message) != null ||
            _isBigFile(message.messagePayload) ||
            rawMessage.isForwardMessage == true &&
                message.messagePayload is FileMessagePayload)) {
      if (!await canRetry()) return;
      final input = MessageInputStore.create(conversationID: conversationID)
          as MessageInputStoreImpl;
      try {
        // ignore: invalid_use_of_internal_member
        await input.sendMessageInternal(message);
      } finally {
        input.dispose();
      }
      return;
    }
    final payload = _convertToSendPayload(message.messagePayload);
    if (payload == null) return;

    final option = SendMessageOption(
      atUserList: message.atUserList,
      needReadReceipt: message.needReadReceipt,
      isExtensionEnabled: message.isExtensionEnabled,
      offlinePushInfo: message.offlinePushInfo,
    );

    await sendChatMedia(
        message: message,
        payload: payload,
        option: option,
        conversationID: conversationID,
        sender: mediaSender,
        beforeSubmit: () async {
          if (!await canRetry()) return false;
          final result = await MessageActionStore.create(message).delete();
          if (!result.isSuccess) throw StateError('重发前删除失败消息失败');
          return true;
        });
  }

  /// 回包丢失不代表投递失败，重发前核对同一条消息并恢复已送达的原气泡。
  static Future<bool> _canRetryAfterTimeout(
    String id,
    V2TimMessage timedOut,
  ) async {
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    try {
      final result = await TencentImSDKPlugin.v2TIMManager
          .getMessageManager()
          .findMessages(
              messageIDList: [id]).timeout(const Duration(seconds: 3));
      if (account != LoginStore.shared.loginState.loginUserInfo?.userID) {
        return false;
      }
      final confirmed = result.code == 0
          ? result.data
              ?.where((message) =>
                  message.msgID == id &&
                  message.status ==
                      sdk_status.MessageStatus.V2TIM_MSG_STATUS_SEND_SUCC)
              .firstOrNull
          : null;
      if (confirmed != null) {
        ChatSendTimeout.markConfirmed(timedOut);
        notificationCenter.post(
          MessageActionNotifyKey.messageEdit,
          MessageEditEventData(message: confirmed),
        );
        return false;
      }
    } on Object {
      // 查询超时仍保留用户的手动重发入口，继续前复核登录。
    }
    return !ChatSendTimeout.wasConfirmed(timedOut) &&
        account == LoginStore.shared.loginState.loginUserInfo?.userID;
  }

  /// 只让 OA 的大文件自定义消息复用真实 SDK 发送记录。
  static bool _isBigFile(MessagePayload? payload) =>
      payload is CustomMessagePayload &&
      BigFileMessage.tryParse(payload.customData) != null;

  static SendMessagePayload? _convertToSendPayload(MessagePayload? payload) {
    if (payload == null) return null;
    switch (payload) {
      case TextMessagePayload p:
        return TextSendMessagePayload(text: p.text);
      case ImageMessagePayload p:
        final path = p.originalImagePath;
        if (path == null || path.isEmpty) return null;
        return ImageSendMessagePayload(
          imagePath: path,
          imageWidth: p.originalImageWidth,
          imageHeight: p.originalImageHeight,
        );
      case VideoMessagePayload p:
        final path = p.videoPath;
        final snapshot = p.videoSnapshotPath;
        final type = p.videoType;
        if (path == null ||
            path.isEmpty ||
            snapshot == null ||
            snapshot.isEmpty ||
            type == null ||
            type.isEmpty) {
          return null;
        }
        return VideoSendMessagePayload(
          videoFilePath: path,
          videoType: type,
          duration: p.videoDuration,
          snapshotPath: snapshot,
          snapshotWidth: p.videoSnapshotWidth,
          snapshotHeight: p.videoSnapshotHeight,
        );
      case AudioMessagePayload p:
        final path = p.audioPath;
        if (path == null || path.isEmpty) return null;
        return AudioSendMessagePayload(
          audioFilePath: path,
          duration: p.audioDuration,
        );
      case FileMessagePayload p:
        final path = p.filePath;
        final name = p.fileName;
        if (path == null || path.isEmpty || name == null || name.isEmpty) {
          return null;
        }
        return FileSendMessagePayload(
          filePath: path,
          fileName: name,
          fileSize: p.fileSize,
        );
      case FaceMessagePayload p:
        final data = p.faceData;
        if (data == null || data.isEmpty) return null;
        return FaceSendMessagePayload(index: p.faceIndex, data: data);
      case CustomMessagePayload p:
        return CustomSendMessagePayload(
          customData: p.customData,
          description: p.description,
          extensionInfo: p.extensionInfo,
        );
      default:
        return null;
    }
  }
}
