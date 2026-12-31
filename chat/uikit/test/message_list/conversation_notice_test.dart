import 'dart:convert';

import 'package:app_ui/app_ui.dart'
    show
        AppColorBuildContext,
        AppDarkColorScheme,
        AppNormalColorScheme,
        AppThemeFactory,
        AppUserAvatarScope;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_selection_policy.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';

const _operator = {'userId': 'u001', 'nameSnapshot': '张三'};
const _member = {'userId': 'u002', 'nameSnapshot': '李四'};
const _time = '2026-11-13T18:00:00+08:00';

String _encode(
  String type,
  Map<String, Object> data, {
  String eventId = 'notice-001',
  int version = 1,
  String time = _time,
}) =>
    jsonEncode({
      'businessID': 'oa_system_notice',
      'version': version,
      'eventId': eventId,
      'type': type,
      'occurredAt': time,
      'data': data,
    });

MessageInfo _custom(String id, String data, {MessageSenderInfo? from}) =>
    MessageInfo(
      msgID: id,
      from: from,
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(customData: data),
    );

/// 直接点系统行内指定文字，确保离线手势拦截和姓名实际命中范围都参与测试。
Future<void> _tapShakePart(WidgetTester tester, int offset) async {
  final paragraph = tester.renderObject<RenderParagraph>(find.descendant(
    of: find.byType(ConversationPeopleNotice),
    matching: find.byType(RichText),
  ));
  final box = paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 1),
      )
      .first;
  await tester.tapAt(paragraph.localToGlobal(box.toRect().center));
}

void main() {
  const multipartPreviews = {
    'group.created': '创建群聊',
    'group.members_invited': '邀请成员入群',
    'group.members_removed': '移出群成员',
    'group.add_manager': '添加群管理员',
    'group.remove_manager': '移除群管理员',
  };
  for (final type in multipartPreviews.keys) {
    test('$type 首片即显示，乱序补片在原行按片序更新', () {
      final field = type == 'group.created' ? 'initialMembers' : 'members';
      MessageInfo part(int index, String name) {
        final data = jsonDecode(_encode(type, {
          if (type != 'group.members_invited') 'operator': _operator,
          if (type == 'group.created')
            'group': {'groupId': 'group', 'nameSnapshot': '测试群'},
          field: [
            {'userId': 'member-$index', 'nameSnapshot': name},
          ],
        })) as Map<String, dynamic>;
        final message = _custom(
            'part-$index',
            jsonEncode({
              ...data,
              'partIndex': index,
              'partCount': 3,
              'totalMemberCount': 3,
            }));
        return message
          ..to = 'group'
          ..conversationType = ConversationType.group;
      }

      final first = part(1, '甲');
      final second = part(2, '乙');
      final third = part(3, '丙');
      expect(ConversationNotice.fromMessage(third)!.multipartPreview,
          multipartPreviews[type]);
      final retry = part(2, '重复')..msgID = 'retry';
      final firstRows = ConversationNotice.visibleMessages([first]);
      expect(firstRows, hasLength(1));
      expect(firstRows.single.msgID, first.msgID);
      final firstText =
          ConversationNotice.fromMessage(firstRows.single)!.textFor('viewer');
      expect(firstText, contains('甲'));
      expect(firstText, isNot(contains('乙')));
      final initial = ConversationNotice.visibleMessages([third, first]);
      expect(initial.single.msgID, first.msgID);
      expect(ConversationNotice.fromMessage(initial.single)!.textFor('viewer'),
          contains('甲、丙'));
      final rows =
          ConversationNotice.visibleMessages([retry, second, ...initial]);
      expect(rows, hasLength(1));
      expect(rows.single.msgID, first.msgID);
      final notice = ConversationNotice.fromMessage(rows.single)!;
      expect(notice.textFor('viewer'), contains('甲、乙、丙'));
      expect(notice.textFor('viewer'), isNot(contains('重复')));
      expect(ConversationNotice.fromMessage(third)!.textFor('viewer'),
          isNot(contains('甲')));
    });
  }

  testWidgets('群系统提示解析双方身份，缺少用户标识的旧通知保留快照', (tester) async {
    MessageInfo notice(String id, String data) => MessageInfo(
          msgID: id,
          to: 'group',
          conversationType: ConversationType.group,
          messageType: MessageType.custom,
          status: MessageStatus.sendSuccess,
          messagePayload: CustomMessagePayload(customData: data),
        );
    final cases = [
      (
        notice(
            'creation',
            _encode('group.created', {
              'operator': _operator,
              'group': {'groupId': 'group', 'nameSnapshot': '群名'},
              'initialMembers': [_member],
            })),
        '管理员昵称 发起群聊，并邀请 无昵称 加入此群',
      ),
      (
        notice(
            'join',
            _encode('group.members_joined', {
              'members': [_operator, _member],
            })),
        '管理员昵称、无昵称 加入了群组',
      ),
      (
        notice(
            'pin',
            _encode('message.pinned', {
              'operator': _operator,
              'messageId': 'pinned',
            })),
        '管理员昵称 置顶了内容',
      ),
      (
        MessageInfo(
          msgID: 'recalled',
          to: 'group',
          conversationType: ConversationType.group,
          messageType: MessageType.text,
          status: MessageStatus.revoked,
          from: MessageSenderInfo(userID: 'u002', nickname: '旧作者姓名'),
          revokerInfo: UserProfile(userID: 'u001', nickname: '旧撤回人姓名'),
        ),
        '管理员昵称 撤回了一条消息',
      ),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatGroupNoticeNameScope(
          groupId: 'group',
          resolveName: (_, userId,
                  {realName, nickname, groupNickname, fallback}) =>
              userId == 'u001' ? '管理员昵称' : '无昵称',
          child: Column(children: [
            for (final (message, _) in cases)
              MessageItem(
                message: message,
                conversationID: 'group_group',
                maxWidth: 360,
                config: const ChatMessageListConfig(),
                messageListStore: null,
                isHighlighted: false,
              ),
          ]),
        ),
      ),
    ));

    for (final (_, text) in cases) {
      expect(find.text(text, findRichText: true), findsOneWidget);
    }
  });

  testWidgets('旧抖一抖正文和摘要更新已知姓名，缺一侧账号保留快照', (tester) async {
    final tapped = <String>[];
    final message = _custom(
        'legacy',
        jsonEncode({
          'businessID': 'oa_window_shake',
          'version': 1,
          'payload': {
            'senderId': '001',
            'senderName': '旧名',
            'targetName': '李四',
            'description': '旧名 抖了 李四 一下',
          },
        }))
      ..conversationType = ConversationType.c2c;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AppUserAvatarScope(
      accountId: 'me',
      requestUsers: null,
      profiles: const {
        (userId: '001', groupId: null): (
          realName: '张三',
          nickname: null,
          avatarUrl: null,
          sort: null,
          signature: null
        ),
      },
      child: Column(children: [
        MessageItem(
            message: message,
            conversationID: 'c2c_001',
            maxWidth: 360,
            config: ChatMessageListConfig(
                onDirectSenderAvatarTap: (_, id) => tapped.add(id)),
            messageListStore: null,
            isHighlighted: false),
        ConversationItem(
            conversation: ConversationInfo(
                conversationID: 'c2c_001',
                type: ConversationType.c2c,
                lastMessage: message),
            contentBuilder: (_, subtitle) => subtitle,
            config: const ChatConversationActionConfig()),
      ]),
    ))));
    expect(find.text('张三 抖了抖 李四', findRichText: true), findsNWidgets(2));
    final line = tester.widget<ConversationPeopleNotice>(
        find.byType(ConversationPeopleNotice));
    expect(line.parts.map((part) => part.userId), ['001', null, null]);
    await _tapShakePart(tester, 0);
    await _tapShakePart(tester, 7);
    expect(tapped, ['001']);
    message.conversationType = ConversationType.group;
    expect(ConversationNotice.fromMessage(message), isNull);
  });

  testWidgets('桌面抖一抖按双方原始账号打开名片，动作和会话摘要保持纯文本', (tester) async {
    const text = '张三 抖了抖 李四';
    final tapped = <String>[];
    final message = _custom(
      'window-shake',
      jsonEncode({
        'businessID': 'oa_window_shake',
        'version': 1,
        'payload': {
          'senderId': 'u001',
          'senderName': '张三',
          'targetId': 200,
          'targetName': '李四',
          'description': '旧客户端描述',
        },
      }),
      from: MessageSenderInfo(userID: 'u001', nickname: '张三'),
    )..conversationType = ConversationType.c2c;
    await tester.pumpWidget(AppUserAvatarScope(
        accountId: '200',
        requestUsers: null,
        child: MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                MessageItem(
                  message: message,
                  conversationID: 'c2c_u001',
                  maxWidth: 360,
                  config: ChatMessageListConfig(
                      onDirectSenderAvatarTap: (_, id) => tapped.add(id)),
                  messageListStore: _NoticeListStore(),
                  isHighlighted: false,
                ),
                ConversationItem(
                  conversation: ConversationInfo(
                    conversationID: 'c2c_u001',
                    type: ConversationType.c2c,
                    lastMessage: message,
                  ),
                  contentBuilder: (_, subtitle) => subtitle,
                  config: const ChatConversationActionConfig(),
                ),
              ],
            ),
          ),
        )));

    final row = find.byType(MessageItem);
    final systemText = find.descendant(
      of: find.byType(ConversationPeopleNotice),
      matching: find.byWidgetPredicate(
        (widget) => widget is Text && widget.textSpan?.toPlainText() == text,
      ),
    );
    final paragraph = tester.widget<Text>(systemText);
    final colors = tester.element(systemText).appColors;
    final spans = (paragraph.textSpan! as TextSpan).children!.cast<TextSpan>();
    expect(find.byType(SystemMessageWidget), findsNothing);
    expect(paragraph.textAlign, TextAlign.center);
    expect(tester.getCenter(systemText).dx, tester.getCenter(row).dx);
    expect(paragraph.style!.color, colors.textSecondary);
    expect(paragraph.style!.height, 16 / 12);
    expect(spans.map((span) => span.text), ['张三', ' 抖了抖 ', '李四']);
    expect(spans[1].style, isNull);
    expect(spans[1].recognizer, isNull);
    for (final (index, id) in [(0, 'u001'), (2, '200')]) {
      expect(spans[index].style?.color, colors.chatMention);
      final identifier = 'tim.windowShake.window-shake.$id';
      expect(spans[index].semanticsIdentifier, identifier);
      final node = tester
          .getSemantics(systemText)
          .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
          .singleWhere((node) => node.identifier == identifier);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    }
    await _tapShakePart(tester, 0);
    await _tapShakePart(tester, 3);
    await _tapShakePart(tester, 7);
    expect(tapped, ['u001', '200']);
    expect(
      find.descendant(
        of: find.byType(ConversationItem),
        matching: find.text(text),
      ),
      findsOneWidget,
    );
  });

  testWidgets('抖一抖不允许跳往会话外账号，预览和转发详情无名片入口', (tester) async {
    final message = _custom(
        'restricted',
        jsonEncode({
          'businessID': 'oa_window_shake',
          'version': 1,
          'payload': {
            'senderId': 'peer',
            'senderName': '张三',
            'targetId': 'other',
            'targetName': '李四',
          },
        }))
      ..conversationType = ConversationType.c2c;
    for (final mode in ['chat', 'preview', 'merged', 'disabled']) {
      await tester.pumpWidget(AppUserAvatarScope(
        accountId: 'me',
        requestUsers: null,
        child: MaterialApp(
            home: Scaffold(
                body: MessageItem(
          message: message,
          conversationID: 'c2c_peer',
          maxWidth: 360,
          config: ChatMessageListConfig(
            previewOnly: mode == 'preview',
            onDirectSenderAvatarTap:
                mode == 'disabled' ? null : (_, __) => fail('不应跳转'),
          ),
          messageListStore: null,
          isInMergedDetailView: mode == 'merged',
          isHighlighted: false,
        ))),
      ));
      final line = tester.widget<ConversationPeopleNotice>(
          find.byType(ConversationPeopleNotice));
      expect(line.parts.map((part) => part.userId),
          [mode == 'chat' ? 'peer' : null, null, null]);
      await _tapShakePart(tester, 7);
    }
  });

  testWidgets('系统管理员转让仅保留新群主名片，同名普通账号仍显示操作人', (tester) async {
    final tapped = <String>[];
    Future<void> showTransfer(String actorId, {bool mixed = false}) async {
      final message = MessageInfo(
        msgID: 'transfer',
        messageType: MessageType.tips,
        status: MessageStatus.sendSuccess,
        conversationType: ConversationType.group,
        to: 'group',
        messagePayload: TipsMessagePayload(groupTips: [
          ChangeGroupOwner(
            opUser: GroupMember(userID: actorId, nickname: '管理员'),
            groupOwner: 'u002',
          ),
          if (mixed)
            ChangeGroupName(
              opUser: GroupMember(userID: 'u003', nickname: '张三'),
              groupName: '产品群',
            ),
        ]),
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatGroupNoticeNameScope(
            groupId: 'group',
            resolveName: (_, id,
                    {realName, nickname, groupNickname, fallback}) =>
                id == 'u002' ? '杨喜' : nickname ?? fallback ?? '',
            child: SystemMessageWidget(
              message: message,
              onOperatorTap: (_, id) => tapped.add(id),
            ),
          ),
        ),
      ));
    }

    // 无原始成员快照的历史消息仍按当前群署名策略展示。
    await showTransfer('administrator');
    final notice = find.text('群主已转让给 杨喜', findRichText: true);
    final nodes = tester
        .getSemantics(notice)
        .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder);
    expect(
      nodes
          .where((n) => n.getSemanticsData().hasAction(SemanticsAction.tap))
          .map((n) => n.identifier),
      ['tim.groupOwnerTransfer.transfer.u002'],
    );
    final paragraph = tester.renderObject<RenderParagraph>(notice);
    final start = paragraph.text.toPlainText().indexOf('杨喜');
    final box = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: start + 2),
        )
        .first;
    await tester.tapAt(paragraph.localToGlobal(box.toRect().center));
    expect(tapped, ['u002']);

    await showTransfer('administrator', mixed: true);
    expect(find.text('群主已转让给 杨喜,张三 将群名称修改为 “产品群”', findRichText: true),
        findsOneWidget);
    await showTransfer('ordinary');
    expect(find.text('管理员 将群主转让给 杨喜', findRichText: true), findsOneWidget);
  });

  testWidgets('腾讯群主转让提示使用成员快照，两个姓名分别打开名片', (tester) async {
    final message = MessageInfo(
      msgID: 'transfer',
      messageType: MessageType.tips,
      status: MessageStatus.sendSuccess,
      conversationType: ConversationType.group,
      to: 'group',
      rawMessage: V2TimMessage.fromJson({
        'message_risk_type_identified': 0,
        'message_elem_array': [
          {
            'elem_type': 5,
            'group_tips_elem_group_id': 'group',
            'group_tips_elem_tip_type': 6,
            'group_tips_elem_changed_group_memberinfo_array': [
              {
                'group_member_info_identifier': 'u002',
                'group_member_info_nick_name': '李四',
              },
            ],
          },
        ],
      }),
      messagePayload: TipsMessagePayload(groupTips: [
        ChangeGroupOwner(
          opUser: GroupMember(userID: 'u001', nickname: '张三'),
          groupOwner: 'u002',
        ),
      ]),
    );
    final tapped = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SystemMessageWidget(
          message: message,
          onOperatorTap: (_, id) => tapped.add(id),
        ),
      ),
    ));

    final notification = find.text('张三 将群主转让给 李四', findRichText: true);
    final paragraph = tester.renderObject<RenderParagraph>(notification);
    final semantics = tester
        .getSemantics(notification)
        .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder);
    expect(find.byType(ConversationPeopleNotice), findsOneWidget);
    expect(paragraph.textAlign, TextAlign.center);
    for (final (name, id) in [('张三', 'u001'), ('李四', 'u002')]) {
      final node = semantics.singleWhere(
        (node) => node.identifier == 'tim.groupOwnerTransfer.transfer.$id',
      );
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      final offset = paragraph.text.toPlainText().indexOf(name);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + name.length),
      );
      await tester.tapAt(paragraph.localToGlobal(boxes.first.toRect().center));
    }
    expect(tapped, ['u001', 'u002']);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatGroupNoticeNameScope(
          groupId: 'group',
          resolveName: (_, id, {realName, nickname, groupNickname, fallback}) =>
              id == 'u001' ? '原群主昵称' : '新群主昵称',
          child: SystemMessageWidget(message: message),
        ),
      ),
    ));
    expect(
      find.text('原群主昵称 将群主转让给 新群主昵称', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('手机号查看提示的两个同名用户打开各自的名片', (tester) async {
    const name = '杨洋阳(一只羊)';
    const text = '$name 查看了 $name 的手机号';
    const operatorId = 7050000000000000019;
    final message = _custom(
      'phone-view',
      jsonEncode({
        'businessID': 'oa_view_phone',
        'version': 1,
        'payload': {
          'operatorUserId': operatorId,
          'operatorName': name,
          'targetUserId': 'recipient',
          'targetName': name,
          'phone': '额外字段不会进入提示',
        },
      }),
      from: MessageSenderInfo(userID: 'system'),
    )
      ..status = MessageStatus.sendSuccess
      ..conversationType = ConversationType.c2c
      ..timestamp = 1700000000
      ..to = 'system';
    final tapped = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageItem(
          message: message,
          conversationID: 'c2c_system',
          maxWidth: 360,
          config: ChatMessageListConfig(
            onPhoneViewPersonTap: (_, id) => tapped.add(id),
          ),
          messageListStore: _NoticeListStore(),
          isHighlighted: false,
        ),
      ),
    ));

    final notification = find.byWidgetPredicate(
      (widget) => widget is RichText && widget.text.toPlainText() == text,
    );
    expect(tester.widget<RichText>(notification).textAlign, TextAlign.center);
    final paragraph = tester.renderObject<RenderParagraph>(notification);
    final semantics = tester
        .getSemantics(notification)
        .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder);
    // 整数长 ID 和字符串 ID 都必须按载荷原值跳转，同名也不能跳错。
    for (final (offset, id) in [
      (0, '7050000000000000019'),
      (text.lastIndexOf(name), 'recipient')
    ]) {
      final node = semantics.singleWhere(
        (node) => node.identifier == 'tim.phoneView.phone-view.$id',
      );
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + name.length),
      );
      await tester.tapAt(paragraph.localToGlobal(boxes.first.toRect().center));
    }
    expect(tapped, ['7050000000000000019', 'recipient']);
    expect(
        MessageUtil.getMessageAbstract(message, tester.element(notification)),
        text);
    expect(ConversationNotice.fromMessage(message)?.occurredAt,
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true));
    expect(canSelectChatMessage(message), isFalse);
  });

  test('手机号查看协议仅接受完整姓名，按 SDK ID 区分重复查看', () {
    const names = {'operatorName': '查看人', 'targetName': '被查看人'};
    String raw(Object? payload, {int version = 1}) => jsonEncode({
          'businessID': 'oa_view_phone',
          'version': version,
          'payload': payload,
        });

    for (final invalid in [
      raw(names, version: 2),
      raw({'operatorName': '查看人'}),
      raw({'operatorName': '查看人', 'targetName': ' '}),
      raw({'operatorName': 1, 'targetName': '被查看人'}),
      raw([names]),
    ]) {
      expect(ConversationNotice.tryParse(invalid), isNull);
    }
    final first = _custom('first-view', raw(names));
    final second = _custom('second-view', raw(names));
    expect(
        ConversationNotice.visibleMessages([second, first]), [second, first]);
    expect(ConversationNotice.visibleMessages([first, first]), [first]);
    final notice = ConversationNotice.fromMessage(first)!;
    expect(notice.textFor('recipient'), '查看人 查看了 被查看人 的手机号');
    expect(
        notice.phoneViewParts().every((part) => part.userId == null), isTrue);
    final invalidIds = ConversationNotice.tryParse(raw({
      ...names,
      'operatorUserId': 100023.5,
      'targetUserId': ' ',
    }))!;
    expect(invalidIds.phoneViewParts(), notice.phoneViewParts());
    final nullableIds = ConversationNotice.tryParse(raw({
      ...names,
      'operatorUserId': null,
      'targetUserId': null,
    }))!;
    expect(nullableIds.phoneViewParts(), notice.phoneViewParts());
  });

  testWidgets('旧建群通知从历史和摘要过滤，直接构建也不占位', (tester) async {
    final legacy = _custom(
      'legacy-create',
      '{"businessID":"group_create","opUser":"张三","cmd":0}',
    );
    final message = MessageInfo(
      msgID: 'ordinary',
      messageType: MessageType.text,
      messagePayload: TextMessagePayload(text: '普通消息'),
    );
    expect(ConversationNotice.visibleMessages([legacy, message]), [message]);
    expect(ConversationNotice.hidesMessage(legacy), isTrue);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: MessageItem(
            message: legacy,
            conversationID: 'group_test',
            isGroup: true,
            maxWidth: 360,
            config: const ChatMessageListConfig(),
            messageListStore: _NoticeListStore(),
            isHighlighted: false,
          ),
        ),
      ),
    ));
    expect(find.textContaining('创建群组'), findsNothing);
    expect(tester.getSize(find.byType(MessageItem)).height, 0);
    expect(
        MessageUtil.getMessageAbstract(
          legacy,
          tester.element(find.byType(MessageItem)),
        ),
        isEmpty);
  });

  testWidgets('收到的邀请、移出与退群通知都交给成员通知构建器', (tester) async {
    final invite = _custom(
      'invite',
      _encode(
          'group.members_invited',
          {
            'operator': _operator,
            'members': [_member, _member],
          },
          eventId: 'invite'),
    );
    final removal = _custom(
      'removal',
      _encode(
          'group.members_removed',
          {
            'operator': _operator,
            'members': [_member],
          },
          eventId: 'removal'),
    );
    final departure = _custom(
      'departure',
      _encode('group.member_left', {'member': _member}, eventId: 'departure'),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          for (final message in [invite, removal, departure])
            MessageItem(
              message: message,
              conversationID: 'group_test',
              isGroup: true,
              maxWidth: 360,
              config: ChatMessageListConfig(
                groupMemberNoticeBuilder: (_, notice) => Text(
                  notice.groupMemberParts().map((part) => part.text).join(),
                  key: ValueKey(notice.eventId),
                ),
              ),
              messageListStore: _NoticeListStore(),
              isHighlighted: false,
            ),
        ]),
      ),
    ));
    expect(find.text('张三 邀请 李四 加入了群组'), findsOneWidget);
    expect(find.text('张三 将 李四 移出了群组'), findsOneWidget);
    expect(find.text('李四 退出了群组'), findsOneWidget);
    expect(
      ConversationNotice.fromMessage(invite)!
          .groupMemberParts()
          .map((part) => part.userId)
          .whereType<String>(),
      ['u001', 'u002'],
    );
  });

  final creationOffline = ValueVariant({false, true});
  testWidgets('建群通知居中换行，发起人和每个受邀人按各自 ID 打开名片', (tester) async {
    const longName = '这是一个超过一行的较长姓名(昵称也会显示在同行并且自然跨行显示)';
    const invitee = {'userId': 'u003', 'nameSnapshot': longName};
    final message = _custom(
      'creation',
      _encode('group.created', {
        'operator': _operator,
        'group': {'groupId': 'test', 'nameSnapshot': '测试群'},
        'initialMembers': [_operator, _member, _member, invitee],
      }),
    );
    final tapped = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 240,
            child: MessageItem(
              message: message,
              conversationID: 'group_test',
              isGroup: true,
              maxWidth: 240,
              config: ChatMessageListConfig(
                onGroupInfoOperatorTap: (_, id) => tapped.add(id),
              ),
              messageListStore:
                  creationOffline.currentValue! ? null : _NoticeListStore(),
              isHighlighted: false,
            ),
          ),
        ),
      ),
    ));

    const text = '张三 发起群聊，并邀请 李四、$longName 加入此群';
    final notification = find.byWidgetPredicate(
      (widget) => widget is RichText && widget.text.toPlainText() == text,
    );
    expect(tester.widget<RichText>(notification).textAlign, TextAlign.center);
    final paragraph = tester.renderObject<RenderParagraph>(notification);
    final semanticsNodes = tester
        .getSemantics(notification)
        .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder);
    for (final (name, id) in [
      ('张三', 'u001'),
      ('李四', 'u002'),
      (longName, 'u003'),
    ]) {
      expect(
        semanticsNodes
            .singleWhere(
              (node) => node.identifier == 'tim.groupCreation.notice-001.$id',
            )
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      final offset = text.indexOf(name);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + name.length),
      );
      if (id == 'u003') expect(boxes.length, greaterThan(1));
      // 点最后一段，确保跨行姓名的后半段也能触发名片。
      await tester.tapAt(paragraph.localToGlobal(boxes.last.toRect().center));
    }
    expect(tapped, ['u001', 'u002', 'u003']);
    expect(
      ConversationNotice.fromMessage(message)?.textFor('u001'),
      '张三 发起群聊，并邀请 李四、$longName 加入此群',
    );
  }, variant: creationOffline);

  testWidgets('设置和撤销管理员走自定义成员通知，普通成员仍可见', (tester) async {
    final operator = GroupMember(userID: 'u001', nickname: '张三');
    final member = GroupMember(userID: 'u002', nickname: '李四');
    for (final (type, tip, ending) in [
      (
        'group.add_manager',
        SetGroupAdmin(opUser: operator, setAdminMembers: [member]),
        '添加为群管理员',
      ),
      (
        'group.remove_manager',
        CancelGroupAdmin(opUser: operator, cancelAdminMembers: [member]),
        '从群管理员中移除',
      ),
    ]) {
      final expected = '张三 将 李四 $ending';
      final data = _encode(
          type,
          {
            'operator': _operator,
            'members': [_member, _member],
          },
          eventId: type);
      final message = _custom(type, data);
      final native = MessageInfo(
        msgID: 'native-$type',
        messageType: MessageType.tips,
        messagePayload: TipsMessagePayload(groupTips: [tip]),
      );
      final people = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MessageItem(
            message: message,
            conversationID: 'group_test',
            isGroup: true,
            maxWidth: 360,
            config: ChatMessageListConfig(
              groupMemberNoticeBuilder: (_, notice) {
                final parts = notice.groupMemberParts();
                people.addAll(
                    parts.map((part) => part.userId).whereType<String>());
                return Text(parts.map((part) => part.text).join());
              },
            ),
            messageListStore: _NoticeListStore(),
            isHighlighted: false,
          ),
        ),
      ));
      expect(find.text(expected), findsOneWidget);
      expect(people, ['u001', 'u002']);
      expect(
        MessageUtil.getMessageAbstract(
            message, tester.element(find.text(expected))),
        expected,
      );
      expect(ConversationNotice.fromMessage(message)?.textFor('u002'),
          '张三 将 李四 $ending');
      expect(ConversationNotice.hidesMessage(native), isTrue);
      expect(
        ConversationNotice.visibleMessages([
          _custom('retry-$type', data),
          native,
          message,
        ]),
        [message],
      );
      expect(
        ConversationNotice.tryParse(_encode(type, {
          'operator': _operator,
          'members': [],
        })),
        isNull,
      );
    }
  });

  test('退群通知保留成员名片标识，移出通知保留所有成员且去重', () {
    final left = ConversationNotice.tryParse(
      _encode('group.member_left', {'member': _member}),
    )!;
    expect(left.groupMemberParts().map((part) => part.userId), ['u002', null]);
    final removed =
        ConversationNotice.tryParse(_encode('group.members_removed', {
      'operator': _operator,
      'members': [
        _member,
        _member,
        {'userId': 'u003', 'nameSnapshot': '王五'}
      ],
    }))!;
    expect(
        removed
            .groupMemberParts()
            .map((part) => part.userId)
            .whereType<String>(),
        ['u001', 'u002', 'u003']);
    expect(removed.groupMemberParts().map((part) => part.text).join(),
        '张三 将 李四、王五 移出了群组');
  });

  testWidgets('后端接管的原生提示不显示，混合提示保留改名', (tester) async {
    final invite = InviteToGroup(
      inviter: GroupMember(userID: 'u001', nickname: '张三'),
      invitees: [GroupMember(userID: 'u002', nickname: '李四')],
    );
    final member = GroupMember(userID: 'u002', nickname: '李四');
    final operator = GroupMember(userID: 'u001', nickname: '张三');
    final tips = [
      invite,
      JoinGroup(joinMember: member),
      QuitGroup(quitMember: member),
      KickedFromGroup(opUser: operator, kickedMembers: [member]),
      PinGroupMessage(opUser: operator),
      UnpinGroupMessage(opUser: operator),
    ];
    final native = [
      for (final (index, tip) in tips.indexed)
        MessageInfo(
          msgID: 'native-$index',
          timestamp: 1,
          messageType: MessageType.tips,
          messagePayload: TipsMessagePayload(groupTips: [tip]),
        ),
    ];
    final rename = ChangeGroupName(opUser: operator, groupName: '产品群');
    final mixed = MessageInfo(
      msgID: 'mixed',
      messageType: MessageType.tips,
      messagePayload: TipsMessagePayload(groupTips: [
        invite,
        rename,
      ]),
    );
    final backend = _custom(
      'backend',
      _encode('group.members_invited', {
        'operator': _operator,
        'members': [_member],
      }),
    );
    expect(ConversationNotice.visibleMessages(native), isEmpty);
    expect(
      ConversationNotice.visibleMessages([backend, ...native, mixed]),
      [backend, mixed],
    );
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    for (final message in native) {
      expect(MessageUtil.getMessageAbstract(message, context), isEmpty);
    }
    expect(
      MessageUtil.getMessageAbstract(mixed, context),
      MessageUtil.getSingleSystemInfoDisplayString(rename, context),
    );
    expect(
      MessageUtil.getMessageAbstract(backend, context),
      '张三 邀请 李四 加入了群组',
    );
  });

  testWidgets('群头像变更不占聊天和会话摘要，混合事件保留改名及名片入口', (tester) async {
    final operator = GroupMember(userID: 'u001', nickname: '张三');
    final avatar =
        ChangeGroupAvatar(opUser: operator, groupAvatar: 'avatar.png');
    final avatarOnly = MessageInfo(
      msgID: 'avatar',
      messageType: MessageType.tips,
      messagePayload: TipsMessagePayload(groupTips: [avatar]),
    );
    final mixed = MessageInfo(
      msgID: 'mixed',
      messageType: MessageType.tips,
      messagePayload: TipsMessagePayload(groupTips: [
        avatar,
        ChangeGroupName(opUser: operator, groupName: '产品群'),
      ]),
    );

    expect(ConversationNotice.hidesMessage(avatarOnly), isTrue);
    expect(ConversationNotice.hidesMessage(mixed), isFalse);
    expect(
      ConversationNotice.hidesNativeMessage(avatarOnly, inChatWindow: true),
      isTrue,
    );
    expect(ConversationNotice.visibleMessages([avatarOnly, mixed]), [mixed]);

    final tapped = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          SystemMessageWidget(message: avatarOnly),
          SystemMessageWidget(
            message: mixed,
            onOperatorTap: (_, id) => tapped.add(id),
          ),
        ]),
      ),
    ));

    expect(find.textContaining('修改了群头像', findRichText: true), findsNothing);
    expect(find.textContaining('产品群', findRichText: true), findsOneWidget);
    await tester.tap(find.text('张三'));
    expect(tapped, ['u001']);
    final context = tester.element(find.byType(Scaffold));
    expect(MessageUtil.getMessageAbstract(avatarOnly, context), isEmpty);
    expect(MessageUtil.getMessageAbstract(mixed, context), '张三 将群名称修改为 “产品群”');
    avatarOnly.status = MessageStatus.revoked;
    expect(ConversationNotice.hidesMessage(avatarOnly), isFalse);
  });

  test('群聊过滤空白原生提示，保留撤回消息和会话摘要原有规则', () {
    for (final tips in [null, <GroupTipsInfo>[]]) {
      final message = MessageInfo(
        msgID: 'empty-tips',
        conversationType: ConversationType.group,
        messageType: MessageType.tips,
        messagePayload: TipsMessagePayload(groupTips: tips),
      );
      expect(ConversationNotice.visibleMessages([message]), isEmpty);
      expect(ConversationNotice.hidesMessage(message), isFalse);
      message.status = MessageStatus.revoked;
      expect(ConversationNotice.visibleMessages([message]), [message]);
    }
  });

  testWidgets('群聊和摘要过滤两种来源的群描述提示，混合事件保留改名', (tester) async {
    final operator = GroupMember(userID: 'u001', nickname: '张三');
    final avatar =
        ChangeGroupAvatar(opUser: operator, groupAvatar: 'avatar.png');
    final change = ChangeGroupIntroduction(
      opUser: operator,
      groupIntroduction: '产品讨论',
    );
    final native = MessageInfo(
      msgID: 'native-description',
      messageType: MessageType.tips,
      messagePayload: TipsMessagePayload(groupTips: [change]),
    );
    final mixed = MessageInfo(
      msgID: 'mixed-description',
      messageType: MessageType.tips,
      messagePayload: TipsMessagePayload(groupTips: [
        avatar,
        change,
        ChangeGroupName(opUser: operator, groupName: '产品群'),
      ]),
    );
    final backend = _custom(
      'server-description',
      _encode('group.description_changed', {
        'operator': _operator,
        'newDescription': '产品讨论',
      }),
    );
    final cleared = _custom(
      'cleared-description',
      _encode(
        'group.description_changed',
        {'operator': _operator, 'newDescription': ''},
        eventId: 'cleared',
      ),
    );

    expect(ConversationNotice.hidesNativeMessage(native), isTrue);
    expect(ConversationNotice.hidesMessage(backend), isTrue);
    expect(ConversationNotice.hidesMessage(mixed), isFalse);
    expect(
      ConversationNotice.hidesNativeMessage(native, inChatWindow: true),
      isTrue,
    );
    expect(
      ConversationNotice.hidesMessage(backend, inChatWindow: true),
      isTrue,
    );
    expect(
      ConversationNotice.visibleMessages([native, backend, cleared]),
      isEmpty,
    );
    expect(
      ConversationNotice.visibleMessages([backend, mixed, native]),
      [mixed],
    );

    final tapped = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SystemMessageWidget(
          message: mixed,
          onOperatorTap: (_, id) => tapped.add(id),
        ),
      ),
    ));

    expect(
      find.textContaining('更新了群描述：产品讨论', findRichText: true),
      findsNothing,
    );
    expect(find.textContaining('修改了群头像', findRichText: true), findsNothing);
    expect(find.textContaining('产品群', findRichText: true), findsOneWidget);
    await tester.tap(find.text('张三'));
    expect(tapped, ['u001']);
    final context = tester.element(find.byType(Scaffold));
    for (final hidden in [native, backend, cleared]) {
      expect(MessageUtil.groupInfoNotice(hidden, context), isNull);
      expect(MessageUtil.getMessageAbstract(hidden, context), isEmpty);
    }
    expect(
        MessageUtil.groupInfoNotice(mixed, context)?.text, '张三 将群名称修改为 “产品群”');
  });

  final welcomeThemes =
      ValueVariant<Brightness>({Brightness.light, Brightness.dark});
  testWidgets('欢迎语群名与正文同色且不可点击，会话摘要按加入者身份显示入群状态', (tester) async {
    final brightness = welcomeThemes.currentValue!;
    final message = _custom(
      'welcome',
      _encode('group.welcome', {
        'group': {'groupId': 'test', 'nameSnapshot': '再遇欢大厅'},
        'member': {'userId': 'u002'},
        'text': '欢迎加入再遇欢大厅群组',
      }),
      from: MessageSenderInfo(userID: 'system', nickname: '投递账号'),
    );
    const welcomeText = '欢迎加入 再遇欢大厅 群组';
    var selections = 0;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: brightness, extensions: [
        brightness == Brightness.dark
            ? const AppDarkColorScheme()
            : const AppNormalColorScheme(),
      ]),
      home: Scaffold(
        body: Column(
          children: [
            MessageItem(
              message: message,
              conversationID: 'group_test',
              isGroup: true,
              maxWidth: 360,
              config: const ChatMessageListConfig(),
              messageListStore: null,
              isHighlighted: false,
              isMultiSelectMode: true,
              onToggleSelection: () => selections++,
            ),
            for (final accountId in ['u002', 'u001', null])
              AppUserAvatarScope(
                accountId: accountId,
                requestUsers: null,
                child: ConversationItem(
                  key: ValueKey(accountId),
                  conversation: ConversationInfo(
                    conversationID: 'group_test',
                    type: ConversationType.group,
                    lastMessage: message,
                  ),
                  contentBuilder: (_, subtitle) => subtitle,
                  config: const ChatConversationActionConfig(),
                ),
              ),
          ],
        ),
      ),
    ));
    final messageRow = find.byType(MessageItem);
    final welcome = find.descendant(
      of: messageRow,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Text && widget.textSpan?.toPlainText() == welcomeText,
      ),
    );
    final paragraph = tester.widget<Text>(welcome);
    final colors = tester.element(welcome).appColors;
    final spans = (paragraph.textSpan! as TextSpan).children!.cast<TextSpan>();
    expect(paragraph.textAlign, TextAlign.center);
    expect(tester.getCenter(welcome).dx, tester.getCenter(messageRow).dx);
    expect(paragraph.style!.color, colors.textSecondary);
    expect(paragraph.style!.fontFamily, AppThemeFactory.fontFamily);
    expect(paragraph.style!.fontSize, 12);
    expect(paragraph.style!.fontWeight, FontWeight.w400);
    expect(spans.map((span) => span.text), ['欢迎加入 ', '再遇欢大厅', ' 群组']);
    expect(
      spans[1].style?.color ?? paragraph.style!.color,
      colors.textSecondary,
    );
    expect(spans[1].recognizer, isNull);
    expect(find.byType(SystemMessageWidget), findsNothing);
    for (final (accountId, summary) in [
      ('u002', '你已加入群组'),
      ('u001', '有新成员加入群组'),
      (null, '有新成员加入群组'),
    ]) {
      final row = find.byKey(ValueKey(accountId));
      expect(
        find.descendant(of: row, matching: find.text(summary)),
        findsOneWidget,
      );
      expect(
        MessageUtil.getMessageAbstract(message, tester.element(row)),
        summary,
      );
    }
    expect(
      find.descendant(
        of: find.byType(ConversationItem),
        matching: find.text(welcomeText),
      ),
      findsNothing,
    );
    await tester.tap(welcome, warnIfMissed: false);
    expect(selections, 0);
  }, variant: welcomeThemes);

  testWidgets('群名称提示的操作人可打开名片', (tester) async {
    final rename = MessageInfo(
      msgID: 'rename',
      messageType: MessageType.tips,
      messagePayload: TipsMessagePayload(groupTips: [
        ChangeGroupName(
          opUser: GroupMember(userID: 'u001', nickname: '张三'),
          groupName: '产品群',
        ),
      ]),
    );
    final tapped = <String>[];
    final store = _NoticeListStore();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageItem(
          message: rename,
          conversationID: 'group_test',
          isGroup: true,
          maxWidth: 360,
          config: ChatMessageListConfig(
            onGroupInfoOperatorTap: (_, id) => tapped.add(id),
          ),
          messageListStore: store,
          isHighlighted: false,
        ),
      ),
    ));

    final name = find.text('张三');
    expect(name, findsOneWidget);
    await tester.tap(name);
    expect(tapped, ['u001']);
  });

  test('群成员通知对本人也保留姓名并按成员 ID 去重', () {
    final raw = _encode('group.members_removed', {
      'operator': _operator,
      'members': [
        _member,
        {'userId': 'u003', 'nameSnapshot': '李四'},
        {'userId': 'u002', 'nameSnapshot': '重复姓名'},
      ],
    });
    final notice = ConversationNotice.tryParse(raw)!;
    expect(notice.textFor('u001'), '张三 将 李四、李四 移出了群组');
    expect(notice.textFor('u002'), '张三 将 李四、李四 移出了群组');
    expect(canSelectChatMessage(_custom('notice', raw)), isFalse);
  });

  test('仅接受当前版本和必填字段完整的提示', () {
    final emptyDescription = {'operator': _operator, 'newDescription': ''};
    const group = {'groupId': 'test', 'nameSnapshot': '测试群'};
    const limitType = 'group.read_receipt_limit_exceeded';
    expect(
      ConversationNotice.tryParse(
        _encode('group.description_changed', emptyDescription),
      )?.textFor(null),
      '张三 清空了群描述',
    );
    for (final raw in [
      '{',
      _encode('group.description_changed', {'operator': _operator}),
      _encode('group.members_joined', {'members': []}),
      _encode('group.member_left', {
        'member': {'userId': 'u002'},
      }),
      _encode('group.welcome', {
        'group': group,
        'member': {'userId': ' '},
      }),
      _encode('group.welcome', {
        'group': {'groupId': 'test'},
        'member': _member,
      }),
      _encode(limitType, {'groupId': 'test'}),
      _encode(limitType, {'groupId': 'test', 'text': ' '}),
      _encode(limitType, {'groupId': 'test', 'text': 1000}),
      _encode(limitType, {'text': '群人数超限'}),
      _encode(limitType, {'groupId': ' ', 'text': '群人数超限'}),
      _encode('group.unknown', emptyDescription),
      _encode('group.description_changed', emptyDescription, version: 2),
      _encode('group.description_changed', emptyDescription,
          time: '2026-11-13T18:00:00'),
    ]) {
      expect(ConversationNotice.tryParse(raw), isNull);
    }
  });

  test('重复事件保留原行，独立撤回记录不生成提示行', () {
    final raw = _encode('group.members_joined', {
      'members': [_operator, _member],
    });
    final recall = _custom(
      'recall',
      _encode(
          'message.recalled', {'operator': _operator, 'messageId': 'original'},
          eventId: 'recall'),
    );
    final old = _custom('original-event', raw);
    final original =
        MessageInfo(msgID: 'original', status: MessageStatus.revoked);
    expect(
      ConversationNotice.visibleMessages([
        _custom('retry', raw),
        recall,
        old,
        original,
      ]),
      [old, original],
    );
  });
}

final class _NoticeListStore extends Fake implements MessageListStore {}
