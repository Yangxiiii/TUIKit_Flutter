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

void main() {
  testWidgets('合并预览支持暂停、续播、切换、退出停止且不清除来源未播放标记', (tester) async {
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
