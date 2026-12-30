import 'dart:io';

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/asr_display_manager.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/merged_message_detail_page.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_action_sheet.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_actions_scope.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_attachments.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_bubble.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_item.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_reaction_bar.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_read_receipt_view.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_tooltip.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/sound_message_widget.dart';
import 'package:tuikit_atomic_x/permission/permission.dart';

Widget _host(Widget child) => MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(body: child),
    );
MessageInfo _voice(
  int seconds, {
  String? asr,
  ConversationType conversation = ConversationType.c2c,
}) =>
    MessageInfo(
      msgID: 'voice',
      conversationType: conversation,
      messageType: MessageType.audio,
      status: MessageStatus.sendSuccess,
      messagePayload: AudioMessagePayload(audioDuration: seconds, asrText: asr),
    );

/// 回执页使用真实的监听状态，成员查询返回空结果，避免测试调用原生 IM。
final class _ReceiptActions extends Fake implements MessageActionStore {
  _ReceiptActions(MessageInfo message)
      : state = MessageActionStore.create(message).state;

  /// 供回执页注册和移除成员列表监听。
  @override
  final MessageActionState state;

  @override
  Future<CompletionHandler> loadReadMembers({required int count}) async =>
      CompletionHandler();

  @override
  Future<CompletionHandler> loadUnreadMembers({required int count}) async =>
      CompletionHandler();
}

/// 模拟平台播放回调，验证实际点击交给原生的音源和控制指令。
List<MethodCall> _recordPlayback() {
  const methods = MethodChannel('tencent_chat_uikit/audio_player');
  const events = MethodChannel('tencent_chat_uikit/audio_player_events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  messenger.setMockMethodCallHandler(events, (_) async => null);
  messenger.setMockMethodCallHandler(methods, (call) async {
    if (call.method == 'getCurrentPosition') return 100;
    calls.add(call);
    final type = switch (call.method) {
      'play' => 'onPlay',
      'pause' => 'onPause',
      'resume' => 'onResume',
      _ => null,
    };
    if (type != null) {
      await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({'type': type}),
          null);
    }
    return null;
  });
  return calls;
}

/// 在同一个测试时钟内复用原生播放通道，验证聊天气泡变化不会打断正在播放的语音。
Future<void> _checkReactionsDuringPlayback(
    WidgetTester tester, List<MethodCall> calls, File file) async {
  calls.clear();
  final message = _voice(2);
  (message.messagePayload as AudioMessagePayload).audioPath = file.path;
  final store = MessageListStore.create(conversationID: 'c2c_peer');
  final player = find.byType(SoundMessageWidget);
  final voice = find.bySemanticsIdentifier('chat.voice.bubble.voice');
  var taps = 0;

  // 用宽于短语音的回复模拟多人回应，检查播放热区不会扩展到下方。
  Future<void> show(int count) => tester.pumpWidget(_host(MessageBubble(
        message: message,
        conversationID: 'c2c_peer',
        isSelf: false,
        maxWidth: 320,
        config: const ChatMessageListConfig(),
        messageListStore: store,
        reactionBar: count == 0
            ? null
            : ChatMessageReactionList(entries: [
                for (var i = 0; i < count; i++)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => taps++,
                    child: SizedBox(width: 210, child: Text('回复$i')),
                  ),
              ]),
      )));
  await show(0);
  final state = tester.state(player);
  final size = tester.getSize(voice);
  await tester.tap(voice);
  await tester.pumpAndSettle();
  expect(calls.map((call) => call.method), ['play']);

  // 首次出现和最后一次移除都会改变外框，不能释放当前正在播放的音源。
  for (final count in [1, 2, 0]) {
    await show(count);
    expect(tester.state(player), same(state));
    expect(tester.getSize(voice), size);
    // 最后一条回应消失后，独立语音条应重新使用自己的默认底色。
    expect(
        tester.widget<SoundMessageWidget>(player).bubbleColor,
        count == 0
            ? null
            : tester
                .element(voice)
                .appColors
                .chatMessageReactionBackground(isSelf: false));
    expect(
        find.bySemanticsIdentifier('chat.voice.unheard.voice'), findsNothing);
    if (count != 0) {
      final reaction = find.text('回复0');
      expect(
          tester.getTopLeft(reaction).dy, tester.getBottomLeft(voice).dy + 8);
      await tester.tap(reaction);
      await tester.pump();
    }
  }
  expect(taps, 2);
  expect(find.byType(ChatMessageReactionList), findsNothing);
  expect(calls.map((call) => call.method), ['play']);
  await tester.tap(voice);
  await tester.pumpAndSettle();
  expect(calls.last.method, 'pause');
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
}

void main() {
  testWidgets('合并预览支持暂停、续播、切换、退出停止，聊天中增删表情回复不中断播放', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final calls = _recordPlayback();
    final dir = Directory.systemTemp.createTempSync('record-voice-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/voice.m4a')..writeAsStringSync('AAC');
    final local = _voice(2, conversation: ConversationType.group);
    (local.messagePayload as AudioMessagePayload).audioPath = file.path;
    const url = 'https://example.org/voice.m4a?signature=123';
    final remote = _voice(3, conversation: ConversationType.unknown)
      ..msgID = '';
    (remote.messagePayload as AudioMessagePayload).audioURL = url;
    // 共享播放器的串行队列跨气泡存活，在同一个测试时钟下依次验证各平台。
    final original = debugDefaultTargetPlatformOverride;
    try {
      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = platform;
        for (final readOnly in [true, false]) {
          calls.clear();
          await tester.pumpWidget(_host(MergedMessageDetailPage.preview(
            messages: [local, remote],
            title: '合并会话记录',
            config: ChatMessageListConfig(previewOnly: readOnly),
            messageListStore:
                MessageListStore.create(conversationID: 'group_g'),
          )));
          await tester.pumpAndSettle();
          for (final label in ['2″', '2″', '2″', '3″']) {
            await tester.tap(find.text(label));
            await tester.pump();
            // 取消旧音源的事件订阅需要让平台消息队列先完成交接。
            if (label == '3″') {
              await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            }
            await tester.pumpAndSettle();
          }
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
          expect(calls.map((c) => c.method),
              ['play', 'pause', 'resume', 'stop', 'play', 'stop'],
              reason: '$platform 只读=$readOnly');
          expect(calls.first.arguments['filePath'], file.path);
          expect(calls[4].arguments['filePath'], url);
        }
      }
    } finally {
      debugDefaultTargetPlatformOverride = original;
    }

    // 带入来源会话的标记管理器，确认播放成功后仍保留未播放状态。
    calls.clear();
    final state = AsrDisplayManager();
    addTearDown(state.dispose);
    await tester.pumpWidget(_host(SoundMessageWidget(
        message: local,
        isSelf: false,
        maxWidth: 390,
        config: const ChatMessageListConfig(),
        isInMergedDetailView: true,
        asrDisplayManager: state)));
    await tester.tap(find.text('2″'));
    await tester.pump();
    expect(calls.first.method, 'play');
    expect(state.wasPlayed('voice'), isFalse);
    // 原会话后续确认资源过期，不能禁用记录中的独立音源。
    state.setExpired('voice');
    await tester.pump();
    expect(find.text('已过期'), findsNothing);
    await tester.tap(find.text('2″'));
    await tester.pump();
    expect(calls.last.method, 'pause');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(state.isExpired('voice'), isTrue);

    // 播放队列跨气泡共享，沿用同一时钟和本地文件验证普通聊天。
    await _checkReactionsDuringPlayback(tester, calls, file);
  });

  testWidgets('窄屏下语音回复只使用一层普通气泡，保留红点和转文字', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final message = _voice(60, conversation: ConversationType.group);
    final store = MessageListStore.create(conversationID: 'group_g');
    const config = ChatMessageListConfig(textBubbleCornerRadius: 9);
    Finder control(String id) => find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.identifier == id);
    final voice = control('chat.voice.bubble.voice');
    final unheard = control('chat.voice.unheard.voice');
    final frame = find.ancestor(
      of: voice,
      matching: find.byWidgetPredicate((w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).borderRadius ==
              BorderRadius.circular(config.textBubbleCornerRadius)),
    );
    // 预留群头像列，逐步缩小可用宽度，核对普通气泡和已有引用外框。
    Size? originalSize;
    for (final (quoted, reacted, width) in [
      (false, false, 280.0),
      (false, true, 280.0),
      (false, true, 260.0),
      (true, true, 280.0),
      (true, true, 260.0),
      (true, false, 280.0),
    ]) {
      await tester.pumpWidget(_host(MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
        child: Padding(
          padding: EdgeInsets.only(left: 320 - width),
          child: MessageBubble(
            message: message,
            conversationID: 'group_g',
            isSelf: false,
            maxWidth: width,
            config: config,
            messageListStore: store,
            replyQuote: quoted ? MessageQuoteInfo(msgID: 'source') : null,
            reactionBar: reacted
                ? const ChatMessageReactionList(entries: [Text('表情回复')])
                : null,
          ),
        ),
      )));
      expect(tester.takeException(), isNull);
      // 引用摘要自带外框，即便没有表情，语音条也要保留回应底色。
      final hasFrame = quoted || reacted;
      expect(frame, hasFrame ? findsOneWidget : findsNothing);
      final colors = tester.element(voice).appColors;
      final body = tester.widget<Container>(
          find.descendant(of: voice, matching: find.byType(Container)).first);
      expect(
          (body.decoration as BoxDecoration).color,
          hasFrame
              ? colors.chatMessageReactionBackground(isSelf: false)
              : colors.chatIncomingBubble);
      expect(find.text('表情回复'), reacted ? findsOneWidget : findsNothing);
      // 红点保留在播放区域与转换入口之间，不得滑到回复下方。
      expect(unheard, findsOneWidget);
      expect(tester.getCenter(unheard).dy, tester.getCenter(voice).dy);
      expect(tester.getRect(unheard).left,
          greaterThan(tester.getRect(voice).right));
      expect(find.text('转文字').hitTestable(), findsOneWidget);
      originalSize ??= tester.getSize(voice);
      if (hasFrame) {
        // 播放器仍按原尺寸布局，整行放不下时仅缩放显示，胶囊不随之缩小。
        final outer = tester.getRect(frame);
        final player = tester.getRect(voice);
        final end = tester.getRect(control('chat.voice.convert.voice')).right;
        expect(tester.getSize(voice), originalSize);
        final row = tester.getSize(find.byType(SoundMessageWidget));
        final scale = ((width - 20) / row.width).clamp(0.0, 1.0);
        expect(player.width, closeTo(originalSize.width * scale, 0.01));
        expect(player.height, closeTo(originalSize.height * scale, 0.01));
        expect(player.left - outer.left, closeTo(10, 0.01));
        expect(outer.right - end, closeTo(10, 0.01));
        if (!quoted) expect(player.top - outer.top, 10);
        if (reacted) {
          final reaction = tester.getRect(find.text('表情回复'));
          expect(reaction.left, closeTo(player.left, 0.01));
          expect(reaction.top - player.bottom, closeTo(8, 0.01));
          expect(outer.bottom - reaction.bottom, closeTo(10, 0.01));
        } else {
          expect(outer.bottom - player.bottom, 10);
        }
      }
    }

    // 双头像进一步挤压正文，旧引用还限制了外框宽度。按实际绘制坐标核对缩放后的点击区。
    for (final legacyQuote in [false, true]) {
      final incoming = MessageInfo(
        msgID: 'voice',
        conversationType: ConversationType.group,
        messageType: MessageType.audio,
        status: MessageStatus.sendSuccess,
        messagePayload: AudioMessagePayload(audioDuration: 60),
        quoteInfo: legacyQuote ? MessageQuoteInfo(msgID: 'source') : null,
        reactionList: [MessageReaction(reactionID: 'like', totalUserCount: 2)],
      );
      await tester.pumpWidget(_host(MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
        child: MessageItem(
          message: incoming,
          conversationID: 'group_g',
          isGroup: true,
          isHighlighted: false,
          maxWidth: 288,
          horizontalPadding: 16,
          messageListStore: store,
          config: const ChatMessageListConfig(
            alignment: 'two-sided',
            isShowLeftAvatar: true,
            isShowRightAvatar: true,
            textBubbleCornerRadius: 9,
          ),
        ),
      )));
      expect(tester.takeException(), isNull);
      final outer = tester.getRect(frame);
      final player = tester.getRect(voice);
      final convert = control('chat.voice.convert.voice');
      final reaction = control('tim.reaction.native.voice.emoji.like');
      expect(outer.width, closeTo(legacyQuote ? 288 * 0.7 : 208, 0.01));
      expect(player.left - outer.left, closeTo(10, 0.01));
      expect(outer.right - tester.getRect(convert).right, closeTo(10, 0.01));
      expect(tester.getCenter(unheard).dy, closeTo(player.center.dy, 0.01));
      expect(tester.getRect(reaction).left, closeTo(player.left, 0.01));
      expect(tester.getRect(reaction).top - player.bottom, closeTo(8, 0.01));
      expect(voice.hitTestable(), findsOneWidget);
      expect(convert.hitTestable(), findsOneWidget);
      expect(reaction.hitTestable(), findsOneWidget);
    }
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  testWidgets('语音回应逐条跟随实际气泡方向，兼容引用和回复详情的对齐设置', (tester) async {
    // 固定收发身份时切换方向，验证列表配置及回复详情的优先级。
    const replies = ChatMessageReactionList(entries: [
      SizedBox(width: 48, height: 22),
      SizedBox(width: 128, height: 22),
    ]);
    final message = _voice(2)..isSentBySelf = true;
    for (final (alignment, quoted, detail, right) in [
      ('left', false, false, false),
      ('right', false, false, true),
      ('left', true, false, false),
      ('two-sided', true, false, true),
      ('right', false, true, false),
    ]) {
      await tester.pumpWidget(_host(MessageBubble(
        message: message,
        conversationID: 'c2c_peer',
        isSelf: true,
        maxWidth: 320,
        config: ChatMessageListConfig(alignment: alignment),
        messageListStore: null,
        replyDetail: detail ? (receipt: null) : null,
        replyQuote: quoted
            ? MessageQuoteInfo(
                msgID: 'source',
                status: MessageStatus.sendSuccess,
                messageType: MessageType.text,
                messagePayload: TextMessagePayload(text: '比语音和全部表情回复都宽的引用原文'),
              )
            : null,
        reactionBar: replies,
      )));
      expect(tester.takeException(), isNull);
      final frame = tester.getRect(find.byType(MessageBubble));
      final voice = tester.getRect(find.byType(SoundMessageWidget));
      final chips = find.descendant(
          of: find.byWidget(replies), matching: find.byType(SizedBox));
      expect(chips, findsNWidgets(2));
      // 既要对齐语音和整组回应，也要让较短的那条跟随同一边缘。
      for (final item in [
        voice,
        tester.getRect(chips.first),
        tester.getRect(chips.last)
      ]) {
        expect(right ? frame.right - item.right : item.left - frame.left, 10);
      }
      expect(tester.getTopLeft(chips.first).dy - voice.bottom, 8);
      expect(frame.bottom - tester.getBottomLeft(chips.last).dy, 10);
    }
  });

  testWidgets('普通只读聊天仍拦截语音点击', (tester) async {
    final calls = _recordPlayback();
    await tester.pumpWidget(_host(MessageItem(
      message: _voice(2),
      conversationID: 'c2c_peer',
      isGroup: false,
      maxWidth: 358,
      messageListStore: MessageListStore.create(conversationID: 'c2c_peer'),
      isHighlighted: false,
      config: const ChatMessageListConfig(previewOnly: true),
    )));
    expect(find.text('2″'), findsOneWidget);
    expect(find.text('2″').hitTestable(), findsNothing);
    await tester.tapAt(tester.getCenter(find.text('2″')));
    await tester.pump();
    expect(calls, isEmpty);
  });

  testWidgets('已读回执中的语音预览使用秒数，缺少载荷时保留标签', (tester) async {
    final store = MessageListStore.create(conversationID: 'group_g');
    for (final seconds in [60, 0, null]) {
      final voice = _voice(seconds ?? 0, conversation: ConversationType.group);
      if (seconds == null) voice.messagePayload = null;
      await tester.pumpWidget(_host(MessageReadReceiptView(
        key: ValueKey(seconds),
        message: voice,
        messageListStore: store,
        messageActionStore: _ReceiptActions(voice),
      )));
      await tester.pump();
      expect(find.text(seconds == 60 ? '[语音] 60″' : '[语音]'), findsOneWidget);
    }
  });

  testWidgets('单聊语音按时长扩展并独立显示红点、转换、过期状态', (tester) async {
    final state = AsrDisplayManager();
    final bubble = GlobalKey();
    Widget body(int seconds) => _host(SoundMessageWidget(
        message: _voice(seconds),
        isSelf: false,
        maxWidth: 390,
        bubbleKey: bubble,
        config: ChatMessageListConfig(),
        conversationID: 'c2c_peer',
        asrDisplayManager: state,
        onConvertToText: () {}));
    await tester.pumpWidget(body(2));
    expect(find.text('2″'), findsOneWidget);
    final shortSize = tester.getSize(find.byKey(bubble));
    expect(shortSize.width, greaterThanOrEqualTo(80));
    expect(shortSize.width, lessThan(182));
    expect(shortSize.height, 40);
    expect(
        find.bySemanticsIdentifier('chat.voice.unheard.voice'), findsOneWidget);
    expect(find.text('转文字'), findsOneWidget);
    await tester.pumpWidget(body(60));
    expect(tester.getSize(find.byKey(bubble)), const Size(182, 40));
    expect(find.text('60″'), findsOneWidget);
    state.markPlayed('voice');
    await tester.pump();
    expect(
        find.bySemanticsIdentifier('chat.voice.unheard.voice'), findsNothing);
    state.setExpired('voice');
    await tester.pump();
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('转文字'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('识别附件展示等待、失败和缓存正文，失败仍保留可重试状态', (tester) async {
    Widget body({bool loading = false, bool failed = false, String? text}) =>
        _host(AsrAttachmentBubble(
            message: _voice(2, asr: text),
            isSelf: false,
            maxWidth: 390,
            isConverting: loading,
            isFailed: failed));
    await tester.pumpWidget(body(loading: true));
    expect(find.text('正在识别'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(body(failed: true));
    expect(find.text('无法识别'), findsOneWidget);
    expect(find.byIcon(AppIcons.triangleAlert), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(body(text: '缓存识别正文'));
    expect(find.text('缓存识别正文'), findsOneWidget);
    expect(find.text('无法识别'), findsNothing);
  });

  testWidgets('语音声波和时长跟随气泡左右位置，底色与转文字仍取决于发送者', (tester) async {
    for (final (alignment, self) in [('left', true), ('right', false)]) {
      final key = GlobalKey();
      await tester.pumpWidget(_host(SoundMessageWidget(
        message: _voice(12)..isSentBySelf = self,
        isSelf: self,
        maxWidth: 390,
        bubbleKey: key,
        config: ChatMessageListConfig(alignment: alignment),
        conversationID: 'c2c_peer',
        onConvertToText: () {},
      )));
      final wave = find.byIcon(AppIcons.voice);
      final label = find.text('12″');
      final right = alignment == 'right';
      expect(tester.renderObject(wave).getTransformTo(null).entry(0, 0),
          right ? -1.0 : 1.0);
      expect(tester.getCenter(wave).dx > tester.getCenter(label).dx, right);
      final bubble = tester.widget<Container>(find.byKey(key));
      final colors = tester.element(wave).appColors;
      expect((bubble.decoration as BoxDecoration).color,
          self ? colors.chatOutgoingBubble : colors.chatIncomingBubble);
      expect(find.text('转文字'), self ? findsNothing : findsOneWidget);
    }
  });

  testWidgets('群聊收发语音复用单聊主气泡尺寸和状态区', (tester) async {
    for (final isSelf in [false, true]) {
      Size? directSize;
      for (final type in [ConversationType.c2c, ConversationType.group]) {
        final bubble = GlobalKey();
        await tester.pumpWidget(_host(SoundMessageWidget(
          message: _voice(60, conversation: type),
          isSelf: isSelf,
          maxWidth: 390,
          bubbleKey: bubble,
          config: const ChatMessageListConfig(),
          conversationID: type == ConversationType.group ? 'group_g' : 'c2c_p',
          onConvertToText: () {},
        )));
        final size = tester.getSize(find.byKey(bubble));
        expect(size, directSize ?? const Size(182, 40));
        directSize ??= size;
        expect(find.text('60″'), findsOneWidget);
        final voice = find.byIcon(AppIcons.voice);
        final duration = find.text('60″');
        expect(voice, findsOneWidget);
        expect(tester.renderObject(voice).getTransformTo(null).entry(0, 0),
            isSelf ? -1.0 : 1.0);
        expect(
            tester.getCenter(voice).dx,
            isSelf
                ? greaterThan(tester.getCenter(duration).dx)
                : lessThan(tester.getCenter(duration).dx));
        expect(find.bySemanticsIdentifier('chat.voice.unheard.voice'),
            isSelf ? findsNothing : findsOneWidget);
        expect(find.text('转文字'), isSelf ? findsNothing : findsOneWidget);
      }
    }
    await tester.pumpWidget(const SizedBox());
  });

  for (final (type, isSelf, seconds) in [
    (ConversationType.c2c, false, 2),
    (ConversationType.group, true, 60),
    (ConversationType.unknown, false, 15),
  ]) {
    testWidgets('合并记录的 ${type.name} 语音气泡和聊天窗口一致', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final isGroup = type == ConversationType.group;
      final conversationId = isGroup ? 'group_g' : 'c2c_peer';
      final source = MessageListStore.create(conversationID: conversationId);
      final voice = _voice(seconds, conversation: type)..isSentBySelf = isSelf;
      final icon = find.byIcon(AppIcons.voice);
      final duration = find.text('$seconds″');
      Finder bubble(Finder button) => find
          .descendant(
            of: button,
            matching: find.byType(Container),
          )
          .first;

      await tester.pumpWidget(_host(MessageItem(
        message: voice,
        conversationID: conversationId,
        isGroup: isGroup,
        maxWidth: 358,
        messageListStore: source,
        isHighlighted: false,
        config: const ChatMessageListConfig(),
      )));
      final chatBubble =
          bubble(find.bySemanticsIdentifier('chat.voice.bubble.voice'));
      final size = tester.getSize(chatBubble);
      final decoration = tester.widget<Container>(chatBubble).decoration;
      final iconOffset = tester.getCenter(icon) - tester.getTopLeft(chatBubble);
      final labelOffset =
          tester.getCenter(duration) - tester.getTopLeft(chatBubble);

      await tester.pumpWidget(_host(MergedMessageDetailPage.preview(
        messages: [voice],
        title: '合并会话记录',
        messageListStore: source,
      )));
      await tester.pumpAndSettle();

      expect(duration, findsOneWidget);
      final recordButton =
          find.bySemanticsIdentifier('tim.record.message.voice');
      expect(recordButton, findsOneWidget);
      expect(
          tester
              .getSemantics(recordButton)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue);
      final recordBubble = bubble(recordButton);
      expect(tester.getSize(recordBubble), size);
      expect(tester.widget<Container>(recordBubble).decoration, decoration);
      final origin = tester.getTopLeft(recordBubble);
      expect(tester.getCenter(icon) - origin, iconOffset);
      expect(tester.getCenter(duration) - origin, labelOffset);
      expect(tester.renderObject(icon).getTransformTo(null).entry(0, 0),
          isSelf ? -1.0 : 1.0);
      expect(
          find.bySemanticsIdentifier('chat.voice.unheard.voice'), findsNothing);
      expect(find.text('转文字'), findsNothing);
      expect(
          tester
              .widget<SoundMessageWidget>(find.byType(SoundMessageWidget))
              .onLongPress,
          isNull);
    });
  }

  testWidgets('单聊语音从未读变为已读时回执都在左下角，发送提示保留在右侧', (tester) async {
    final message = _voice(2)
      ..isSentBySelf = true
      ..needReadReceipt = true;
    Future<void> show() => tester.pumpWidget(_host(MessageItem(
          message: message,
          conversationID: 'c2c_peer',
          messageListStore: null,
          isHighlighted: false,
          config: const ChatMessageListConfig(enableReadReceipt: true),
        )));
    final bubble = find.byType(SoundMessageWidget);
    final read = find.byIcon(AppIcons.read);
    final unread = find.byIcon(AppIcons.unread);

    for (final isRead in [false, true]) {
      message.readReceiptInfo = MessageReceipt(isPeerRead: isRead);
      await show();
      final indicator = isRead ? read : unread;
      final receipt = tester.getRect(indicator);
      expect(
          tester.widget<Icon>(indicator).semanticLabel, isRead ? '已读' : '未读');
      expect(receipt.right, lessThan(tester.getRect(bubble).left));
      expect(receipt.bottom, closeTo(tester.getRect(bubble).bottom, 0.01));
      expect(isRead ? unread : read, findsNothing);
    }

    message
      ..needReadReceipt = false
      ..readReceiptInfo = null;
    await show();
    expect(read, findsNothing);
    expect(unread, findsNothing);

    // 发送进度和失败提示不属于阅读回执，仍留在气泡与头像之间。
    message.status = MessageStatus.sending;
    await show();
    expect(tester.getRect(find.byType(CircularProgressIndicator)).left,
        greaterThan(tester.getRect(bubble).right));
    message.status = MessageStatus.sendFail;
    await show();
    final retry = find.bySemanticsIdentifier('tim.message.retry.voice');
    expect(
        tester.getRect(retry).left, greaterThan(tester.getRect(bubble).right));
    expect(read, findsNothing);
    expect(unread, findsNothing);
  });

  testWidgets('群聊己方语音回执位于气泡左下角', (tester) async {
    const conversationId = 'group_g';
    const receiptKey = ValueKey('group-voice-receipt');
    final message = MessageInfo(
      msgID: 'group-voice',
      conversationType: ConversationType.group,
      messageType: MessageType.audio,
      messagePayload: AudioMessagePayload(audioDuration: 2),
      isSentBySelf: true,
      status: MessageStatus.sendSuccess,
      needReadReceipt: true,
    );
    await tester.pumpWidget(_host(MessageItem(
      message: message,
      conversationID: conversationId,
      isGroup: true,
      messageListStore: MessageListStore.create(conversationID: conversationId),
      isHighlighted: false,
      config: ChatMessageListConfig(
        enableReadReceipt: true,
        groupReadReceiptBuilder: (_, __, ___) =>
            const SizedBox(key: receiptKey, width: 18, height: 18),
      ),
    )));
    final receipt = tester.getRect(find.byKey(receiptKey));
    final bubble = tester.getRect(find.byType(SoundMessageWidget));
    expect(receipt.right, lessThan(bubble.left));
    expect(receipt.bottom, closeTo(bubble.bottom, 0.01));
  });

  testWidgets('群聊长按语音提供播放方式，可以隐藏和恢复已有识别结果', (tester) async {
    final state = AsrDisplayManager();
    addTearDown(state.dispose);
    const conversationId = 'group_g';
    final store = MessageListStore.create(conversationID: conversationId);
    var items = <MessageMenuItem>[];
    await tester.pumpWidget(_host(MessageActionsScope(
      config: null,
      onMessagesChanged: (_) {},
      showActions: (_, __, ___, actions, ____) => items = actions,
      child: MessageBubble(
        message: _voice(2, conversation: ConversationType.group, asr: '识别正文'),
        isSelf: false,
        maxWidth: 310,
        conversationID: conversationId,
        messageListStore: store,
        asrDisplayManager: state,
        config: const ChatMessageListConfig(),
      ),
    )));
    final bubble = find.text('2″');
    await tester.longPress(bubble);
    expect(items.singleWhere((item) => item.id == 'audio-route').title, '听筒播放');
    final cancel = items.singleWhere((item) => item.id == 'voice-text');
    expect(cancel.title, '取消转文字');
    cancel.onTap!();
    await tester.pump();
    expect(state.isHidden('voice'), isTrue);

    await tester.longPress(bubble);
    final restore = items.singleWhere((item) => item.id == 'voice-text');
    expect(restore.title, '语音转文字');
    restore.onTap!();
    await tester.pump();
    expect(state.isHidden('voice'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('语音路由和转文字在撤回分组之前，点击回调只执行一次', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var route = 0;
    var close = 0;
    await tester.pumpWidget(_host(MediaQuery(
      data: const MediaQueryData(
          size: Size(390, 844), viewPadding: EdgeInsets.only(bottom: 34)),
      child: Align(
          alignment: Alignment.bottomCenter,
          child: MessageActionSheet(items: [
            MessageMenuItem(
                id: 'audio-route', title: '听筒播放', onTap: () => route++),
            MessageMenuItem(id: 'voice-text', title: '语音转文字', onTap: () {}),
            MessageMenuItem(id: 'recall', title: '撤回', onTap: () {}),
          ], onClose: () => close++, onBounds: (_) {})),
    )));
    await tester.pump();
    expect(find.byIcon(AppIcons.format), findsOneWidget);
    expect(find.byIcon(AppIcons.text), findsNothing);
    expect(tester.getSize(find.byType(MessageActionSheet)).height,
        closeTo(217, .01));
    expect(
        844 -
            tester
                .getBottomRight(
                    find.bySemanticsIdentifier('tim.message.action.recall'))
                .dy,
        closeTo(34, .01));
    expect(tester.getTopLeft(find.text('听筒播放')).dy,
        lessThan(tester.getTopLeft(find.text('语音转文字')).dy));
    expect(tester.getTopLeft(find.text('语音转文字')).dy,
        lessThan(tester.getTopLeft(find.text('撤回')).dy));
    await tester.tap(find.text('听筒播放'));
    expect(route, 1);
    expect(close, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('麦克风权限提示复用公共弹窗，有取消与设置操作', (tester) async {
    var confirmed = false;
    await tester.pumpWidget(_host(Builder(
      builder: (context) => Permission.buildSettingsPrompt(
        context,
        PermissionType.microphone,
        onCancel: () => fail('不能在确认时触发取消'),
        onConfirm: () => confirmed = true,
      ),
    )));
    expect(find.text('麦克风权限未开启'), findsOneWidget);
    expect(find.bySemanticsIdentifier('app.permission.cancel'), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('app.permission.confirm'));
    expect(confirmed, isTrue);
  });

  test('显示状态按当前列表隔离，重试清除失败并重新显示，清理不删SDK正文', () {
    final state = AsrDisplayManager();
    state.setFailed('a', true);
    state.hide('a');
    state.setConverting('a', true);
    expect(state.hasFailed('a'), isFalse);
    expect(state.isHidden('a'), isFalse);
    expect(state.isConverting('a'), isTrue);
    state.setExpired('a');
    expect(state.wasPlayed('a'), isTrue);
    expect(state.isConverting('a'), isFalse);
    state.clear();
    expect(state.wasPlayed('a'), isFalse);
    expect(state.isExpired('a'), isFalse);
    state.dispose();
  });
}
