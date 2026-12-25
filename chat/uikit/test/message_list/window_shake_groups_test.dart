import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/local_message_window.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/window_shake_groups.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/window_shake_counter.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

/// 构造同一单聊双方的已投递消息，秒数与序号彼此独立。
MessageInfo _shake(int second, {bool reverse = false, String? target = '002'}) {
  final sender = reverse ? '002' : '001';
  return MessageInfo(
    msgID: 'shake-$second',
    from: MessageSenderInfo(userID: sender),
    to: '002',
    isSentBySelf: !reverse,
    timestamp: 1800000000 + second,
    sequence: second * 100,
    status: MessageStatus.sendSuccess,
    conversationType: ConversationType.c2c,
    messageType: MessageType.custom,
    messagePayload: CustomMessagePayload(
        customData: jsonEncode({
      'businessID': 'oa_window_shake',
      'version': 1,
      'payload': {
        'senderId': sender,
        'targetId': reverse ? '001' : target,
        'senderName': '张三',
        'targetName': '李四',
      }
    })),
  );
}

/// 测试输入按时间正序书写，转为聊天窗口使用的倒序索引。
WindowShakeGroups _groups(List<MessageInfo> rows,
        {int divider = -1, String? pending}) =>
    WindowShakeGroups.build(rows.reversed.toList(),
        unreadDivider: divider,
        hasHistoryGap: (older, newer) =>
            (older == pending) != (newer == pending));

void main() {
  test('本机首屏的三组抖一抖在 SDK 分批接管时保持计数、原始索引和未读分界', () {
    // 同秒多次抖动使用独立消息身份，第二组跨越两个在线分页边界。
    final local = List.generate(
        59, (i) => _shake(0, reverse: i >= 19 && i < 43)..msgID = 'id-$i');
    final window = LocalMessageWindow()..seed(local, isDirectEntry: true);
    expect(ChatMessageVisibility.directEntryRowCount(local), 3);
    for (final size in [0, 20, 40, 59]) {
      final rows = window.merge(local.take(size));
      final groups = WindowShakeGroups.build(rows,
          unreadDivider: -1, hasHistoryGap: window.hasHistoryGap);
      expect(rows, hasLength(59));
      expect(groups.hiddenCount, 56);
      expect(groups.counter(58)?.count, 16);
      expect(groups.counter(42)?.count, 24);
      expect(groups.counter(18)?.count, 19);
      expect(groups.anchor(19), 42);
      final divided = WindowShakeGroups.build(rows,
          unreadDivider: 19, hasHistoryGap: window.hasHistoryGap);
      expect(divided.counter(42)?.count, 23);
      expect(divided.anchor(19), 19);
    }
  });

  test('未衔接的历史仍分组，重叠后允许组尾接新消息，重新定位清除衔接依据', () {
    final window = LocalMessageWindow()
      ..seed([_shake(1), _shake(0)], isDirectEntry: true);
    int hidden(List<MessageInfo> sdk) =>
        WindowShakeGroups.build(window.merge(sdk),
                unreadDivider: -1, hasHistoryGap: window.hasHistoryGap)
            .hiddenCount;
    expect(hidden([_shake(2)]), 1);
    expect(hidden([_shake(2), _shake(1)]), 2);
    window.clear();
    window.seed([_shake(0)]);
    expect(hidden([_shake(1)]), 0);
  });

  test('首屏估算跳过未投递的抖动，正文和十秒边界仍断组', () {
    expect(
        ChatMessageVisibility.directEntryRowCount([
          _shake(10),
          _shake(9),
          _shake(4, reverse: true)..status = MessageStatus.sendFail,
          _shake(0),
          MessageInfo(messageType: MessageType.text),
          _shake(0),
        ]),
        4);
  });

  test('从首条起算十秒，单条不显示次数，身份缺失兼容旧记录', () {
    final rows = [_shake(0, target: null), _shake(5), _shake(9), _shake(10)];
    final groups = _groups(rows);
    expect(groups.counter(3), (count: 3, latestId: 'shake-9'));
    expect(groups.anchor(1), 3);
    expect(groups.anchor(2), 3);
    expect(groups.counter(0), isNull);
    expect(groups.anchor(0), 0);
    final separate = _groups([_shake(0), _shake(9), _shake(18)]);
    expect(separate.counter(2)?.count, 2);
    expect(separate.anchor(0), 0);
  });

  test('正文、反向、不同当事人、跨日、乱序及无时间都隔开分组', () {
    final midnight = DateTime(2026, 12, 25).millisecondsSinceEpoch ~/ 1000;
    for (final middle in [
      MessageInfo(messageType: MessageType.text),
      _shake(1, reverse: true),
      _shake(1, target: '003'),
      _shake(1)..to = '003',
      _shake(1)..timestamp = null,
    ]) {
      final groups = _groups([_shake(0), middle, _shake(2)]);
      expect(groups.counter(2), isNull);
      expect(groups.anchor(0), 0);
    }
    expect(_groups([_shake(0), _shake(-1)]).anchor(0), 0);
    expect(
        _groups([
          _shake(0)..timestamp = midnight - 1,
          _shake(1)..timestamp = midnight
        ]).anchor(0),
        0);
  });

  test('未读、缺口隔开，补齐及前插后按新首条重新计算', () {
    final rows = [_shake(5), _shake(9), _shake(11)];
    expect(_groups(rows, divider: 1).counter(1)?.count, 2);
    expect(_groups(rows, pending: 'shake-5').anchor(0), 1);
    expect(_groups(rows).counter(2)?.count, 3);
    final earlier = _groups([_shake(0), ...rows]);
    expect(earlier.counter(3)?.count, 3);
    expect(earlier.anchor(0), 0);
  });

  test('非单聊、错误元素、非法协议和缺少姓名不识别为抖一抖', () {
    for (final invalid in [
      _shake(1)..conversationType = ConversationType.group,
      _shake(1)..messageType = MessageType.text,
      for (final raw in [
        '{',
        '{"businessID":"oa_window_shake","version":1,"payload":{}}',
        '{"businessID":"other","version":1,"payload":{"senderName":"张三","targetName":"李四"}}'
      ])
        _shake(1)..messagePayload = CustomMessagePayload(customData: raw),
    ]) {
      expect(ConversationNotice.fromMessage(invalid), isNull);
    }
    expect(ConversationNotice.fromMessage(_shake(2))?.isWindowShake, isTrue);
  });

  testWidgets('减少动态效果时次数静止，历史重算不播放动画', (tester) async {
    for (final reduced in [true, false]) {
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: WindowShakeCounter(
          counter: (count: 2, latestId: 'last'),
          animate: reduced,
          child: Builder(
              builder: (context) => WindowShakeCounter.suffix(context)!),
        ),
      )));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text(' x2'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);
    }
  });
}
