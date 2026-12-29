import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/chat_media_sender.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/big_file_message.dart';

/// 模拟 SDK 发布消息及异步完成发送，不依赖网络。
class _Input implements MessageInputStore {
  _Input({this.pending, this.publishOtherRequest = false});

  /// 可挂起发送结果，用于观察消息先进入聊天列表的情况。
  final Completer<CompletionHandler>? pending;

  /// 在本次正式消息前发布同会话、同负载的另一条消息。
  final bool publishOtherRequest;
  int calls = 0;
  final payload = CustomMessagePayload(
      customData: const BigFileMessage(
              url: 'https://files.test/a', name: 'a.pdf', size: 1)
          .toCustomData(),
      extensionInfo: 'task');
  @override
  Future<CompletionHandler> sendMessage(
      {required SendMessagePayload payload, SendMessageOption? option}) async {
    calls++;
    notificationCenter.post(
        MessageSendNotifyKey.messageSendBegin,
        MessageSendEventData(
            conversationID: 'c2c_other',
            message:
                MessageInfo(msgID: 'other', messagePayload: this.payload)));
    if (publishOtherRequest) {
      notificationCenter.post(
        MessageSendNotifyKey.messageSendBegin,
        MessageSendEventData(
          conversationID: 'c2c_peer',
          message: MessageInfo(
            msgID: 'other-request',
            messagePayload: this.payload,
          ),
        ),
      );
    }
    notificationCenter.post(
        MessageSendNotifyKey.messageSendBegin,
        MessageSendEventData(
            conversationID: 'c2c_peer',
            message: MessageInfo(
                msgID: 'real',
                messagePayload: this.payload,
                offlinePushInfo: option?.offlinePushInfo)));
    await Future<void>.delayed(Duration.zero);
    return pending?.future ?? CompletionHandler();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('相册只在宿主实际发布文件卡片后提示，无需预先生成文件占位', () async {
    var notices = 0;
    for (final type in [MessageType.video, MessageType.file]) {
      await sendChatMedia(
        message: MessageInfo(messageType: MessageType.video),
        payload: const VideoSendMessagePayload(
          videoFilePath: '/cache/album.mp4',
          videoType: 'mp4',
          duration: 1,
          snapshotPath: '',
        ),
        option: SendMessageOption(),
        conversationID: 'c2c_peer',
        store: _Input(),
        onAlbumFileFallback: () => notices++,
        sender: (request) async {
          expect(request.albumUploadPlaceholder, isNull);
          expect(notices, 0);
          request.showLocalMessage(MessageInfo(messageType: type));
          expect(notices, type == MessageType.file ? 1 : 0);
          return CompletionHandler();
        },
      );
    }
    expect(notices, 1);
  });

  test('占位仅匹配同会话同任务SDK消息，发送结束取消监听，失败行删除发生在发送边界', () async {
    final input = _Input();
    final created = <String>[];
    var deleted = 0;
    final option = SendMessageOption(
        offlinePushInfo: OfflinePushInfo(description: '[图片]'));
    await sendChatMedia(
        message: MessageInfo(),
        payload: CustomSendMessagePayload(
            customData: input.payload.customData, extensionInfo: 'task'),
        option: option,
        conversationID: 'c2c_peer',
        store: input,
        beforeSend: () async {
          deleted++;
        },
        sender: (request) => request.send(request.payload,
            onCreated: (m) => created.add(m.msgID)));
    expect(created, ['real']);
    expect(deleted, 1);
    // 相册图片转为大文件后，通知跟随最终消息类型和文件名。
    expect(option.offlinePushInfo!.description, '[文件]a.pdf');
    notificationCenter.post(
        MessageSendNotifyKey.messageSendBegin,
        MessageSendEventData(
            conversationID: 'c2c_peer',
            message:
                MessageInfo(msgID: 'late', messagePayload: input.payload)));
    await Future<void>.delayed(Duration.zero);
    expect(created, ['real']);
  });

  test('语音进入聊天列表时只回调同一会话同一路径的发送', () async {
    const audioPath = '/cache/auto.m4a';
    final pending = Completer<CompletionHandler>();
    final created = <String>[];
    final sending = sendChatMedia(
      message: MessageInfo(),
      payload:
          const AudioSendMessagePayload(audioFilePath: audioPath, duration: 60),
      option: SendMessageOption(),
      conversationID: 'c2c_peer',
      store: _Input(pending: pending),
      onMessageCreated: (message) => created.add(message.msgID),
    );

    // 其他会话或同会话的其他录音不能触发本次浮层关闭。
    for (final (conversation, path, id) in [
      ('c2c_other', audioPath, 'other'),
      ('c2c_peer', '/cache/other.m4a', 'wrong-path'),
      ('c2c_peer', audioPath, 'queued'),
    ]) {
      notificationCenter.post(
        MessageSendNotifyKey.messageSendBegin,
        MessageSendEventData(
          conversationID: conversation,
          message: MessageInfo(
            msgID: id,
            messagePayload:
                AudioMessagePayload(audioPath: path, audioDuration: 60),
          ),
        ),
      );
    }
    await Future<void>.delayed(Duration.zero);
    expect(created, ['queued']);
    pending.complete(CompletionHandler());
    await sending;
  });

  test('SDK 创建前失败保留排队气泡，重试后由同一请求的正式消息接管', () async {
    final input = _Input(publishOtherRequest: true);
    final option = SendMessageOption(offlinePushInfo: OfflinePushInfo());
    final message = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: input.payload,
    );
    final queued = QueuedMediaMessage(message, option: option);
    var attempts = 0;
    final result = await sendChatMedia(
      message: message,
      payload: CustomSendMessagePayload(
        customData: input.payload.customData,
        extensionInfo: input.payload.extensionInfo,
      ),
      option: option,
      conversationID: 'c2c_peer',
      store: input,
      queuedMediaPlaceholder: queued,
      sender: (request) async {
        if (++attempts == 1) return CompletionHandler()..errorCode = -1;
        return request.send(request.payload);
      },
    );
    expect(result.isSuccess, isFalse);
    expect(queued.status, MessageStatus.sendFail);
    expect(queued.sdkMessageId, isNull);
    await Future.wait([queued.retry(), queued.retry()]);
    expect(queued.sdkMessageId, 'real');
    expect(attempts, 2);
  });
}
