import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/mention/mention_info.dart';
import 'package:tencent_chat_uikit/src/message_input/mention/mention_text_editing_controller.dart';
import 'package:tencent_chat_uikit/src/message_input/mention/message_mentions.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';

void main() {
  test('位置按 UTF-16 计算，重复身份按首次出现生成提醒', () {
    final items = MessageMentions.encode(
      '😀 @同名 @同名 @同名',
      [
        MentionInfo(userID: 'first', displayName: '同名', startIndex: 3),
        MentionInfo(userID: 'second', displayName: '同名', startIndex: 7),
        MentionInfo(userID: 'first', displayName: '同名', startIndex: 11),
      ],
      0,
    );
    expect(items.map((item) => item['start']), [3, 7, 11]);
    expect(items.map((item) => item['length']), [3, 3, 3]);
    expect(MessageMentions.targets(items), ['first', 'second']);
  });

  test('标题与格式标记计入位置，草稿刷新保留成员标识', () {
    final draft = RichContentDraft(
      title: '题',
      blocks: [
        RichContentDraftTextBlock(1, '😀 **@成员**', mentions: [
          MentionInfo(userID: '42', displayName: '成员', startIndex: 5),
        ]),
      ],
    );
    final restored =
        RichContentDraft.tryParsePersisted(draft.toPersistedString())!;
    expect(restored.nativeMentionText, isNull);
    expect(restored.messageMentions.single['start'], 12);
    expect(restored.messageMentions.single['userID'], '42');
    expect(restored.hasSameContentAs(draft), isTrue);
  });

  test('移除正文外围空白行后仍能从富文本消息块恢复提及', () {
    final draft = RichContentDraft(title: '  题  ', blocks: [
      RichContentDraftTextBlock(1, ' \n  **@成员**  \n　  ', mentions: [
        MentionInfo(userID: '42', displayName: '成员', startIndex: 6),
      ]),
    ]);
    final outgoing = draft.withoutOuterBlankLinesForSend();
    final message = outgoing.toMessage()!;
    final block = message.blocks.whereType<RichTextBlock>().single;
    final resolved = MessageMentions.decodeItems(
      outgoing.messageMentions,
      block.text,
      0,
    ).single;
    expect(resolved.startIndex, block.text.indexOf('@成员'));
    expect(resolved.userID, '42');
    expect(block.leadingTitle!.body, '  **@成员**  ');
    expect(RichContentDraft.fromMessage(message).title, draft.title);
  });

  test('覆盖选中的同名提及撤销身份，其余成员仍可提醒', () {
    final controller = MentionTextEditingController();
    addTearDown(controller.dispose);
    controller.insertMentions(const TextSelection.collapsed(offset: 0), [
      MentionInfo(userID: 'first', displayName: '同名', startIndex: 0),
      MentionInfo(userID: 'second', displayName: '同名', startIndex: 0),
    ]);
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 4);
    controller.value = const TextEditingValue(
      text: '你好！ @同名 ',
      selection: TextSelection.collapsed(offset: 4),
    );
    expect(controller.mentionList.single.userID, 'second');
    expect(controller.mentionList.single.startIndex, 4);
  });

  test('插入提及按英文标点登记范围，保留原正文标点', () {
    final controller = MentionTextEditingController()..text = '原文（保留）…… ';
    addTearDown(controller.dispose);
    controller.insertMentions(
      TextSelection.collapsed(offset: controller.text.length),
      [
        MentionInfo(userID: 'first', displayName: '李四（四哥）……', startIndex: 0),
        MentionInfo(userID: 'second', displayName: '张三', startIndex: 0),
      ],
    );
    expect(controller.text, '原文（保留）…… @李四(四哥)... @张三 ');
    final items =
        MessageMentions.encode(controller.text, controller.mentionList, 0);
    expect(MessageMentions.targets(items), ['first', 'second']);
    expect(items.last['start'], controller.text.indexOf('@张三'));
  });

  test('非法范围和重叠定位回退为普通文本', () {
    const text = '@同名';
    final item = {
      'kind': 'user',
      'userID': '42',
      'displayName': '同名',
      'blockIndex': 0,
      'start': 0,
      'length': 3,
    };
    expect(
        MessageMentions.decodeItems([
          item,
          {...item, 'userID': '43'}
        ], text, 0),
        isEmpty);
    expect(
        MessageMentions.decodeItems([
          {...item, 'start': -1}
        ], text, 0),
        isEmpty);
    expect(
        MessageMentions.decodeItems([
          {...item, 'userID': 42}
        ], text, 0),
        isEmpty);
  });
}
