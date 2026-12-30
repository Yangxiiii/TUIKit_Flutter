import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_action_sheet.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_recall_notice.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_recall_scope.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_tooltip.dart';

Widget _host(Widget body) => MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(body: body),
    );

void main() {
  test('菜单资格拒绝未来、120秒、他人和未知自定义协议', () {
    final now = DateTime.utc(2026, 10, 25);
    final message = MessageInfo(
      msgID: 'message',
      isSentBySelf: true,
      conversationType: ConversationType.c2c,
      status: MessageStatus.sendSuccess,
      messageType: MessageType.text,
      timestamp: now.millisecondsSinceEpoch ~/ 1000 - 119,
    );
    expect(ChatMessageRecallConfig.isEligible(message, now), isTrue);
    for (final age in [-1, 120]) {
      message.timestamp = now.millisecondsSinceEpoch ~/ 1000 - age;
      expect(ChatMessageRecallConfig.isEligible(message, now), isFalse);
    }
    message.timestamp = now.millisecondsSinceEpoch ~/ 1000;
    message.isSentBySelf = false;
    expect(ChatMessageRecallConfig.isEligible(message, now), isFalse);
    message.isSentBySelf = true;
    message.messageType = MessageType.custom;
    message.messagePayload =
        CustomMessagePayload(customData: '{"businessID":"av_call"}');
    expect(ChatMessageRecallConfig.isEligible(message, now), isFalse);
  });

  test('图文撤回草稿保留块顺序和远端附件，持久化往返无需重复上传', () {
    const message = RichContentMessage([
      RichTextBlock('**原文**\n'),
      RichImageBlock('https://example.com/image.png', 100, 200),
      RichFileBlock(
          'https://example.com/file.pdf', '文档.pdf', 123, 'application/pdf'),
    ]);
    final draft = RichContentDraft.fromMessage(message);
    expect(draft.canSend, isTrue);
    expect(draft.toMessage()!.toCustomData(), message.toCustomData());
    final restored =
        RichContentDraft.tryParsePersisted(draft.toPersistedString());
    expect(restored!.canSend, isTrue);
    expect(restored.toMessage()!.toCustomData(), message.toCustomData());
    expect(
        ChatMessageRecallConfig.supportsCustomMessage(message.toCustomData()),
        isTrue);
  });

  testWidgets('宿主允许的自定义卡片长按可撤回，气泡和摘要随后使用撤回文案', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const data = '{"businessID":"oa_personal_card","version":1,'
        '"payload":{"userId":"owner"}}';
    for (final (id, type) in [
      ('c2c_peer', ConversationType.c2c),
      ('group_team', ConversationType.group),
    ]) {
      final message = MessageInfo(
        msgID: 'card-$id',
        isSentBySelf: true,
        conversationType: type,
        status: MessageStatus.sendSuccess,
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        from: MessageSenderInfo(userID: 'me', nickname: '发送人'),
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(customData: data),
      );
      final store = MessageListStore.create(conversationID: id);
      final recalled = <MessageInfo>[];

      // 用宿主白名单打开真实菜单，再以成功回调后的消息状态核对两处文案。
      Future<void> show(String key) => tester.pumpWidget(_host(
            MessageRecallScope(
              config: ChatMessageRecallConfig(
                canRecall: (message) => ChatMessageRecallConfig.isEligible(
                  message,
                  DateTime.now(),
                  supportsCustom: (raw) => raw == data,
                ),
                recall: (_, __) async => null,
                editableUntil: (_) => null,
                prepareReedit: (_) => (draft: null, error: null),
                onLocalMessageSent: (_) {},
              ),
              onRecall: recalled.add,
              onReedit: (_) {},
              child: Center(
                child: MessageBubble(
                  key: ValueKey('$id-$key'),
                  message: message,
                  conversationID: id,
                  isSelf: true,
                  maxWidth: 310,
                  messageListStore: store,
                  config: ChatMessageListConfig(
                    isSupportRecall: true,
                    customContentBuilder: (_, __, ___) => const Text('个人名片'),
                  ),
                ),
              ),
            ),
          ));
      await show('sent');
      await tester.longPress(find.text('个人名片'));
      await tester.pumpAndSettle();
      final recall = find.bySemanticsIdentifier('tim.message.action.recall');
      expect(recall, findsOneWidget);
      await tester.tap(recall);
      await tester.pumpAndSettle();
      expect(recalled, [message]);

      message.status = MessageStatus.revoked;
      await show('revoked');
      expect(find.text('个人名片'), findsNothing);
      expect(find.text('你撤回了一条消息'), findsOneWidget);
      expect(find.textContaining('重新编辑', findRichText: true), findsNothing);
      expect(
        MessageUtil.getMessageAbstract(
          message,
          tester.element(find.byType(MessageBubble)),
        ),
        '你撤回了一条消息',
      );
    }
  });

  testWidgets('本人提示和蓝色链接同列居中，到期只移除链接且无气泡背景', (tester) async {
    var edits = 0;
    await tester.pumpWidget(_host(MessageRecallNotice(
      messageId: 'id',
      text: '你撤回了一条消息',
      editableUntil: DateTime.now().add(const Duration(seconds: 1)),
      onReedit: () => edits++,
    )));
    expect(find.text('你撤回了一条消息'), findsOneWidget);
    expect(find.text(' 重新编辑'), findsOneWidget);
    final semantics = find.byWidgetPredicate((w) =>
        w is Semantics && w.properties.identifier == 'tim.message.reedit.id');
    expect(semantics, findsOneWidget);
    await tester.tap(semantics);
    expect(edits, 1);
    final linkStyle = tester.widget<Text>(find.text(' 重新编辑')).style!;
    final context = tester.element(find.byType(MessageRecallNotice));
    expect(linkStyle.color, context.appColors.primary);
    expect(
        find.descendant(
            of: find.byType(MessageRecallNotice),
            matching: find.byType(Container)),
        findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(' 重新编辑'), findsNothing);
    expect(find.text('你撤回了一条消息'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('他人提示包含姓名，不显示头像、重新编辑或额外时间', (tester) async {
    final message = MessageInfo(
        isSentBySelf: false,
        from: MessageSenderInfo(userID: 'peer', nickname: '姓名(昵称)'));
    await tester.pumpWidget(_host(MessageRecallNotice(
        messageId: 'id', text: chatMessageRecallText(message))));
    expect(find.text('“姓名(昵称)” 撤回了一条消息'), findsOneWidget);
    expect(find.text(' 重新编辑'), findsNothing);
    expect(find.byType(CircleAvatar), findsNothing);
  });

  testWidgets('群聊本人撤回使用你并保留重新编辑，其他成员仍可点击实际撤回人', (tester) async {
    final own = MessageInfo(
      msgID: 'own-recall',
      conversationType: ConversationType.group,
      status: MessageStatus.revoked,
      isSentBySelf: true,
      from: MessageSenderInfo(userID: 'me', nickname: '旧昵称'),
      to: 'team',
    );
    final byAdmin = MessageInfo(
      msgID: 'admin-recall',
      conversationType: ConversationType.group,
      status: MessageStatus.revoked,
      isSentBySelf: true,
      from: MessageSenderInfo(userID: 'me', nickname: '旧昵称'),
      to: 'team',
      revokerInfo: UserProfile(userID: 'admin', nickname: '群管理员'),
      revokeReason: '群规则',
    );
    for (final (message, viewer, name, operatorId, withRecallScope) in [
      (own, 'me', null, 'me', true),
      (own, 'other', '张三(小张)', 'me', true),
      (byAdmin, 'me', '群管理员', 'admin', true),
      (byAdmin, 'me', '群管理员', 'admin', false),
      (byAdmin, 'admin', null, 'admin', false),
    ]) {
      message.isSentBySelf = viewer == message.from.userID;
      final reason = message.revokeReason;
      final expected = name == null
          ? '你撤回了一条消息'
          : '$name 撤回了一条消息${reason == null ? '' : ': $reason'}';
      final opened = <String>[];
      final edits = <String>[];
      final canReedit = identical(message, own) && viewer == 'me';
      final bubble = MessageBubble(
        message: message,
        conversationID: 'group_team',
        isSelf: message.isSentBySelf,
        maxWidth: 310,
        config: ChatMessageListConfig(
          onGroupInfoOperatorTap: (_, id) => opened.add(id),
        ),
        messageListStore: null,
      );
      await tester.pumpWidget(_host(AppUserAvatarScope(
        accountId: viewer,
        requestUsers: null,
        profiles: const {
          (userId: 'me', groupId: null): (
            realName: '张三',
            nickname: '小张',
            avatarUrl: null,
            sort: null,
            signature: null,
          ),
        },
        child: withRecallScope
            ? MessageRecallScope(
                config: ChatMessageRecallConfig(
                  canRecall: (_) => false,
                  recall: (_, __) async => null,
                  editableUntil: (_) => canReedit
                      ? DateTime.now().add(const Duration(minutes: 1))
                      : null,
                  prepareReedit: (_) => (draft: null, error: null),
                  onLocalMessageSent: (_) {},
                ),
                onRecall: (_) {},
                onReedit: edits.add,
                child: bubble,
              )
            : bubble,
      )));
      expect(
        MessageUtil.getMessageAbstract(
          message,
          tester.element(find.byType(MessageBubble)),
        ),
        expected,
      );
      final reedit =
          find.bySemanticsIdentifier('tim.message.reedit.${message.msgID}');
      expect(reedit, canReedit ? findsOneWidget : findsNothing);
      if (name == null) {
        // “你”是普通文字，不能沿用原姓名的名片点击区域。
        expect(find.text(expected), findsOneWidget);
        expect(
            tester
                .widget<MessageRecallNotice>(find.byType(MessageRecallNotice))
                .operator,
            isNull);
        if (canReedit) {
          await tester.tap(reedit);
          expect(edits, [message.msgID]);
        }
        expect(opened, isEmpty);
        continue;
      }
      final notice = find.byWidgetPredicate((widget) =>
          widget is RichText &&
          widget.text.toPlainText(includePlaceholders: false) == expected);
      expect(notice, findsOneWidget);
      expect(find.textContaining('你撤回'), findsNothing);
      final semantics = tester
          .getSemantics(notice)
          .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder);
      final nameLink = semantics.singleWhere((node) =>
          node.identifier == 'tim.message.recall.${message.msgID}.$operatorId');
      expect(
          nameLink.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      final paragraph = tester.renderObject<RenderParagraph>(notice);
      final nameBox = paragraph
          .getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: name.length))
          .single;
      await tester.tapAt(paragraph.localToGlobal(nameBox.toRect().center));
      expect(opened, [operatorId]);
    }
  });

  testWidgets('菜单只在具有回调且未到期时显示撤回，超时从分组移除', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(Align(
      alignment: Alignment.bottomCenter,
      child: MessageActionSheet(
        items: [
          MessageMenuItem(id: 'recall', title: '撤回', onTap: () {}),
          MessageMenuItem(id: 'copy', title: '复制', onTap: () {}),
        ],
        recallExpiresAt: DateTime.now().add(const Duration(seconds: 1)),
        onClose: () {},
        onBounds: (_) {},
      ),
    )));
    await tester.pump();
    expect(find.text('撤回'), findsOneWidget);
    final heightWithRecall =
        tester.getSize(find.byType(MessageActionSheet)).height;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('撤回'), findsNothing);
    expect(tester.getSize(find.byType(MessageActionSheet)).height,
        closeTo(heightWithRecall - 48 - 15, .01));
    expect(
        844 -
            tester
                .getBottomRight(
                    find.bySemanticsIdentifier('tim.message.action.copy'))
                .dy,
        closeTo(25, .01));
    await tester.pumpWidget(_host(
        MessageActionSheet(items: const [], onClose: () {}, onBounds: (_) {})));
    await tester.pump();
    expect(find.text('撤回'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
