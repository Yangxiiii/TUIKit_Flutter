import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart' show listEquals;

/// 比较 SDK 已发布的稳定群聊窗口，保留消息对象原地修改前的展示状态。
class GroupMessageWindowRepeatFilter {
  /// 仅为最新端的短窗口保存对照，历史分页仍使用完整的更新路径。
  static const _maxMessages = 40;

  /// 保存上次发布时的值，因为 SDK 回执和媒体进度可能原地改写对象。
  List<Object>? _previous;

  /// 只有同一批 SDK 对象且所有受支持的展示字段均未变化才跳过重建。
  bool isRepeat(List<MessageInfo> messages) {
    if (messages.length > _maxMessages) {
      reset();
      return false;
    }
    final next = <Object>[];
    for (final message in messages) {
      final value = _capture(message);
      if (value == null) {
        reset();
        return false;
      }
      next.add(value);
    }
    if (listEquals(_previous, next)) return true;
    _previous = next;
    return false;
  }

  /// 本地消息事件、外部配置和定位可直接改变窗口，后续需重建比较基准。
  void reset() => _previous = null;

  /// 引用、回应、非成功态及未支持的协议仍交给原有刷新流程。
  static Object? _capture(MessageInfo message) {
    if (message.runtimeType != MessageInfo ||
        message.msgID.isEmpty ||
        message.status != MessageStatus.sendSuccess ||
        message.quoteInfo != null ||
        message.reactionList.isNotEmpty ||
        message.extensionList.isNotEmpty ||
        message.atUserList.isNotEmpty) {
      return null;
    }
    final payload = _capturePayload(message.messagePayload);
    if (payload == null) return null;
    final sender = message.from;
    final receipt = message.readReceiptInfo;
    // 原始消息的本机自定义字段可能被 SDK 原地更新。
    // ignore: invalid_use_of_internal_member
    final raw = message.rawMessage;
    // 原对象决定气泡菜单的 SDK 操作目标，同 ID 的新对象必须继续接管本地候选。
    return (
      message,
      message.msgID,
      message.timestamp,
      message.sequence,
      message.to,
      message.isSentBySelf,
      message.conversationType,
      message.messageType,
      (
        sender.userID,
        sender.avatarURL,
        sender.nickname,
        sender.friendRemark,
        sender.nameCard
      ),
      payload,
      message.uploadMediaProgress,
      message.downloadMediaProgress,
      message.isPinned,
      message.needReadReceipt,
      receipt == null
          ? null
          : (receipt.isPeerRead, receipt.readCount, receipt.unreadCount),
      message.isExtensionEnabled,
      (raw, raw?.localCustomData, raw?.localCustomInt, raw?.cloudCustomData),
    );
  }

  /// 仅识别可以由标量准确记录的载荷，媒体下载路径变更也会失效。
  static Object? _capturePayload(MessagePayload? payload) => switch (payload) {
        TextMessagePayload(
          :final text,
          :final translateLanguage,
          translatedText: null
        ) =>
          (text, translateLanguage),
        CustomMessagePayload(
          :final customData,
          :final description,
          :final extensionInfo
        ) =>
          (customData, description, extensionInfo),
        ImageMessagePayload p => (
            p.originalImageWidth,
            p.originalImageHeight,
            p.originalImageSize,
            p.originalImagePath,
            p.originalImageURL,
            p.largeImagePath,
            p.largeImageURL,
            p.thumbImagePath,
            p.thumbImageURL,
          ),
        VideoMessagePayload p => (
            p.videoSnapshotWidth,
            p.videoSnapshotHeight,
            p.videoSnapshotPath,
            p.videoSnapshotURL,
            p.videoType,
            p.videoSize,
            p.videoDuration,
            p.videoPath,
            p.videoURL,
          ),
        AudioMessagePayload p => (
            p.audioSize,
            p.audioDuration,
            p.audioPath,
            p.audioURL,
            p.asrLanguage,
            p.asrText
          ),
        FileMessagePayload p => (p.fileName, p.fileSize, p.filePath, p.fileURL),
        FaceMessagePayload p => (p.faceIndex, p.faceData),
        _ => null,
      };
}
