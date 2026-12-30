import 'package:app_core/app_core.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/pending_rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/big_file_message.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/upload_message_order.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';

MessageInfo _upload(String id, int timestamp) => MessageInfo(
      msgID: id,
      isSentBySelf: true,
      messageType: MessageType.file,
      timestamp: timestamp,
      status: MessageStatus.sending,
    );

MessageInfo _sent(String id, String uploadId, int timestamp) => MessageInfo(
      msgID: id,
      isSentBySelf: true,
      messageType: MessageType.custom,
      timestamp: timestamp,
      messagePayload: CustomMessagePayload(
        extensionInfo: uploadId,
        customData: const BigFileMessage(
                url: 'https://files.example/attachment', name: 'file', size: 1)
            .toCustomData(),
      ),
    );

List<String> _ids(Iterable<MessageInfo> messages) =>
    messages.map((message) => message.msgID).toList();

/// 只建立本地占位，乱序回包由各用例按实际刷新顺序插入。
MessageInfo _pendingRich() => PendingRichContentMessage(
      draft:
          const RichContentDraft(blocks: [RichContentDraftTextBlock(1, '正文')]),
      conversationID: 'c2c_peer',
      option: SendMessageOption(),
      guard: ActionGuard(),
      store: MessageInputStore.create(conversationID: 'c2c_peer'),
    ).message
      ..timestamp = 100;

MessageInfo _sentRich(String id, MessageInfo pending, {bool forward = false}) =>
    MessageInfo(
      msgID: id,
      isSentBySelf: true,
      messageType: MessageType.custom,
      status: MessageStatus.sendSuccess,
      timestamp: 104,
      rawMessage: forward
          ? V2TimMessage.fromJson({
              'message_msg_id': id,
              'message_is_forward_message': true,
              'message_risk_type_identified': 0,
            })
          : null,
      messagePayload: CustomMessagePayload(
        extensionInfo: pending.msgID,
        customData:
            const RichContentMessage([RichTextBlock('正文')]).toCustomData(),
      ),
    );

void main() {
  test('富文本上传乱序接管，正式行先到与刷新重试均保留相邻消息位置', () {
    final order = UploadMessageOrder();
    final first = _pendingRich();
    final second = _pendingRich();
    final peer = MessageInfo(msgID: 'peer', timestamp: 100);
    final old = MessageInfo(msgID: 'old', timestamp: 98);
    final sentFirst = _sentRich('first', first);
    final sentSecond = _sentRich('second', second);

    order.apply([second, peer, first, old]);
    first.status = MessageStatus.sendFail;
    expect(order.apply([first, second, peer, old]), [second, peer, first, old]);
    first.status = MessageStatus.sending;
    // SDK 追加正式行时，本机气泡的删除事件还没到。
    expect(order.apply([sentSecond, first, second, peer, old]),
        [sentSecond, peer, first, old]);
    expect(order.apply([sentFirst, sentSecond, first, peer, old]),
        [sentSecond, peer, sentFirst, old]);
    expect(order.displayTimestamp(sentFirst), 100);
    expect(sentFirst.timestamp, 104);

    // SDK 后续更新可能不再带扩展，转发保留了原扩展也只能作为新行。
    final updated = MessageInfo(msgID: sentFirst.msgID, timestamp: 104);
    final forward = _sentRich('forward', first);
    expect(order.apply([forward, updated, sentSecond, peer, old]),
        [forward, sentSecond, peer, updated, old]);
    expect(order.apply([forward, sentSecond, first, peer, old]),
        [forward, sentSecond, peer, old]);
  });

  test('富文本上传首次刷新即重叠时只接管自己的原消息，转发和其他类型不可冒用', () {
    final order = UploadMessageOrder();
    final pending = _pendingRich();
    final sent = _sentRich('real', pending);
    final forwarded = _sentRich('forward', pending, forward: true);
    final incoming = _sentRich('incoming', pending)..isSentBySelf = false;
    final file = _sent('file', pending.msgID, 105);
    expect(order.apply([forwarded, incoming, file, sent, pending]),
        [forwarded, incoming, file, sent]);
    expect(order.displayTimestamp(forwarded), 104);
    expect(order.displayTimestamp(file), 105);
    expect(order.displayTimestamp(sent), 100);
  });

  test('富文本上传群提及代发没有扩展字段时按任务绑定的正式 ID 在原位接管', () async {
    final order = UploadMessageOrder();
    final sent = MessageInfo(
      msgID: 'submitted',
      isSentBySelf: true,
      messageType: MessageType.custom,
      timestamp: 104,
    );
    final task = PendingRichContentMessage(
      draft:
          const RichContentDraft(blocks: [RichContentDraftTextBlock(1, '正文')]),
      conversationID: 'group_team',
      option: SendMessageOption(),
      guard: ActionGuard(),
      store: MessageInputStore.create(conversationID: 'group_team'),
      sendMention: (payload, handOff) async {
        sent.messagePayload =
            CustomMessagePayload(customData: payload.customData);
        handOff(sent);
        return CompletionHandler();
      },
    );
    final local = task.message..timestamp = 100;
    final peer = MessageInfo(msgID: 'peer', timestamp: 102);
    order.apply([peer, local]);
    expect((await task.send(showLocalMessage: false)).isSuccess, isTrue);
    expect(order.apply([sent, peer]), [peer, sent]);
    expect(order.displayTimestamp(sent), 100);
    // 刚重进会话时，正式行和迟到的占位也可能在首次刷新同时出现。
    final reopened = UploadMessageOrder();
    expect(reopened.apply([sent, peer, local]), [sent, peer]);
    expect(reopened.displayTimestamp(sent), 100);
  });

  test('后选文件先完成时，两个气泡均在原位接管并保留中间收到的消息', () {
    final order = UploadMessageOrder();
    final older = MessageInfo(msgID: 'older', timestamp: 99);
    final first = _upload('oa_upload_first', 100);
    final peer = MessageInfo(msgID: 'peer', timestamp: 100);
    final second = _upload('album_second', 100);
    final firstSent = _sent('first', first.msgID, 103);
    final secondSent = _sent('second', second.msgID, 102);

    order.apply([first, older]);
    expect(_ids(order.apply([second, peer, first, older])),
        ['album_second', 'peer', 'oa_upload_first', 'older']);
    expect(_ids(order.apply([secondSent, second, peer, first, older])),
        ['second', 'peer', 'oa_upload_first', 'older']);
    expect(_ids(order.apply([firstSent, secondSent, peer, first, older])),
        ['second', 'peer', 'first', 'older']);
    expect(order.apply([firstSent, secondSent, peer, older]),
        [secondSent, peer, firstSent, older]);
    expect(order.displayTimestamp(firstSent), first.timestamp);
    expect(firstSent.timestamp, 103);

    final forward = _sent('forward', first.msgID, 104);
    expect(_ids(order.apply([forward, firstSent, secondSent, peer, older])),
        ['forward', 'second', 'peer', 'first', 'older']);

    final revoked = MessageInfo(
        msgID: firstSent.msgID, timestamp: 103, status: MessageStatus.revoked);
    expect(order.apply([forward, revoked, secondSent, peer, older]),
        [forward, secondSent, peer, revoked, older]);
    expect(order.apply([forward, secondSent, peer, first, older]),
        [forward, secondSent, peer, older]);
  });

  test('相册占位更新或失败重试保持原位，加载旧历史仍按时间插入', () {
    final order = UploadMessageOrder();
    final first = _upload('album_first', 100);
    final second = _upload('oa_upload_second', 100);
    final history = MessageInfo(msgID: 'history', timestamp: 99);
    order.apply([first]);
    order.apply([second, first]);
    final updated = _upload(first.msgID, 100)..status = MessageStatus.sendFail;

    expect(order.apply([updated, second, history]), [second, updated, history]);
    expect(order.apply([second, history]), [second, history]);
  });
}
