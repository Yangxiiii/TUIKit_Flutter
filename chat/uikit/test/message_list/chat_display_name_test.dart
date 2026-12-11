import 'package:app_core/app_core.dart' show AppUserProfile;
import 'package:app_ui/app_ui.dart' show AppUserAvatarScope, AppUserProfileKey;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_markdown.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/quote_message_preview.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/extended_text.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

void main() {
  testWidgets('写入共享资料后重开聊天，标题、作者、引用和提及按身份更新', (tester) async {
    final profiles = ValueNotifier(<AppUserProfileKey, AppUserProfile?>{});
    addTearDown(profiles.dispose);
    final sender = MessageSenderInfo(userID: 'author', nickname: '旧作者');
    final direct = ConversationInfo(
      conversationID: 'c2c_author',
      type: ConversationType.c2c,
      title: '旧标题',
    );
    final group = MessageInfo(
      from: sender,
      conversationType: ConversationType.group,
      to: 'team',
    );
    final mention = MentionInfo(
      userID: 'author',
      displayName: '旧作者',
      startIndex: 0,
    );
    final quote = MessageQuoteInfo(
      msgID: 'source',
      sender: sender,
      status: MessageStatus.sendSuccess,
      messageType: MessageType.text,
      messagePayload: ChatQuotePersonText(
        text: '[个人名片]旧持有人',
        userId: 'card-holder',
        prefix: '[个人名片]',
      ),
    );

    // 缓存位于导航栈外，退出后写入新资料，模拟下一次独立打开聊天窗口。
    await tester.pumpWidget(ValueListenableBuilder(
      valueListenable: profiles,
      builder: (_, value, child) => AppUserAvatarScope(
        accountId: 'me',
        profiles: value,
        requestUsers: null,
        child: child!,
      ),
      child: MaterialApp(
        home: Builder(builder: (context) {
          return Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => Scaffold(
                    appBar: AppBar(
                      title: Text(chatConversationDisplayName(context, direct)),
                    ),
                    body: Column(children: [
                      Text(chatSenderDisplayName(context, group)),
                      QuoteMessagePreview(
                        quoteInfo: quote,
                        compactIdentifier: 'test.quote',
                      ),
                      RichContentMarkdown(
                        data: '@旧作者 后面仍是旧作者',
                        textStyle: const TextStyle(),
                        mentions: [mention],
                        mentionGroupId: 'team',
                      ),
                      Text(chatPersonDisplayName(context, 'other',
                          nickname: '其他人')),
                    ]),
                  ),
                ),
              ),
              child: const Text('打开聊天'),
            ),
          );
        }),
      ),
    ));
    Future<void> open() async {
      await tester.tap(find.text('打开聊天'));
      await tester.pumpAndSettle();
    }

    String? quoteText() => tester
        .widget<ExtendedText>(find.descendant(
          of: find.byType(QuoteMessagePreview),
          matching: find.byType(ExtendedText),
        ))
        .data;

    await open();
    expect(find.text('旧标题'), findsOneWidget);
    expect(find.text('旧作者'), findsOneWidget);
    expect(quoteText(), '旧作者：[个人名片]旧持有人');
    await tester.pageBack();
    await tester.pumpAndSettle();

    profiles.value = {
      (userId: 'author', groupId: null): _profile('新实名', '新个人昵称'),
      (userId: 'author', groupId: 'team'): _profile(null, '本群昵称'),
      (userId: 'author', groupId: 'another'): _profile(null, '别群昵称'),
      (userId: 'card-holder', groupId: null): _profile('新持有人', '名片昵称'),
    };
    await tester.pump();
    await open();
    expect(find.text('新实名(新个人昵称)'), findsOneWidget);
    expect(find.text('新实名(本群昵称)'), findsOneWidget);
    expect(quoteText(), '新实名(新个人昵称)：[个人名片]新持有人(名片昵称)');
    expect(find.textContaining('@新实名(本群昵称)', findRichText: true), findsOneWidget);
    expect(find.textContaining('后面仍是旧作者', findRichText: true), findsOneWidget);
    expect(find.text('其他人'), findsOneWidget);
    expect(find.textContaining('别群昵称', findRichText: true), findsNothing);
    expect(mention.displayName, '旧作者');

    profiles.value = {
      ...profiles.value,
      (userId: 'author', groupId: null): _profile('', ''),
      (userId: 'author', groupId: 'team'): _profile(null, ''),
    };
    await tester.pump();
    expect(find.text('旧标题'), findsNothing);
    expect(find.text('旧作者'), findsNothing);
    expect(find.text('author'), findsNWidgets(2));
  });
}

AppUserProfile _profile(String? name, String? nickname) => (
      realName: name,
      nickname: nickname,
      avatarUrl: null,
      sort: null,
      signature: null,
    );
