import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_core/app_core.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/impl/message/message_action_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart';
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageRoute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart' hide IconButton;
import 'package:tencent_chat_uikit/src/message_input/mention/mention_text_editing_controller.dart';
import 'package:tencent_chat_uikit/src/message_input/chat_media_sender.dart'
    show ChatFileIconBuilder;
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/offline_failed_message.dart';
import 'package:tencent_chat_uikit/src/message_input/pending_rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_input/message_clipboard.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/rich_content_editor_sheet.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/voice_record_preview.dart';
import 'package:tencent_chat_uikit/src/message_input/utils/image_size_reader.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_resender.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/upload_message_order.dart';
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
import 'package:tencent_cloud_chat_sdk/models/v2_tim_group_at_info.dart';
import 'package:tencent_cloud_chat_sdk/enum/offlinePushInfo.dart' as sdk_model;
import 'package:tencent_cloud_chat_sdk/models/v2_tim_msg_create_info_result.dart';
import 'package:tencent_cloud_chat_sdk/models/v2_tim_value_callback.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';

void main() {
  test('原生文件发送等到共享名额才清理失败旧行，文字发送可先完成', () async {
    final first = Completer<void>();
    final second = Completer<void>();
    final running = [
      FileUploadQueue.shared.run(() => first.future),
      FileUploadQueue.shared.run(() => second.future),
    ];
    final store = _UploadQueueInputStore();
    final events = store.events;
    final file = sendChatMedia(
      message: MessageInfo(messageType: MessageType.file),
      payload: const FileSendMessagePayload(
          filePath: '/test/file.txt', fileName: 'file.txt'),
      option: SendMessageOption(),
      conversationID: 'c2c_queue',
      store: store,
      beforeSubmit: () async {
        events.add('remove failed row');
        return true;
      },
    );
    await sendChatMedia(
      message: MessageInfo(messageType: MessageType.text),
      payload: const TextSendMessagePayload(text: 'hello'),
      option: SendMessageOption(),
      conversationID: 'c2c_queue',
      store: store,
    );
    expect(events, ['text']);

    first.complete();
    await file;
    expect(events, ['text', 'remove failed row', 'file']);
    second.complete();
    await Future.wait(running);

    final confirmed = await sendChatMedia(
      message: MessageInfo(messageType: MessageType.file),
      payload: const FileSendMessagePayload(
          filePath: '/test/confirmed.txt', fileName: 'confirmed.txt'),
      option: SendMessageOption(),
      conversationID: 'c2c_queue',
      store: store,
      beforeSubmit: () async => false,
    );
    expect(confirmed.isSuccess, isTrue);
    expect(events, ['text', 'remove failed row', 'file']);
  });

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
          MessageInfo? fixedReplyTarget,
          int fixedReplyCount = 0,
          ValueChanged<MessageInfo>? onFixedReplySent,
          String? placeholder,
          ValueChanged<MessageInfo>? onLocalMessageSent,
          bool connectionUnavailable = false,
          String? offlineAccountId,
          ValueChanged<OfflineFailedMessage>? onOfflineFailure,
          ValueChanged<String>? onOfflineFailureHandedOff,
          ChatRichMentionSender? richMentionSender,
          ChatMentionPicker? mentionPicker,
          Future<void> Function(ChatMoreMessageSender)? onPersonalCard,
          ChatFileSelector? fileSelector,
          ChatFileIconBuilder? fileIconBuilder,
          ChatMediaSender? mediaSender,
          ChatImageStickerPack? imageStickerPack,
          Future<void> Function()? onWindowShake,
          bool enableCalls = false,
          ActionGuard? actionGuard,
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
                fileIconBuilder: fileIconBuilder,
                sendMuted: sendMuted,
                connectionUnavailable: connectionUnavailable,
                offlineAccountId: offlineAccountId,
                onOfflineFailure: onOfflineFailure,
                onOfflineFailureHandedOff: onOfflineFailureHandedOff,
                replyConfig: replyConfig,
                fixedReplyTarget: fixedReplyTarget,
                fixedReplyCount: fixedReplyCount,
                onFixedReplySent: onFixedReplySent,
                placeholder: placeholder,
                onLocalMessageSent: onLocalMessageSent,
                config: ChatMessageInputConfig(
                    actionGuard: actionGuard ?? ActionGuard(),
                    onWindowShake: onWindowShake,
                    isShowVideoCall: enableCalls || onWindowShake != null,
                    isShowAudioCall: enableCalls,
                    mentionPicker: mentionPicker,
                    onPersonalCard: onPersonalCard,
                    richMentionSender: richMentionSender,
                    fileSelector: fileSelector,
                    mediaSender: mediaSender,
                    imageStickerPack: imageStickerPack,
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

  /// 与群聊宿主一样使用全屏路由，覆盖导航时焦点的转移与恢复。
  Future<List<MentionInfo>?> pickMember(BuildContext context) =>
      Navigator.of(context, rootNavigator: true)
          .push(CupertinoPageRoute<List<MentionInfo>>(
        fullscreenDialog: true,
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).pop([
                MentionInfo(userID: 'member', displayName: '小张', startIndex: 0),
              ]),
              child: const Text('选择小张'),
            ),
          ),
        ),
      ));

  for (final rich in [false, true]) {
    for (final mode in ['表情', '系统键盘', '收起']) {
      testWidgets('工具栏 @ 返回保持输入状态：${rich ? "展开" : "普通"}，$mode', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.padding = const FakeViewPadding(bottom: 34);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewInsets);
        const code = '[ZDEmoji_Like]';
        final emoji = mode == '表情';
        if (emoji) {
          EmojiManager.configure(
              assetPackage: 'tuikit_atomic_x',
              emojis: const [
                EmojiPickerModelItem(
                    name: code,
                    label: '点赞',
                    path: 'call_assets/handsfree_on.png'),
              ]);
        }
        await mount(tester,
            conversationID: 'group_test', mentionPicker: pickMember);
        sdk.conversations.completeDraft('前后');
        await tester.pumpAndSettle();
        if (rich) {
          await tester.tap(find.byKey(const Key('open_rich_content_editor')));
          await tester.pumpAndSettle();
        }
        final field = find.byKey(
            Key(rich ? 'rich_content_text_1' : 'message_input_text_field'));
        await tester.tap(field);
        await tester.pumpAndSettle();
        final input = tester.widget<ExtendedTextField>(field);
        final controller = input.controller! as MentionTextEditingController;
        final prefix =
            rich ? 'rich_content_overlay_toolbar' : 'message_input_toolbar';
        final mention = find.bySemanticsIdentifier('tim.$prefix.mention');
        controller.selection = const TextSelection.collapsed(offset: 1);
        if (emoji) {
          await tester.tap(find.bySemanticsIdentifier('tim.$prefix.emoji'));
          await tester.pumpAndSettle();
          // 展开编辑器的遮罩会合并底层语义，直接定位面板网格中的表情控件。
          await tester.tap(find.byWidgetPredicate((widget) =>
              widget is Semantics &&
              widget.properties.identifier == 'tim.emoji.insert.$code'));
        } else if (mode == '收起') {
          input.focusNode!.unfocus();
        }
        await tester.pumpAndSettle();
        final before = emoji ? '前$code' : '前';
        final toolbar = find.byKey(const Key('message_input_shared_toolbar'));
        // 表情内容始终按完整高度布局，用工具条的位置判断实际可见高度。
        final bottom = tester.getBottomLeft(toolbar).dy;
        if (emoji) expect(bottom, lessThan(844 - 200));
        for (final select in [false, true]) {
          if (mode == '系统键盘') {
            await tester.tap(field);
            tester.view.viewInsets = const FakeViewPadding(bottom: 320);
            await tester.pumpAndSettle();
            controller.selection = const TextSelection.collapsed(offset: 1);
            expect(input.focusNode!.hasFocus, isTrue);
          }
          tester.testTextInput.log.clear();
          await tester.tap(mention);
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
          expect(input.focusNode!.hasFocus, isFalse);
          expect(tester.testTextInput.isVisible, isFalse);
          if (select) {
            await tester.tap(find.text('选择小张'));
          } else {
            await tester.binding.handlePopRoute();
          }
          await tester.pumpAndSettle();
          expect(tester.getBottomLeft(toolbar).dy, closeTo(bottom, .01));
          expect(
              find.byType(EmojiPicker), emoji ? findsOneWidget : findsNothing);
          expect(input.focusNode!.hasFocus, emoji);
          expect(tester.testTextInput.log.map((call) => call.method),
              isNot(contains('TextInput.show')));
          final inserted = select ? '$before@小张 ' : before;
          expect(controller.text, '$inserted后');
          expect(controller.selection,
              TextSelection.collapsed(offset: inserted.length));
          if (select) expect(controller.mentionList.single.userID, 'member');
        }
      },
          variant: const TargetPlatformVariant({
            TargetPlatform.android,
            TargetPlatform.iOS,
            TargetPlatform.ohos,
          }));
    }
  }

  testWidgets('群聊两个 @ 入口都能打开全屏选人并回填原编辑器', (tester) async {
    await mount(tester,
        conversationID: 'group_test', mentionPicker: pickMember);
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

  testWidgets('群聊富文本键入 @ 或提交全角 ＠ 后打开选人并替换触发符', (tester) async {
    const member = 'member';
    var pickerOpens = 0;
    await mount(tester, conversationID: 'group_test', mentionPicker: (context) {
      pickerOpens++;
      return Navigator.of(context, rootNavigator: true)
          .push<List<MentionInfo>>(MaterialPageRoute(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).pop([
                MentionInfo(userID: member, displayName: '小张', startIndex: 0),
              ]),
              child: const Text('选择小张'),
            ),
          ),
        ),
      ));
    });
    sdk.conversations.completeDraft('');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('rich_content_text_1'));
    await tester.tap(field);
    await tester.pumpAndSettle();
    final editor = tester.widget<ExtendedTextField>(field);
    final controller = editor.controller! as MentionTextEditingController;

    // 取消选人后保留半角 @ 和光标，不登记成员身份。
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '@', selection: TextSelection.collapsed(offset: 1)));
    await tester.pumpAndSettle();
    final choose = find.text('选择小张');
    expect(choose.hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(controller.text, '@');
    expect(controller.mentionList, isEmpty);
    expect(editor.focusNode!.hasFocus, isTrue);

    // 草稿回填不触发选人，IME 组合态也要等到提交后才触发。
    controller.value = const TextEditingValue(
        text: '前中后', selection: TextSelection(baseOffset: 1, extentOffset: 2));
    const edited = TextEditingValue(
        text: '前＠后', selection: TextSelection.collapsed(offset: 2));
    tester.testTextInput.updateEditingValue(
        edited.copyWith(composing: const TextRange(start: 1, end: 2)));
    await tester.pumpAndSettle();
    expect(pickerOpens, 1);
    tester.testTextInput.updateEditingValue(edited);
    await tester.pumpAndSettle();
    expect(choose.hitTestable(), findsOneWidget);
    await tester.tap(choose);
    await tester.pumpAndSettle();
    expect(controller.text, '前@小张 后');
    expect(controller.mentionList.single.userID, member);
    expect(controller.mentionList.single.startIndex, 1);
    expect(controller.selection.baseOffset, '前@小张 '.length);
    expect(editor.focusNode!.hasFocus, isTrue);
    expect(pickerOpens, 2);

    // 收起后仍由原普通输入框继续处理键入 @。
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    final normal = find.byKey(const Key('message_input_text_field'));
    await tester.tap(normal);
    await tester.pumpAndSettle();
    const continued = '前@小张 后@';
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: continued,
        selection: TextSelection.collapsed(offset: continued.length)));
    await tester.pumpAndSettle();
    expect(choose.hitTestable(), findsOneWidget);
    expect(pickerOpens, 3);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
        tester.widget<ExtendedTextField>(normal).controller!.text, continued);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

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

  /// 在真实异步区完成 120 × 60 测试图的解码，避免清理目录时 Windows 仍占用文件。
  Future<void> precacheEditorPreview(WidgetTester tester, String path) async {
    final context = tester.element(find.byType(MessageInput));
    final scale = MediaQuery.devicePixelRatioOf(context) * 1.5;
    final preview = ResizeImage(
      FileImage(File(path)),
      width: (120 * scale).ceil(),
      height: (60 * scale).ceil(),
      policy: ResizeImagePolicy.fit,
    );
    await tester.runAsync(() async {
      Object? readError;
      await precacheImage(preview, context, onError: (error, _) {
        readError = error;
      });
      expect(readError, isNull, reason: '临时预览图应在挂载附件前成功解码');
    });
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
    '系统键盘视频封面可用',
    '系统键盘视频首帧不可用',
    '读取视频信息期间删除',
    '读取视频信息期间展开',
    '读取视频信息期间发送',
    '展开编辑器粘贴视频',
    '系统键盘图片',
    '系统键盘纯富文本',
    '外部同名剪贴板',
  ]) {
    testWidgets('$route 在原选区恢复已验证的消息内容', (tester) async {
      const channel = MethodChannel('tencent_chat_uikit');
      const frameChannel = MethodChannel('tencent_chat_uikit/video_frame');
      const videoUrl = 'https://example.com/a.mp4?signature=test';
      const coverUrl = 'https://example.com/a.jpg';
      const imagePath = '/data/user/0/test/cache/preview.png';
      final messenger = tester.binding.defaultBinaryMessenger;
      final isImage = route == '系统键盘图片';
      final isRichTextOnly = route == '系统键盘纯富文本';
      final coverWorks = route == '系统键盘视频封面可用';
      final frameUnavailable = route == '系统键盘视频首帧不可用';
      final hasCover = coverWorks || route == '系统键盘剪贴板';
      final missingMetadata = route == '输入框菜单';
      final deleteDuringMetadata = route == '读取视频信息期间删除';
      final expandDuringMetadata = route == '读取视频信息期间展开';
      final sendDuringMetadata = route == '读取视频信息期间发送';
      final pasteInEditor = route == '展开编辑器粘贴视频';
      final hasVideoMetadata = missingMetadata ||
          route == '系统键盘剪贴板' ||
          deleteDuringMetadata ||
          expandDuringMetadata ||
          sendDuringMetadata ||
          pasteInEditor;
      final frameRequests = <MethodCall>[];
      final metadataRequests = <MethodCall>[];
      final videoMetadata = Completer<Map<String, int>?>();
      final cache = PaintingBinding.instance.imageCache;
      Future<void> cachePreview(Size size, Future<ImageInfo> result) async {
        final scale = tester.view.devicePixelRatio * 1.5;
        final preview = ResizeImage(
            isImage
                ? FileImage(File(imagePath))
                : const CachedNetworkImageProvider(coverUrl),
            width: (size.width * scale).ceil(),
            height: (size.height * scale).ceil(),
            policy: ResizeImagePolicy.fit);
        cache.putIfAbsent(await preview.obtainKey(ImageConfiguration.empty),
            () => OneFrameImageStreamCompleter(result));
      }

      // 图片按手机本地路径预加载，避免测试机盘符影响草稿识别。视频沿用远端封面缓存。
      final brokenCover = Completer<ImageInfo>();
      if (isImage || hasCover) {
        final previewImage = isImage || coverWorks
            ? await tester
                .runAsync(() => createTestImage(width: 32, height: 16))
            : null;
        await cachePreview(
            const Size(120, 60),
            previewImage != null
                ? Future.value(ImageInfo(image: previewImage))
                : brokenCover.future);
      }
      final frameBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQcHnxHwAEAAJEfJjuTwAAAABJRU5ErkJggg==');
      messenger.setMockMethodCallHandler(frameChannel, (call) async {
        if (call.method == 'readVideoMetadata') {
          metadataRequests.add(call);
          return hasVideoMetadata ? videoMetadata.future : null;
        }
        frameRequests.add(call);
        return frameUnavailable ? null : frameBytes;
      });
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
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(frameChannel, null);
        cache.clear();
        cache.clearLiveImages();
      });

      await mount(tester);
      sdk.conversations.completeDraft('');
      await tester.pump();
      await enter(tester, '前删后');
      if (pasteInEditor) {
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
        await tester.pumpAndSettle();
      }
      final field = tester.widget<ExtendedTextField>(find.byKey(Key(
          pasteInEditor ? 'rich_content_text_1' : 'message_input_text_field')));
      field.focusNode!.requestFocus();
      field.controller!.selection =
          const TextSelection(baseOffset: 1, extentOffset: 2);
      await tester.pump();
      final copied = CopiedChatMessage.fromMessage(MessageInfo(
        messagePayload: isImage
            ? ImageMessagePayload(
                originalImagePath: imagePath,
                originalImageWidth: 120,
                originalImageHeight: 60,
              )
            : CustomMessagePayload(
                customData: RichContentMessage([
                  if (isRichTextOnly)
                    const RichTextBlock('**加粗**、*斜体*')
                  else ...[
                    const RichTextBlock('**加粗**'),
                    RichFileBlock(videoUrl, 'a.mp4', 10, 'video/mp4',
                        thumbnailUrl: hasCover ? coverUrl : null,
                        width: missingMetadata ? null : 120,
                        height: missingMetadata ? null : 60,
                        videoDuration: missingMetadata ? null : 232),
                  ],
                ]).toCustomData(preserveLegacyDimensions: true),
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
      await tester.pumpAndSettle();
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
        final attachmentId = pasteInEditor ? 2 : 1;
        expect(field.controller!.text,
            '前**加粗**${richContentAttachmentToken(attachmentId)}后');
        expect(videoDurationIcon, findsOneWidget);
        expect(find.text(missingMetadata ? '--:--' : '3:52'), findsOneWidget);
        final frame = find.descendant(
          of: find.byType(RichContentVideoPreview),
          matching: find.byWidgetPredicate(
              (widget) => widget is RawImage && widget.image != null),
        );
        if (hasCover) expect(frameRequests, isEmpty);
        if (hasCover && !coverWorks) {
          brokenCover.completeError(StateError('封面已过期'));
          await tester.pump();
        }
        if (!frameUnavailable) {
          // 等待 Flutter 引擎解码，确保输入框确实绘出静态图。
          for (var attempt = 0;
              attempt < 50 && frame.evaluate().isEmpty;
              attempt++) {
            await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 10)));
            await tester.pump();
          }
        }
        expect(frameRequests.map((call) => (call.method, call.arguments)),
            coverWorks ? isEmpty : [('readFirstFrame', videoUrl)]);
        expect(frame, frameUnavailable ? findsNothing : findsOneWidget);
        expect(metadataRequests.map((call) => (call.method, call.arguments)),
            [('readVideoMetadata', videoUrl)]);
        if (deleteDuringMetadata) {
          field.controller!.text = '留下新内容';
          await tester.pump();
        }
        if (expandDuringMetadata) {
          await tester.tap(find.byKey(const Key('open_rich_content_editor')));
          await tester.pumpAndSettle();
        }
        if (sendDuringMetadata) {
          sendButton(tester).onPressed!();
          await tester.pump();
          expect(sdk.messages.pending, hasLength(1));
        }
        if (hasVideoMetadata) {
          // 卡片按真实尺寸更新后会使用新的解码尺寸，仍模拟同一封面过期。
          final resizedCover =
              hasCover && !coverWorks ? Completer<ImageInfo>() : null;
          if (resizedCover != null) {
            await cachePreview(const Size(90, 160), resizedCover.future);
          }
          // 取回已旋转的竖屏尺寸和毫秒时长，覆盖历史空值或错误的快照信息。
          videoMetadata
              .complete({'width': 1080, 'height': 1920, 'durationMs': 65000});
          await tester.pumpAndSettle();
          final video = expandDuringMetadata || pasteInEditor
              ? find.descendant(
                  of: find.byType(RichContentEditorSheet),
                  matching: find.byType(RichContentVideoPreview))
              : find.byType(RichContentVideoPreview);
          if (deleteDuringMetadata) {
            expect(video, findsNothing);
            expect(field.controller!.text, '留下新内容');
          } else {
            expect(find.text('1:05'), findsOneWidget);
            expect(tester.getSize(video), const Size(90, 160));
          }
          if (resizedCover != null) {
            resizedCover.completeError(StateError('封面已过期'));
            await tester.pump();
          }
          if (!deleteDuringMetadata) {
            // 展开编辑器或更新尺寸会重新解码首帧。等待当前编辑区真正绘制后再释放图片缓存。
            final visibleFrame = find.descendant(
              of: video,
              matching: find.byWidgetPredicate(
                  (widget) => widget is RawImage && widget.image != null),
            );
            for (var attempt = 0;
                attempt < 50 &&
                    (visibleFrame.evaluate().isEmpty ||
                        cache.pendingImageCount > 0);
                attempt++) {
              await tester.runAsync(
                  () => Future<void>.delayed(const Duration(milliseconds: 10)));
              await tester.pump();
            }
            expect(visibleFrame, findsOneWidget);
          }
        }
        if (sendDuringMetadata) {
          // 尺寸和时长的更新不是一次新的用户编辑，旧发送成功后应清空草稿。
          sdk.messages.completeSend();
          await tester.pumpAndSettle();
          expect(field.controller!.text, isEmpty);
        }
      }
      if (isImage || isRichTextOnly || route == '外部同名剪贴板') {
        expect(frameRequests, isEmpty);
        expect(metadataRequests, isEmpty);
      }
      if (!isImage && !sendDuringMetadata) {
        expect(sendButton(tester).onPressed, isNotNull);
      }
    });
  }

  for (final expanded in [false, true]) {
    testWidgets('${expanded ? '展开' : '普通'}输入粘贴远端文件后显示卡片并保留原地址', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const channel = MethodChannel('tencent_chat_uikit');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? token;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'writeMessageClipboard') {
          token = call.arguments['token'] as String;
          return null;
        }
        return token;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      var uploads = 0;
      await mount(
        tester,
        fileIconBuilder: (_, __) => const Icon(Icons.picture_as_pdf),
        uploader: (_) async {
          uploads++;
          return 'https://example.com/reupload.pdf';
        },
      );
      sdk.conversations.completeDraft('');
      await tester.pump();
      await enter(tester, '开头');
      if (expanded) {
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
        await tester.pumpAndSettle();
      }
      final input = tester.widget<ExtendedTextField>(find.byKey(
          Key(expanded ? 'rich_content_text_1' : 'message_input_text_field')));
      input.focusNode!.requestFocus();
      await tester.pump();
      const url = 'https://example.com/report.pdf?signature=test';
      final message = CopiedChatMessage.fromMessage(MessageInfo(
        messagePayload: CustomMessagePayload(
          customData: const RichContentMessage([
            RichTextBlock('资料'),
            RichFileBlock(url, '报告.pdf', 1024, 'application/pdf'),
            RichTextBlock('请查收'),
          ]).toCustomData(),
        ),
      ))!;
      await MessageClipboard.copy(message, 'c2c_test');
      final submitted = '开头${message.preview}';
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: submitted,
        selection: TextSelection.collapsed(offset: submitted.length),
      ));
      await tester.pumpAndSettle();
      expect(find.text('报告.pdf'), findsOneWidget);
      expect(find.text('1.0 KB'), findsOneWidget);
      expect(find.byIcon(Icons.picture_as_pdf), findsOneWidget);
      expect(find.text(url), findsNothing);
      if (!expanded) {
        final controller = input.controller!;
        final fileToken =
            richContentAttachmentTokenPattern.firstMatch(controller.text)!;
        controller.selection = TextSelection.collapsed(offset: fileToken.end);
        await tester.pump();
        // 退格触及文件令牌时整块移除，位置两侧的正文应完整保留。
        tester.testTextInput.updateEditingValue(TextEditingValue(
          text: controller.text
              .replaceRange(fileToken.end - 1, fileToken.end, ''),
          selection: TextSelection.collapsed(offset: fileToken.end - 1),
        ));
        await tester.pumpAndSettle();
        expect(controller.text, '开头资料请查收');
        expect(find.text('报告.pdf'), findsNothing);
        controller.selection =
            TextSelection(baseOffset: 2, extentOffset: controller.text.length);
        await tester.pump();
        tester.testTextInput.updateEditingValue(TextEditingValue(
          text: submitted,
          selection: TextSelection.collapsed(offset: submitted.length),
        ));
        await tester.pumpAndSettle();
        expect(find.text('报告.pdf'), findsOneWidget);
      }
      // 同一文件块应在编辑器切换后继续显示为卡片。
      if (expanded) {
        await tester.tap(find.byTooltip('收起富文本编辑器'));
      } else {
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
      }
      await tester.pumpAndSettle();
      expect(find.text('报告.pdf'), findsOneWidget);
      expect(find.text('1.0 KB'), findsOneWidget);
      expect(find.byIcon(Icons.picture_as_pdf), findsOneWidget);

      sendButton(tester).onPressed!();
      await tester.pump();
      final blocks =
          RichContentMessage.tryParse(sdk.messages.customData.single)!.blocks;
      expect(blocks.map((block) => block.runtimeType),
          [RichTextBlock, RichFileBlock, RichTextBlock]);
      expect((blocks.first as RichTextBlock).text, '开头资料');
      expect((blocks.last as RichTextBlock).text, '请查收');
      final file = blocks[1] as RichFileBlock;
      expect((file.url, file.name, file.size, file.mimeType),
          (url, '报告.pdf', 1024, 'application/pdf'));
      expect(uploads, 0);
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
      expect(find.text('报告.pdf'), findsNothing);
    });
  }

  testWidgets('普通发送只过滤首尾空白行', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '有内容');
    final previousSend = sendButton(tester).onPressed!;

    // 即使此前的发送回调仍可调用，发送前也必须以当前正文判空。
    for (final blank in ['   ', '\n\r\n', ' \r\n　 ']) {
      await enter(tester, blank);
      expect(sendButton(tester).onPressed, isNull);
      previousSend();
      await tester.pump();
    }
    expect(sdk.messages.created, 0);

    for (final (text, expected) in [
      ('  单行消息  ', '  单行消息  '),
      ('　\n 第一行 \n\n \t\n 第二行 \n  ', ' 第一行 \n\n \t\n 第二行 '),
      ('\r\n 甲 \r\n \r\n 乙 \r　', ' 甲 \r\n \r\n 乙 '),
    ]) {
      await enter(tester, text);
      sendButton(tester).onPressed!();
      await tester.pump();
      expect(sdk.messages.textMessages.last, expected);
      sdk.messages.completeSend();
      await tester.pump();
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('普通正文在 iOS 通过系统键盘发送，其他端保留工具栏发送', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '测试键盘');
    await tester.tap(find.byKey(const Key('message_input_text_field')));
    await tester.pump();
    final isIOS =
        Theme.of(tester.element(find.byType(MessageInput))).platform ==
            TargetPlatform.iOS;
    expect(tester.testTextInput.setClientArgs?['inputAction'],
        isIOS ? 'TextInputAction.send' : 'TextInputAction.newline');
    final toolbarSend =
        find.bySemanticsIdentifier('tim.message_input_toolbar.send');
    expect(toolbarSend, isIOS ? findsNothing : findsOneWidget);

    await tester.tap(find.byTooltip('文字格式'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('关闭文字格式'), findsOneWidget);
    expect(toolbarSend, isIOS ? findsNothing : findsOneWidget);
    if (isIOS) {
      final toolbar = find.byKey(const Key('message_input_shared_toolbar'));
      final underline = find.byTooltip('下划线');
      expect(tester.getTopRight(toolbar).dx - tester.getTopRight(underline).dx,
          closeTo(4, 0.01));
    }
    await tester.pumpWidget(const SizedBox.shrink());
    // 鸿蒙的键盘位移动画会在停稳后延迟记录速度。
    await tester.pump(const Duration(milliseconds: 500));
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  testWidgets('iOS 键盘沿用发送校验，展开富文本后正文换行', (tester) async {
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '  ');
    final input = find.byKey(const Key('message_input_text_field'));
    await tester.tap(input);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(sdk.messages.created, 0);

    const composing = TextEditingValue(
      text: 'ni',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    tester.testTextInput.updateEditingValue(composing);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    final field = tester.widget<ExtendedTextField>(input);
    expect(sdk.messages.created, 0);
    expect(field.controller?.value, composing);

    // 候选词已提交时，连续触发键盘发送也只提交一次。
    tester.testTextInput.enterText('你好');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(sdk.messages.textMessages, ['你好']);
    expect(field.focusNode?.hasFocus, isTrue);
    sdk.messages.completeSend();
    await tester.pump();

    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final body = find.descendant(
      of: find.byKey(const Key('rich_content_body')),
      matching: find.byType(ExtendedTextField),
    );
    await tester.tap(find.byKey(const Key('rich_content_title')));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.setClientArgs?['inputAction'],
        'TextInputAction.next');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.setClientArgs?['inputAction'],
        'TextInputAction.newline');
    tester.testTextInput.enterText('第一行\n');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    await tester.pump();
    expect(find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.send'),
        findsOneWidget);
    expect(tester.widget<ExtendedTextField>(body).controller?.text, '第一行\n');
    expect(sdk.messages.textMessages, ['你好']);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  for (final (scenario, leave, sync, delivered, group, code, expected) in [
    ('仅最终回包有标识', false, null, 'confirmed', 'test', 0, 'confirmed'),
    ('退出会话后才成功', true, null, 'confirmed', 'test', 0, 'confirmed'),
    ('同步标识和回包一致', false, 'same', 'same', 'test', 0, 'same'),
    ('全体提及只有同步标识', false, 'sync', null, 'test', 0, 'sync'),
    ('仅有临时标识', false, '${V2TimMessage.createIDPrefix}1', null, 'test', 0, null),
    ('回包群不符', false, 'wrong', 'wrong', 'other', 0, null),
    ('发送失败', true, 'failed', null, 'test', 1, null),
  ]) {
    testWidgets('群提及撤回凭据按正式标识登记一次，$scenario', (tester) async {
      final store = LoginStore.shared;
      final previous = store.loginState.loginUserInfo;
      await store.setSelfInfo(userInfo: UserProfile(userID: 'sender'));
      addTearDown(() async {
        await store.setSelfInfo(userInfo: previous ?? UserProfile(userID: ''));
      });
      final sent = <MessageInfo>[];
      await mount(tester,
          conversationID: 'group_test', onLocalMessageSent: sent.add);
      sdk.conversations.completeDraft('');
      await tester.pump();
      final input = tester.state<MessageInputState>(find.byType(MessageInput));
      final all = sync == 'sync';
      final target = all ? V2TimGroupAtInfo.AT_ALL_TAG : 'member';
      input.insertMention(userID: target, displayName: all ? '所有人' : '小张');
      await tester.pump();
      // 创建消息的临时标识不能用于撤回。正式标识可能仅随最终回包返回。
      sdk.messages.mentionDraft = V2TimMessage.fromJson({
        'elem_type': 1,
        'message_msg_id': sync ?? '${V2TimMessage.createIDPrefix}1',
        'message_risk_type_identified': 0,
      });
      if (Theme.of(tester.element(find.byType(MessageInput))).platform ==
          TargetPlatform.iOS) {
        await tester.tap(find.byKey(const Key('message_input_text_field')));
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.send);
      } else {
        sendButton(tester).onPressed!();
      }
      await tester.pump();
      expect(sdk.messages.groupIDs, ['test']);
      if (sync != null) sdk.messages.publishNextMessageId();
      expect(sent, isEmpty);
      if (leave) await tester.pumpWidget(const SizedBox.shrink());
      sdk.messages.pending.single.complete(V2TimValueCallback<V2TimMessage>(
        code: code,
        desc: '',
        data: delivered == null
            ? null
            : V2TimMessage.fromJson({
                'elem_type': 1,
                'message_msg_id': delivered,
                'message_risk_type_identified': 0,
                'message_sender': 'sender',
                'message_conv_type': 2,
                'message_conv_id': group,
                'message_status': 2,
                'message_is_from_self': true,
                'message_cloud_custom_str':
                    sdk.messages.mentionDraft!.cloudCustomData,
              }),
      ));
      await tester.pump();
      if (expected == null) {
        expect(sent, isEmpty);
      } else {
        expect(sent.single.msgID, expected);
        expect(sent.single.from.userID, 'sender');
        expect(sent.single.to, 'test');
        expect(sent.single.status, MessageStatus.sendSuccess);
        expect(sent.single.atUserList, [target]);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
        variant: const TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));
  }

  testWidgets('富文本提及退出会话后回查成功仍登记，重发时保留被提及的成员', (tester) async {
    final sent = <MessageInfo>[];
    final confirmed = Completer<MessageInfo>();
    final members = <Object?>[];
    await mount(tester,
        conversationID: 'group_test',
        onLocalMessageSent: sent.add, richMentionSender: (_, mentions, __) {
      members.addAll(mentions.map((item) => item['userID']));
      return confirmed.future;
    });
    sdk.conversations.completeDraft('');
    await tester.pump();
    final input = tester.state<MessageInputState>(find.byType(MessageInput));
    input.restoreRecalledDraft(ChatMessageRecallDraft(
      richContent: const RichContentMessage([
        RichTextBlock('**标题**\n\n@小张 请确认', title: true),
      ]).toCustomData(),
      cloudCustomData: '''
{"messageMentions":{"version":1,"items":[
{"kind":"user","userID":"zhang","displayName":"小张","blockIndex":0,"start":8,"length":3}]}}
''',
    ));
    await tester.pump();
    sendButton(tester).onPressed!();
    await tester.pump();
    expect(members, ['zhang']);
    expect(sent, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    final message = MessageInfo(
      msgID: 'rich',
      isSentBySelf: true,
      from: MessageSenderInfo(userID: 'sender'),
      conversationType: ConversationType.group,
      to: 'test',
      messageType: MessageType.custom,
      status: MessageStatus.sendSuccess,
    );
    confirmed.complete(message);
    await tester.pump();
    expect(sent.single, same(message));
  });

  group('回复详情固定原消息', () {
    const hint = '发给张三（小张）';
    final field = find.byKey(const Key('message_input_text_field'));
    Finder cancel() => find.bySemanticsIdentifier('tim.reply.cancel');

    MessageInfo originalMessage({bool group = true}) => MessageInfo(
          msgID: 'original',
          timestamp: 12345,
          conversationType:
              group ? ConversationType.group : ConversationType.c2c,
          from: MessageSenderInfo(userID: 'zhang', nickname: '小张'),
          to: group ? 'test' : 'zhang',
          status: MessageStatus.sendSuccess,
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '详情原文'),
        );

    for (final closeInput in [false, true]) {
      testWidgets('图文气泡群回复上传中${closeInput ? '关闭' : '保留'}输入框，保留引用和手动提及，只走一次业务代发',
          (tester) async {
        final store = LoginStore.shared;
        final previous = store.loginState.loginUserInfo;
        await store.setSelfInfo(userInfo: UserProfile(userID: 'sender'));
        addTearDown(() async {
          await store.setSelfInfo(
              userInfo: previous ?? UserProfile(userID: ''));
        });
        final path = await createPreview(tester);
        final bubbles = _SendingBubbles(conversationID: 'group_test');
        final source = originalMessage();
        final image = Completer<String>();
        final sources = <String>[];
        final mentions = <Map<String, Object>>[];
        final submitted = <CustomMessagePayload>[];
        final recorded = <MessageInfo>[];
        final replies = <MessageInfo>[];
        final reopened = <MessageInfo>[];
        await mount(tester,
            conversationID: 'group_test',
            fixedReplyTarget: source,
            uploader: (_) => image.future,
            onLocalMessageSent: recorded.add,
            onFixedReplySent: replies.add,
            mentionPicker: (_) async =>
                [MentionInfo(userID: 'wang', displayName: '小王', startIndex: 0)],
            replyConfig: ChatMessageReplyConfig(
              project: (_, __) => (quotes: {}, replies: {}),
              openDetails: (_, __, ___, ____) {},
              sendError: (_) => (message: '发送失败', reset: false),
              canStart: (_, __, ___) => true,
              contentTooLongMessage: '回复内容超长',
              sendMentionReply: (id, send) {
                sources.add(id);
                return send();
              },
            ),
            richMentionSender: (payload, members, quote) async {
              submitted.add(payload);
              mentions.addAll(members);
              return MessageInfo(
                msgID: 'actual',
                isSentBySelf: true,
                from: MessageSenderInfo(userID: 'sender'),
                conversationType: ConversationType.group,
                to: 'test',
                messageType: MessageType.custom,
                messagePayload: payload,
                status: MessageStatus.sendSuccess,
                quoteInfo: MessageQuoteInfo(msgID: quote!.msgID),
              );
            });
        await precacheEditorPreview(tester, path);
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
        await tester.pumpAndSettle();
        final editor = tester.state<RichContentEditorSheetState>(
            find.byType(RichContentEditorSheet));
        await editor.insertMention();
        await editor.insertProcessedMedia(
            AlbumMedia(id: 1, mediaType: AlbumMediaType.image, mediaPath: path),
            readSize: (_) async => const ImageSize(120, 60));
        await tester.pump();
        sendButton(tester).onPressed!();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        // 只让气泡展示本地预览，收到业务回查前不能登记本机凭据或增加回复数。
        expect(bubbles.shown.single.status, MessageStatus.sending);
        expect(bubbles.shown.single.quoteInfo?.msgID, source.msgID);
        expect(bubbles.shown.single.atUserList, ['wang']);
        expect(submitted, isEmpty);
        expect(replies, isEmpty);
        expect(recorded, isEmpty);
        // 页面退出后仍按提交时的原文代发，回执只交给仍在展示的详情页。
        if (closeInput) {
          await tester.pumpWidget(const SizedBox.shrink());
          await mount(tester,
              conversationID: 'group_test',
              fixedReplyTarget: source,
              onFixedReplySent: reopened.add);
        }
        image.complete('https://example.com/answer.png');
        await tester.pumpAndSettle();
        expect(sources, [source.msgID]);
        expect(mentions.single['userID'], 'wang');
        final content =
            RichContentMessage.tryParse(submitted.single.customData)!;
        expect(content.plainTextPreview, contains('@小王'));
        expect(content.blocks.whereType<RichImageBlock>().single.url,
            'https://example.com/answer.png');
        expect(sdk.messages.created, 0);
        expect(sdk.messages.mentionMessages, isEmpty);
        if (closeInput) {
          expect(replies, isEmpty);
          expect(reopened.single.msgID, 'actual');
        } else {
          expect(replies.single.msgID, 'actual');
        }
        expect(recorded.single.msgID, 'actual');
        expect(recorded.single.quoteInfo?.msgID, source.msgID);
        expect(bubbles.shown.single.msgID, 'actual');
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('回复详情回执在群提及最终确认时保留正文、原文和正式标识', (tester) async {
      final store = LoginStore.shared;
      final previous = store.loginState.loginUserInfo;
      await store.setSelfInfo(userInfo: UserProfile(userID: 'sender'));
      addTearDown(() async {
        await store.setSelfInfo(userInfo: previous ?? UserProfile(userID: ''));
      });
      final source = originalMessage();
      final replies = <MessageInfo>[];
      final recorded = <MessageInfo>[];
      await mount(tester,
          conversationID: 'group_test',
          fixedReplyTarget: source,
          onFixedReplySent: replies.add,
          onLocalMessageSent: recorded.add);
      final input = tester.state<MessageInputState>(find.byType(MessageInput));
      input.insertMention(userID: 'member', displayName: '小张');
      await tester.pump();
      // 发送时尚无正式标识，最终确认只补全标识和发送时间，正文来自原提交。
      sdk.messages.mentionDraft = V2TimMessage.fromJson({
        'elem_type': 1,
        'message_msg_id': '${V2TimMessage.createIDPrefix}1',
        'message_risk_type_identified': 0,
      });
      sendButton(tester).onPressed!();
      await tester.pump();
      expect(replies, isEmpty);
      sdk.messages.pending.single.complete(V2TimValueCallback<V2TimMessage>(
        code: 0,
        desc: '',
        data: V2TimMessage.fromJson({
          'elem_type': 1,
          'message_msg_id': 'confirmed',
          'message_sender': 'sender',
          'message_conv_type': 2,
          'message_conv_id': 'test',
          'message_status': 2,
          'message_server_time': 1700000001,
          'message_is_from_self': true,
          'message_risk_type_identified': 0,
        }),
      ));
      await tester.pumpAndSettle();
      expect(recorded.single.msgID, 'confirmed');
      final reply = replies.single;
      expect(reply.msgID, 'confirmed');
      expect(reply.quoteInfo?.msgID, source.msgID);
      expect((reply.messagePayload as TextMessagePayload).text,
          sdk.messages.mentionMessages.single.text);
      expect(reply.atUserList, ['member']);
      expect(reply.timestamp, 1700000001);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('回复详情回执只接纳当前原文的云引用，使用正式标识且不修改聊天消息', (tester) async {
      final source = originalMessage(group: false);
      final replies = <MessageInfo>[];
      const cloud = '{"messageReply":{"version":1,"messageID":"original"}}';
      await mount(tester,
          conversationID: 'c2c_zhang',
          fixedReplyTarget: source,
          onFixedReplySent: replies.add,
          replyConfig: ChatMessageReplyConfig(
            // 由宿主判定云端引用归属，详情输入不另行解析业务载荷。
            project: (window, _) {
              final child = window.last;
              final matches =
                  ChatMessageReplyConfig.cloudDataOf(child) == cloud;
              return (
                quotes: {
                  child.msgID: MessageQuoteInfo(
                      msgID: matches ? source.msgID : 'other-source')
                },
                replies: {},
              );
            },
            openDetails: (_, __, ___, ____) {},
            sendError: (_) => (message: '发送失败', reset: false),
            canStart: (_, __, ___) => true,
            contentTooLongMessage: '回复内容超长',
          ));

      // 模拟聊天窗口与详情页收到同一个可变对象，正式回包未携带原生引用。
      MessageInfo publish(String data,
          {String user = 'zhang',
          String sender = 'sender',
          int? status = 2,
          int risk = 0}) {
        final sent = MessageInfo(
          msgID: 'synced',
          status: MessageStatus.sendSuccess,
          from: MessageSenderInfo(userID: 'sender'),
          to: 'zhang',
          isSentBySelf: true,
          conversationType: ConversationType.c2c,
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '新回复'),
          rawMessage: V2TimMessage.fromJson({
            'elem_type': 1,
            'message_msg_id': 'confirmed',
            'message_sender': sender,
            'message_conv_type': 1,
            'message_conv_id': user,
            if (status != null) 'message_status': status,
            'message_is_from_self': true,
            'message_risk_type_identified': risk,
            'message_cloud_custom_str': data,
          }),
        );
        notificationCenter.post(
          MessageSendNotifyKey.messageSendSuccess,
          MessageSendEventData(conversationID: 'c2c_zhang', message: sent),
        );
        return sent;
      }

      publish('{}');
      publish(cloud, user: 'other');
      publish(cloud, sender: 'other');
      publish(cloud, risk: 2);
      // 成功通知不能覆盖明确的失败、删除或撤回状态。
      for (final status in [3, 4, 6]) {
        publish(cloud, status: status);
      }
      final sent = publish(cloud, user: '', status: 0);
      await tester.pumpAndSettle();
      expect(replies.single.msgID, 'confirmed');
      expect(replies.single.quoteInfo?.msgID, source.msgID);
      expect((replies.single.messagePayload as TextMessagePayload).text, '新回复');
      expect(sent.msgID, 'synced');
      expect(sent.quoteInfo, isNull);
      replies.clear();
      publish(cloud, status: null);
      await tester.pumpAndSettle();
      expect(replies.single.msgID, 'confirmed');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final (scenario, self, sender, sequence, accepted) in [
      ('回查确认本人', null, 'sender', 12, true),
      ('原包否认本人', false, 'sender', 12, false),
      ('发送账号不符', null, 'other', 12, false),
      ('无有效群序号', null, 'sender', 0, false),
    ]) {
      testWidgets('回复详情回执核对富文本提及代发身份，$scenario', (tester) async {
        final store = LoginStore.shared;
        final previous = store.loginState.loginUserInfo;
        await store.setSelfInfo(userInfo: UserProfile(userID: 'sender'));
        addTearDown(() async {
          await store.setSelfInfo(
              userInfo: previous ?? UserProfile(userID: ''));
        });
        final source = originalMessage();
        final replies = <MessageInfo>[];
        final recorded = <MessageInfo>[];
        await mount(tester,
            conversationID: 'group_test',
            fixedReplyTarget: source,
            onFixedReplySent: replies.add,
            onLocalMessageSent: recorded.add,
            richMentionSender: (payload, _, quoted) async {
          // 代发回查未给出本人方向时，转换器会把界面消息的方向设为否。
          final raw = V2TimMessage.fromJson({
            'message_msg_id': 'rich',
            'message_sender': sender,
            'message_conv_type': 2,
            'message_conv_id': 'test',
            'message_seq': sequence,
            'message_status': 2,
            if (self != null) 'message_is_from_self': self,
            'message_risk_type_identified': 0,
          });
          return MessageInfo(
            msgID: 'rich',
            from: MessageSenderInfo(userID: sender),
            to: 'test',
            sequence: sequence,
            conversationType: ConversationType.group,
            messageType: MessageType.custom,
            messagePayload: payload,
            status: MessageStatus.sendSuccess,
            quoteInfo: MessageQuoteInfo(msgID: quoted!.msgID),
            rawMessage: raw,
          );
        });
        final input =
            tester.state<MessageInputState>(find.byType(MessageInput));
        input.restoreRecalledDraft(ChatMessageRecallDraft(
          richContent: const RichContentMessage([
            RichTextBlock('**标题**\n\n@小张 请确认', title: true),
          ]).toCustomData(),
          cloudCustomData: '''
{"messageMentions":{"version":1,"items":[
{"kind":"user","userID":"zhang","displayName":"小张","blockIndex":0,"start":8,"length":3}]}}
''',
        ));
        await tester.pump();
        sendButton(tester).onPressed!();
        await tester.pumpAndSettle();
        expect(recorded.single.isSentBySelf, isFalse);
        if (accepted) {
          expect(replies.single.isSentBySelf, isTrue);
          expect(replies.single.quoteInfo?.msgID, source.msgID);
        } else {
          expect(replies, isEmpty);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    for (final detail in [false, true]) {
      testWidgets('${detail ? '回复详情隐藏' : '普通聊天和长按回复保留'}群名片直达入口',
          (tester) async {
        var opened = 0;
        await mount(tester,
            conversationID: 'group_test',
            fixedReplyTarget: detail ? originalMessage() : null,
            replyConfig: ChatMessageReplyConfig(
              project: (_, __) => (quotes: {}, replies: {}),
              openDetails: (_, __, ___, ____) {},
              sendError: (_) => (message: '发送失败', reset: false),
              canStart: (_, __, ___) => true,
              contentTooLongMessage: '回复内容超长',
            ), onPersonalCard: (_) async {
          opened++;
        });
        if (!detail) sdk.conversations.completeDraft('');
        await tester.pumpAndSettle();
        final card = find
            .bySemanticsIdentifier('tim.message_input_toolbar.personalCard');
        expect(find.bySemanticsIdentifier('tim.message_input_toolbar.more'),
            findsNothing);
        for (final action in ['emoji', 'mention', 'album', 'file']) {
          expect(
              find.bySemanticsIdentifier('tim.message_input_toolbar.$action'),
              findsOneWidget);
        }
        if (detail) {
          expect(card, findsNothing);
          await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
          await tester.pumpAndSettle();
          expect(card, findsNothing);
          expect(find.byIcon(AppIcons.circleAdd), findsNothing);
          return;
        }

        // 名片独立发送，打开选人页不得清除临时引用。
        expect(card.hitTestable(), findsOneWidget);
        final state =
            tester.state<MessageInputState>(find.byType(MessageInput));
        state.setQuotedMessage(originalMessage());
        await tester.pumpAndSettle();
        expect(cancel(), findsOneWidget);
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(opened, 1);
        expect(cancel(), findsOneWidget);
      },
          variant: const TargetPlatformVariant({
            TargetPlatform.android,
            TargetPlatform.iOS,
            TargetPlatform.ohos
          }));

      testWidgets('${detail ? '回复详情隐藏' : '普通聊天保留'}通话入口，仍可按住说话', (tester) async {
        // 两个页面使用相同的通话配置，只有详情绑定固定回复目标。
        await mount(tester,
            conversationID: 'c2c_zhang',
            fixedReplyTarget: detail ? originalMessage(group: false) : null,
            enableCalls: true);
        if (!detail) sdk.conversations.completeDraft('');
        await tester.pumpAndSettle();
        expect(find.bySemanticsIdentifier('tim.message_input_toolbar.call'),
            detail ? findsNothing : findsOneWidget);

        await tester.tap(find.byTooltip('切换语音输入'));
        await tester.pump();
        expect(find.bySemanticsIdentifier('chat.voice.hold'), findsOneWidget);
      });
    }

    testWidgets('空闲、聚焦和展开只显示作者提示，不自动提及或读写会话草稿', (tester) async {
      await mount(tester,
          conversationID: 'group_test',
          fixedReplyTarget: originalMessage(),
          placeholder: hint);
      await tester.pumpAndSettle();
      // 会话草稿读取会创建等待中的 SDK 请求，详情打开后不应发起该请求。
      expect(sdk.conversations._pending, isNull);
      expect(find.text(hint), findsOneWidget);
      expect(find.textContaining('详情原文'), findsNothing);
      expect(cancel(), findsNothing);
      await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
      await tester.pumpAndSettle();
      final inline = tester.widget<ExtendedTextField>(field);
      final body = inline.controller! as MentionTextEditingController;
      expect(inline.decoration?.hintText, hint);
      expect(body.text, isEmpty);
      expect(body.mentionList, isEmpty);
      expect(cancel(), findsNothing);

      // 展开编辑器使用独立输入控件，正文提示也不能回退成群名。
      await tester.tap(find.byKey(const Key('open_rich_content_editor')));
      await tester.pumpAndSettle();
      final rich = tester.widget<ExtendedTextField>(
          find.byKey(const Key('rich_content_text_1')));
      expect(rich.decoration?.hintText, hint);
      expect(rich.controller!.text, isEmpty);
      expect(cancel(), findsNothing);
      rich.controller!.text = '详情里的未发内容';
      await tester.pump();
      await tester.tap(find.byTooltip('收起富文本编辑器'));
      await tester.pumpAndSettle();
      expect(body.text, '详情里的未发内容');

      // 防抖保存和离页补存都不能覆盖普通聊天页的原草稿。
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(sdk.conversations.saved, isEmpty);
    });

    for (final group in [false, true]) {
      testWidgets('${group ? '群聊' : '单聊'}连续发送始终引用原文，提示不进入消息', (tester) async {
        final source = originalMessage(group: group);
        final submitted = <ChatMediaSendRequest>[];
        await mount(tester,
            conversationID: group ? 'group_test' : 'c2c_zhang',
            fixedReplyTarget: source,
            placeholder: hint, mediaSender: (request) async {
          submitted.add(request);
          return CompletionHandler();
        });
        await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
        await tester.pumpAndSettle();

        // 两次输入均从空正文开始，首条成功不应消耗详情的回复目标。
        for (final text in ['收到', '再确认一下']) {
          final controller =
              tester.widget<ExtendedTextField>(field).controller!;
          expect(controller.text, isEmpty);
          tester.testTextInput.enterText(text);
          await tester.pump();
          if (Theme.of(tester.element(field)).platform == TargetPlatform.iOS) {
            await tester.testTextInput.receiveAction(TextInputAction.send);
          } else {
            sendButton(tester).onPressed!();
          }
          await tester.pumpAndSettle();
          expect((submitted.last.payload as TextSendMessagePayload).text, text);
          expect(submitted.last.option.quotedMessage?.msgID, source.msgID);
          expect(submitted.last.message.quoteInfo?.timestamp, source.timestamp);
          expect(submitted.last.message.atUserList, isEmpty);
          expect(controller.text, isEmpty);
          expect(cancel(), findsNothing);
        }
        expect(submitted, hasLength(2));
        await tester.pumpWidget(const SizedBox.shrink());
        // 等待鸿蒙键盘位移动画的延迟回调结束。
        await tester.pump(const Duration(seconds: 1));
        expect(sdk.conversations.saved, isEmpty);
      },
          variant: const TargetPlatformVariant({
            TargetPlatform.android,
            TargetPlatform.iOS,
            TargetPlatform.ohos
          }));
    }

    testWidgets('手动提及仅提醒选中成员，创建失败后重试仍引用原消息', (tester) async {
      final sources = <String>[];
      final source = originalMessage();
      await mount(tester,
          conversationID: 'group_test',
          fixedReplyTarget: source,
          placeholder: hint,
          mentionPicker: (_) async =>
              [MentionInfo(userID: 'wang', displayName: '小王', startIndex: 0)],
          replyConfig: ChatMessageReplyConfig(
            project: (_, __) => (quotes: {}, replies: {}),
            openDetails: (_, __, ___, ____) {},
            sendError: (_) => (message: '发送失败', reset: false),
            canStart: (_, __, ___) => true,
            contentTooLongMessage: '回复内容超长',
            sendMentionReply: (id, send) {
              sources.add(id);
              return send();
            },
          ));
      await tester.tap(find.byTooltip('提及成员'));
      await tester.pumpAndSettle();
      final body = tester.widget<ExtendedTextField>(field).controller!;
      expect(body.text, '@小王 ');
      await enter(tester, '@小王 请确认');

      // 测试 SDK 默认拒绝创建提及，保留手动提及便于在同一页面重试。
      for (var attempt = 1; attempt <= 2; attempt++) {
        sendButton(tester).onPressed!();
        await tester.pump(const Duration(seconds: 1));
        expect(sources, List.filled(attempt, source.msgID));
        expect(sdk.messages.mentionMessages, hasLength(attempt));
        expect(sdk.messages.mentionMessages.last.targets, ['wang']);
        expect(sdk.messages.mentionMessages.last.text, '@小王 请确认');
        expect(body.text, '@小王 请确认');
        expect(cancel(), findsNothing);
      }
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('只剩一个回复名额时历史文件占用名额，成功后只刷新本条且不改原件', (tester) async {
      final source = originalMessage(group: false);
      final file = MessageInfo(
        msgID: 'file',
        status: MessageStatus.sendSuccess,
        messageType: MessageType.file,
        messagePayload: FileMessagePayload(fileName: '历史文件.pdf'),
      );
      // ignore: invalid_use_of_internal_member
      file.rawMessage = _Message('file');
      final confirmed = <MessageInfo>[];
      final bound = <String>[];
      final checks = <int>[];
      await mount(tester,
          fixedReplyTarget: source,
          fixedReplyCount: 9,
          onFixedReplySent: confirmed.add,
          placeholder: hint,
          replyConfig: ChatMessageReplyConfig(
            project: (_, __) => (quotes: {}, replies: {}),
            openDetails: (_, __, ___, ____) {},
            sendError: (_) => (message: '发送失败', reset: false),
            canStart: (_, __, count) {
              checks.add(count);
              return count < 10;
            },
            contentTooLongMessage: '回复内容超长',
            sendMentionReply: (id, send) {
              bound.add(id);
              return send();
            },
          ),
          fileSelector: (_) async => [
                file,
                MessageInfo(
                  messageType: MessageType.file,
                  messagePayload: FileMessagePayload(
                      filePath: '/待发.pdf', fileName: '待发.pdf'),
                ),
              ]);
      await tester
          .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.file'));
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(checks, [9, 10]);
      expect(sdk.messages.sentIds, ['forward_file']);
      expect(bound, [source.msgID]);
      expect(file.quoteInfo, isNull);
      // 输入仓库发布创建事件时尚未确认送达，不能先计入成功回复。
      sdk.messages.publishNextMessageId();
      await tester.pump();
      expect(confirmed, isEmpty);
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
      expect(confirmed.single.msgID, 'forward_file');
      expect(confirmed.single.quoteInfo?.msgID, source.msgID);
      // 详情刷新返回前连续选择，也不能再次使用已经成功提交的名额。
      await tester.pump(const Duration(seconds: 1));
      await tester
          .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.file'));
      await tester.pumpAndSettle();
      expect(checks, [9, 10, 10, 10]);
      expect(sdk.messages.sentIds, ['forward_file']);
      expect(sdk.conversations.saved, isEmpty);
    });

    testWidgets('批量选择手机文件时每条都引用原文，保留未发正文', (tester) async {
      final source = originalMessage();
      final submitted = <ChatMediaSendRequest>[];
      await mount(tester,
          conversationID: 'group_test',
          fixedReplyTarget: source,
          placeholder: hint,
          fileSelector: (_) async => [
                for (final name in ['第一份.pdf', '第二份.pdf'])
                  MessageInfo(
                    messageType: MessageType.file,
                    messagePayload:
                        FileMessagePayload(filePath: '/$name', fileName: name),
                  ),
              ],
          mediaSender: (request) async {
            submitted.add(request);
            return CompletionHandler();
          });
      await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
      await tester.pumpAndSettle();
      await enter(tester, '待补充说明');
      await tester
          .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.file'));
      // 附件在占位气泡派发后才进入发送队列。
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(submitted, hasLength(2));
      for (final request in submitted) {
        expect(request.option.quotedMessage?.msgID, source.msgID);
        expect(request.message.quoteInfo?.msgID, source.msgID);
      }
      expect(tester.widget<ExtendedTextField>(field).controller!.text, '待补充说明');
      expect(sdk.conversations.saved, isEmpty);
    });
  });

  group('群聊回复自动提及', () {
    const zhang = (userID: 'zhang', displayName: '小张');
    const other = (userID: 'other', displayName: '小张');
    Finder cancel() => find.bySemanticsIdentifier('tim.reply.cancel');
    final input = find.byKey(const Key('message_input_text_field'));
    final sources = <String>[];
    final config = ChatMessageReplyConfig(
      project: (_, __) => (quotes: {}, replies: {}),
      openDetails: (_, __, ___, ____) {},
      sendError: (_) => (message: '发送失败', reset: false),
      canStart: (_, __, ___) => true,
      contentTooLongMessage: '回复内容超长',
      sendMentionReply: (id, send) {
        sources.add(id);
        return send();
      },
    );
    setUp(sources.clear);

    MessageInfo source(String id) => MessageInfo(
          msgID: 'source-$id',
          conversationType: ConversationType.group,
          from: MessageSenderInfo(userID: id, nickname: '小张'),
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '原文'),
        );

    MentionTextEditingController body(WidgetTester tester) =>
        tester.widget<ExtendedTextField>(input).controller!
            as MentionTextEditingController;

    testWidgets('草稿迟到时只补入最终对象，取消后还原原稿', (tester) async {
      await mount(tester, conversationID: 'group_test', replyConfig: config);
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(source('zhang'), sender: zhang);
      state.setQuotedMessage(source('other'), sender: other);
      sdk.conversations.completeDraft('原稿');
      await tester.pumpAndSettle();
      final controller = body(tester);
      expect(controller.text, '原稿@小张 ');
      expect(controller.mentionList.single.userID, 'other');
      expect(controller.selection.extentOffset, controller.text.length);
      await tester.tap(cancel());
      await tester.pump();
      expect(controller.text, '原稿');
      expect(controller.mentionList, isEmpty);
    });

    testWidgets('切换同名成员只替换自动提及，保留选区正文和手动提及', (tester) async {
      await mount(tester,
          conversationID: 'group_test',
          replyConfig: config,
          mentionPicker: (_) async => throw StateError('回复不应弹出选人'));
      sdk.conversations.completeDraft('前后');
      await tester.pumpAndSettle();
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      final controller = body(tester);
      controller.selection =
          const TextSelection(baseOffset: 1, extentOffset: 0);
      state.setQuotedMessage(source('zhang'), sender: zhang);
      state.setQuotedMessage(source('zhang'), sender: zhang);
      expect(controller.text, '前@小张 后');
      expect(controller.selection.extentOffset, 5);
      state.insertMention(userID: 'wang', displayName: '小王');
      state.setQuotedMessage(source('other'), sender: other);
      await tester.pump();
      expect(controller.text, '前@小张 @小王 后');
      expect(controller.mentionList.map((m) => m.userID), ['other', 'wang']);
      // 用户已有的同人提及可以直接复用，取消引用不能将它一起删掉。
      state.setQuotedMessage(source('wang'),
          sender: (userID: 'wang', displayName: '新昵称'));
      await tester.pump();
      await tester.tap(cancel());
      await tester.pump();
      expect(controller.text, '前@小王 后');
      expect(controller.mentionList.single.userID, 'wang');
      expect(controller.mentionList.single.startIndex, 1);
    });

    testWidgets('手动退格删除后可仅引用，重新手动提及同一人后取消仍保留', (tester) async {
      await mount(tester, conversationID: 'group_test', replyConfig: config);
      sdk.conversations.completeDraft('');
      await tester.pump();
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(source('zhang'), sender: zhang);
      await tester.pump();
      final controller = body(tester);
      await enter(tester, '@小张');
      expect(controller.text, isEmpty);
      expect(controller.mentionList, isEmpty);
      expect(cancel(), findsOneWidget);
      state.insertMention(userID: 'zhang', displayName: '小张');
      await tester.pump();
      await tester.tap(cancel());
      await tester.pump();
      expect(controller.text, '@小张 ');
      expect(controller.mentionList.single.userID, 'zhang');
    });

    testWidgets('旧草稿末尾缺少提及空格时保留已有身份且不越界', (tester) async {
      await mount(tester, conversationID: 'group_test', replyConfig: config);
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(source('zhang'), sender: zhang);
      sdk.conversations.completeDraft(RichContentDraft(blocks: [
        RichContentDraftTextBlock(1, '@小王', mentions: [
          MentionInfo(userID: 'wang', displayName: '小王', startIndex: 0),
        ]),
      ]).toPersistedString());
      await tester.pumpAndSettle();
      expect(body(tester).text, '@小张 @小王');
      expect(body(tester).mentionList.map((m) => m.userID), ['zhang', 'wang']);
      await tester.tap(cancel());
      await tester.pump();
      expect(body(tester).text, '@小王');
      expect(body(tester).mentionList.single.startIndex, 0);
    });

    testWidgets('已有三十个不同提及仍可引用且不自动追加', (tester) async {
      await mount(tester, conversationID: 'group_test', replyConfig: config);
      sdk.conversations.completeDraft('');
      await tester.pump();
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      for (var i = 0; i < 30; i++) {
        state.insertMention(userID: 'member-$i', displayName: '成员$i');
      }
      state.setQuotedMessage(source('zhang'), sender: zhang);
      await tester.pump();
      expect(body(tester).mentionList, hasLength(30));
      expect(body(tester).text, isNot(contains('@小张')));
      expect(cancel(), findsOneWidget);
    });

    testWidgets('草稿未返回就取消回复时不补入提及', (tester) async {
      await mount(tester, conversationID: 'group_test', replyConfig: config);
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(source('zhang'), sender: zhang);
      await tester.pump();
      await tester.tap(cancel());
      sdk.conversations.completeDraft('原稿');
      await tester.pumpAndSettle();
      expect(body(tester).text, '原稿');
      expect(body(tester).mentionList, isEmpty);
    });

    testWidgets('草稿返回前展开后取消仅移除自动提及，收起保留新输入', (tester) async {
      await mount(tester, conversationID: 'group_test', replyConfig: config);
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(source('zhang'), sender: zhang);
      await tester.pump();
      await tester.tap(find.byKey(const Key('open_rich_content_editor')));
      await tester.pumpAndSettle();
      sdk.conversations.completeDraft('');
      await tester.pump();
      final editor = find.byType(RichContentEditorSheet);
      final field = tester.widget<ExtendedTextField>(find.descendant(
          of: editor, matching: find.byKey(const Key('rich_content_text_1'))));
      final rich = field.controller! as MentionTextEditingController;
      expect(rich.mentionList.single.userID, 'zhang');
      rich.text = '@小张 已收到';
      await tester.pump();
      await tester.tap(find.descendant(of: editor, matching: cancel()));
      await tester.pumpAndSettle();
      expect(rich.text, '已收到');
      expect(rich.mentionList, isEmpty);
      expect(cancel(), findsNothing);
      await tester.tap(find.byTooltip('收起富文本编辑器'));
      await tester.pumpAndSettle();
      expect(body(tester).text, '已收到');
      expect(body(tester).mentionList, isEmpty);
    });

    testWidgets('独立文件发送消耗引用后仅移除自动提及', (tester) async {
      await mount(tester,
          conversationID: 'group_test',
          replyConfig: config,
          fileSelector: (_) async => [
                MessageInfo(
                  messageType: MessageType.file,
                  messagePayload: FileMessagePayload(
                      filePath: '/test.pdf', fileName: 'test.pdf'),
                )
              ]);
      sdk.conversations.completeDraft('原稿');
      await tester.pump();
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(source('zhang'), sender: zhang);
      await tester.pump();
      expect(body(tester).text, '原稿@小张 ');
      await tester
          .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.file'));
      await tester.pump();
      await tester.pump(Duration.zero);
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
      expect(cancel(), findsNothing);
      expect(body(tester).text, '原稿');
      expect(body(tester).mentionList, isEmpty);
    });

    for (final switchReply in [false, true]) {
      testWidgets('富文本回复回包后${switchReply ? '保留新选择的同人回复' : '清空已发送内容'}',
          (tester) async {
        final confirmed = Completer<MessageInfo>();
        final sourceMessage = source('zhang');
        await mount(tester, conversationID: 'group_test', replyConfig: config,
            richMentionSender: (_, mentions, quote) {
          expect(quote, same(sourceMessage));
          expect(mentions.single['userID'], 'zhang');
          return confirmed.future;
        });
        sdk.conversations.completeDraft(const RichContentDraft(
          title: '通知',
          blocks: [RichContentDraftTextBlock(1, '收到')],
        ).toPersistedString());
        await tester.pump();
        final state =
            tester.state<MessageInputState>(find.byType(MessageInput));
        state.setQuotedMessage(sourceMessage, sender: zhang);
        await tester.pump();
        sendButton(tester).onPressed!();
        await tester.pump();
        expect(sources, ['source-zhang']);
        // 即使重新点选同一条消息，前一次回包也只能清理它自己的回复。
        if (switchReply) state.setQuotedMessage(sourceMessage, sender: zhang);
        confirmed.complete(MessageInfo(msgID: 'sent'));
        await tester.pumpAndSettle();
        expect(body(tester).text, switchReply ? '收到@小张 ' : '');
        expect(body(tester).mentionList, hasLength(switchReply ? 1 : 0));
        expect(cancel(), switchReply ? findsOneWidget : findsNothing);
      });
    }

    testWidgets('原生文字发送绑定原消息，创建失败后保留引用和成员供重试', (tester) async {
      await mount(tester, conversationID: 'group_test', replyConfig: config);
      sdk.conversations.completeDraft('');
      await tester.pump();
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(source('zhang'), sender: zhang);
      await tester.pump();
      await enter(tester, '@小张 收到');
      // 测试 SDK 在创建阶段返回失败，每次重试都应携带同一引用和唯一提醒目标。
      for (var attempt = 1; attempt <= 2; attempt++) {
        if (Theme.of(tester.element(input)).platform == TargetPlatform.iOS) {
          await tester.testTextInput.receiveAction(TextInputAction.send);
        } else {
          sendButton(tester).onPressed!();
        }
        await tester.pump(const Duration(seconds: 1));
        expect(sources, List.filled(attempt, 'source-zhang'));
        expect(sdk.messages.mentionMessages, hasLength(attempt));
        expect(sdk.messages.mentionMessages.last.targets, ['zhang']);
        expect(sdk.messages.mentionMessages.last.text, '@小张 收到');
        expect(body(tester).mentionList.single.userID, 'zhang');
        expect(cancel(), findsOneWidget);
      }
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpWidget(const SizedBox.shrink());
    },
        variant: const TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));
  });

  testWidgets('群聊原生提及发送保留空格和目标成员', (tester) async {
    await mount(tester, conversationID: 'group_test');
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, ' \n  ');
    tester
        .state<MessageInputState>(find.byType(MessageInput))
        .insertMention(userID: 'member', displayName: '小张');
    await tester.pump();
    if (Theme.of(tester.element(find.byType(MessageInput))).platform ==
        TargetPlatform.iOS) {
      expect(find.bySemanticsIdentifier('tim.message_input_toolbar.send'),
          findsNothing);
      await tester.tap(find.byKey(const Key('message_input_text_field')));
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.send);
    } else {
      sendButton(tester).onPressed!();
    }
    await tester.pump();
    final message = sdk.messages.mentionMessages.single;
    expect(message.text, '  @小张 ');
    expect(message.targets, ['member']);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox.shrink());
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }));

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
    for (final (source, preview) in [
      ('[ZDEmoji_Like]', '[点赞]'),
      ('[ZDEmoji_Like][ZDEmoji_Smile]', '[点赞][微笑]'),
      ('你好[ZDEmoji_Like]', '你好[点赞]'),
      ('[ZDEmoji_Unknown]', '[ZDEmoji_Unknown]'),
      ('${'字' * 48}[ZDEmoji_Like]', '字' * 48),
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
      expect(sdk.messages.pushDescriptions.last, preview);
      sdk.messages.completeSend();
      await tester.pump();
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('富文本推送先按会话摘要转换表情再截取，正文与搜索字段仍保留编码', (tester) async {
    EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
      EmojiPickerModelItem(
          name: '[ZDEmoji_Like]',
          label: '点赞',
          path: 'call_assets/handsfree_on.png'),
    ]);
    await mount(tester);
    final prefix = '字' * 42;
    final body = '$prefix[ZDEmoji_Like]尾巴';
    sdk.conversations.completeDraft(RichContentDraft(
      title: '通知',
      blocks: [RichContentDraftTextBlock(1, body)],
    ).toPersistedString());
    await tester.pumpAndSettle();
    sendButton(tester).onPressed!();
    await tester.pump();
    expect(sdk.messages.pushDescriptions.single, '通知 $prefix[点赞]尾');
    expect(sdk.messages.customData.single, contains(body));
    expect(sdk.messages.customDescriptions.single, startsWith('**通知**'));
    sdk.messages.completeSend();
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
      title: '   ',
      blocks: [RichContentDraftTextBlock(1, '\n  [ZDEmoji_Like]  \n  ')],
    ).toPersistedString());
    await tester.pump();
    await tester
        .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.send'));
    await tester.pump();
    expect(sdk.messages.faceMessages, [(index: 0, data: '  [ZDEmoji_Like]  ')]);
    expect(sdk.messages.customData, isEmpty);
    sdk.messages.completeSend();
    await tester.pumpWidget(const SizedBox());
  });

  for (final expanded in [true, false]) {
    testWidgets('${expanded ? '展开' : '收起'}富文本发送只过滤首尾空白行', (tester) async {
      await mount(tester);
      sdk.conversations.completeDraft('');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('open_rich_content_editor')));
      await tester.pumpAndSettle();

      final title = find.byKey(const Key('rich_content_title'));
      final body = find.byKey(const Key('rich_content_text_1'));
      await tester.tap(title);
      await tester.pump();
      tester.testTextInput.enterText('  ');
      await tester.tap(body);
      await tester.pump();
      tester.testTextInput.enterText(' \n\n　 ');
      await tester.pumpAndSettle();
      final editor = tester.state<RichContentEditorSheetState>(
          find.byType(RichContentEditorSheet));
      expect(editor.canSend, isFalse);
      await editor.send();
      expect(sdk.messages.created, 0);

      await tester.tap(title);
      await tester.pump();
      tester.testTextInput.enterText('  通知 *原文*  ');
      await tester.tap(body);
      await tester.pump();
      tester.testTextInput.enterText(' \n  **正文**  \n　\n 第二行 \n\n');
      await tester.pumpAndSettle();
      if (expanded) {
        unawaited(editor.send());
      } else {
        await tester.tap(find.byTooltip('收起富文本编辑器'));
        await tester.pumpAndSettle();
        sendButton(tester).onPressed!();
      }
      await tester.pump();
      final content =
          RichContentMessage.tryParse(sdk.messages.customData.single)!;
      expect(content.title, '  通知 *原文*  ');
      expect((content.blocks.single as RichTextBlock).leadingTitle!.body,
          '  **正文**  \n　\n 第二行 ');
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('原音与语音转文字的通用失败提示不会覆盖回复上限', (tester) async {
    var code = 8001;
    await mount(tester,
        voicePreview: true,
        fixedReplyTarget: MessageInfo(
          msgID: 'original',
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '原文'),
        ),
        replyConfig: ChatMessageReplyConfig(
          project: (_, __) => (quotes: {}, replies: {}),
          openDetails: (_, __, ___, ____) {},
          sendError: (error) => (
            message: isReplyLimitCode(error) ? '该消息的回复内容已达上限' : '回复失败',
            reset: false,
          ),
          canStart: (_, __, ___) => true,
          contentTooLongMessage: '输入内容过长',
        ),
        mediaSender: (_) async => CompletionHandler()..errorCode = code);
    await tester.pumpAndSettle();
    // 只打开输入区的录音预览浮层，直接验证发送回调，不启动麦克风。
    final portals = tester.widgetList<OverlayPortal>(find.descendant(
        of: find.byType(MessageInput), matching: find.byType(OverlayPortal)));
    portals
        .firstWhere((portal) => portal.child is IgnorePointer)
        .controller
        .show();
    await tester.pumpAndSettle();
    final preview =
        tester.widget<VoiceRecordPreview>(find.byType(VoiceRecordPreview));
    final audio = RecordInfo(duration: 1, path: '/test/voice.m4a');
    expect(await preview.onSendAudio(audio), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('该消息的回复内容已达上限'), findsOneWidget);
    AppToast.clear('tim.reply.error');
    await tester.pump();
    code = 93000;
    expect(await preview.onSendText('转换后的文字', []), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('该消息的回复内容已达上限'), findsOneWidget);
    code = -1;
    expect(await preview.onSendAudio(audio), isFalse);
    await tester.pumpAndSettle();
    expect(find.text('语音消息发送失败'), findsOneWidget);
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
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('atomic_x/permission'),
      (_) async => 'granted',
    );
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
      Future<void> emit(String type,
              [Map<String, Object?> fields = const {}]) =>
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
            for (var id = 10; id <= 14; id++) {'id': id, 'mediaType': id % 2},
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
      expect(
          editor.beginMediaPreparation(AlbumMedia(
            id: id,
            mediaType: id.isEven ? AlbumMediaType.video : AlbumMediaType.image,
          )),
          isNotNull);
    }
    await tester.pump();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pump();

    final album = find.bySemanticsIdentifier('tim.message_input_toolbar.album');
    final controller = tester
        .widget<ExtendedTextField>(
          find.byKey(const Key('message_input_text_field')),
        )
        .controller!;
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
    // 测试直接创建的五个占位没有原生任务，结束前从草稿移除。
    controller.clear();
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

  /// 用七列多行目录复现手机底部安全区和最后一列表情的点击边界。
  Future<void> openComposerEmojis(WidgetTester tester, String id,
      {bool withReply = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    const image =
        AssetImage('call_assets/handsfree_on.png', package: 'tuikit_atomic_x');
    EmojiManager.configure(
      assetPackage: 'tuikit_atomic_x',
      emojis: List.generate(
          42,
          (i) => EmojiPickerModelItem(
              name: '[ZDEmoji_Test$i]', label: '表情$i', path: image.assetName)),
    );
    // 保留可切换的图片分类，验证两个按钮仅属于默认表情。
    await mount(tester,
        conversationID: id,
        imageStickerPack: ChatImageStickerPack(
          label: '图片表情',
          cover: image,
          stickers: const [],
          prepareImage: (_) async => throw StateError('不应发送图片'),
        ));
    sdk.conversations.completeDraft('');
    await tester.pump();
    // 引用和提及会请求输入焦点，先装配草稿再打开表情面板。
    if (withReply) {
      final state = tester.state<MessageInputState>(find.byType(MessageInput));
      state.setQuotedMessage(MessageInfo(
          msgID: 'quote',
          status: MessageStatus.sendSuccess,
          messageType: MessageType.text,
          messagePayload: TextMessagePayload(text: '原文')));
      state.insertMention(userID: 'member', displayName: '小张');
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('表情'));
    await tester.pumpAndSettle();
  }

  testWidgets('普通输入框连续插入表情后跟随光标，中途编辑不跳到末尾', (tester) async {
    await openComposerEmojis(tester, 'c2c_test');
    const code = '[ZDEmoji_Test0]';
    final emoji = find.bySemanticsIdentifier('tim.emoji.insert.$code');
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    final controller = field.controller!;
    final scroll = field.scrollController!;
    final render = tester
        .state<ExtendedEditableTextState>(find.byType(ExtendedEditableText))
        .renderEditable as ExtendedRenderEditable;

    // 一个表情在草稿里占多个字符，在排版时只占一个位置。
    void expectInsertedEmojiVisible() {
      final caret = render.getActualSelection()!.extent;
      final box = render
          .getBoxesForSelection(TextSelection(
            baseOffset: caret.offset - 1,
            extentOffset: caret.offset,
          ))
          .single;
      expect(box.top, greaterThanOrEqualTo(-0.5),
          reason: '表情位置 $box，正文滚动偏移 ${scroll.offset}');
      expect(box.bottom, lessThanOrEqualTo(render.size.height + 0.5));
      expect(render.getLocalRectForCaret(caret).center.dy,
          inInclusiveRange(0.0, render.size.height));
    }

    // 从空输入框连续点选，确保滚动来自表情插入而非系统键盘或焦点变化。
    for (var i = 0; i < 70; i++) {
      await tester.tap(emoji);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(controller.text, code * 70);
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, 0.5));
    expectInsertedEmojiVisible();

    // 用户手动滚回首行再插入表情，不能强制滚到底部。
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    controller.selection = TextSelection.collapsed(offset: code.length);
    await tester.tap(emoji);
    await tester.pumpAndSettle();
    expect(controller.selection.extentOffset, code.length * 2);
    expectInsertedEmojiVisible();
    await tester.pumpWidget(const SizedBox());
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.ohos,
      }));

  testWidgets('群聊普通输入框长文字末尾插入快捷表情后跟随光标', (tester) async {
    await openComposerEmojis(tester, 'group_test');
    const text = '第一行\n第二行\n第三行\n第四行\n第五行';
    await enter(tester, text);
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    final scroll = field.scrollController!;
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    expect(scroll.offset, 0);

    // 快捷栏与表情网格共用插入路径，退格后仍需保留原有多行正文。
    await tester
        .tap(find.bySemanticsIdentifier('tim.emoji.quick.[ZDEmoji_Test0]'));
    await tester.pumpAndSettle();
    expect(field.controller!.text, '$text[ZDEmoji_Test0]');
    expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, 0.5));
    await tester.tap(find.bySemanticsIdentifier('tim.emoji.delete'));
    await tester.pumpAndSettle();
    expect(field.controller!.text, text);
    expect(field.controller!.selection.extentOffset, text.length);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('普通表情面板仅 iOS 右下角发送，退格固定在上方且不挡末行', (tester) async {
    await openComposerEmojis(tester, 'c2c_test');
    final send = find.bySemanticsIdentifier('tim.emoji.send');
    final delete = find.bySemanticsIdentifier('tim.emoji.delete');
    final category = find.bySemanticsIdentifier('tim.emoji.category.default');
    expect(delete, findsOneWidget);
    final isIOS =
        Theme.of(tester.element(category)).platform == TargetPlatform.iOS;
    if (isIOS) {
      expect(send, findsOneWidget);
      final sendRect = tester.getRect(send);
      final deleteRect = tester.getRect(delete);
      expect(sendRect.right, 390);
      expect(sendRect.bottom, 844 - 34);
      expect(deleteRect.bottom, sendRect.top);
      expect(deleteRect.center.dx, sendRect.center.dx);
      expect(
          tester
              .getSemantics(send)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isFalse);
      await tester.tap(send);
      await tester.pump();
      expect(sdk.messages.created, 0);

      // 滚至目录末端，最后一个表情必须仍然可以插入和整块删除。
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(tester.getRect(send), sendRect);
      expect(tester.getRect(delete), deleteRect);
      final last =
          find.bySemanticsIdentifier('tim.emoji.insert.[ZDEmoji_Test41]');
      expect(tester.getRect(last).bottom, lessThanOrEqualTo(deleteRect.top));
      await tester.tap(last);
      await tester.pumpAndSettle();
      final field =
          tester.widget<ExtendedTextField>(find.byType(ExtendedTextField));
      expect(field.controller!.text, '[ZDEmoji_Test41]');
      expect(
          tester
              .getSemantics(send)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue);
      await tester.tap(delete);
      await tester.pump();
      expect(field.controller!.text, isEmpty);
      await tester.tap(last);
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.tap(send);
      await tester.pump();
      expect(sdk.messages.faceMessages, [(index: 0, data: '[ZDEmoji_Test41]')]);
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
    } else {
      expect(send, findsNothing);
      expect(tester.getCenter(delete).dy, tester.getCenter(category).dy);
    }
    await tester
        .tap(find.bySemanticsIdentifier('tim.emoji.category.image_stickers'));
    await tester.pumpAndSettle();
    expect(delete, findsNothing);
    expect(send, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 500));
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.ohos,
      }));

  testWidgets('iOS 群聊表情面板连续退格后发送文字和表情', (tester) async {
    await openComposerEmojis(tester, 'group_test');
    await enter(tester, '你好👍🏽[ZDEmoji_Test1]');
    final delete = find.bySemanticsIdentifier('tim.emoji.delete');
    await tester.tap(delete);
    await tester.pump();
    await tester.tap(delete);
    await tester.pump();
    final field =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField));
    expect(field.controller!.text, '你好');
    await tester
        .tap(find.bySemanticsIdentifier('tim.emoji.quick.[ZDEmoji_Test0]'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.emoji.send'));
    await tester.pump();
    expect(sdk.messages.textMessages, ['你好[ZDEmoji_Test0]']);
    expect(sdk.messages.groupIDs, ['test']);
    sdk.messages.completeSend();
    await tester.pumpAndSettle();
    expect(field.controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox());
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('iOS 群聊表情面板提交提及失败时保留引用与草稿', (tester) async {
    await openComposerEmojis(tester, 'group_test', withReply: true);
    await tester
        .tap(find.bySemanticsIdentifier('tim.emoji.quick.[ZDEmoji_Test0]'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.emoji.send'));
    await tester.pump();
    // 模拟的 SDK 拒绝创建提及消息，原成员和表情应保留以便再次提交。
    final message = sdk.messages.mentionMessages.single;
    expect(message.text, '@小张 [ZDEmoji_Test0]');
    expect(message.targets, ['member']);
    expect(find.textContaining('原文'), findsOneWidget);
    final field =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField));
    expect(field.controller!.text, message.text);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox());
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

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

  for (final conversation in ['c2c_test', 'group_test']) {
    testWidgets('$conversation 跨端表情连续发送保持面板展开，保留草稿和引用', (tester) async {
      final store = LoginStore.shared;
      final previous = store.loginState.loginUserInfo;
      await store.setSelfInfo(userInfo: UserProfile(userID: 'sender'));
      addTearDown(() async {
        await store.setSelfInfo(userInfo: previous ?? UserProfile(userID: ''));
      });
      const image = AssetImage('call_assets/handsfree_on.png',
          package: 'tuikit_atomic_x');
      // 面板需要非空的默认表情目录，独立运行时不能依赖其他用例的注册顺序。
      EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
        EmojiPickerModelItem(
            name: '[ZDEmoji_Like]',
            label: '点赞',
            path: 'call_assets/handsfree_on.png'),
      ]);
      var now = DateTime(2026);
      final snapshot = OaStickerMessage.validate(
        id: '90071992547409933',
        assetId: '90071992547409934',
        name: '比心',
        url: 'https://cdn.test/old.webp',
        sha256: 'a' * 64,
      )!;
      final like = OaStickerMessage.validate(
        id: '35',
        assetId: '36',
        name: '点赞',
        url: 'https://cdn.test/like.webp',
        sha256: 'b' * 64,
      )!;
      await mount(
        tester,
        conversationID: conversation,
        actionGuard: ActionGuard(now: () => now),
        imageStickerPack: ChatImageStickerPack.catalog(
          defaultCover: image,
          builder: (_, render) => render(const [
            ChatImageStickerGroup(
                id: '23',
                label: '动态',
                cover: image,
                stickers: [
                  ChatImageSticker(id: 'heart', label: '比心', image: image),
                  ChatImageSticker(id: 'like', label: '点赞', image: image),
                ]),
          ]),
          prepareImage: (_) async => fail('跨端协议不能上传原图'),
          prepareSticker: (id) => id == 'heart' ? snapshot : like,
        ),
      );
      sdk.conversations.completeDraft('');
      await tester.pump();
      await enter(tester, '保留草稿');
      tester
          .state<MessageInputState>(find.byType(MessageInput))
          .setQuotedMessage(MessageInfo(
              msgID: 'quote',
              status: MessageStatus.sendSuccess,
              messageType: MessageType.text,
              messagePayload: TextMessagePayload(text: '保留引用')));
      await tester.pump();
      await tester
          .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsIdentifier('tim.emoji.category.23'));
      await tester.pumpAndSettle();
      final sticker = find.bySemanticsIdentifier('tim.emoji.sticker.heart');
      final field = tester.widget<ExtendedTextField>(
          find.byKey(const Key('message_input_text_field')));
      final selection = field.controller!.selection;
      // 首条消息尚未回包时，原分类仍可点击，同图防重不应阻止另一张表情。
      await tester.tap(sticker);
      await tester.pump();
      expect(sticker.hitTestable(), findsOneWidget);
      await tester.tap(sticker);
      await tester.pump();
      expect(sdk.messages.mediaPaths, isEmpty);
      expect(sdk.messages.customData, [snapshot.toPayload().customData]);
      expect(sdk.messages.customDescriptions, ['[表情]']);
      expect(sdk.messages.customExtensions, ['oa_sticker']);
      expect(sdk.messages.pushDescriptions, ['[表情]']);
      expect(sdk.messages.receivers.single,
          conversation.startsWith('c2c_') ? 'test' : '');
      expect(sdk.messages.groupIDs.single,
          conversation.startsWith('group_') ? 'test' : '');
      await tester.tap(find.bySemanticsIdentifier('tim.emoji.sticker.like'));
      await tester.pump();
      expect(sdk.messages.customData,
          [snapshot.toPayload().customData, like.toPayload().customData]);
      sdk.messages.completeSend();
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
      expect(sticker.hitTestable(), findsOneWidget);
      expect(find.textContaining('保留引用'), findsOneWidget);
      expect(field.controller!.text, '保留草稿');
      expect(field.controller!.selection, selection);

      // 防重窗口到期后可再次发送，迟到的回包不能重新打开用户已收起的面板。
      now = now.add(const Duration(milliseconds: 500));
      await tester.tap(sticker);
      await tester.pump();
      expect(sdk.messages.customData, hasLength(3));
      expect(sdk.messages.customData.last, snapshot.toPayload().customData);
      tester
          .state<MessageInputState>(find.byType(MessageInput))
          .collapseAllPanels();
      await tester.pump();
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
      expect(find.byType(EmojiPicker), findsNothing);
    },
        variant: const TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.ohos,
        }));
  }

  testWidgets('跨端表情重发使用原始消息身份，不创建第二条消息', (tester) async {
    final sticker = OaStickerMessage.validate(
        id: '1',
        assetId: '2',
        name: '比心',
        url: 'https://cdn.test/old.webp',
        sha256: 'a' * 64)!;
    final failed = MessageInfo(
        msgID: 'failed',
        messageType: MessageType.custom,
        messagePayload: sticker.toPayload(),
        status: MessageStatus.sendFail);
    // 失败行携带首次发送的 SDK 对象，重试只能走同一个 ID。
    // ignore: invalid_use_of_internal_member
    failed.rawMessage = _Message('failed');
    final retry =
        MessageResender.resend(message: failed, conversationID: 'c2c_test');
    await tester.pump();
    expect(sdk.messages.created, 0);
    expect(sdk.messages.sentIds, ['failed']);
    sdk.messages.completeSend();
    await retry;
  });

  for (final (conversation, dynamicCatalog) in [
    ('c2c_test', true),
    ('group_test', true),
    ('c2c_test', false),
  ]) {
    testWidgets('$conversation 图片表情直接发送并保留草稿、引用和选中分类（动态目录 $dynamicCatalog）',
        (tester) async {
      final store = LoginStore.shared;
      final previous = store.loginState.loginUserInfo;
      await store.setSelfInfo(userInfo: UserProfile(userID: 'sender'));
      addTearDown(() async {
        await store.setSelfInfo(userInfo: previous ?? UserProfile(userID: ''));
      });
      const image = AssetImage('call_assets/handsfree_on.png',
          package: 'tuikit_atomic_x');
      const defaultEmojiCover =
          AssetImage('call_assets/mute_on.png', package: 'tuikit_atomic_x');
      EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
        EmojiPickerModelItem(
            name: '[ZDEmoji_Like]',
            label: '点赞',
            path: 'call_assets/handsfree_on.png'),
      ]);
      var now = DateTime(2026);
      var prepared = 0;
      final requests = <ChatMediaSendRequest>[];
      const stickers = [
        ChatImageSticker(id: 'happy_birthday', label: '生日快乐', image: image),
      ];
      final path =
          dynamicCatalog ? '/test/sample.webp' : '/test/happy_birthday.png';
      Future<ImageMessagePayload> prepareImage(String id) async {
        expect(id, 'happy_birthday');
        prepared++;
        return ImageMessagePayload(
            originalImagePath: path,
            originalImageWidth: 96,
            originalImageHeight: 96);
      }

      await mount(
        tester,
        conversationID: conversation,
        actionGuard: ActionGuard(now: () => now),
        imageStickerPack: dynamicCatalog
            ? ChatImageStickerPack.catalog(
                defaultCover: defaultEmojiCover,
                builder: (_, render) => render(const [
                  ChatImageStickerGroup(
                      id: '23', label: '新表情', cover: image, stickers: stickers),
                ]),
                prepareImage: prepareImage,
              )
            : ChatImageStickerPack(
                label: '固定分类',
                cover: image,
                defaultEmojiCover: defaultEmojiCover,
                stickers: stickers,
                prepareImage: prepareImage,
              ),
        mediaSender: (request) {
          requests.add(request);
          return request.send(request.payload);
        },
      );
      sdk.conversations.completeDraft('');
      await tester.pump();
      await enter(tester, '保留草稿');
      tester
          .state<MessageInputState>(find.byType(MessageInput))
          .setQuotedMessage(MessageInfo(
              msgID: 'quote',
              status: MessageStatus.sendSuccess,
              messageType: MessageType.text,
              messagePayload: TextMessagePayload(text: '保留引用')));
      await tester.pump();
      final toolbarEmoji =
          find.bySemanticsIdentifier('tim.message_input_toolbar.emoji');
      final toolbarSmile = find.descendant(
          of: toolbarEmoji, matching: find.byIcon(AppIcons.emoji));
      final toolbarKeyboard = find.descendant(
          of: toolbarEmoji, matching: find.byIcon(AppIcons.inputKeyboard));
      final defaultCategory =
          find.bySemanticsIdentifier('tim.emoji.category.default');
      final defaultCategoryImage =
          find.descendant(of: defaultCategory, matching: find.byType(Image));
      expect(toolbarSmile, findsOneWidget);
      await tester.tap(toolbarEmoji);
      await tester.pumpAndSettle();
      final sticker =
          find.bySemanticsIdentifier('tim.emoji.sticker.happy_birthday');
      final delete = find.bySemanticsIdentifier('tim.emoji.delete');
      expect(sticker, findsNothing);
      expect(delete, findsOneWidget);
      expect(toolbarKeyboard, findsOneWidget);
      expect(toolbarSmile, findsNothing);
      expect(
          tester.widget<Image>(defaultCategoryImage).image, defaultEmojiCover);
      await tester.tap(find.bySemanticsIdentifier(dynamicCatalog
          ? 'tim.emoji.category.23'
          : 'tim.emoji.category.image_stickers'));
      await tester.pumpAndSettle();
      expect(toolbarKeyboard, findsOneWidget);
      expect(
          tester.widget<Image>(defaultCategoryImage).image, defaultEmojiCover);
      expect(find.text('生日快乐'), findsOneWidget);
      expect(delete, findsNothing);
      await tester.tap(sticker);
      await tester.tap(sticker);
      await tester.pump(const Duration(milliseconds: 1));
      expect(prepared, 1);
      expect(requests, hasLength(1));
      expect(requests.single.message.messageType, MessageType.image);
      expect(requests.single.option.quotedMessage, isNull);
      expect(sdk.messages.mediaPaths, [path]);
      expect(sdk.messages.receivers.single,
          conversation.startsWith('c2c_') ? 'test' : '');
      expect(sdk.messages.groupIDs.single,
          conversation.startsWith('group_') ? 'test' : '');

      now = now.add(const Duration(milliseconds: 500));
      await tester.tap(sticker);
      await tester.pump(const Duration(milliseconds: 1));
      expect(prepared, 2);
      expect(sdk.messages.pending, hasLength(2));
      sdk.messages.completeSend();
      sdk.messages.completeSend();
      await tester.pumpAndSettle();
      expect(sticker, findsOneWidget);
      expect(toolbarKeyboard, findsOneWidget);
      expect(find.textContaining('保留引用'), findsOneWidget);
      final field = tester.widget<ExtendedTextField>(
          find.byKey(const Key('message_input_text_field')));
      expect(field.controller!.text, '保留草稿');
      await tester.tap(defaultCategory);
      await tester.pumpAndSettle();
      await tester
          .tap(find.bySemanticsIdentifier('tim.emoji.quick.[ZDEmoji_Like]'));
      await tester.pumpAndSettle();
      expect(field.controller!.text, '保留草稿[ZDEmoji_Like]');
      expect(toolbarKeyboard, findsOneWidget);
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(field.controller!.text, '保留草稿');
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(field.controller!.text, '保留草');

      // 模拟原生键盘恢复，确认同一个按钮仍有切换动作并保留选区。
      final selection = field.controller!.selection;
      final keyboardHeight = tester.getSize(find.byType(EmojiPicker)).height;
      addTearDown(tester.view.resetViewInsets);
      tester.testTextInput.log.clear();
      await tester.tap(toolbarEmoji);
      await tester.pump();
      tester.view.viewInsets = FakeViewPadding(
          bottom: keyboardHeight * tester.view.devicePixelRatio);
      await tester.pumpAndSettle();
      expect(find.byType(EmojiPicker), findsNothing);
      expect(toolbarSmile, findsOneWidget);
      expect(toolbarKeyboard, findsNothing);
      expect(field.controller!.selection, selection);
      expect(field.focusNode!.hasFocus, isTrue);
      expect(
          tester.testTextInput.log
              .any((call) => call.method == 'TextInput.show'),
          isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
    },
        variant: const TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.ohos,
        }));
  }

  testWidgets('媒体加载时收起或重开仍可完成预览，普通输入区删除占位后不被迟到结果复活', (tester) async {
    final path = await createPreview(tester);
    for (final mode in ['normal', 'reopen', 'delete']) {
      var uploads = 0;
      await mount(tester, uploader: (_) async {
        uploads++;
        return 'https://example.com/resource-$uploads';
      });
      if (mode == 'normal') {
        await precacheEditorPreview(tester, path);
        sdk.conversations.completeDraft('');
      }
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
      await tester.pump();
      expect(loading, findsNothing);
      expect(uploads, 0);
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

  for (final mode in ['仍在加载', '离开时完成', '重开后删除', '处理失败']) {
    testWidgets('返回会话列表再打开富文本时的视频草稿：$mode', (tester) async {
      final conversation = 'c2c_return_$mode';
      final path = await createPreview(tester);
      await mount(tester, conversationID: conversation);
      await precacheEditorPreview(tester, path);
      sdk.conversations.completeDraft('');
      await tester.pump();
      final open = find.byKey(const Key('open_rich_content_editor'));
      await tester.tap(open);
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
        readSize: (_) => dimensions.future,
      );
      await tester.pump();
      await tester.tap(find.byTooltip('收起富文本编辑器'));
      await tester.pump();
      // 卸载聊天输入组件，模拟最小化后返回会话列表。
      await tester.pumpWidget(const SizedBox.shrink());
      final savedWhileLoading = sdk.conversations.saved.last!;

      Future<void> finishPreparation() async {
        dimensions.complete(mode == '处理失败' ? null : const ImageSize(120, 60));
        await tester.pump();
        await preparing;
        await tester.pump();
      }

      if (mode == '离开时完成') await finishPreparation();
      sdk.conversations._pending = null;
      await mount(tester, conversationID: conversation);
      if (mode == '离开时完成') {
        sdk.conversations.completeDraft(sdk.conversations.saved.last!);
      }
      await tester.pump();
      await tester.tap(open);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final loading = find.bySemanticsIdentifier(
          'tim.rich_content.media_loading.${placeholder.id}');
      if (mode != '离开时完成') {
        expect(loading, findsOneWidget);
        expect(sendButton(tester).onPressed, isNull);
        if (mode == '重开后删除') {
          final field = tester.widget<ExtendedTextField>(find.descendant(
            of: find.byType(RichContentEditorSheet),
            matching: find.byWidgetPredicate((widget) =>
                widget is ExtendedTextField &&
                widget.controller?.text
                        .contains(richContentAttachmentToken(placeholder.id)) ==
                    true),
          ));
          field.controller!.text = '';
          await tester.pump();
        }
        await finishPreparation();
        // SDK 迟到的占位快照不能覆盖已完成的预览或刚执行的删除。
        sdk.conversations.completeDraft(savedWhileLoading);
        await tester.pump();
      }

      await tester.pump();
      expect(loading, findsNothing);
      expect(
          find.bySemanticsIdentifier(
              'tim.rich_content.media_failed.${placeholder.id}'),
          mode == '处理失败' ? findsOneWidget : findsNothing);
      final ready = mode == '仍在加载' || mode == '离开时完成';
      expect(videoDurationIcon, ready ? findsOneWidget : findsNothing);
      expect(sendButton(tester).onPressed, ready ? isNotNull : isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      // 鸿蒙测试工具链的转场会查询 LTPO，切页后推进模拟时钟以完成该查询的超时回调。
      await tester.pump(const Duration(milliseconds: 500));
      expect(sdk.conversations.saved.last, isNot(savedWhileLoading));
      expect(tester.takeException(), isNull);
    },
        variant: const TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.ohos,
        }));
  }

  testWidgets('图文气泡提交后再上传图片、视频封面和视频，成功后原位交给 SDK', (tester) async {
    final path = await createPreview(tester);
    final bubbles = _SendingBubbles();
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
    await precacheEditorPreview(tester, path);
    sdk.conversations.completeDraft('正文');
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
    // 编辑、收起都不预传，点击后只发布一条包含全部附件的图文气泡。
    expect(uploads, isEmpty);
    expect(editor.canSend, isTrue);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    expect(uploads, isEmpty);
    sendButton(tester).onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final local = bubbles.shown.single;
    expect(local.status, MessageStatus.sending);
    final preview =
        (local.messagePayload as PendingRichContentMessage).draft.localPreview;
    expect(preview.plainTextPreview, '正文');
    expect(preview.mediaBlocks, hasLength(2));
    expect(uploads, hasLength(1));
    expect(sdk.messages.created, 0);
    imageUpload.complete(imageUrl);
    await tester.pump();
    // 视频封面长度从文件异步读取，等待真实文件系统和测试时钟都处理完回调。
    final waitForCover = Stopwatch()..start();
    while (uploads.length < 2 &&
        waitForCover.elapsed < const Duration(seconds: 5)) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(uploads, hasLength(2));
    expect(bubbles.shown.single.msgID, local.msgID);
    expect(find.text('输入内容过长'), findsNothing);

    coverUrl.complete('https://example.com/cover.png');
    await tester.pump();
    expect(uploads.last.isVideo, isTrue);
    expect(sdk.messages.created, 0);
    expect(bubbles.shown.single.status, MessageStatus.sending);
    videoUrl.complete('https://example.com/video.mp4');
    await tester.pump();
    expect(sdk.messages.created, 1);
    expect(uploads, hasLength(3));
    expect(
        sdk.messages.customDescriptions.single, 'oarichimage oarichvideo 正文');
    expect(sdk.messages.pushDescriptions.single, isNotEmpty);
    expect(sdk.messages.pushDescriptions.single, isNot(contains('oarich')));
    final customData = sdk.messages.customData.single;
    expect(customData, isNot(contains(path)));
    expect(customData, isNot(contains('/tmp/video.mp4')));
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
    sdk.messages.publishNextMessageId();
    await tester.pump();
    expect(bubbles.shown.single.msgID, 'test_1');
    expect(bubbles.shown.single.status, MessageStatus.sending);
    sdk.messages.completeSend();
    await tester.pump(const Duration(seconds: 4));
    expect(bubbles.shown.single.status, MessageStatus.sendSuccess);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('图文气泡在远端地址导致超限时标记失败，禁止向 SDK 提交', (tester) async {
    final path = await createPreview(tester);
    final bubbles = _SendingBubbles();
    final image = Completer<String>();
    await mount(tester, uploader: (_) => image.future);
    await precacheEditorPreview(tester, path);
    sdk.conversations.completeDraft('a' * 9750);
    await tester.pump();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    await editor.insertProcessedMedia(
        AlbumMedia(id: 1, mediaType: AlbumMediaType.image, mediaPath: path),
        readSize: (_) async => const ImageSize(120, 60));
    await tester.pump();
    expect(editor.canSend, isTrue);
    sendButton(tester).onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final placeholder = bubbles.shown.single;
    expect(placeholder.status, MessageStatus.sending);
    image.complete('https://example.com/${'x' * 550}.png');
    await tester.pump();
    expect(bubbles.shown.single.msgID, placeholder.msgID);
    expect(bubbles.shown.single.status, MessageStatus.sendFail);
    final task =
        bubbles.shown.single.messagePayload as PendingRichContentMessage;
    expect(task.draft.isOverByteLimit, isTrue);
    expect(task.draft.localPreview.plainTextPreview, 'a' * 9750);
    expect(sdk.messages.created, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('图文气泡离线提交只登记失败行，恢复后手动重试并在正式消息创建时交接', (tester) async {
    final store = LoginStore.shared;
    final previous = store.loginState.loginUserInfo;
    await store.setSelfInfo(userInfo: UserProfile(userID: 'sender'));
    addTearDown(() async {
      await store.setSelfInfo(userInfo: previous ?? UserProfile(userID: ''));
    });
    final path = await createPreview(tester);
    final bubbles = _SendingBubbles();
    final failures = <OfflineFailedMessage>[];
    final removed = <String>[];
    final uploaded = <String>[];
    final image = Completer<String>();
    Future<void> showInput({required bool offline}) => mount(tester,
            connectionUnavailable: offline,
            offlineAccountId: 'sender',
            onOfflineFailure: failures.add,
            onOfflineFailureHandedOff: removed.add, uploader: (attachment) {
          uploaded.add(attachment.localPath);
          return image.future;
        });

    await showInput(offline: true);
    await precacheEditorPreview(tester, path);
    sdk.conversations.completeDraft('离线正文');
    await tester.pump();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    await editor.insertProcessedMedia(
        AlbumMedia(id: 1, mediaType: AlbumMediaType.image, mediaPath: path),
        readSize: (_) async => const ImageSize(120, 60));
    await tester.pump();
    sendButton(tester).onPressed!();
    await tester.pumpAndSettle();
    final failed = failures.single;
    expect(failed.status, MessageStatus.sendFail);
    final pending = failed.messagePayload as PendingRichContentMessage;
    expect(pending.draft.localPreview.plainTextPreview, '离线正文');
    expect(find.byType(RichContentEditorSheet), findsNothing);
    expect(uploaded, isEmpty);
    expect(bubbles.shown, isEmpty);
    expect(sdk.messages.created, 0);

    // 恢复网络不自动重发，连续重试也仅上传一份且不新增占位气泡。
    await showInput(offline: false);
    await tester.pumpAndSettle();
    expect(uploaded, isEmpty);
    expect(removed, isEmpty);
    final retries = Future.wait([failed.retry(), failed.retry()]);
    await tester.pump();
    expect(uploaded, [path]);
    expect(bubbles.shown, isEmpty);
    expect(sdk.messages.created, 0);
    image.complete('https://example.com/offline.png');
    await tester.pump();
    expect(sdk.messages.customData.single, contains('离线正文'));
    expect(sdk.messages.customData.single,
        contains('https://example.com/offline.png'));
    expect(sdk.messages.customData.single, isNot(contains(path)));
    expect(removed, isEmpty);
    sdk.messages.publishNextMessageId();
    await tester.pump();
    expect(removed, [failed.msgID]);
    expect(bubbles.shown.single.msgID, 'test_1');
    sdk.messages.completeSend();
    await tester.pump(const Duration(seconds: 4));
    await retries;
    expect(removed, [failed.msgID]);
    expect(failures, hasLength(1));
    expect(bubbles.shown.single.status, MessageStatus.sendSuccess);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('图文气泡上传失败保留本地预览，原位重试自动投递并保留下一份草稿', (tester) async {
    final path = await createPreview(tester);
    final bubbles = _SendingBubbles();
    var attempts = 0;
    final first = Completer<String>();
    final retry = Completer<String>();
    await mount(tester,
        uploader: (_) => ++attempts == 1 ? first.future : retry.future);
    await precacheEditorPreview(tester, path);
    sdk.conversations.completeDraft('正文');
    await tester.pump();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    await editor.insertProcessedMedia(
        AlbumMedia(id: 1, mediaType: AlbumMediaType.image, mediaPath: path),
        readSize: (_) async => const ImageSize(120, 60));
    await tester.pump();
    expect(attempts, 0);
    expect(editor.canSend, isTrue);
    sendButton(tester).onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(RichContentEditorSheet), findsNothing);
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(field.controller!.text, isEmpty);
    expect(attempts, 1);
    final local = bubbles.shown.single;
    expect(local.status, MessageStatus.sending);
    await enter(tester, '下一份草稿');
    first.completeError(StateError('模拟上传失败'));
    await tester.pump();
    expect(bubbles.shown.single.msgID, local.msgID);
    expect(bubbles.shown.single.status, MessageStatus.sendFail);
    final pending = local.messagePayload as PendingRichContentMessage;
    expect(pending.draft.localPreview.plainTextPreview, '正文');
    expect(
        pending.draft.localPreview.blocks
            .whereType<RichImageBlock>()
            .single
            .url,
        Uri.file(path).toString());
    expect(find.text('附件上传失败，请点击发送重试'), findsNothing);
    expect(field.controller!.text, '下一份草稿');
    // 由失败气泡的重发入口继续同一份任务，成功后不再需要点击输入区的发送。
    final result =
        MessageResender.resend(message: local, conversationID: 'c2c_test');
    await tester.pump();
    expect(attempts, 2);
    expect(bubbles.shown.single.msgID, local.msgID);
    expect(bubbles.shown.single.status, MessageStatus.sending);
    expect(sdk.messages.created, 0);
    retry.complete('https://example.com/image.png');
    await tester.pump();
    expect(sdk.messages.created, 1);
    expect(sdk.messages.customData.single, contains('正文'));
    expect(sdk.messages.customData.single, isNot(contains('下一份草稿')));
    sdk.messages.publishNextMessageId();
    await tester.pump();
    sdk.messages.completeSend();
    await tester.pump(const Duration(seconds: 4));
    await result;
    expect(bubbles.shown.single.status, MessageStatus.sendSuccess);
    expect(field.controller!.text, '下一份草稿');
    await tester.pumpWidget(const SizedBox.shrink());
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  for (final expanded in [true, false]) {
    testWidgets('${expanded ? '展开' : '收起'}编辑器同时显示纯媒体气泡，乱序回包也在原位交接',
        (tester) async {
      final path = await createPreview(tester);
      final bubbles = _SendingBubbles();
      await mount(tester, uploader: (_) => throw StateError('纯媒体不应预上传'));
      sdk.conversations.completeDraft('  \n');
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
              duration: 1500),
          readSize: (_) async => const ImageSize(120, 60));
      await tester.pump();
      if (!expanded) {
        await tester.tap(find.byTooltip('收起富文本编辑器'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }
      sendButton(tester).onPressed!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // 两条气泡在 SDK 回传首个 ID 前就同屏显示，列表内部按从新到旧排列。
      expect(find.byType(RichContentEditorSheet), findsNothing);
      final field = tester.widget<ExtendedTextField>(
          find.byKey(const Key('message_input_text_field')));
      expect(field.controller!.text, isEmpty);
      expect(bubbles.shown.map((m) => m.messageType),
          [MessageType.video, MessageType.image]);
      expect(bubbles.shown.map((m) => m.status),
          List.filled(2, MessageStatus.sending));
      expect(sdk.messages.mediaPaths, [path, '/tmp/video.mp4']);
      expect(sdk.messages.sentIds, ['test_1', 'test_2']);

      final imagePlaceholderId = bubbles.shown.last.msgID;
      sdk.messages.publishNextMessageId(index: 1);
      await tester.pump();
      expect(bubbles.shown.map((m) => m.msgID), ['test_2', imagePlaceholderId]);
      sdk.messages.completeSend(index: 1);
      await tester.pump();

      sdk.messages.publishNextMessageId();
      await tester.pump();
      expect(bubbles.shown.map((m) => m.msgID), ['test_2', 'test_1']);
      expect(sdk.messages.customData, isEmpty);
      sdk.messages.completeSend(code: expanded ? 0 : -1);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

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

  testWidgets('撤回重编时高亮原有和恢复的提及，再次发送保留两位成员', (tester) async {
    await mount(tester, conversationID: 'group_test');
    sdk.conversations.completeDraft('');
    await tester.pump();
    final state = tester.state<MessageInputState>(find.byType(MessageInput));
    state.insertMention(userID: 'wang', displayName: '小王');
    state.restoreRecalledDraft(const ChatMessageRecallDraft(
      text: '@小张 请确认 @小李',
      cloudCustomData: '''
{"messageMentions":{"version":1,"items":[
{"kind":"user","userID":"zhang","displayName":"小张","blockIndex":0,"start":0,"length":3},
{"kind":"user","userID":"li","displayName":"小李","blockIndex":0,"start":0,"length":3}]}}
''',
    ));
    await tester.pump();
    final input = find.byKey(const Key('message_input_text_field'));
    final field = tester.widget<ExtendedTextField>(input);
    final text = field.controller!.text;
    expect(text, '@小王 \n@小张 请确认 @小李');
    final linkColor =
        SemanticColorScheme.of(tester.element(input)).textColorLink;
    final highlights = <String>[];
    field.specialTextSpanBuilder!.build(text).visitChildren((span) {
      if (span is TextSpan &&
          span.style?.color == linkColor &&
          span.text != null) {
        highlights.add(span.text!.trim());
      }
      return true;
    });
    expect(highlights, ['@小王', '@小张']);

    if (Theme.of(tester.element(input)).platform == TargetPlatform.iOS) {
      await tester.tap(input);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.send);
    } else {
      sendButton(tester).onPressed!();
    }
    await tester.pump();
    final resent = sdk.messages.mentionMessages.single;
    expect(resent.text, text);
    expect(resent.targets, ['wang', 'zhang']);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox.shrink());
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('撤回图文回填保留现有草稿和原文的提及', (tester) async {
    await mount(tester, conversationID: 'group_test');
    sdk.conversations.completeDraft('');
    await tester.pump();
    final state = tester.state<MessageInputState>(find.byType(MessageInput));
    state.insertMention(userID: 'wang', displayName: '小王');
    state.restoreRecalledDraft(ChatMessageRecallDraft(
      richContent: const RichContentMessage([
        RichTextBlock('**标题**\n\n@小张 请确认', title: true),
      ]).toCustomData(),
      cloudCustomData: '''
{"messageMentions":{"version":1,"items":[
{"kind":"user","userID":"zhang","displayName":"小张","blockIndex":0,"start":8,"length":3}]}}
''',
    ));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    final saved =
        RichContentDraft.tryParsePersisted(sdk.conversations.saved.last!)!;
    expect(saved.title, '标题');
    expect(
        saved.messageMentions.map((item) => item['userID']), ['wang', 'zhang']);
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

  testWidgets('引用输入栏展示宿主摘要，撤回时优先显示撤回提示', (tester) async {
    await mount(tester,
        replyConfig: ChatMessageReplyConfig(
          project: (window, isRevoked) => (quotes: {}, replies: {}),
          openDetails: (context, message, replies, store) {},
          sendError: (_) => (message: '', reset: false),
          canStart: (context, message, count) => true,
          contentTooLongMessage: '回复内容超长',
          previewSummary: (_, message) =>
              message.msgID == 'card' ? '[个人名片]张三(小张)' : null,
        ));
    sdk.conversations.completeDraft('');
    await tester.pump();
    final state = tester.state<MessageInputState>(find.byType(MessageInput));
    final card = MessageInfo(
      msgID: 'card',
      messageType: MessageType.custom,
      status: MessageStatus.sendSuccess,
      messagePayload: CustomMessagePayload(customData: '{}'),
    );
    state.setQuotedMessage(card);
    await tester.pump();
    expect(find.textContaining('[个人名片]张三(小张)'), findsOneWidget);

    card.status = MessageStatus.revoked;
    state.invalidateRecalledQuote([card]);
    await tester.pump();
    expect(find.textContaining('[个人名片]张三(小张)'), findsNothing);
    expect(find.textContaining('此消息已撤回'), findsOneWidget);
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

  testWidgets('三份手机文件立即显示，第二份失败即放行第三份并保留气泡次序', (tester) async {
    final bubbles = _SendingBubbles();
    final visibleAtStart = <int>[];
    await mount(
      tester,
      fileSelector: (_) async => [
        for (final name in ['A.pdf', 'B.pdf', 'C.pdf'])
          MessageInfo(
            messageType: MessageType.file,
            messagePayload: FileMessagePayload(
              filePath: '/same.pdf',
              fileName: name,
            ),
          ),
      ],
      mediaSender: (request) {
        visibleAtStart.add(bubbles.shown.length);
        return request.send(request.payload);
      },
    );
    sdk.conversations.completeDraft('');
    await tester.pump();
    await tester
        .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.file'));
    await tester.pump();

    Iterable<String?> names() => bubbles.shown
        .map((m) => (m.messagePayload as FileMessagePayload).fileName);
    expect(names(), ['C.pdf', 'B.pdf', 'A.pdf']);
    expect(bubbles.shown.map((m) => m.status),
        List.filled(3, MessageStatus.sending));
    expect(sdk.messages.sentIds, isEmpty);
    await tester.pump(Duration.zero);
    expect(visibleAtStart, [3, 3]);
    expect(sdk.messages.sentIds, ['test_1', 'test_2']);

    sdk.messages.publishNextMessageId(index: 1);
    sdk.messages.completeSend(code: -1, index: 1);
    await tester.pump();
    expect(sdk.messages.sentIds, ['test_1', 'test_2', 'test_3']);
    expect(bubbles.shown[1].status, MessageStatus.sendFail);

    sdk.messages.publishNextMessageId(index: 1);
    sdk.messages.publishNextMessageId();
    await tester.pump();
    expect(bubbles.shown.map((m) => m.msgID), ['test_3', 'test_2', 'test_1']);
    expect(names(), ['C.pdf', 'B.pdf', 'A.pdf']);
    sdk.messages.completeSend();
    sdk.messages.completeSend();
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('混选立即显示整批气泡，历史文件在名额内转发原消息', (tester) async {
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
    final bubbles = _SendingBubbles();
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
    await tester
        .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.file'));
    await tester.pump();
    expect(bubbles.shown.map((m) => m.messagePayload),
        [phone.messagePayload, bigFile.messagePayload, file.messagePayload]);
    expect(bubbles.shown.map((m) => m.status),
        List.filled(3, MessageStatus.sending));
    await tester.pump(Duration.zero);
    expect(sdk.messages.forwardSources, [original, originalBig]);
    expect(sdk.messages.sentIds, ['forward_remote-file', 'forward_remote-big']);
    expect(uploads, isEmpty);

    sdk.messages.publishNextMessageId(index: 1);
    sdk.messages.completeSend(index: 1);
    await tester.pump();
    expect(sdk.messages.sentIds,
        ['forward_remote-file', 'forward_remote-big', 'test_1']);
    expect(sdk.messages.receivers, ['test', 'test', 'test']);
    expect(uploads, [phone]);
    expect(sdk.messages.filePaths, ['/phone.pdf']);

    sdk.messages.publishNextMessageId(index: 1);
    sdk.messages.publishNextMessageId();
    await tester.pump();
    expect(bubbles.shown.map((m) => m.msgID),
        ['test_1', 'forward_remote-big', 'forward_remote-file']);
    sdk.messages.completeSend();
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

  testWidgets('普通输入与富文本的光标垂直居中于当前视觉行', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mount(tester);
    sdk.conversations.completeDraft('');
    final expand = find.byKey(const Key('open_rich_content_editor'));
    final inline = find.byKey(const Key('message_input_text_field'));
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsIdentifier('tim.input.text'));
    } finally {
      semantics.dispose();
    }
    await tester.pumpAndSettle();

    ExtendedRenderEditable renderer(Finder field) => tester
        .state<ExtendedEditableTextState>(
          find.descendant(
              of: field, matching: find.byType(ExtendedEditableText)),
        )
        .renderEditable as ExtendedRenderEditable;

    double caretCenter(ExtendedRenderEditable render, TextPosition position) =>
        render.localToGlobal(render.getLocalRectForCaret(position).center).dy;

    final misaligned = <String>[];
    void checkCenter(String target, double actual, double expected) {
      if ((actual - expected).abs() > 0.5) {
        misaligned.add('$target：实际 $actual，预期 $expected');
      }
    }

    // 单行空输入的光标与输入区右侧同一行的展开按钮对齐。
    checkCenter(
        '空白输入框',
        caretCenter(renderer(inline), const TextPosition(offset: 0)),
        tester.getCenter(expand).dy);

    Future<void> checkLines(Finder field, String text) async {
      await tester.tap(field);
      await tester.pump();
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ));
      await tester.pump();
      final render = renderer(field);
      expect(render.text!.toPlainText(), text);
      final painter = TextPainter(
        text: render.text,
        textDirection: render.textDirection,
        textScaler: render.textScaler,
        strutStyle: render.strutStyle,
      )..layout(maxWidth: render.size.width - render.cursorWidth - 1);
      try {
        final lines = painter.computeLineMetrics();
        expect(lines, isNotEmpty);
        for (final (position, line) in [
          (const TextPosition(offset: 0), lines.first),
          (TextPosition(offset: text.length), lines.last),
        ]) {
          final center = line.baseline + (line.descent - line.ascent) / 2;
          checkCenter(
              '${field.description}，第 ${line.lineNumber + 1} 行，偏移 ${position.offset}',
              caretCenter(render, position),
              render.localToGlobal(Offset(0, center)).dy);
        }
      } finally {
        painter.dispose();
      }
    }

    final wrapped = List.filled(5, '你好 Aa').join(' ');
    await checkLines(inline, '你好 Aa\n第二行');
    await checkLines(inline, wrapped);
    await tester.tap(expand);
    await tester.pumpAndSettle();
    final title = find.byKey(const Key('rich_content_title'));
    final body = find.byKey(const Key('rich_content_text_1'));
    await checkLines(title, '你好 Aa');
    await checkLines(body, '你好 Aa\n第二行\n');
    await checkLines(body, wrapped);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    final collapsed = tester.widget<ExtendedTextField>(inline).controller!;
    expect(collapsed.text, wrapped);
    expect(
        collapsed.selection, TextSelection.collapsed(offset: wrapped.length));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect(misaligned, isEmpty);
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('普通输入和展开编辑器退格时立即同步光标格式', (tester) async {
    const source = '**甲**乙';
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    final input = tester.state<MessageInputState>(find.byType(MessageInput));
    const inlineField = Key('message_input_text_field');
    const richField = Key('rich_content_text_1');
    for (final expanded in [false, true]) {
      input.restoreRecalledDraft(ChatMessageRecallDraft(
          richContent: const RichContentMessage([RichTextBlock(source)])
              .toCustomData()));
      await tester.pumpAndSettle();
      if (expanded) {
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.byTooltip('文字格式'));
        await tester.pumpAndSettle();
      }

      final field = find.byKey(expanded ? richField : inlineField);
      await tester.tap(field);
      await tester.pump();
      final controller = tester.widget<ExtendedTextField>(field).controller!;
      final toolbar = expanded
          ? 'tim.rich_content_overlay_toolbar'
          : 'tim.message_input_toolbar';
      final bold = find.descendant(
          of: find.bySemanticsIdentifier('$toolbar.format.bold'),
          matching: find.byType(IconButton));
      bool boldSelected() => tester.widget<IconButton>(bold).isSelected!;

      controller.selection =
          const TextSelection.collapsed(offset: source.length);
      await tester.pump();
      expect(boldSelected(), isFalse);

      // 一次更新同时删除普通文字并让光标落到粗体正文末尾。
      tester.testTextInput.updateEditingValue(const TextEditingValue(
          text: '**甲**', selection: TextSelection.collapsed(offset: 5)));
      await tester.pump();
      expect(boldSelected(), isTrue);

      // 删除最后一个粗体字符后，格式器清理空标记，工具栏立即清除粗体选中态。
      tester.testTextInput.updateEditingValue(const TextEditingValue(
          text: '**甲*', selection: TextSelection.collapsed(offset: 4)));
      await tester.pump();
      expect(controller.text, isEmpty);
      expect(boldSelected(), isFalse);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('iOS 中文组词跨越格式边界时输入框继续隐藏标签', (tester) async {
    const source = '前 **~~粗体文字~~** 后';
    const composingText = '前 **~~粗体wenzi~~** 后';
    final start = composingText.indexOf('wenzi');
    final composing = TextRange(start: start, end: start + 'wenzi'.length);
    await mount(tester);
    sdk.conversations.completeDraft('');
    await tester.pump();
    tester
        .state<MessageInputState>(find.byType(MessageInput))
        .restoreRecalledDraft(ChatMessageRecallDraft(
            richContent: const RichContentMessage([RichTextBlock(source)])
                .toCustomData()));
    await tester.pumpAndSettle();

    // 普通输入和展开编辑器都模拟系统键盘替换格式段内的文字。
    for (final expanded in [false, true]) {
      if (expanded) {
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
        await tester.pumpAndSettle();
      }
      final field = find.byKey(
          Key(expanded ? 'rich_content_text_1' : 'message_input_text_field'));
      await tester.tap(field);
      await tester.pump();
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: composingText,
        selection: TextSelection.collapsed(offset: composing.end),
        composing: composing,
      ));
      await tester.pump();

      final editable = tester.state<ExtendedEditableTextState>(find.descendant(
          of: field, matching: find.byType(ExtendedEditableText)));
      final rendered = editable.buildTextSpan();
      expect(rendered.toPlainText(), '前 粗体wenzi 后');
      TextDecoration? composingDecoration;
      rendered.visitChildren((span) {
        if (span is TextSpan && span.text == 'wenzi') {
          composingDecoration = span.style?.decoration;
        }
        return true;
      });
      expect(composingDecoration?.contains(TextDecoration.underline), isTrue);
      expect(composingDecoration?.contains(TextDecoration.lineThrough), isTrue);
      final controller = tester.widget<ExtendedTextField>(field).controller!;
      expect(controller.value.composing, composing);
      expect(controller.text, composingText);

      // 输入法扩大组合区并覆盖闭合标签时，标签仍只占原文偏移。
      final extendedComposing =
          TextRange(start: composing.start, end: composingText.indexOf(' 后'));
      tester.testTextInput.updateEditingValue(
          controller.value.copyWith(composing: extendedComposing));
      await tester.pump();
      expect(controller.value.composing, extendedComposing);
      expect(editable.buildTextSpan().toPlainText(), '前 粗体wenzi 后');

      // 模拟确认候选词，核对原文及隐藏标签在提交后仍正确。
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: source,
        selection: TextSelection.collapsed(offset: start + '文字'.length),
      ));
      await tester.pump();
      expect(controller.text, source);
      expect(controller.value.composing.isCollapsed, isTrue);
      expect(editable.buildTextSpan().toPlainText(), '前 粗体文字 后');
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('普通单聊抖一抖紧随文字格式，保留草稿并防止重复投递', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final first = Completer<void>();
    var calls = 0;
    var now = DateTime(2026);
    await mount(tester, actionGuard: ActionGuard(now: () => now),
        onWindowShake: () async {
      if (++calls == 1) await first.future;
    });
    sdk.conversations.completeDraft('');
    await tester.pump();
    await enter(tester, '保留草稿');
    await tester.pumpAndSettle();

    // 完整快捷栏在窄屏仍按相同顺序分配触控区，iOS 不保留发送占位。
    final shake = find.bySemanticsIdentifier('tim.message_input_toolbar.shake');
    expect(shake, findsOneWidget);
    expect(
        tester
            .getSemantics(shake)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue);
    expect(tester.getCenter(find.byIcon(AppIcons.shake)).dx,
        greaterThan(tester.getCenter(find.byIcon(AppIcons.format)).dx));
    if (Theme.of(tester.element(shake)).platform == TargetPlatform.iOS) {
      expect(find.byIcon(AppIcons.send1), findsNothing);
    } else {
      expect(tester.getCenter(shake).dx,
          lessThan(tester.getCenter(find.byIcon(AppIcons.send1)).dx));
    }

    // 首次请求跨过节流窗口仍在途，完成后重新放行并验证短时连点。
    await tester.tap(shake);
    now = now.add(const Duration(seconds: 1));
    await tester.tap(shake);
    expect(calls, 1);
    first.complete();
    await tester.pump();
    await tester.tap(shake);
    await tester.pump();
    await tester.tap(shake);
    await tester.pump();
    // 第二次已立即完成，同一时刻的下一次点击也应独立投递。
    expect(calls, 3);
    final draft =
        tester.widget<ExtendedTextField>(find.byType(ExtendedTextField).first);
    expect(draft.controller!.text, '保留草稿');
    await tester.tap(find.byTooltip('文字格式'));
    await tester.pumpAndSettle();
    expect(find.byIcon(AppIcons.shake), findsNothing);
    await tester.tap(find.byTooltip('关闭文字格式'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    expect(find.byIcon(AppIcons.shake), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('群聊即使收到回调也不展示抖一抖', (tester) async {
    await mount(tester,
        conversationID: 'group_test', onWindowShake: () async {});
    sdk.conversations.completeDraft('');
    await tester.pump();
    expect(find.byIcon(AppIcons.shake), findsNothing);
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

/// 以列表相同的通知与排序投影观察占位和正式气泡的交接。
final class _SendingBubbles {
  _SendingBubbles({String conversationID = 'c2c_test'}) {
    final begin = notificationCenter.addListener<MessageSendEventData>(
        MessageSendNotifyKey.messageSendBegin, (event) {
      if (event.conversationID != conversationID) return;
      final message = event.message as MessageInfo;
      _messages.removeWhere((item) => item.msgID == message.msgID);
      _messages.insert(0, message);
      shown = _order.apply(_messages);
    });
    final delete = notificationCenter.addListener<MessageDeleteEventData>(
        MessageActionNotifyKey.messageDelete, (event) {
      _messages.removeWhere(
          (message) => event.messageIDList.contains(message.msgID));
      shown = _order.apply(_messages);
    });
    addTearDown(begin.cancel);
    addTearDown(delete.cancel);
  }

  final _messages = <MessageInfo>[];
  final _order = UploadMessageOrder();

  /// 当前对话从新到旧展示的气泡。
  List<MessageInfo> shown = [];
}

class _UploadQueueInputStore extends MessageInputStoreImpl {
  _UploadQueueInputStore() : super('c2c_queue');

  final events = <String>[];

  @override
  Future<CompletionHandler> sendMessage({
    required SendMessagePayload payload,
    SendMessageOption? option,
  }) async {
    events.add(payload is FileSendMessagePayload ? 'file' : 'text');
    return CompletionHandler();
  }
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
        #setSelfInfo => Future.value(V2TimCallback(code: 0, desc: '')),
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

  /// 保留 SDK 创建自定义消息时收到的扩展字段。
  final customExtensions = <String?>[];
  final customDescriptions = <String>[];
  final pushDescriptions = <String?>[];
  final textMessages = <String>[];

  /// 捕获群聊原生提及创建时的正文和成员，无需登录 SDK。
  final mentionMessages = <({String text, List<String> targets})>[];

  /// 设置后让原生提及继续走真实输入仓库和异步回执，其余用例仅检查创建参数。
  V2TimMessage? mentionDraft;

  final faceMessages = <({int index, String data})>[];
  final forwardSources = <V2TimMessage>[];
  final filePaths = <String>[];
  final mediaPaths = <String>[];
  final sentIds = <String?>[];
  final receivers = <String?>[];
  final groupIDs = <String?>[];
  final pending = <Completer<V2TimValueCallback<V2TimMessage>>>[];

  /// 测试可让排队气泡先渲染，再逐条触发 SDK 的正式消息 ID。
  final _publishIds = <VoidCallback>[];

  void publishNextMessageId({int index = 0}) => _publishIds.removeAt(index)();

  void completeSend({int code = 0, int index = 0}) =>
      pending.removeAt(index).complete(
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
            // 历史附件的成功通知也会核对回包身份及时间，使用真实 SDK 的稀疏消息。
            messageInfo: V2TimMessage.fromJson({
              'message_msg_id': 'forward_${source.msgID}',
              'message_is_forward_message': true,
              'message_risk_type_identified': 0,
            }),
          ),
        ));
      case #createTextAtMessage:
        mentionMessages.add((
          text: call.namedArguments[#text] as String,
          targets: call.namedArguments[#atUserList] as List<String>,
        ));
        if (mentionDraft != null) {
          return Future.value(V2TimValueCallback<V2TimMsgCreateInfoResult>(
            code: 0,
            desc: '',
            data: V2TimMsgCreateInfoResult(messageInfo: mentionDraft),
          ));
        }
        return Future.value(V2TimValueCallback<V2TimMsgCreateInfoResult>(
          code: 1,
          desc: '测试只观察提及创建参数',
        ));
      case #createTextMessage:
      case #createFaceMessage:
      case #createCustomMessage:
      case #createFileMessage:
      case #createImageMessage:
      case #createVideoMessage:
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
          customExtensions.add(call.namedArguments[#extension] as String?);
          customDescriptions.add(call.namedArguments[#desc] as String);
        }
        if (call.memberName == #createFileMessage) {
          filePaths.add(call.namedArguments[#filePath] as String);
        }
        if (call.memberName == #createImageMessage) {
          mediaPaths.add(call.namedArguments[#imagePath] as String);
        } else if (call.memberName == #createVideoMessage) {
          mediaPaths.add(call.namedArguments[#videoFilePath] as String);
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
        final id = (call.namedArguments[#message] as V2TimMessage?)?.msgID;
        sentIds.add(id);
        final onId =
            call.namedArguments[#onSyncMsgID] as void Function(String)?;
        if (id != null && onId != null) _publishIds.add(() => onId(id));
        receivers.add(call.namedArguments[#receiver] as String?);
        groupIDs.add(call.namedArguments[#groupID] as String?);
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
  String? sender;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
