import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/group_message_window_repeat_filter.dart';

void main() {
  test('等价的 SDK 回调跳过布局，原地编辑、回执和撤回继续刷新', () {
    final filter = GroupMessageWindowRepeatFilter();
    final payload = TextMessagePayload(text: '原文');
    final message = MessageInfo(
      msgID: 'one',
      status: MessageStatus.sendSuccess,
      messageType: MessageType.text,
      messagePayload: payload,
    );
    expect(filter.isRepeat([message]), isFalse);
    message.extensionList = [];
    expect(filter.isRepeat([message]), isTrue);

    payload.text = '修改后的内容';
    expect(filter.isRepeat([message]), isFalse);
    message.readReceiptInfo = MessageReceipt(readCount: 1);
    expect(filter.isRepeat([message]), isFalse);
    message.readReceiptInfo!.readCount = 2;
    expect(filter.isRepeat([message]), isFalse);
    expect(filter.isRepeat([message]), isTrue);
    message.status = MessageStatus.revoked;
    expect(filter.isRepeat([message]), isFalse);
  });
}
