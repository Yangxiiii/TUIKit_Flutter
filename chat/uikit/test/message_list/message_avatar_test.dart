import 'package:app_ui/app_ui.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';

const _profileAvatar = 'https://example.com/profile.png';
const _rawAvatar = 'https://example.com/raw.png';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('纯表情和文字加表情使用相同的表情尺寸与气泡外观', (tester) async {
    EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
      EmojiPickerModelItem(
          name: '[ZDEmoji_Like]',
          label: '点赞',
          path: 'call_assets/handsfree_on.png'),
      EmojiPickerModelItem(
          name: '[ZDEmoji_Smile]',
          label: '微笑',
          path: 'call_assets/handsfree_on.png'),
    ]);
    for (final (isSelf, hasQuote, conversationType) in [
      (false, false, ConversationType.c2c),
      (true, false, ConversationType.group),
      (false, true, ConversationType.c2c),
      (true, true, ConversationType.c2c),
    ]) {
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
          body: Column(children: [
            for (final (id, type, payload) in [
              (
                'face',
                MessageType.face,
                FaceMessagePayload(faceData: '[ZDEmoji_Like][ZDEmoji_Smile]'),
              ),
              (
                'mixed',
                MessageType.text,
                TextMessagePayload(text: '你好[ZDEmoji_Like][ZDEmoji_Smile]'),
              ),
            ])
              MessageBubble(
                message: MessageInfo(
                  msgID: id,
                  messageType: type,
                  conversationType: conversationType,
                  messagePayload: payload,
                  status: MessageStatus.sendSuccess,
                ),
                conversationID: conversationType == ConversationType.group
                    ? 'group_peer'
                    : 'c2c_peer',
                isSelf: isSelf,
                maxWidth: 390,
                replyQuote: hasQuote
                    ? MessageQuoteInfo(
                        msgID: 'original',
                        messagePayload: TextMessagePayload(text: '原消息'),
                      )
                    : null,
                config: const ChatMessageListConfig(
                    enableReadReceipt: false, textBubbleCornerRadius: 13),
                messageListStore: _ListStore(),
              ),
          ]),
        ),
      ));
      final face = find.bySemanticsIdentifier('tim.chat.message.face');
      final mixed = find.bySemanticsIdentifier('tim.chat.message.mixed');
      Finder images(Finder message) =>
          find.descendant(of: message, matching: find.byType(Image));
      expect(images(face), findsNWidgets(2));
      expect(images(mixed), findsNWidgets(2));
      expect(tester.getSize(images(face).first),
          tester.getSize(images(mixed).first));
      expect(tester.getSize(images(face).last),
          tester.getSize(images(mixed).last));
      expect(
        tester
            .widgetList<Image>(images(face))
            .map((image) => image.semanticLabel),
        ['点赞', '微笑'],
      );
      final colors = SemanticColorScheme.of(tester.element(face));
      final decoration = BoxDecoration(
        color:
            isSelf ? colors.bgColorBubbleOwn : colors.bgColorBubbleReciprocal,
        borderRadius: BorderRadius.circular(13),
      );
      Finder bubble(Finder message) => find.descendant(
            of: message,
            matching: find.byWidgetPredicate((widget) =>
                widget is Container && widget.decoration == decoration),
          );
      expect(bubble(face), findsOneWidget);
      expect(bubble(mixed), findsOneWidget);
      if (hasQuote) {
        final divider = BoxDecoration(
          border: Border(
            left: BorderSide(
              color: isSelf
                  ? const Color.fromRGBO(60, 60, 67, 0.3)
                  : const Color(0xFFE5E5EA),
            ),
          ),
        );
        expect(
          find.descendant(
            of: bubble(face),
            matching: find.byWidgetPredicate((widget) =>
                widget is Container && widget.decoration == divider),
          ),
          findsOneWidget,
        );
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> mount(WidgetTester tester, MessageInfo message,
          {String alignment = 'two-sided'}) =>
      tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
            body: MessageItem(
          message: message,
          conversationID: 'c2c_peer',
          messageListStore: _ListStore(),
          isHighlighted: false,
          config: ChatMessageListConfig(
            alignment: alignment,
            isShowLeftAvatar: true,
            isShowRightAvatar: true,
            enableReadReceipt: false,
          ),
        )),
      ));

  testWidgets('上传占位、SDK 发送与完成阶段共用发送者头像，原始空值或旧值不覆盖', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
    });
    final image = (await tester.runAsync(() => createTestImage()))!;
    final pixelSize =
        (AvatarSize.s.value * tester.view.devicePixelRatio).ceil();
    final avatarKey = await ResizeImage.resizeIfNeeded(
      pixelSize,
      pixelSize,
      const CachedNetworkImageProvider(_profileAvatar),
    ).obtainKey(ImageConfiguration.empty);
    cache.putIfAbsent(
        avatarKey,
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image))));
    for (final alignment in ['two-sided', 'left', 'right']) {
      for (final stage in [
        (MessageStatus.sending, null),
        (MessageStatus.sending, ''),
        (MessageStatus.sending, _rawAvatar),
        (MessageStatus.sendSuccess, _rawAvatar),
        (MessageStatus.sendFail, ''),
      ]) {
        final message = MessageInfo(
          msgID: 'self',
          isSentBySelf: true,
          status: stage.$1,
          from: MessageSenderInfo(
              userID: 'self', nickname: '本人', avatarURL: _profileAvatar),
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '发送内容'),
          rawMessage: stage.$2 == null ? null : _RawMessage(stage.$2),
        );
        await mount(tester, message, alignment: alignment);
        final avatar = tester.widget<Avatar>(find.byType(Avatar));
        expect((avatar.content as AvatarImageContent).url, _profileAvatar,
            reason: '$alignment ${stage.$1} ${stage.$2}');
        expect((avatar.content as AvatarImageContent).name, '本人');
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('发送者头像缺省时回退原始消息头像，双方均缺省时仍使用默认头像', (tester) async {
    for (final profile in <String?>[null, '']) {
      for (final raw in <String?>[_rawAvatar, null]) {
        await mount(
            tester,
            MessageInfo(
              msgID: 'peer',
              from: MessageSenderInfo(
                  userID: 'peer', nickname: '同事', avatarURL: profile),
              messageType: MessageType.text,
              messagePayload: TextMessagePayload(text: '接收内容'),
              rawMessage: _RawMessage(raw),
            ));
        final avatar = tester.widget<Avatar>(find.byType(Avatar));
        final url = (avatar.content as AvatarImageContent).url;
        expect(raw == null ? url == null || url.isEmpty : url == raw, isTrue);
        expect((avatar.content as AvatarImageContent).name, '同事');
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('名片确认清空头像后，历史消息使用默认头像', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: AppUserAvatarScope(
        accountId: 'account',
        requestUsers: null,
        profiles: const {
          (userId: 'peer', groupId: null): (
            realName: '新姓名',
            nickname: '新昵称',
            avatarUrl: '',
            sort: null,
            signature: null,
          ),
        },
        child: Scaffold(
          body: MessageItem(
            message: MessageInfo(
              msgID: 'peer',
              from: MessageSenderInfo(userID: 'peer', avatarURL: _rawAvatar),
              messageType: MessageType.text,
              messagePayload: TextMessagePayload(text: '历史消息'),
            ),
            conversationID: 'group_team',
            isGroup: true,
            isHighlighted: false,
            messageListStore: _ListStore(),
            config: const ChatMessageListConfig(isShowLeftAvatar: true),
          ),
        ),
      ),
    ));
    final avatar = tester.widget<Avatar>(find.byType(Avatar));
    expect((avatar.content as AvatarImageContent).url, isEmpty);
    expect((avatar.content as AvatarImageContent).name, '新姓名(新昵称)');
  });

  testWidgets('默认文字头像优先采用群名片与个人昵称', (tester) async {
    final sender = MessageSenderInfo(
        userID: 'peer', nickname: '昵称', friendRemark: '备注', nameCard: '群名片');
    for (final expected in ['群名片', '昵称', 'peer']) {
      await mount(
          tester,
          MessageInfo(
            msgID: 'peer',
            conversationType: ConversationType.group,
            to: 'g',
            from: sender,
            messageType: MessageType.text,
            messagePayload: TextMessagePayload(text: '内容'),
          ));
      final avatar = tester.widget<Avatar>(find.byType(Avatar));
      expect((avatar.content as AvatarImageContent).name, expected);
      switch (expected) {
        case '群名片':
          sender.nameCard = '';
        case '昵称':
          sender.nickname = '';
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('SDK个人头像使用公共Sort渐变并保留角标和点击动作', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: AppUserAvatarScope(
        accountId: 'account',
        sorts: const {'peer': '0'},
        requestUsers: null,
        child: Scaffold(
            body: Center(
                child: Avatar.image(
          userID: 'peer',
          name: 'Alice',
          shape: AvatarShape.roundedRectangle,
          badge: const CountBadge(3),
          onClick: () => taps++,
        ))),
      ),
    ));
    expect(find.text('Al'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    final avatar = tester.widget<AppUserAvatar>(find.byType(AppUserAvatar));
    expect(avatar.userId, 'peer');
    expect(
        avatar.borderRadius, BorderRadius.circular(AvatarSize.m.borderRadius));
    await tester.tap(find.text('Al'));
    expect(taps, 1);
  });
}

class _ListStore implements MessageListStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 只提供渲染字段，避免 SDK 消息构造函数读取原生服务器时间。
class _RawMessage implements V2TimMessage {
  _RawMessage(this.faceUrl);

  @override
  final String? faceUrl;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      switch (invocation.memberName) {
        #elemType => 1,
        #sender => 'self',
        _ => null,
      };
}
