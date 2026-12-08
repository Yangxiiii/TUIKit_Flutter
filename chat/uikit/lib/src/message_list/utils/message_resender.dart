import 'package:atomic_x_core/atomicxcore.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import '../../message_input/chat_media_sender.dart';
import '../../message_input/pending_rich_content_message.dart';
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
    // 转发文件和 COS 已登记文件都有真实 SDK 消息，复用原消息及远端引用。
    // ignore: invalid_use_of_internal_member
    final rawMessage = message.rawMessage;
    if (rawMessage != null &&
        (_isBigFile(message.messagePayload) ||
            rawMessage.isForwardMessage == true &&
                message.messagePayload is FileMessagePayload)) {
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
          final result = await MessageActionStore.create(message).delete();
          if (!result.isSuccess) throw StateError('重发前删除失败消息失败');
        });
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
