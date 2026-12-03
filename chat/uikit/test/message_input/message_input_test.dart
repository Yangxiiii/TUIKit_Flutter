import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_core/app_core.dart';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageRoute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart' hide IconButton;
import 'package:tencent_chat_uikit/src/message_input/mention/mention_text_editing_controller.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/message_clipboard.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/rich_content_editor_sheet.dart';
import 'package:tencent_chat_uikit/src/message_input/utils/image_size_reader.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_resender.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_video_preview.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker_platform.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_conversation_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_friendship_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_manager.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_message_manager.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_callback.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_conversation.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_conversation_result.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_message.dart';
import 'package:tencent_cloud_chat_sdk/enum/offlinePushInfo.dart' as sdk_model;
import 'package:tencent_cloud_chat_sdk/models/v2_tim_msg_create_info_result.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

void main() {
  final videoDurationIcon = find.descendant(
    of: find.byType(RichContentVideoPreview),
    matching: find.byIcon(AppIcons.cameraOn),
  );
  late V2TIMManager original;
  late _Sdk sdk;
  setUp(() {
    original = TencentImSDKPlugin.v2TIMManager;
    sdk = _Sdk();
    TencentImSDKPlugin.v2TIMManager = sdk;
  });
  tearDown(() => TencentImSDKPlugin.v2TIMManager = original);

  Future<void> mount(WidgetTester tester,
          {RichContentAttachmentUploader? uploader,
          ChatMessageReplyConfig? replyConfig,
          ChatMentionPicker? mentionPicker,
          ChatFileSelector? fileSelector,
          ChatMediaSender? mediaSender,
          String conversationID = 'c2c_test',
          Widget? message,
          bool voicePreview = false,
          bool sendMuted = false}) =>
      tester.pumpWidget(
        MaterialApp(
          builder: AppDialog.init(),
          theme: AppThemeFactory.create(
            const AppNormalColorScheme(),
            Brightness.light,
          ),
          home: Scaffold(
            body: Column(children: [
              if (message != null) message,
              const Spacer(),
              MessageInput(
                conversationID: conversationID,
                sendMuted: sendMuted,
                replyConfig: replyConfig,
                config: ChatMessageInputConfig(
                    actionGuard: ActionGuard(),
                    mentionPicker: mentionPicker,
                    fileSelector: fileSelector,
                    mediaSender: mediaSender,
                    previewVoiceBeforeSend: voicePreview,
                    enableReadReceipt: false,
                    richContentAttachmentUploader: uploader),
              )
            ]),
          ),
        ),
      );

  testWidgets('长按群成员头像保留原草稿，成员退群后撤销长按入口', (tester) async {
    const conversation = 'group_test';
    final memberIds = ValueNotifier<Set<String>>({'member'});
    addTearDown(memberIds.dispose);
    String? openedContact;
    final message = MessageInfo(
      msgID: 'avatar-message',
      conversationType: ConversationType.group,
      from: MessageSenderInfo(userID: 'member', nickname: '小张'),
      messageType: MessageType.text,
      messagePayload: TextMessagePayload(text: '测试消息'),
    );
    await mount(tester,
        conversationID: conversation,
        mentionPicker: (_) async => throw StateError('头像长按不应弹出选人'),
        message: ValueListenableBuilder<Set<String>>(
          valueListenable: memberIds,
          builder: (context, ids, child) => MessageItem(
            message: message,
            conversationID: conversation,
            isGroup: true,
            maxWidth: 350,
            messageListStore: null,
            isHighlighted: false,
            config: ChatMessageListConfig(
              alignment: AppBuilder.MESSAGE_ALIGNMENT_RIGHT,
              avatarMentionMemberIds: ids,
            ),
            onUserClick: (userID) => openedContact = userID,
            onUserLongPress: (userID, displayName) => tester
                .state<MessageInputState>(find.byType(MessageInput))
                .insertMention(userID: userID, displayName: displayName),
          ),
        ));
    sdk.conversations.completeDraft('');
    await tester.pumpAndSettle();
    final avatar =
        find.bySemanticsIdentifier('tim.message.avatar.avatar-message');
    expect(
        tester
            .getSemantics(avatar)
            .getSemanticsData()
            .hasAction(SemanticsAction.longPress),
        isTrue);
    await tester.longPress(avatar);
    await tester.pumpAndSettle();
    final field =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField));
    final input = field.controller! as MentionTextEditingController;
    expect(input.text, '@小张 ');
    expect(field.focusNode!.hasFocus, isTrue);

    input.value = const TextEditingValue(
      text: '@小张 草稿',
      selection: TextSelection(baseOffset: 6, extentOffset: 4),
    );
    await tester.pump();
    await tester.longPress(avatar);
    await tester.pumpAndSettle();
    expect(input.text, '@小张 草稿@小张 ');
    expect(
        input.mentionsIn(0, input.text.length).map((mention) => mention.userID),
        ['member', 'member']);

    memberIds.value = const {'another-member'};
    await tester.pumpAndSettle();
    expect(avatar, findsNothing);
    final historicalAvatar = find.byWidgetPredicate(
      (widget) => widget is Avatar && widget.userID == 'member',
    );
    await tester.longPress(historicalAvatar);
    await tester.pumpAndSettle();
    expect(input.text, '@小张 草稿@小张 ');
    await tester.tap(historicalAvatar);
    expect(openedContact, 'member');
  });

  testWidgets('群聊两个 @ 入口都能打开全屏选人并回填原编辑器', (tester) async {
    await mount(tester,
        conversationID: 'group_test',
        mentionPicker: (context) => Navigator.of(context, rootNavigator: true)
                .push(CupertinoPageRoute<List<MentionInfo>>(
              fullscreenDialog: true,
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop([
                      MentionInfo(
                          userID: 'member', displayName: '小张', startIndex: 0),
                    ]),
                    child: const Text('选择小张'),
                  ),
                ),
              ),
            )));
    sdk.conversations.completeDraft('');
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('提及成员'));
    await tester.pumpAndSettle();
    final choose = find.text('选择小张');
    expect(choose.hitTestable(), findsOneWidget);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    final normalField = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(normalField.controller!.text, '@小张 ');

    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = find.byType(RichContentEditorSheet);
    final editorState = tester.state(editor);
    final editorMention = find.descendant(
      of: find.byKey(const Key('rich_content_overlay_toolbar')),
      matching: find.byTooltip('提及成员'),
    );
    await tester.tap(editorMention);
    await tester.pumpAndSettle();
    expect(choose.hitTestable(), findsOneWidget);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    expect(tester.state(editor), same(editorState));
    final richField = tester.widget<ExtendedTextField>(find
        .descendant(of: editor, matching: find.byType(ExtendedTextField))
        .last);
    expect(richField.controller!.text, '@小张 @小张 ');

    await tester.tap(editorMention);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.state(editor), same(editorState));
    expect(richField.controller!.text, '@小张 @小张 ');
  });

  Future<void> enter(WidgetTester tester, String text) async {
    if (find.byType(ExtendedTextField).evaluate().isEmpty) {
      await tester.tap(find.textContaining('发送给 '));
      await tester.pump();
    }
    final input =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField).first);
    input.controller!.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    await tester.pump();
  }

  Future<String> createPreview(WidgetTester tester) async {
    late Directory directory;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('send_media_');
      await File('${directory.path}/preview.png').writeAsBytes(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQcHnxHwAEAAJEfJjuTwAAAABJRU5ErkJggg=='));
    });
    addTearDown(() => directory.deleteSync(recursive: true));
    return '${directory.path}/preview.png';
  }

  IconButton sendButton(WidgetTester tester) =>
      tester.widget<IconButton>(find.ancestor(
        of: find.descendant(
            of: find.byKey(const Key('message_input_shared_toolbar')),
            matching: find.byIcon(AppIcons.send1)),
        matching: find.byType(IconButton),
      ));

  testWidgets('禁言时底部输入失去焦点和点击能力，解禁后保留草稿', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '保留这条草稿');
    expect(sendButton(tester).onPressed, isNotNull);

    await mount(tester, sendMuted: true);
    await tester.pumpAndSettle();
    final muted = find.bySemanticsIdentifier('tim.input.muted');
    expect(muted, findsOneWidget);
    expect(find.descendant(of: muted, matching: find.byType(ColorFiltered)),
        findsOneWidget);
    expect(sendButton(tester).onPressed, isNull);
    expect(find.byIcon(AppIcons.send1).hitTestable(), findsNothing);
    final field =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField));
    expect(field.focusNode!.hasFocus, isFalse);

    await mount(tester);
    await tester.pumpAndSettle();
    expect(muted, findsNothing);
    expect(sendButton(tester).onPressed, isNotNull);
    expect(field.controller!.text, '保留这条草稿');
  });

  for (final route in [
    '输入框菜单',
    '系统键盘剪贴板',
    '系统键盘图片',
    '系统键盘纯富文本',
    '外部同名剪贴板',
  ]) {
    testWidgets('$route 在原选区恢复已验证的消息内容', (tester) async {
      const channel = MethodChannel('tencent_chat_uikit');
      final messenger = tester.binding.defaultBinaryMessenger;
      final isImage = route == '系统键盘图片';
      final isRichTextOnly = route == '系统键盘纯富文本';
      String? token;
      var reads = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'writeMessageClipboard') {
          final preview = isImage
              ? '[图片]'
              : isRichTextOnly
                  ? '加粗、斜体'
                  : '加粗\n[视频]';
          expect(call.arguments['text'], preview);
          token = call.arguments['token'] as String;
          return null;
        }
        reads++;
        return token;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await mount(tester);
      sdk.conversations.completeDraft('');
      await tester.pump();
      await enter(tester, '前删后');
      final field = tester.widget<ExtendedTextField>(
          find.byKey(const Key('message_input_text_field')));
      field.focusNode!.requestFocus();
      field.controller!.selection =
          const TextSelection(baseOffset: 1, extentOffset: 2);
      await tester.pump();
      final copied = CopiedChatMessage.fromMessage(MessageInfo(
        messagePayload: isImage
            ? ImageMessagePayload(
                originalImagePath: await createPreview(tester),
                originalImageWidth: 120,
                originalImageHeight: 60,
              )
            : CustomMessagePayload(
                customData: RichContentMessage([
                  if (isRichTextOnly)
                    const RichTextBlock('**加粗**、*斜体*')
                  else ...const [
                    RichTextBlock('**加粗**'),
                    RichFileBlock(
                        'https://example.com/a.mp4', 'a.mp4', 10, 'video/mp4',
                        width: 120, height: 60, videoDuration: 232),
                  ],
                ]).toCustomData(),
              ),
      ))!;
      await MessageClipboard.copy(copied, 'c2c_test');
      final previewText = '前${copied.preview}后';
      if (route == '输入框菜单') {
        final editable = tester.state<ExtendedEditableTextState>(
            find.byType(ExtendedEditableText));
        editable.clipboardStatus.value = ClipboardStatus.pasteable;
        expect(editable.showToolbar(), isTrue);
        await tester.pumpAndSettle();
        expect(find.bySemanticsIdentifier('tim.input.clipboard.paste'),
            findsOneWidget);
        await tester.tap(find.text('Paste'));
      } else {
        if (route == '外部同名剪贴板') token = null;
        // 系统键盘不调用输入框菜单，而是一次提交替换后的正文和光标。
        tester.testTextInput.updateEditingValue(TextEditingValue(
          text: previewText,
          selection: TextSelection.collapsed(offset: previewText.length - 1),
        ));
      }
      if (isImage) {
        // 文件解码等待实际 I/O，只测输入框已挂载图片，避免占位动画无限等待。
        await tester.pump();
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
      }
      expect(reads, 1);
      if (route == '外部同名剪贴板') {
        expect(field.controller!.text, previewText);
        expect(videoDurationIcon, findsNothing);
      } else if (isRichTextOnly) {
        expect(field.controller!.text, '前**加粗**、*斜体*后');
        final fieldContext =
            tester.element(find.byKey(const Key('message_input_text_field')));
        final span = field.specialTextSpanBuilder!.build(
          field.controller!.text,
          textStyle: DefaultTextStyle.of(fieldContext).style,
        );
        final styles = <String, TextStyle?>{};
        span.visitChildren((child) {
          if (child is TextSpan && child.text != null) {
            styles[child.text!] = child.style;
          }
          return true;
        });
        expect(styles['加粗']?.fontWeight, FontWeight.bold);
        expect(styles['斜体']?.fontStyle, FontStyle.italic);
      } else if (isImage) {
        expect(field.controller!.text, '前${richContentAttachmentToken(1)}后');
        expect(find.byKey(const Key('rich_content_inline_image_1')),
            findsOneWidget);
      } else {
        expect(
            field.controller!.text, '前**加粗**${richContentAttachmentToken(1)}后');
        expect(videoDurationIcon, findsOneWidget);
        expect(find.text('3:52'), findsOneWidget);
      }
      if (!isImage) expect(sendButton(tester).onPressed, isNotNull);
    });
  }

  testWidgets('单个及多个纯表情调用SDK表情消息，混合正文仍调用文本消息', (tester) async {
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
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    for (final source in [
      '[ZDEmoji_Like]',
      '[ZDEmoji_Like][ZDEmoji_Smile]',
      '你好[ZDEmoji_Like]',
      '[ZDEmoji_Unknown]',
    ]) {
      final faces = sdk.messages.faceMessages.length;
      await enter(tester, source);
      await tester
          .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.send'));
      await tester.pump();
      if (EmojiManager.isOnlyEmojis(source)) {
        expect(sdk.messages.faceMessages.length, faces + 1);
        expect(sdk.messages.faceMessages.last, (index: 0, data: source));
      } else {
        expect(sdk.messages.faceMessages.length, faces);
        expect(sdk.messages.textMessages.last, source);
      }
      sdk.messages.completeSend();
      await tester.pump();
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('纯表情富文本草稿不再编码成自定义富文本消息', (tester) async {
    EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
      EmojiPickerModelItem(
          name: '[ZDEmoji_Like]',
          label: '点赞',
          path: 'call_assets/handsfree_on.png'),
    ]);
    await mount(tester);
    sdk.conversations.completeDraft(const RichContentDraft(
      blocks: [RichContentDraftTextBlock(1, '[ZDEmoji_Like]')],
    ).toPersistedString());
    await tester.pump();
    await tester
        .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.send'));
    await tester.pump();
    expect(sdk.messages.faceMessages, [(index: 0, data: '[ZDEmoji_Like]')]);
    expect(sdk.messages.customData, isEmpty);
    sdk.messages.completeSend();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('权限等待期间松手或离开后，不补启动原生采音', (tester) async {
    // 共享硬件队列属于同一应用会话，两个场景在同一测试Zone中逐次释放。
    for (final leavePage in [false, true]) {
      sdk = _Sdk();
      TencentImSDKPlugin.v2TIMManager = sdk;
      const permissionChannel = MethodChannel('atomic_x/permission');
      const playerChannel = MethodChannel('tencent_chat_uikit/audio_player');
      const recorderChannel =
          MethodChannel('tencent_chat_uikit/audio_recorder');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final permission = Completer<String>();
      var checks = 0;
      var playerCalls = 0;
      var starts = 0;
      messenger.setMockMethodCallHandler(permissionChannel, (_) async {
        checks++;
        return permission.future;
      });
      messenger.setMockMethodCallHandler(playerChannel, (_) async {
        playerCalls++;
        return null;
      });
      messenger.setMockMethodCallHandler(recorderChannel, (call) async {
        if (call.method == 'startRecord') starts++;
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(permissionChannel, null);
        messenger.setMockMethodCallHandler(playerChannel, null);
        messenger.setMockMethodCallHandler(recorderChannel, null);
      });
      await mount(tester, voicePreview: true);
      sdk.conversations.completeDraft('');
      await tester.pump();
      await tester.tap(find.byTooltip('切换语音输入'));
      await tester.pump();
      final gesture = await tester.startGesture(
          tester.getCenter(find.bySemanticsIdentifier('chat.voice.hold')));
      await tester.pumpAndSettle();
      expect(checks, 1, reason: '共享播放器停止调用数：$playerCalls');
      if (leavePage) await tester.pumpWidget(const SizedBox());
      await gesture.up();
      permission.complete('granted');
      await tester.pump(const Duration(seconds: 3));
      expect(starts, 0);
      expect(
          find.bySemanticsIdentifier('chat.voice.preview_text'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('鸿蒙输入工具栏选择图片时收起键盘并保留聊天草稿', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '保留这段草稿');
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pump();
    expect(field.focusNode!.hasFocus, isTrue);
    tester.testTextInput.log.clear();

    await tester
        .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.album'));
    // 先检查 Flutter 已请求隐藏键盘，再卸载以避免调用测试宿主没有的鸿蒙原生相册。
    await tester.idle();
    expect(field.focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.log.map((call) => call.method),
        contains('TextInput.hide'));
    expect(field.controller!.text, '保留这段草稿');
    await tester.pumpWidget(const SizedBox.shrink());
    // 鸿蒙 Flutter 在视口位移动画后保留 500 毫秒的速度统计定时器。
    await tester.pump(const Duration(milliseconds: 500));
  }, variant: const TargetPlatformVariant({TargetPlatform.ohos}));

  testWidgets('收起富文本后相册按剩余名额追加到原草稿，拦截超额回调', (tester) async {
    const method = MethodChannel('atomic_x/album_picker');
    const events = MethodChannel('atomic_x/album_picker_events');
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final limits = <int>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() async {
      await AlbumPickerPlatform.dispose();
      messenger.setMockMethodCallHandler(method, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    messenger.setMockMethodCallHandler(method, (call) async {
      final args = call.arguments as Map;
      limits.add(args['maxCount'] as int);
      expect(args['pickMode'], 2);
      Future<void> emit(String type, [Map<String, Object?> fields = const {}]) =>
          messenger.handlePlatformMessage(
            events.name,
            codec.encodeSuccessEnvelope({
              'sessionId': args['sessionId'],
              'type': type,
              ...fields,
            }),
            (_) {},
          );

      if (limits.length == 1) {
        // 模拟原生错误地多返回一项，图片和视频仍只能追加四项。
        await emit('onPickConfirm', {
          'pickedAlbumMedias': [
            for (var id = 10; id <= 14; id++)
              {'id': id, 'mediaType': id % 2},
          ],
        });
        await emit('onMediaProcessed');
      } else {
        await emit('onCancel');
      }
      return null;
    });

    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
      find.byType(RichContentEditorSheet),
    );
    for (var id = 1; id <= 5; id++) {
      expect(editor.beginMediaPreparation(AlbumMedia(
        id: id,
        mediaType: id.isEven ? AlbumMediaType.video : AlbumMediaType.image,
      )), isNotNull);
    }
    await tester.pump();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pump();

    final album = find.bySemanticsIdentifier('tim.message_input_toolbar.album');
    final controller = tester.widget<ExtendedTextField>(
      find.byKey(const Key('message_input_text_field')),
    ).controller!;
    Iterable<RegExpMatch> tokens() =>
        richContentAttachmentTokenPattern.allMatches(controller.text);
    expect(tokens(), hasLength(5));
    await tester.tap(album);
    await tester.pump();
    expect(limits, [4]);
    expect(tokens(), hasLength(9));
    expect(sdk.messages.sentIds, isEmpty);

    await tester.tap(album);
    await tester.pump();
    expect(limits, [4]);
    final removed = tokens().last;
    controller.value = TextEditingValue(
      text: controller.text.replaceRange(removed.start, removed.end, ''),
      selection: TextSelection.collapsed(offset: removed.start),
    );
    await tester.pump();
    await tester.tap(album);
    await tester.pump();
    expect(limits, [4, 1]);
    expect(tokens(), hasLength(8));
  });

  testWidgets('表情与系统键盘在同一区域切换，焦点选区和输入连接持续保留', (tester) async {
    EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
      EmojiPickerModelItem(
          name: '[ZDEmoji_Like]',
          label: '点赞',
          path: 'call_assets/handsfree_on.png'),
    ]);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '前中后');
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    field.controller!.selection =
        const TextSelection(baseOffset: 1, extentOffset: 2);
    final focus = field.focusNode!;
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    final toolbar = find.byKey(const Key('message_input_shared_toolbar'));
    final top = tester.getRect(toolbar).bottom;
    tester.testTextInput.log.clear();
    await tester.tap(find.byTooltip('表情'));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(field.controller!.selection,
        const TextSelection(baseOffset: 1, extentOffset: 2));
    for (final inset in [200.0, 80.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pumpAndSettle();
      expect(tester.getRect(toolbar).bottom, closeTo(top, .01));
    }
    expect(tester.getSize(find.byType(EmojiPicker)).height, 320);
    expect(find.bySemanticsIdentifier('tim.emoji.send'), findsNothing);
    expect(find.bySemanticsIdentifier('tim.emoji.delete'), findsNothing);
    expect(sendButton(tester).onPressed, isNotNull);
    // 模拟隐藏IME会关闭原生连接的平台，焦点与选区仍须保留，切回时重新建立客户端。
    tester
        .state<ExtendedEditableTextState>(find.byType(ExtendedEditableText))
        .connectionClosed();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(field.controller!.selection,
        const TextSelection(baseOffset: 1, extentOffset: 2));
    final emoji = find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.properties.identifier == 'tim.emoji.insert.[ZDEmoji_Like]');
    await tester.tap(emoji);
    await tester.pumpAndSettle();
    expect(field.controller!.text, '前[ZDEmoji_Like]后');
    expect(field.controller!.selection.baseOffset, 15);
    expect(focus.hasFocus, isTrue);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.hide'),
        isTrue);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isFalse);
    expect(
        tester.testTextInput.log
            .any((call) => call.method == 'TextInput.clearClient'),
        isFalse);
    await tester.tap(find.byTooltip('显示键盘'));
    await tester.pumpAndSettle();
    for (final inset in [100.0, 200.0, 320.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(toolbar).bottom, closeTo(top, .01));
    }
    expect(find.byType(EmojiPicker), findsNothing);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isTrue);
    expect(
        tester.testTextInput.log
            .any((call) => call.method == 'TextInput.clearClient'),
        isFalse);
    expect(focus.hasFocus, isTrue);
    expect(field.controller!.selection.baseOffset, 15);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('空闲区直接打开表情不闪现系统键盘，首次输入没有额外空格', (tester) async {
    EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
      EmojiPickerModelItem(
          name: '[ZDEmoji_Like]',
          label: '点赞',
          path: 'call_assets/handsfree_on.png'),
    ]);
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    tester.testTextInput.log.clear();
    await tester.tap(find.byTooltip('表情'));
    await tester.pumpAndSettle();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isFalse);
    await tester.tap(find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.properties.identifier == 'tim.emoji.quick.[ZDEmoji_Like]'));
    await tester.pumpAndSettle();
    expect(field.controller!.text, '[ZDEmoji_Like]');
    expect(field.controller!.selection.baseOffset, 14);
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('媒体加载时收起或重开仍可完成预览，普通输入区删除占位后不被迟到结果复活', (tester) async {
    final path = await createPreview(tester);
    for (final mode in ['normal', 'reopen', 'delete']) {
      var uploads = 0;
      await mount(tester, uploader: (_) async {
        uploads++;
        return 'https://example.com/resource-$uploads';
      });
      if (mode == 'normal') sdk.conversations.completeDraft('');
      await tester.pump();
      await tester.tap(find.byKey(const Key('open_rich_content_editor')));
      await tester.pumpAndSettle();
      final editor = tester.state<RichContentEditorSheetState>(
          find.byType(RichContentEditorSheet));
      final placeholder = editor.beginMediaPreparation(
          AlbumMedia(id: 1, mediaType: AlbumMediaType.video))!;
      final dimensions = Completer<ImageSize?>();
      final preparing = editor.completeMediaPreparation(
          placeholder,
          AlbumMedia(
              id: 1,
              mediaType: AlbumMediaType.video,
              mediaPath: '/tmp/video.mp4',
              videoThumbnailPath: path),
          readSize: (_) => dimensions.future);
      await tester.pump();
      expect(sendButton(tester).onPressed, isNull);
      await tester.tap(find.byTooltip('收起富文本编辑器'));
      await tester.pump();
      final loading = find.bySemanticsIdentifier(
          'tim.rich_content.media_loading.${placeholder.id}');
      expect(loading, findsOneWidget);
      if (mode == 'reopen') {
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
        await tester.pump();
      } else if (mode == 'delete') {
        final input = tester.widget<ExtendedTextField>(
            find.byKey(const Key('message_input_text_field')));
        final token = richContentAttachmentTokenPattern
            .firstMatch(input.controller!.text)!;
        input.controller!.value = TextEditingValue(
            text:
                input.controller!.text.replaceRange(token.start, token.end, ''),
            selection: TextSelection.collapsed(offset: token.start));
        await tester.pump();
      }
      dimensions.complete(const ImageSize(120, 60));
      await tester.pump();
      await preparing;
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(loading, findsNothing);
      expect(uploads, mode == 'delete' ? 0 : 2);
      if (mode == 'delete') {
        expect(videoDurationIcon, findsNothing);
        expect(sendButton(tester).onPressed, isNull);
      } else {
        expect(videoDurationIcon, findsOneWidget);
        expect(sendButton(tester).onPressed, isNotNull);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('提前上传图和视频，返回的远端地址超限时保留草稿并禁发', (tester) async {
    final path = await createPreview(tester);
    final imageUrl = 'https://example.com/${'x' * 550}.png';
    final coverUrl = Completer<String>();
    final imageUpload = Completer<String>();
    final videoUrl = Completer<String>();
    final uploads = <RichContentLocalAttachment>[];
    await mount(tester, uploader: (attachment) {
      uploads.add(attachment);
      if (attachment.isVideo) return videoUrl.future;
      if (attachment.mimeType == 'image/*') return coverUrl.future;
      return imageUpload.future;
    });
    sdk.conversations.completeDraft('a' * 9750);
    await tester.pump();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    await editor.insertProcessedMedia(
        AlbumMedia(id: 1, mediaType: AlbumMediaType.image, mediaPath: path),
        readSize: (_) async => const ImageSize(120, 60));
    await editor.insertProcessedMedia(
        AlbumMedia(
            id: 2,
            mediaType: AlbumMediaType.video,
            mediaPath: '/tmp/video.mp4',
            videoThumbnailPath: path,
            duration: 232999),
        readSize: (_) async => const ImageSize(120, 60));
    await tester.pump();
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    expect(uploads, hasLength(2));
    expect(editor.canSend, isFalse);
    expect(find.text('输入内容过长'), findsNothing);

    coverUrl.complete('https://example.com/cover.png');
    await tester.pump();
    expect(uploads.last.isVideo, isTrue);
    videoUrl.complete('https://example.com/video.mp4');
    await tester.pump();
    expect(sdk.messages.created, 0);
    expect(find.text('输入内容过长'), findsNothing);

    // 上传结果跨展开、收起边界后仍更新当前输入，不发布未校验的气泡。
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(sendButton(tester).onPressed, isNull);
    imageUpload.complete(imageUrl);
    await tester.pump();
    await tester.pump();
    expect(find.text('输入内容过长'), findsOneWidget);
    expect(sendButton(tester).onPressed, isNull);
    expect(sdk.messages.created, 0);
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(field.controller!.text, contains('a' * 9750));
    await enter(tester, field.controller!.text.replaceFirst('a' * 9750, ''));
    expect(sendButton(tester).onPressed, isNotNull);
    sendButton(tester).onPressed!();
    await tester.pump();
    expect(sdk.messages.created, 1);
    expect(uploads, hasLength(3));
    expect(sdk.messages.customDescriptions.single, 'oarichimage oarichvideo');
    expect(sdk.messages.pushDescriptions.single, isNotEmpty);
    expect(sdk.messages.pushDescriptions.single, isNot(contains('oarich')));
    final customData = sdk.messages.customData.single;
    final blocks = jsonDecode(customData)['payload']['blocks'] as List;
    final videoData = blocks.singleWhere(
        (block) => block['url'] == 'https://example.com/video.mp4');
    expect(videoData['videoDuration'], 232);
    expect(videoData.containsKey('durationMs'), isFalse);
    final message = RichContentMessage.tryParse(customData)!;
    final image = message.blocks.whereType<RichImageBlock>().single;
    final video = message.blocks.whereType<RichFileBlock>().single;
    expect(image.url, imageUrl);
    expect(video.url, 'https://example.com/video.mp4');
    expect(video.thumbnailUrl, 'https://example.com/cover.png');
    expect(video.videoDuration, 232);
    expect((image.width, image.height), (120, 60));
    expect((video.width, video.height), (120, 60));
    sdk.messages.completeSend();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('上传失败保留富文本，重试取得地址后才允许发送', (tester) async {
    final path = await createPreview(tester);
    var attempts = 0;
    final retry = Completer<String>();
    await mount(tester, uploader: (_) async {
      if (++attempts == 1) throw StateError('模拟上传失败');
      return retry.future;
    });
    sdk.conversations.completeDraft('');
    await tester.pump();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    await editor.insertProcessedMedia(
        AlbumMedia(id: 1, mediaType: AlbumMediaType.image, mediaPath: path),
        readSize: (_) async => const ImageSize(120, 60));
    await tester.pump();
    expect(attempts, 1);
    expect(editor.canSend, isTrue);
    await editor.send();
    await tester.pump();
    expect(attempts, 2);
    expect(editor.canSend, isFalse);
    expect(sdk.messages.created, 0);
    retry.complete('https://example.com/image.png');
    await tester.pump();
    expect(editor.canSend, isTrue);
    expect(sdk.messages.created, 0);
    unawaited(editor.send());
    await tester.pump();
    expect(sdk.messages.created, 1);
    sdk.messages.completeSend();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('撤回文本回填保留已有草稿，迟到加载不能覆盖回填内容', (tester) async {
    await mount(tester);
    final state = tester.state<MessageInputState>(find.byType(MessageInput));
    state.restoreRecalledDraft(const ChatMessageRecallDraft(text: '撤回原文'));
    sdk.conversations.completeDraft('迟到的旧草稿');
    await tester.pump();
    var input =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField).first);
    expect(input.controller!.text, '撤回原文');
    input.controller!.text = '正在输入';
    state.restoreRecalledDraft(const ChatMessageRecallDraft(text: '再次回填'));
    await tester.pump();
    input =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField).first);
    expect(input.controller!.text, '正在输入\n再次回填');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(sdk.conversations.saved.last, '正在输入\n再次回填');
  });

  testWidgets('富文本撤回回填后保存完整远端文件，原有文字草稿不丢失', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('已有草稿');
    await tester.pump();
    final state = tester.state<MessageInputState>(find.byType(MessageInput));
    state.restoreRecalledDraft(ChatMessageRecallDraft(
        richContent: const RichContentMessage([
      RichTextBlock('**原消息标题**\n\n**原消息**', title: true),
      RichFileBlock(
          'https://example.com/file.pdf', '文档.pdf', 123, 'application/pdf'),
    ]).toCustomData()));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    final draft =
        RichContentDraft.tryParsePersisted(sdk.conversations.saved.last!);
    expect(draft, isNotNull);
    expect(draft!.canSend, isTrue);
    expect(draft.title, '原消息标题');
    final message = draft.toMessage()!;
    expect(message.plainTextPreview, contains('已有草稿'));
    expect(message.plainTextPreview, contains('**原消息**'));
    expect(message.blocks.whereType<RichFileBlock>().single.url,
        'https://example.com/file.pdf');
    expect(sdk.messages.created, 0);
  });

  testWidgets('撤回原消息后清理输入区引用，不能继续显示原文', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    final state = tester.state<MessageInputState>(find.byType(MessageInput));
    final message = MessageInfo(
        msgID: 'quoted',
        messageType: MessageType.text,
        messagePayload: TextMessagePayload(text: '应被清除的引用原文'),
        status: MessageStatus.sendSuccess);
    state.setQuotedMessage(message);
    await tester.pump();
    expect(find.textContaining('应被清除的引用原文'), findsOneWidget);
    message.status = MessageStatus.revoked;
    state.invalidateRecalledQuote([message]);
    await tester.pump();
    expect(find.textContaining('应被清除的引用原文'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('回复复用普通输入并显示引用，超限提示后可发送截断正文', (tester) async {
    await mount(tester,
        replyConfig: ChatMessageReplyConfig(
          project: (window, isRevoked) => (quotes: {}, replies: {}),
          openDetails: (context, message, replies, store) {},
          sendError: (_) => (message: '', reset: false),
          canStart: (context, message, count) => true,
          contentTooLongMessage: '回复内容超长',
        ));
    sdk.conversations.completeDraft('');
    await tester.pump();
    final state = tester.state<MessageInputState>(find.byType(MessageInput));
    state.setQuotedMessage(ChatUtil.convertToUIMessage(V2TimMessage.fromJson({
      'message_msg_id': 'quoted',
      'message_conv_id': 'test',
      'message_conv_type': 1,
      'message_status': 2,
      'message_risk_type_identified': 0,
      'message_elem_array': [
        {'elem_type': 0, 'text_elem_content': '被回复的原文'},
      ],
    })
      ..nickName = '原作者'));
    await tester.pump();
    final cancel = find.bySemanticsIdentifier('tim.reply.cancel');
    final input = find.byType(ExtendedTextField);
    expect(tester.widget<ExtendedTextField>(input).decoration?.hintText,
        '发送给 测试会话');
    expect(
        tester.getBottomLeft(cancel).dy, lessThan(tester.getTopLeft(input).dy));
    expect(find.byKey(const Key('open_rich_content_editor')), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(sendButton(tester).onPressed, isNull);

    final content = '字' * 4001;
    tester.testTextInput.enterText(content);
    await tester.pump();
    await tester.pump();
    expect(find.text('回复内容超长'), findsOneWidget);
    expect(sendButton(tester).onPressed, isNotNull);
    await tester.tap(cancel);
    await tester.pump();
    expect(cancel, findsNothing);
    expect(find.byKey(const Key('open_rich_content_editor')), findsOneWidget);
    expect(
        tester.widget<ExtendedTextField>(input).controller!.text, '字' * 3413);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle(const Duration(milliseconds: 300));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('安卓展开富文本时隐藏通话和文件，收起后恢复普通文件选择', (tester) async {
    final semantics = tester.ensureSemantics();
    var requests = 0;
    await tester.pumpWidget(MaterialApp(
      theme:
          AppThemeFactory.create(const AppNormalColorScheme(), Brightness.light)
              .copyWith(platform: TargetPlatform.android),
      home: Scaffold(
        body: Column(children: [
          const Expanded(child: SizedBox()),
          MessageInput(
            conversationID: 'c2c_test',
            config: ChatMessageInputConfig(
              isShowVideoCall: true,
              fileSelector: (_) async {
                requests++;
                return [];
              },
            ),
          ),
        ]),
      ),
    ));
    sdk.conversations.completeDraft('');
    await tester.pump();
    final normalFile =
        find.bySemanticsIdentifier('tim.message_input_toolbar.file');
    final normalCall =
        find.bySemanticsIdentifier('tim.message_input_toolbar.call');
    expect(normalFile, findsOneWidget);
    expect(normalCall, findsOneWidget);
    expect(
        tester
            .getSemantics(normalFile)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    await tester.tap(normalFile);
    await tester.pump();
    expect(requests, 1);
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final overlayFile =
        find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.file');
    final overlayCall =
        find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.call');
    expect(overlayFile, findsNothing);
    expect(overlayCall, findsNothing);
    expect(normalFile, findsNothing);
    expect(normalCall, findsNothing);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    expect(overlayFile, findsNothing);
    expect(normalCall, findsOneWidget);
    expect(
        tester
            .getSemantics(normalFile)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    await tester.tap(normalFile);
    await tester.pump();
    expect(requests, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('混选聊天与手机文件时逐条转发原消息，只有手机文件走上传', (tester) async {
    final original = _Message('remote-file');
    final originalBig = _Message('remote-big');
    final file = MessageInfo(
      msgID: 'remote-file',
      status: MessageStatus.sendSuccess,
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(fileName: '未下载.pdf', fileSize: 4),
    );
    final bigFile = MessageInfo(
      msgID: 'remote-big',
      status: MessageStatus.sendSuccess,
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(
        customData: const BigFileMessage(
          url: 'https://files.test/big',
          name: '大文件.zip',
          size: 104857601,
        ).toCustomData(),
      ),
    );
    // ignore: invalid_use_of_internal_member
    file.rawMessage = original;
    // ignore: invalid_use_of_internal_member
    bigFile.rawMessage = originalBig;
    final phone = MessageInfo(
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(
        filePath: '/phone.pdf',
        fileName: 'phone.pdf',
      ),
    );
    final uploads = <MessageInfo>[];
    await mount(
      tester,
      fileSelector: (_) async => [file, bigFile, phone],
      mediaSender: (request) {
        uploads.add(request.message);
        return request.send(request.payload);
      },
    );
    sdk.conversations.completeDraft('');
    await tester.pump();
    await tester.tap(
        find.bySemanticsIdentifier('tim.message_input_toolbar.file'));
    await tester.pump();
    expect(sdk.messages.forwardSources, [original]);
    expect(sdk.messages.sentIds, ['forward_remote-file']);

    sdk.messages.completeSend();
    await tester.pump();
    expect(sdk.messages.forwardSources, [original, originalBig]);
    expect(sdk.messages.sentIds, ['forward_remote-file', 'forward_remote-big']);

    sdk.messages.completeSend();
    await tester.pump();
    expect(sdk.messages.sentIds,
        ['forward_remote-file', 'forward_remote-big', 'test_1']);
    expect(sdk.messages.receivers, ['test', 'test', 'test']);
    expect(uploads, [phone]);
    expect(sdk.messages.filePaths, ['/phone.pdf']);
    sdk.messages.completeSend();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('聊天文件的失败行重试时复用 SDK 转发副本', (tester) async {
    final failed = MessageInfo(
      msgID: 'failed-forward',
      status: MessageStatus.sendFail,
      messageType: MessageType.file,
      messagePayload: FileMessagePayload(fileName: '未下载.pdf'),
    );
    // ignore: invalid_use_of_internal_member
    failed.rawMessage = _Message('failed-forward')..isForwardMessage = true;
    final retry = MessageResender.resend(
      message: failed,
      conversationID: 'c2c_test',
      mediaSender: (_) => throw StateError('转发重试不应上传附件'),
    );
    await tester.pump();
    expect(sdk.messages.sentIds, ['failed-forward']);
    expect(sdk.messages.filePaths, isEmpty);
    sdk.messages.completeSend();
    await retry;
    expect(failed.status, MessageStatus.sendSuccess);
  });

  testWidgets('聊天输入框移动光标同步嵌套格式，末尾沿用且主动切换有效', (tester) async {
    const source = '**粗体** 普通 ~**~~*组合*~~**~';
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    tester
        .state<MessageInputState>(find.byType(MessageInput))
        .restoreRecalledDraft(ChatMessageRecallDraft(
            richContent: const RichContentMessage([RichTextBlock(source)])
                .toCustomData()));
    await tester.pump();
    await tester.tap(find.byTooltip('文字格式'));
    await tester.pumpAndSettle();
    final controller = tester
        .widget<ExtendedTextField>(find.byType(ExtendedTextField).first)
        .controller!;
    bool selected(String label) =>
        tester
            .widget<IconButton>(find.ancestor(
                of: find.byTooltip(label), matching: find.byType(IconButton)))
            .isSelected ??
        false;
    for (final offset in [3, source.indexOf('体') + 1, source.indexOf(' ')]) {
      controller.selection = TextSelection.collapsed(offset: offset);
      await tester.pump();
      expect(selected('粗体'), isTrue, reason: '光标 $offset');
    }
    for (final offset in [0, source.indexOf('粗')]) {
      controller.selection = TextSelection.collapsed(offset: offset);
      await tester.pump();
      expect(selected('粗体'), isFalse, reason: '格式正文前 $offset');
    }
    controller.selection =
        TextSelection.collapsed(offset: source.indexOf('普') + 1);
    await tester.pump();
    expect(selected('粗体'), isFalse);
    controller.selection =
        TextSelection.collapsed(offset: source.indexOf('组') + 1);
    await tester.pump();
    for (final label in ['粗体', '斜体', '下划线', '删除线']) {
      expect(selected(label), isTrue);
    }
    controller.selection = TextSelection.collapsed(offset: source.indexOf('组'));
    await tester.pump();
    for (final label in ['粗体', '斜体', '下划线', '删除线']) {
      expect(selected(label), isFalse, reason: '嵌套正文前');
    }
    controller.selection = const TextSelection.collapsed(offset: 3);
    await tester.pump();
    await tester.tap(find.byTooltip('粗体'));
    await tester.pump();
    expect(selected('粗体'), isFalse);
    final start = controller.text.indexOf('普通');
    controller.selection =
        TextSelection(baseOffset: start, extentOffset: start + 2);
    await tester.pump();
    await tester.tap(find.byTooltip('下划线'));
    await tester.pump();
    expect(controller.text, source.replaceFirst('普通', '~普通~'));
    expect(controller.selection.textInside(controller.text), '普通');
    expect(selected('下划线'), isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('320宽输入与格式工具栏保持可切换且不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('文字格式'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('粗体'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('恢复草稿显示正文但不主动弹出键盘', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('原草稿');
    await tester.pump();
    final input =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField).first);
    expect(input.controller!.text, '原草稿');
    expect(input.focusNode!.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('迟到的旧草稿不能覆盖新输入且新内容继续保存', (tester) async {
    await mount(tester);
    await enter(tester, '新输入');
    sdk.conversations.completeDraft('旧草稿');
    await tester.pump();
    expect(
      tester
          .widget<ExtendedTextField>(find.byType(ExtendedTextField).first)
          .controller!
          .text,
      '新输入',
    );
    await tester.pump(const Duration(milliseconds: 850));
    expect(sdk.conversations.saved.last, '新输入');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('读取未完成便退出既不清空旧草稿也不操作销毁的输入框', (tester) async {
    await mount(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(sdk.conversations.saved, isEmpty);
    sdk.conversations.completeDraft('仍应保留');
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(sdk.conversations.saved, isEmpty);
  });

  testWidgets('草稿读取异常后仍能保存新输入', (tester) async {
    await mount(tester);
    sdk.conversations.pending.completeError(StateError('读取失败'));
    await tester.pump();
    await enter(tester, '读取失败后的新输入');
    await tester.pump(const Duration(milliseconds: 850));
    expect(sdk.conversations.saved.last, '读取失败后的新输入');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('草稿读取失败后直接退出不会把旧草稿清空', (tester) async {
    await mount(tester);
    sdk.conversations.pending.complete(
      V2TimValueCallback<V2TimConversation>(code: 1, desc: '读取失败'),
    );
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(sdk.conversations.saved, isEmpty);
  });

  testWidgets('普通消息按UTF-8字节校验，超限保留输入，回退后恢复', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, 'a' * 5000);
    expect(sendButton(tester).onPressed, isNotNull);
    final text = '${'字' * 3412}😀';
    await enter(tester, text);
    final send = find.bySemanticsIdentifier('tim.message_input_toolbar.send');
    final staleSend = sendButton(tester).onPressed!;
    expect(send, findsOneWidget);
    expect(
        tester
            .getSemantics(send)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    expect(find.bySemanticsIdentifier('tim.input.text'), findsOneWidget);
    await enter(tester, '$text甲');
    await tester.pumpAndSettle();
    expect(
        tester
            .getSemantics(send)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse);
    expect(find.text('输入内容过长'), findsOneWidget);
    expect(
      tester
          .widget<ExtendedTextField>(find.byType(ExtendedTextField).first)
          .controller!
          .text,
      '$text甲',
    );
    final toast = find.byWidgetPredicate((widget) =>
        widget is Semantics &&
        widget.properties.identifier == 'tim.input.text_limit');
    expect(toast, findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(toast, findsNothing);
    final controller = tester
        .widget<ExtendedTextField>(find.byType(ExtendedTextField).first)
        .controller!;
    controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();
    await tester.pump();
    expect(toast, findsNothing);
    await enter(tester, '$text甲乙');
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await enter(tester, '$text甲');
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);
    // 即使触发超限前留下的发送回调，提交时也必须重新校验字节数。
    staleSend();
    await tester.pump();
    expect(sdk.messages.created, 0);
    await enter(tester, text);
    expect(
        tester
            .getSemantics(send)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('展开的富文本标题仍超限时，等长替换也再次提示', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    final title = tester
        .widget<ExtendedTextField>(find.byKey(const Key('rich_content_title')))
        .controller!;
    final prefix = '字' * 3414;
    final toast = find.text('输入内容过长');
    title.text = '$prefix甲';
    await tester.pump();
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);
    expect(editor.canSend, isFalse);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(toast, findsNothing);
    title.text = '$prefix乙';
    await tester.pump();
    await tester.pumpAndSettle();
    expect(toast, findsOneWidget);
    expect(editor.canSend, isFalse);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('普通输入可修改富文本标题和正文，展开后保留草稿', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft(RichContentDraft(
      title: '通知',
      blocks: [const RichContentDraftTextBlock(0, '正文')],
    ).toPersistedString());
    await tester.pumpAndSettle();
    final inlineTitle = find.bySemanticsIdentifier('tim.input.title');
    final inlineBody = find.byKey(const Key('message_input_text_field'));
    expect(tester.getTopLeft(inlineTitle).dy,
        lessThan(tester.getTopLeft(inlineBody).dy));
    expect(find.byType(TextField), findsNothing);
    expect(sendButton(tester).onPressed, isNotNull);

    await tester.tap(inlineTitle);
    await tester.pump();
    final titleDecoration = tester.widget<InputDecorator>(
      find.descendant(of: inlineTitle, matching: find.byType(InputDecorator)),
    );
    expect(titleDecoration.isFocused, isTrue);
    expect(titleDecoration.decoration.focusedBorder, InputBorder.none);
    tester.testTextInput.enterText('更新标题');
    await tester.pump();
    tester.testTextInput.log.clear();
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect(tester.widget<ExtendedTextField>(inlineBody).focusNode!.hasFocus,
        isTrue);
    expect(tester.testTextInput.log.map((call) => call.method),
        isNot(contains('TextInput.clearClient')));
    tester.testTextInput.enterText('更新正文');
    await tester.pump(const Duration(seconds: 1));
    final saved =
        RichContentDraft.tryParsePersisted(sdk.conversations.saved.last!)!;
    expect(saved.title, '更新标题');
    expect(saved.plainTextPreview, '更新标题 更新正文');

    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final title = find.byKey(const Key('rich_content_title'));
    expect(tester.widget<ExtendedTextField>(title).controller!.text, '更新标题');
    await tester.tap(title);
    await tester.pump();
    final overlay = find.byKey(const Key('rich_content_overlay_toolbar'));
    final send = find.ancestor(
      of: find.descendant(of: overlay, matching: find.byIcon(AppIcons.send1)),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(send).onPressed, isNotNull);
    final format = find.descendant(
      of: overlay,
      matching: find.widgetWithIcon(IconButton, AppIcons.format),
    );
    expect(tester.widget<IconButton>(format).onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect(tester.widget<IconButton>(send).onPressed, isNotNull);
    final pasted = '字' * 4000;
    tester.testTextInput.enterText(pasted);
    await tester.pump();
    await tester.pump();
    final body = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    expect(body.controller!.text.length, lessThan(pasted.length));
    expect(tester.widget<IconButton>(send).onPressed, isNotNull);
    await tester.pump(const Duration(seconds: 4));
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    await tester.tap(inlineBody);
    await tester.pump();
    tester.testTextInput.enterText('发送正文');
    await tester.pump();
    sendButton(tester).onPressed!();
    await tester.pump();
    final sent = RichContentMessage.tryParse(sdk.messages.customData.single)!;
    expect(sent.title, '更新标题');
    expect(sent.plainTextPreview, contains('发送正文'));
    sdk.messages.completeSend();
    await tester.pump();
    expect(inlineTitle, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('仅有标题的富文本可在普通输入发送，成功后清除标题和发送状态', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft(
        const RichContentDraft(title: '原始标题').toPersistedString());
    await tester.pumpAndSettle();
    final title = find.bySemanticsIdentifier('tim.input.title');
    await tester.tap(title);
    await tester.pump();
    tester.testTextInput.enterText('新标题');
    await tester.pump();
    sendButton(tester).onPressed!();
    await tester.pump();
    expect(RichContentMessage.tryParse(sdk.messages.customData.single)!.title,
        '新标题');

    sdk.messages.completeSend();
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(sendButton(tester).onPressed, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('内联富文本重复提交合并，成功不会清掉等待期间新增文字', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '待发送');
    await tester.tap(find.byTooltip('文字格式'));
    await tester.pumpAndSettle();
    final send = sendButton(tester).onPressed!;
    send();
    send();
    await tester.pump();
    expect(sdk.messages.created, 1);
    expect(sdk.messages.pending, hasLength(1));
    await enter(tester, '等待期间新输入');
    sdk.messages.completeSend();
    await tester.pump();
    expect(
      tester
          .widget<ExtendedTextField>(find.byType(ExtendedTextField).first)
          .controller!
          .text,
      '等待期间新输入',
    );
    send();
    await tester.pump();
    expect(sdk.messages.created, 2);
    sdk.messages.completeSend();
    await tester.pump();
    expect(
      tester
          .widget<ExtendedTextField>(find.byType(ExtendedTextField).first)
          .controller!
          .text,
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('发送失败显示精确提示并允许重试', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '失败前输入');
    final send = sendButton(tester).onPressed!;
    send();
    await tester.pump();
    sdk.messages.completeSend(code: 1);
    await tester.pump();
    expect(find.text('消息发送失败'), findsOneWidget);
    await enter(tester, '再次发送');
    send();
    await tester.pump();
    expect(sdk.messages.created, 2);
    sdk.messages.completeSend();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('SDK异常也会释放发送任务并保留重试能力', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '异常前输入');
    final send = sendButton(tester).onPressed!;
    send();
    await tester.pump();
    sdk.messages.pending.removeAt(0).completeError(StateError('模拟SDK异常'));
    await tester.pump();
    expect(find.text('消息发送失败'), findsOneWidget);
    await enter(tester, '异常后重试');
    send();
    await tester.pump();
    expect(sdk.messages.created, 2);
    sdk.messages.completeSend();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

final class _Sdk implements V2TIMManager {
  final conversations = _Conversations();
  final messages = _Messages();
  final friends = _Friends();

  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #getConversationManager => conversations,
        #getMessageManager => messages,
        #getFriendshipManager => friends,
        #callExperimentalAPI => Future.value(
            V2TimValueCallback<String>(code: 0, desc: '', data: ''),
          ),
        _ => super.noSuchMethod(call),
      };
}

final class _Conversations implements V2TIMConversationManager {
  Completer<V2TimValueCallback<V2TimConversation>>? _pending;
  // 在Widget测试的异步区域内创建Future，避免结果跨测试回合才回填。
  Completer<V2TimValueCallback<V2TimConversation>> get pending =>
      _pending ??= Completer<V2TimValueCallback<V2TimConversation>>();
  final saved = <String?>[];

  void completeDraft(String draft) => pending.complete(
        V2TimValueCallback(
          code: 0,
          desc: '',
          data: V2TimConversation(
            conversationID: 'c2c_test',
            type: 1,
            userID: 'test',
            showName: '测试会话',
            draftText: draft,
          ),
        ),
      );

  @override
  dynamic noSuchMethod(Invocation call) {
    switch (call.memberName) {
      case #getConversation:
        return pending.future;
      case #setConversationDraft:
        saved.add(call.namedArguments[#draftText] as String?);
        return Future.value(V2TimCallback(code: 0, desc: ''));
      case #getTotalUnreadMessageCount:
        return Future.value(
            V2TimValueCallback<int>(code: 0, desc: '', data: 0));
      case #getConversationListByFilter:
        return Future.value(
          V2TimValueCallback<V2TimConversationResult>(
            code: 0,
            desc: '',
            data:
                V2TimConversationResult(isFinished: true, conversationList: []),
          ),
        );
      case #addConversationListener:
      case #removeConversationListener:
        return Future<void>.value();
      default:
        return super.noSuchMethod(call);
    }
  }
}

final class _Messages implements V2TIMMessageManager {
  int created = 0;
  final customData = <String>[];
  final customDescriptions = <String>[];
  final pushDescriptions = <String?>[];
  final textMessages = <String>[];
  final faceMessages = <({int index, String data})>[];
  final forwardSources = <V2TimMessage>[];
  final filePaths = <String>[];
  final sentIds = <String?>[];
  final receivers = <String?>[];
  final pending = <Completer<V2TimValueCallback<V2TimMessage>>>[];

  void completeSend({int code = 0}) => pending.removeAt(0).complete(
        V2TimValueCallback<V2TimMessage>(code: code, desc: ''),
      );

  @override
  dynamic noSuchMethod(Invocation call) {
    switch (call.memberName) {
      case #createForwardMessage:
        final source = call.namedArguments[#message] as V2TimMessage;
        forwardSources.add(source);
        return Future.value(V2TimValueCallback<V2TimMsgCreateInfoResult>(
          code: 0,
          desc: '',
          data: V2TimMsgCreateInfoResult(
            messageInfo: _Message('forward_${source.msgID}')
              ..isForwardMessage = true,
          ),
        ));
      case #createTextMessage:
      case #createFaceMessage:
      case #createCustomMessage:
      case #createFileMessage:
        if (call.memberName == #createTextMessage) {
          textMessages.add(call.namedArguments[#text] as String);
        } else if (call.memberName == #createFaceMessage) {
          faceMessages.add((
            index: call.namedArguments[#index] as int,
            data: call.namedArguments[#data] as String
          ));
        }
        if (call.memberName == #createCustomMessage) {
          customData.add(call.namedArguments[#data] as String);
          customDescriptions.add(call.namedArguments[#desc] as String);
        }
        if (call.memberName == #createFileMessage) {
          filePaths.add(call.namedArguments[#filePath] as String);
        }
        created++;
        return Future.value(
          V2TimValueCallback<V2TimMsgCreateInfoResult>(
            code: 0,
            desc: '',
            data: V2TimMsgCreateInfoResult(
              messageInfo: _Message('test_$created'),
            ),
          ),
        );
      case #sendMessage:
        sentIds.add((call.namedArguments[#message] as V2TimMessage?)?.msgID);
        receivers.add(call.namedArguments[#receiver] as String?);
        pushDescriptions.add((call.namedArguments[#offlinePushInfo]
                as sdk_model.OfflinePushInfo?)
            ?.desc);
        final result = Completer<V2TimValueCallback<V2TimMessage>>();
        pending.add(result);
        return result.future;
      default:
        return super.noSuchMethod(call);
    }
  }
}

final class _Friends implements V2TIMFriendshipManager {
  @override
  dynamic noSuchMethod(Invocation call) => switch (call.memberName) {
        #addFriendListener || #removeFriendListener => Future<void>.value(),
        _ => super.noSuchMethod(call),
      };
}

final class _Message implements V2TimMessage {
  _Message(this.msgID);

  @override
  String? msgID;
  @override
  int? timestamp = 1;
  @override
  bool? isSupportMessageExtension;
  @override
  bool? needReadReceipt;
  @override
  bool? isForwardMessage;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
