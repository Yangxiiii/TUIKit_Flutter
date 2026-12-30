import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart'
    show CustomMessagePayload, MessageInfo;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show EmojiManager, EmojiPicker, EmojiPickerModelItem;
import 'package:tencent_chat_uikit/src/message_input/src/chat_special_text_span_builder.dart';
import 'package:tencent_chat_uikit/src/message_input/message_clipboard.dart';
import 'package:tencent_chat_uikit/src/message_input/message_input.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_selection_format.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/rich_content_editor_sheet.dart';
import 'package:tencent_chat_uikit/src/message_input/utils/image_size_reader.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_markdown_format.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_content_video_preview.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart'
    show SemanticColorScheme;
import 'package:tuikit_atomic_x/album_picker/album_picker.dart';

void main() {
  final videoDurationIcon = find.descendant(
    of: find.byType(RichContentVideoPreview),
    matching: find.byIcon(AppIcons.cameraOn),
  );

  testWidgets('普通输入复制和剪切图片，验证剪贴板后可在展开编辑器恢复', (tester) async {
    const conversation = 'group_test';
    const imageUrl = 'https://example.com/copy.png';
    const channel = MethodChannel('tencent_chat_uikit');
    final messenger = tester.binding.defaultBinaryMessenger;
    final writes = <String>[];
    var acceptToken = true;
    String? token;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'writeMessageClipboard') {
        writes.add(call.arguments['text'] as String);
        token = acceptToken ? call.arguments['token'] as String : null;
        return null;
      }
      expect(call.method, 'readMessageClipboardToken');
      return token;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return call.method == 'Clipboard.hasStrings' ? {'value': true} : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await _openInlineClipboardInput(tester, conversation, '前');
    final message = CopiedChatMessage.fromMessage(MessageInfo(
      messagePayload: CustomMessagePayload(
        customData: const RichContentMessage([
          RichImageBlock(imageUrl, 24, 24),
        ]).toCustomData(),
      ),
    ))!;
    await MessageClipboard.copy(message, conversation);
    tester.testTextInput.enterText('前${message.preview}');
    await tester.pumpAndSettle();

    final input = find.byKey(const Key('message_input_text_field'));
    final controller = tester.widget<ExtendedTextField>(input).controller!;
    final editor = tester.state<ExtendedEditableTextState>(
      find.descendant(of: input, matching: find.byType(ExtendedEditableText)),
    );
    final source = controller.text;
    final media = richContentAttachmentTokenPattern.firstMatch(source)!;
    final selection =
        TextSelection(baseOffset: media.start, extentOffset: media.end);

    // 三端使用同一菜单语义入口，系统仅收到图片标签，应用内仍可恢复地址。
    controller.selection = selection;
    await _tapClipboardMenu(tester, editor, 'copy');
    expect(controller.text, source);
    expect(writes.last, '[图片]');
    final copied = await MessageClipboard.read(conversation);
    expect(copied?.sameConversation, isTrue);
    expect(copied?.message.richDraft?.toMessage()?.blocks.single,
        isA<RichImageBlock>().having((image) => image.url, 'url', imageUrl));

    // 写入成功但回读不到身份时保留图片与原选区，允许在同一菜单重试。
    acceptToken = false;
    controller.selection = selection;
    await _tapClipboardMenu(tester, editor, 'cut');
    expect(controller.value.text, source);
    expect(controller.selection, selection);
    expect(find.text('剪切失败，请稍后重试'), findsOneWidget);
    AppToast.dismiss();
    await tester.pumpAndSettle();

    acceptToken = true;
    await _tapClipboardMenu(tester, editor, 'cut');
    expect(controller.text, '前');
    expect(writes, List.filled(4, '[图片]'));

    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final body = _richBodyFields().first;
    final expanded = tester.state<ExtendedEditableTextState>(
      find.descendant(of: body, matching: find.byType(ExtendedEditableText)),
    );
    final expandedController =
        tester.widget<ExtendedTextField>(body).controller!;
    // 通过编辑手势入口选中正文，创建选择工具栏并用图片替换该选区。
    expanded.userUpdateTextEditingValue(
      expandedController.value.copyWith(
        selection: const TextSelection(baseOffset: 0, extentOffset: 1),
      ),
      SelectionChangedCause.longPress,
    );
    expanded.clipboardStatus.value = ClipboardStatus.pasteable;
    await _tapClipboardMenu(tester, expanded, 'paste');
    expect(
        richContentAttachmentTokenPattern.allMatches(expandedController.text),
        hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('普通输入复制纯文字，剪切等待期间继续输入会保留新草稿', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final writes = <String>[];
    Completer<void>? pendingWrite;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        writes.add(call.arguments['text'] as String);
        await pendingWrite?.future;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    const source = '前**正文';
    await _openInlineClipboardInput(tester, 'c2c_test', source);
    final input = find.byKey(const Key('message_input_text_field'));
    final controller = tester.widget<ExtendedTextField>(input).controller!;
    final editor = tester.state<ExtendedEditableTextState>(
      find.descendant(of: input, matching: find.byType(ExtendedEditableText)),
    );
    final selection = TextSelection(baseOffset: 1, extentOffset: source.length);
    controller.selection = selection;
    await _tapClipboardMenu(tester, editor, 'copy');
    expect(writes, ['**正文']);
    expect(controller.text, source);

    pendingWrite = Completer<void>();
    controller.selection = selection;
    await _tapClipboardMenu(tester, editor, 'cut');
    expect(writes, ['**正文', '**正文']);
    expect(controller.text, source);
    tester.testTextInput.enterText('后续输入');
    await tester.pump();
    pendingWrite.complete();
    await tester.pumpAndSettle();
    expect(controller.text, '后续输入');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('长按菜单复制和剪切局部格式时静默写入，聊天内粘贴恢复原样', (tester) async {
    const channel = MethodChannel('tencent_chat_uikit');
    const source = '前**甲乙**和[官网](https://example.com)后';
    const fragment = '**乙**和[官](https://example.com)';
    const remainder = '前**甲**[网](https://example.com)后';
    final messenger = tester.binding.defaultBinaryMessenger;
    final writes = <String>[];
    String? token;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'writeMessageClipboard') {
        writes.add(call.arguments['text'] as String);
        token = call.arguments['token'] as String;
        return null;
      }
      expect(call.method, 'readMessageClipboardToken');
      return token;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(_testApp(
      const RichContentDraft(blocks: [RichContentDraftTextBlock(1, source)]),
      onSend: (_) async => true,
    ));
    await tester.pumpAndSettle();
    final body = _richBodyFields().first;
    final controller = tester.widget<ExtendedTextField>(body).controller!;
    final editor = tester.state<ExtendedEditableTextState>(
      find.descendant(of: body, matching: find.byType(ExtendedEditableText)),
    );

    // 选区从加粗正文内部跨到链接文字内部，平台菜单依据真实选区显示动作。
    final selection = TextSelection(
      baseOffset: source.indexOf('乙'),
      extentOffset: source.indexOf('网'),
    );
    Future<void> tapMenu(String action) async {
      expect(editor.showToolbar(), isTrue);
      await tester.pumpAndSettle();
      await tester
          .tap(find.bySemanticsIdentifier('tim.input.clipboard.$action'));
      await tester.pumpAndSettle();
    }

    controller.selection = selection;
    await tester.pump();
    await tapMenu('copy');
    expect(controller.text, source);
    expect(writes, ['乙和官']);
    expect(find.text('已复制到剪贴板'), findsNothing);

    controller.selection = selection;
    await tester.pump();
    await tapMenu('cut');
    expect(controller.text, remainder);
    expect(writes, ['乙和官', '乙和官']);
    expect(find.text('已复制到剪贴板'), findsNothing);
    expect(find.text('已剪切到剪贴板'), findsNothing);

    controller.selection = TextSelection.collapsed(offset: remainder.length);
    editor.clipboardStatus.value = ClipboardStatus.pasteable;
    await tester.pump();
    await tapMenu('paste');
    expect(controller.text, '$remainder$fragment');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  for (final expanded in [false, true]) {
    testWidgets('${expanded ? '展开' : '普通'}输入粘贴按剩余媒体名额截取并提示', (tester) async {
      const clipboard = MethodChannel('tencent_chat_uikit');
      const videoChannel = MethodChannel('tencent_chat_uikit/video_frame');
      const toastId = 'tim.input.clipboard.media_limit';
      final messenger = tester.binding.defaultBinaryMessenger;
      String? token;
      final preparedVideos = <String>[];
      messenger.setMockMethodCallHandler(clipboard, (call) async {
        if (call.method == 'writeMessageClipboard') {
          token = call.arguments['token'] as String;
          return null;
        }
        expect(call.method, 'readMessageClipboardToken');
        return token;
      });
      messenger.setMockMethodCallHandler(videoChannel, (call) async {
        if (call.method == 'readVideoMetadata') {
          preparedVideos.add(call.arguments as String);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(clipboard, null);
        messenger.setMockMethodCallHandler(videoChannel, null);
      });

      final conversation = expanded ? 'group_test' : 'c2c_test';
      final submissions = <String>[];
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: Scaffold(
          body: Column(children: [
            const Spacer(),
            MessageInput(
              conversationID: conversation,
              conversationDisplayName: '目标会话',
              sdkAvailable: false,
              connectionUnavailable: true,
              offlineAccountId: 'fixture',
              onOfflineFailure: (message) => submissions.add(
                (message.messagePayload as CustomMessagePayload).customData,
              ),
              onOfflineFailureHandedOff: (_) {},
            ),
          ]),
        ),
      ));
      await tester.tap(find.text('发送给 目标会话'));
      await tester.pump();
      tester.testTextInput.enterText('原文');
      await tester.pump();
      if (expanded) {
        await tester.tap(find.byKey(const Key('open_rich_content_editor')));
        await tester.pumpAndSettle();
      }
      final input = find.byKey(
          Key(expanded ? 'rich_content_text_1' : 'message_input_text_field'));
      final field = tester.widget<ExtendedTextField>(input);
      final controller = field.controller!;
      field.focusNode!.requestFocus();
      await tester.pump();

      Future<void> paste(List<RichContentBlock> blocks,
          {bool useMenu = false, TextSelection? selection}) async {
        final message = CopiedChatMessage.fromMessage(MessageInfo(
          messagePayload: CustomMessagePayload(
            customData: RichContentMessage(blocks).toCustomData(),
          ),
        ))!;
        await MessageClipboard.copy(message, conversation);
        final editor = tester.state<ExtendedEditableTextState>(
          find.descendant(
              of: input, matching: find.byType(ExtendedEditableText)),
        );
        editor.requestKeyboard();
        await tester.pump();
        final target = selection ??
            TextSelection.collapsed(offset: controller.text.length);
        controller.selection = target;
        await tester.pump();
        if (useMenu) {
          editor.clipboardStatus.value = ClipboardStatus.pasteable;
          expect(editor.showToolbar(), isTrue);
          await tester.pumpAndSettle();
          await tester
              .tap(find.bySemanticsIdentifier('tim.input.clipboard.paste'));
        } else {
          // 系统键盘先提交可见预览，随后由真实输入回调恢复媒体。
          tester.testTextInput.updateEditingValue(TextEditingValue(
            text: controller.text
                .replaceRange(target.start, target.end, message.preview),
            selection: TextSelection.collapsed(
                offset: target.start + message.preview.length),
          ));
        }
        await tester.pumpAndSettle();
      }

      List<RegExpMatch> tokens() => richContentAttachmentTokenPattern
          .allMatches(controller.text)
          .toList();
      const photoUrl = 'https://example.com/photo';
      const videoUrl = 'https://example.com/video';
      RichImageBlock photo(int i) => RichImageBlock('$photoUrl$i.png', 24, 24);
      RichFileBlock video(int i) =>
          RichFileBlock('$videoUrl$i.mp4', 'video$i.mp4', 100, 'video/mp4',
              thumbnailUrl: 'https://example.com/cover.png',
              width: 24,
              height: 24);
      await paste([for (var i = 0; i < 6; i++) photo(i)]);
      expect(tokens(), hasLength(6));
      expect(find.bySemanticsIdentifier(toastId), findsNothing);

      // 草稿已有六张图片，新批次只能保留前三个视频，后面的文字和文件继续插入。
      await paste([
        for (var i = 0; i < 5; i++) video(i),
        const RichTextBlock('**尾文**'),
        const RichFileBlock(
            'https://example.com/a.pdf', '说明.pdf', 100, 'application/pdf'),
      ],
          useMenu: true,
          selection: const TextSelection(baseOffset: 1, extentOffset: 2));
      expect(tokens(), hasLength(10), reason: '九个媒体及一个普通文件');
      expect(controller.text, contains('**尾文**'));
      expect(preparedVideos, [for (var i = 0; i < 3; i++) '$videoUrl$i.mp4']);
      expect(find.text('最多只能选择9个'), findsOneWidget);
      expect(find.bySemanticsIdentifier(toastId), findsOneWidget);
      AppToast.clear(toastId);
      await tester.pumpAndSettle();

      // 名额用完时清除系统预览。替换已有的一个媒体时可恰好补回一个。
      final fullText = controller.text;
      await paste([video(9)],
          selection: const TextSelection.collapsed(offset: 1));
      expect(controller.text, fullText);
      expect(find.bySemanticsIdentifier(toastId), findsOneWidget);
      AppToast.clear(toastId);
      await tester.pumpAndSettle();
      final previousMedia = tokens().last;
      await paste([photo(9)],
          selection: TextSelection(
            baseOffset: previousMedia.start,
            extentOffset: previousMedia.end,
          ));
      expect(tokens(), hasLength(10));
      expect(find.bySemanticsIdentifier(toastId), findsNothing);

      if (expanded) {
        await tester.tap(find.byTooltip('收起富文本编辑器'));
        await tester.pumpAndSettle();
      }
      final normalInput = find.byKey(const Key('message_input_text_field'));
      if (Theme.of(tester.element(normalInput)).platform ==
          TargetPlatform.iOS) {
        await tester.tap(normalInput);
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.send);
      } else {
        await tester
            .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.send'));
      }
      await tester.pumpAndSettle();
      final sent = RichContentMessage.tryParse(submissions.single)!;
      expect(sent.blocks.whereType<RichImageBlock>().map((block) => block.url),
          [for (var i = 0; i < 5; i++) '$photoUrl$i.png', '${photoUrl}9.png']);
      expect(sent.blocks.whereType<RichFileBlock>().map((block) => block.name),
          ['video0.mp4', 'video1.mp4', 'video2.mp4', '说明.pdf']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 500));
    },
        variant: const TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));
  }

  testWidgets('剪切富文本时系统只接收纯文本则保留原草稿和选区', (tester) async {
    const channel = MethodChannel('tencent_chat_uikit');
    const source = '前**正文**后';
    const selection = TextSelection(baseOffset: 3, extentOffset: 5);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'writeMessageClipboard') {
        expect(call.arguments['text'], '正文');
      }
      // 模拟系统没有保存剪贴板身份，原始格式无法还原。
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(_testApp(
      const RichContentDraft(blocks: [RichContentDraftTextBlock(1, source)]),
      onSend: (_) async => true,
    ));
    await tester.pumpAndSettle();
    final body = _richBodyFields().first;
    final controller = tester.widget<ExtendedTextField>(body).controller!;
    final editor = tester.state<ExtendedEditableTextState>(
      find.descendant(of: body, matching: find.byType(ExtendedEditableText)),
    );
    controller.selection = selection;
    await tester.pump();
    expect(editor.showToolbar(), isTrue);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.input.clipboard.cut'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.text, source);
    expect(controller.selection, selection);
    expect(find.text('剪切失败，请稍后重试'), findsOneWidget);
    AppToast.dismiss();
    await tester.pumpAndSettle();
  });

  testWidgets('群聊通话图标保留点击区域并打开媒体选择', (tester) async {
    var opened = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          const Spacer(),
          MessageInput(
            conversationID: 'group_test',
            sdkAvailable: false,
            config: ChatMessageInputConfig(
              isShowVideoCall: true,
              callLauncher: (_, mediaType) async {
                // 公共入口由用户选择通话方式，不预选视频。
                expect(mediaType, isNull);
                opened = true;
              },
            ),
          ),
        ]),
      ),
    ));
    final button = find.bySemanticsIdentifier('tim.message_input_toolbar.call');
    final icon = find.descendant(
        of: button, matching: find.byIcon(AppIcons.startVideoConference));
    expect(tester.getSize(button), const Size.square(44));
    expect(tester.getSize(icon), const Size.square(24));
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(opened, isTrue);
  });

  testWidgets('iOS 单聊展开页使用接收昵称，隐藏快捷图标后相册和格式依次前移', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: const Scaffold(
            body: Column(children: [
          Expanded(child: SizedBox()),
          MessageInput(
            conversationID: 'c2c_peer',
            conversationDisplayName: '小明',
            config: ChatMessageInputConfig(isShowVideoCall: true),
          ),
        ]))));
    expect(
        find.descendant(
            of: find.bySemanticsIdentifier('tim.message_input_toolbar.call'),
            matching: find.byIcon(AppIcons.startVideoConference)),
        findsOneWidget);
    final normalSend =
        find.bySemanticsIdentifier('tim.message_input_toolbar.send');
    expect(normalSend, findsNothing);
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    expect(find.text('发送给 小明'), findsOneWidget);
    final toolbar = find.byKey(const Key('rich_content_overlay_toolbar'));
    expect(find.descendant(of: toolbar, matching: find.byTooltip('视频通话')),
        findsNothing);
    expect(find.descendant(of: toolbar, matching: find.byTooltip('插入文件')),
        findsNothing);
    expect(find.descendant(of: toolbar, matching: find.byTooltip('提及成员')),
        findsNothing);
    double shortcutX(String tooltip) => tester
        .getCenter(
            find.descendant(of: toolbar, matching: find.byTooltip(tooltip)))
        .dx;
    final emojiX = shortcutX('表情');
    expect(shortcutX('插入图片/视频') - emojiX, 44);
    expect(shortcutX('文字格式') - emojiX, 88);
    final richSend =
        find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.send');
    expect(tester.getTopRight(toolbar).dx - tester.getTopRight(richSend).dx, 4);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('收起富文本时保留表情键盘高度和正文选区，普通输入继续原位插入', (tester) async {
    _configureEditorEmojis();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Expanded(child: SizedBox()),
        MessageInput(conversationID: 'c2c_emoji_editor_handoff'),
      ])),
    ));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    field.controller!.value = const TextEditingValue(
        text: '前中后', selection: TextSelection(baseOffset: 1, extentOffset: 2));
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byKey(const Key('rich_content_overlay_toolbar')),
        matching: find.byTooltip('表情')));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    final keyboardRect = tester.getRect(find.byType(EmojiPicker));
    tester.testTextInput.log.clear();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    expect(find.byType(EmojiPicker), findsOneWidget);
    final normal = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(normal.focusNode!.hasFocus, isTrue);
    expect(normal.controller!.text, '前中后');
    expect(normal.controller!.selection,
        const TextSelection(baseOffset: 1, extentOffset: 2));
    expect(tester.getRect(find.byType(EmojiPicker)), keyboardRect);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isFalse);
    await tester.tap(_emojiControl('tim.emoji.quick.[ZDEmoji_Like]'));
    await tester.pumpAndSettle();
    expect(normal.controller!.text, '前[ZDEmoji_Like]后');
    expect(normal.controller!.selection.baseOffset, 15);
    expect(normal.focusNode!.hasFocus, isTrue);
    // 再次展开仍沿用当前表情模式和光标，不能只修复单向收起。
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final reopened = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    final reopenedField = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    expect(reopened.showEmojiPanel, isTrue);
    expect(reopenedField.controller!.selection.baseOffset, 15);
    expect(reopenedField.focusNode!.hasFocus, isTrue);
    expect(tester.getRect(find.byType(EmojiPicker)), keyboardRect);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('空白草稿收起后仍保留表情键盘和可输入焦点', (tester) async {
    _configureEditorEmojis();
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Expanded(child: SizedBox()),
        MessageInput(conversationID: 'c2c_empty_emoji_handoff'),
      ])),
    ));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byKey(const Key('rich_content_overlay_toolbar')),
        matching: find.byTooltip('表情')));
    await tester.pumpAndSettle();
    tester.testTextInput.log.clear();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    final normal = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(normal.controller!.text, isEmpty);
    expect(normal.controller!.selection.baseOffset, 0);
    expect(normal.focusNode!.hasFocus, isTrue);
    expect(find.byType(EmojiPicker), findsOneWidget);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isFalse);
    await tester.tap(_emojiControl('tim.emoji.quick.[ZDEmoji_Like]'));
    await tester.pumpAndSettle();
    expect(normal.controller!.text, '[ZDEmoji_Like]');
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('独立附件前缀计入交接选区，反向选择在正文块内保持方向', (tester) async {
    final key = GlobalKey<RichContentEditorSheetState>();
    final offset = 1 + richContentAttachmentToken(27).length;
    final selection =
        TextSelection(baseOffset: offset + 3, extentOffset: offset + 1);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RichContentEditorSheet(
      key: key,
      conversationName: '测试',
      initialDraft: const RichContentDraft(blocks: [
        RichContentDraftTextBlock(1, '前'),
        RichContentDraftAttachmentBlock(27,
            attachment: RichContentLocalAttachment(
              type: RichContentAttachmentType.file,
              localPath: '/tmp/test.pdf',
              fileName: 'test.pdf',
              fileSize: 12,
              mimeType: 'application/pdf',
            )),
        RichContentDraftTextBlock(28, '后正文末'),
      ]),
      initialSelection: selection,
      onSend: (_) async => false,
    ))));
    await tester.pumpAndSettle();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_28')));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(field.controller!.selection,
        const TextSelection(baseOffset: 3, extentOffset: 1));
    expect(key.currentState!.inlineSelection, selection);
    // 文件卡片不唤起键盘，点击下方留白仍回到文件后的正文和原反向选区。
    tester.testTextInput.hide();
    await tester.tap(find.text('test.pdf'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tapAt(_bodyBlankPoint(tester));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(key.currentState!.inlineSelection, selection);
    tester.testTextInput.hide();
    await tester.tap(find.byTooltip('删除附件'));
    await tester.pumpAndSettle();
    expect(find.text('test.pdf'), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('富文本表情键盘从覆盖层打开，插入和退格只修改正文，切换后草稿保留', (tester) async {
    _configureEditorEmojis();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Expanded(child: SizedBox()),
        MessageInput(conversationID: 'c2c_rich_emoji'),
      ])),
    ));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    field.controller!.value = const TextEditingValue(
        text: '前后', selection: TextSelection.collapsed(offset: 1));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    final toolbar = find.byKey(const Key('rich_content_overlay_toolbar'));
    final keyboardTop = tester.getRect(toolbar).bottom;
    final originalSelection = field.controller!.selection;
    tester.testTextInput.log.clear();
    await tester
        .tap(find.descendant(of: toolbar, matching: find.byTooltip('表情')));
    await tester.pump();
    for (final inset in [180.0, 60.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pumpAndSettle();
      expect(tester.getRect(toolbar).bottom, closeTo(keyboardTop, .01));
    }
    expect(field.controller!.selection, originalSelection);
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.hide'),
        isTrue);
    expect(
        tester.testTextInput.log
            .any((call) => call.method == 'TextInput.clearClient'),
        isFalse);
    expect(find.byType(EmojiPicker), findsOneWidget);
    expect(editor.showEmojiPanel, isTrue);
    expect(_emojiControl('tim.emoji.send'), findsNothing);
    expect(_emojiControl('tim.emoji.delete'), findsNothing);
    expect(find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.send'),
        findsOneWidget);
    expect(field.controller!.text, '前后');
    expect(field.focusNode!.hasFocus, isTrue);
    expect(tester.getRect(find.byType(EmojiPicker)).top,
        closeTo(tester.getRect(toolbar).bottom, .01));
    expect(
        tester
            .getRect(find.byKey(const Key('rich_content_editor_layer')))
            .bottom,
        closeTo(tester.getRect(toolbar).top, .01));
    await tester.tap(_emojiControl('tim.emoji.insert.[ZDEmoji_Like]'));
    await tester.pumpAndSettle();
    expect(field.controller!.text, '前[ZDEmoji_Like]后');
    expect(field.controller!.selection.baseOffset, 15);
    expect(field.focusNode!.hasFocus, isTrue);
    await tester
        .tap(find.descendant(of: toolbar, matching: find.byTooltip('显示键盘')));
    await tester.pumpAndSettle();
    for (final inset in [120.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(toolbar).bottom, closeTo(keyboardTop, .01));
    }
    expect(
        tester.testTextInput.log.any((call) => call.method == 'TextInput.show'),
        isTrue);
    expect(
        tester.testTextInput.log
            .any((call) => call.method == 'TextInput.clearClient'),
        isFalse);
    expect(find.byType(EmojiPicker), findsNothing);
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    final normal = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(normal.controller!.text, '前[ZDEmoji_Like]后');
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('叠加格式中间插入表情，展开与收起后均隐藏标签并保留两侧样式', (tester) async {
    _configureEditorEmojis();
    const source = '**~~前后~~**';
    const code = '[ZDEmoji_Like]';
    const inserted = '**~~前$code后~~**';
    final offset = source.indexOf('后');
    await _openInlineClipboardInput(tester, 'c2c_formatted_emoji', source);
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();

    // 从格式正文的两个字之间打开面板，光标偏移包含前面的隐藏标记。
    final body = _richBodyFields();
    tester.widget<ExtendedTextField>(body).controller!.selection =
        TextSelection.collapsed(offset: offset);
    await tester.pump();
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.emoji'));
    await tester.pumpAndSettle();
    await tester.tap(_emojiControl('tim.emoji.quick.$code'));
    await tester.pumpAndSettle();

    // 表情在排版中只占一位，原文选区和整项删除仍依赖完整令牌范围。
    void expectFormattedEmoji(Finder field) {
      final controller = tester.widget<ExtendedTextField>(field).controller!;
      expect(controller.text, inserted);
      expect(controller.selection,
          TextSelection.collapsed(offset: offset + code.length));
      final editable = tester.state<ExtendedEditableTextState>(find.descendant(
          of: field, matching: find.byType(ExtendedEditableText)));
      final rendered = editable.buildTextSpan();
      expect(rendered.toPlainText(), '前\uFFFC后');
      expect(ExtendedTextLibraryUtils.textSpanToActualText(rendered), inserted);
      final emoji = _flattenInlineSpans(rendered).whereType<ImageSpan>().single;
      expect(emoji.actualText, code);
      expect(emoji.start, offset);
      for (final word in ['前', '后']) {
        final style = _flattenTextSpans(rendered)
            .singleWhere((span) => span.text == word)
            .style!;
        expect(style.fontWeight, FontWeight.bold);
        expect(style.decoration?.contains(TextDecoration.lineThrough), isTrue);
      }
    }

    // 收起后从普通输入框重新取渲染结果，覆盖草稿和光标交接。
    expectFormattedEmoji(body);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    final normal = find.byKey(const Key('message_input_text_field'));
    expectFormattedEmoji(normal);

    // 模拟输入法退格只删掉右方括号，控件应整项删除表情并恢复原光标和格式。
    final controller = tester.widget<ExtendedTextField>(normal).controller!;
    final editable = tester.state<ExtendedEditableTextState>(find.descendant(
        of: normal, matching: find.byType(ExtendedEditableText)));
    final end = controller.selection.extentOffset;
    editable.updateEditingValue(TextEditingValue(
      text: inserted.replaceRange(end - 1, end, ''),
      selection: TextSelection.collapsed(offset: end - 1),
    ));
    await tester.pumpAndSettle();
    expect(controller.text, source);
    expect(controller.selection, TextSelection.collapsed(offset: offset));
    expect(editable.buildTextSpan().toPlainText(), '前后');
    await tester.pumpWidget(const SizedBox());
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('独立富文本表情面板替换正文选区，发送交出完整令牌草稿', (tester) async {
    _configureEditorEmojis();
    addTearDown(tester.view.resetViewInsets);
    final key = GlobalKey<RichContentEditorSheetState>();
    RichContentDraft? sent;
    await tester.pumpWidget(_testApp(const RichContentDraft(), editorKey: key,
        onSend: (draft) async {
      sent = draft;
      return false;
    }));
    await tester.pumpAndSettle();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    field.controller!.value = const TextEditingValue(
        text: '甲中乙', selection: TextSelection(baseOffset: 1, extentOffset: 2));
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('表情'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    expect(find.byType(EmojiPicker), findsOneWidget);
    expect(field.controller!.text, '甲中乙');
    await tester.tap(_emojiControl('tim.emoji.quick.[ZDEmoji_Like]'));
    await tester.pumpAndSettle();
    expect(field.controller!.text, '甲[ZDEmoji_Like]乙');
    expect(field.focusNode!.hasFocus, isTrue);
    expect(_emojiControl('tim.emoji.send'), findsNothing);
    expect(_emojiControl('tim.emoji.delete'), findsNothing);
    await tester
        .tap(find.bySemanticsIdentifier('tim.rich_content_toolbar.send'));
    await tester.pumpAndSettle();
    expect((sent!.blocks.single as RichContentDraftTextBlock).text,
        '甲[ZDEmoji_Like]乙');
    expect(sent!.characterCount, 3);
    expect(key.currentState!.showEmojiPanel, isTrue);
    await tester.tap(find.byKey(const Key('rich_content_text_1')));
    await tester.pumpAndSettle();
    expect(key.currentState!.showEmojiPanel, isFalse);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    expect(find.byType(EmojiPicker), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相册扣除已有图片和视频，满额时阻止打开，删除后释放名额', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('atomic_x/permission'),
      (_) async => 'granted',
    );
    const picker = MethodChannel('atomic_x/album_picker');
    const events = MethodChannel('atomic_x/album_picker_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final limits = <int>[];
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(picker, (call) async {
      if (call.method == 'pickMedia') {
        limits.add((call.arguments as Map)['maxCount'] as int);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(events, null);
      messenger.setMockMethodCallHandler(picker, null);
    });

    final key = GlobalKey<RichContentEditorSheetState>();
    await tester.pumpWidget(_testApp(const RichContentDraft(),
        editorKey: key, onSend: (_) async => false));
    final editor = key.currentState!;
    // 已确认但尚未处理完成的图片也已经占用发送名额。
    for (var id = 1; id <= 5; id++) {
      expect(
          editor.beginMediaPreparation(
              AlbumMedia(id: id, mediaType: AlbumMediaType.image)),
          isNotNull);
    }
    await editor.pickAlbumMedia();
    expect(limits, [4]);
    expect(
        editor.beginMediaPreparation(
            AlbumMedia(id: 6, mediaType: AlbumMediaType.video)),
        isNotNull);
    await editor.pickAlbumMedia();
    expect(limits, [4, 3]);
    for (var id = 7; id <= 9; id++) {
      expect(
          editor.beginMediaPreparation(
              AlbumMedia(id: id, mediaType: AlbumMediaType.video)),
          isNotNull);
    }
    expect(
        editor.beginMediaPreparation(
            AlbumMedia(id: 10, mediaType: AlbumMediaType.image)),
        isNull);
    expect(
        editor.beginMediaPreparation(
            AlbumMedia(id: 11, mediaType: AlbumMediaType.video)),
        isNull);
    await editor.pickAlbumMedia();
    expect(limits, [4, 3]);

    await tester.pump();
    final controller =
        tester.widget<ExtendedTextField>(_richBodyFields()).controller!;
    final token =
        richContentAttachmentTokenPattern.allMatches(controller.text).last;
    controller.value = TextEditingValue(
      text: controller.text.replaceRange(token.start, token.end, ''),
      selection: TextSelection.collapsed(offset: token.start),
    );
    await editor.pickAlbumMedia();
    expect(limits, [4, 3, 1]);
  });

  test('富文本发送合计校验图片和视频，普通文件不占媒体额度', () {
    RichContentDraft draftWith(int count) => RichContentDraft(blocks: [
          for (var index = 0; index < count; index++)
            RichContentDraftAttachmentBlock(
              index,
              attachment: RichContentLocalAttachment(
                type: index.isEven
                    ? RichContentAttachmentType.image
                    : RichContentAttachmentType.file,
                localPath: '',
                fileName: index.isEven ? 'image.jpg' : 'video.mp4',
                fileSize: 1,
                mimeType: index.isEven ? 'image/jpeg' : 'video/mp4',
                width: 120,
                height: 60,
              ),
              remoteUrl: 'https://example.com/item',
              thumbnailUrl:
                  index.isEven ? null : 'https://example.com/cover.jpg',
              status: RichContentAttachmentStatus.uploaded,
            ),
          const RichContentDraftAttachmentBlock(
            20,
            attachment: RichContentLocalAttachment(
              type: RichContentAttachmentType.file,
              localPath: '',
              fileName: '普通文件.txt',
              fileSize: 1,
              mimeType: 'text/plain',
            ),
            remoteUrl: 'https://example.com/file.txt',
            status: RichContentAttachmentStatus.uploaded,
          ),
        ]);

    final full = draftWith(9);
    expect(full.mediaCount, 9);
    expect(full.canSend, isTrue);
    expect(full.canSubmit, isTrue);
    final legacy = draftWith(10);
    expect(legacy.remainingMediaCount, 0);
    expect(legacy.canSend, isFalse);
    expect(legacy.canSubmit, isFalse);
  });

  testWidgets('视频处理期间显示可整体删除的加载占位，删除后迟到结果不回填', (tester) async {
    final key = GlobalKey<RichContentEditorSheetState>();
    RichContentDraft? current;
    await tester.pumpWidget(_testApp(const RichContentDraft(),
        editorKey: key,
        canUploadAttachments: true,
        onDraftChanged: (draft) => current = draft,
        onSend: (_) async => false));
    await tester.pump();
    final original = key.currentState!.beginMediaPreparation(
        AlbumMedia(id: 1, mediaType: AlbumMediaType.video))!;
    await tester.pump();
    final loading = find
        .bySemanticsIdentifier('tim.rich_content.media_loading.${original.id}');
    expect(loading, findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final rect = tester.getRect(loading);
    expect(rect.width, lessThanOrEqualTo(120));
    expect(rect.height, lessThanOrEqualTo(160));
    final box = tester.widget<Container>(
        find.descendant(of: loading, matching: find.byType(Container)));
    final decoration = box.decoration! as BoxDecoration;
    expect(decoration.borderRadius, BorderRadius.circular(4));
    final fill =
        find.descendant(of: loading, matching: find.byType(ColoredBox));
    expect(tester.widget<ColoredBox>(fill).color, const Color(0xFF8E8E99));
    expect(tester.getRect(fill), rect);
    expect(current!.canSubmit, isFalse);
    expect(key.currentState!.canSend, isFalse);
    final dimensions = Completer<ImageSize?>();
    final preparing = key.currentState!.completeMediaPreparation(
        original,
        AlbumMedia(
            id: 1,
            mediaType: AlbumMediaType.video,
            mediaPath: '/tmp/video.mp4',
            videoThumbnailPath: '/tmp/cover.png'),
        readSize: (_) => dimensions.future);
    final controller =
        tester.widget<ExtendedTextField>(_richBodyFields()).controller!;
    final token =
        richContentAttachmentTokenPattern.firstMatch(controller.text)!;
    controller.selection = TextSelection.collapsed(offset: token.end);
    await tester.pump();
    // 模拟一次退格删除令牌边界，必须整体删除占位而不是留下半个隐藏令牌。
    tester.testTextInput.updateEditingValue(TextEditingValue(
        text: controller.text.replaceRange(token.end - 1, token.end, ''),
        selection: TextSelection.collapsed(offset: token.end - 1)));
    await tester.pump();
    expect(loading, findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    dimensions.complete(const ImageSize(1920, 1080));
    await tester.pump();
    await preparing;
    expect(
        current!.blocks.whereType<RichContentDraftAttachmentBlock>(), isEmpty);
    expect(find.byType(RichContentVideoPreview), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('批量导出的视频缺少可读封面时仍可按选择顺序发送', (tester) async {
    final key = GlobalKey<RichContentEditorSheetState>();
    final cover = await _createVideoThumbnail(tester);
    final directory = File(cover).parent;
    final unreadableCover = File('${directory.path}/unreadable.png')
      ..writeAsStringSync('无法解码的封面');
    // 模拟原生成功交付的沙盒文件；此处只验证封面解码和编辑器提交。
    final videos = [
      for (var id = 1; id <= 3; id++)
        File('${directory.path}/video_$id.mp4')..writeAsStringSync('已导出'),
    ];
    RichContentDraft? sent;
    await tester.pumpWidget(_testApp(const RichContentDraft(), editorKey: key,
        onSend: (draft) async {
      sent = draft;
      return false;
    }));
    final editor = key.currentState!;
    final placeholders = [
      for (var id = 1; id <= videos.length; id++)
        editor.beginMediaPreparation(
            AlbumMedia(id: id, mediaType: AlbumMediaType.video))!,
    ];
    final send = find.bySemanticsIdentifier('tim.rich_content_toolbar.send');
    await tester.pump();
    expect(editor.canSend, isFalse);

    // 后两项分别缺少封面和带有无法解码的封面，处理终态还可能乱序返回。
    final covers = [cover, null, unreadableCover.path];
    final results = await tester.runAsync(() => Future.wait([
          for (final index in [2, 1, 0])
            editor.completeMediaPreparation(
              placeholders[index],
              AlbumMedia(
                id: index + 1,
                mediaType: AlbumMediaType.video,
                mediaPath: videos[index].path,
                videoThumbnailPath: covers[index],
              ),
            ),
        ]));
    await tester.pump();
    expect(results, [true, true, true]);
    expect(editor.canSend, isTrue);
    await tester.tap(send);
    await tester.pump();
    final attachments = sent!.blocks
        .whereType<RichContentDraftAttachmentBlock>()
        .map((block) => block.attachment)
        .toList();
    expect(attachments.map((item) => item.localPath),
        videos.map((item) => item.path));
    expect(attachments.first.thumbnailPath, cover);
    expect(attachments[1].thumbnailPath, attachments[2].thumbnailPath);
    expect(attachments[1].thumbnailPath, isNotNull);

    final missing = AlbumMedia(
      id: 4,
      mediaType: AlbumMediaType.video,
      mediaPath: '${directory.path}/missing.mp4',
    );
    final failed = editor.beginMediaPreparation(missing)!;
    expect(
        await tester
            .runAsync(() => editor.completeMediaPreparation(failed, missing)),
        isFalse);
    await tester.pump();
    expect(editor.canSend, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    // 鸿蒙视口动画结束后仍需让输入速度统计定时器走完。
    await tester.pump(const Duration(milliseconds: 500));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('多媒体占位按确认顺序插入，乱序完成不改变正文、光标和元素顺序', (tester) async {
    final key = GlobalKey<RichContentEditorSheetState>();
    final path = await _createVideoThumbnail(tester);
    RichContentDraft? current;
    await tester.pumpWidget(_testApp(
        const RichContentDraft(blocks: [RichContentDraftTextBlock(1, '前后')]),
        editorKey: key,
        canUploadAttachments: true,
        onDraftChanged: (draft) => current = draft,
        onSend: (_) async => false));
    await tester.pump();
    final controller =
        tester.widget<ExtendedTextField>(_richBodyFields()).controller!;
    controller.selection = const TextSelection.collapsed(offset: 1);
    final first = key.currentState!.beginMediaPreparation(
        AlbumMedia(id: 1, mediaType: AlbumMediaType.video))!;
    final second = key.currentState!.beginMediaPreparation(
        AlbumMedia(id: 2, mediaType: AlbumMediaType.image))!;
    controller.selection = const TextSelection.collapsed(offset: 0);
    final text = controller.text;
    final dimensions = Completer<ImageSize?>();
    final pending = key.currentState!.completeMediaPreparation(
        first,
        AlbumMedia(
            id: 1,
            mediaType: AlbumMediaType.video,
            mediaPath: '/tmp/video.mp4',
            videoThumbnailPath: path),
        readSize: (_) => dimensions.future);
    await key.currentState!.completeMediaPreparation(second,
        AlbumMedia(id: 2, mediaType: AlbumMediaType.image, mediaPath: path),
        readSize: (_) async => const ImageSize(100, 60));
    await tester.pump();
    expect(current!.canSubmit, isFalse);
    final pendingVideo = find.bySemanticsIdentifier(
      'tim.rich_content.media_loading.${first.id}',
    );
    expect(pendingVideo, findsOneWidget);
    dimensions.complete(const ImageSize(100, 60));
    await tester.pump();
    await pending;
    expect(controller.text, text);
    expect(controller.selection, const TextSelection.collapsed(offset: 0));
    expect(
        current!.blocks
            .whereType<RichContentDraftAttachmentBlock>()
            .map((block) => block.id),
        [first.id, second.id]);
    // 本地准备全部完成即可提交，正式负载仍须等待气泡上传。
    expect(key.currentState!.canSend, isTrue);
    expect(current!.canSend, isFalse);
    expect(pendingVideo, findsNothing);
    expect(find.byType(RichContentVideoPreview), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地处理失败停止 loading，保留正文并禁止误发未处理媒体', (tester) async {
    final key = GlobalKey<RichContentEditorSheetState>();
    RichContentDraft? current;
    await tester.pumpWidget(_testApp(
        const RichContentDraft(blocks: [RichContentDraftTextBlock(1, '保留正文')]),
        editorKey: key,
        canUploadAttachments: true,
        onDraftChanged: (draft) => current = draft,
        onSend: (_) async => false));
    await tester.pump();
    final inserted = key.currentState!.insertProcessedMedia(
        AlbumMedia(
            id: 1,
            mediaType: AlbumMediaType.image,
            mediaPath: '/tmp/missing.png'),
        readSize: (_) async => throw StateError('模拟解码失败'));
    await tester.pump();
    expect(await inserted, isFalse);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    expect(current!.plainTextPreview, contains('保留正文'));
    expect(current!.canSubmit, isFalse);
    expect(current!.toMessage(), isNull);
    expect(tester.takeException(), isNull);
  });

  test('未取得沙盒路径的处理中草稿可保存，恢复后停止 loading 且仍禁止发送', () {
    const draft = RichContentDraft(blocks: [
      RichContentDraftTextBlock(1, '正文'),
      RichContentDraftAttachmentBlock(2,
          attachment: RichContentLocalAttachment(
              type: RichContentAttachmentType.file,
              localPath: '',
              fileName: 'media_1',
              fileSize: 0,
              mimeType: 'video/mp4'),
          status: RichContentAttachmentStatus.preparing)
    ]);
    final restored =
        RichContentDraft.tryParsePersisted(draft.toPersistedString())!;
    expect(restored.plainTextPreview, draft.plainTextPreview);
    expect(
        restored.blocks
            .whereType<RichContentDraftAttachmentBlock>()
            .single
            .status,
        RichContentAttachmentStatus.preparationFailed);
    expect(restored.canSubmit, isFalse);
    expect(restored.toMessage(), isNull);
  });

  testWidgets('普通输入框长正文滑动时显示右侧滚动条，停止后淡出且展开按钮不移动', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Spacer(),
        MessageInput(conversationID: 'c2c_scrollbar')
      ])),
    ));
    await tester.tap(find.text('发送给 c2c_scrollbar'));
    await tester.pump();
    final field = find.byKey(const Key('message_input_text_field'));
    final input = tester.widget<ExtendedTextField>(field);
    final bar = find.byKey(const Key('message_input_scrollbar'));
    final scrollbar = tester.widget<RawScrollbar>(bar);
    expect(scrollbar.controller, same(input.scrollController));
    expect(scrollbar.scrollbarOrientation, ScrollbarOrientation.right);
    final button = find.byKey(const Key('open_rich_content_editor'));
    input.controller!.text = List.filled(30, '可滚动正文').join('\n');
    await tester.pumpAndSettle();
    final buttonRect = tester.getRect(button);
    expect(scrollbar.controller!.position.maxScrollExtent, greaterThan(0));
    scrollbar.controller!.jumpTo(0);
    await tester.pump();
    await tester.drag(field, const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 200));
    final painter = tester
        .widgetList<CustomPaint>(
            find.descendant(of: bar, matching: find.byType(CustomPaint)))
        .map((widget) => widget.foregroundPainter)
        .whereType<ScrollbarPainter>()
        .single;
    expect(painter.fadeoutOpacityAnimation.value, greaterThan(0));
    expect(tester.getRect(button), buttonRect);
    // 直接拖动滑块到底，正文和可见滑块必须同时到达各自的底部。
    for (final kind in [
      ui.PointerDeviceKind.mouse,
      ui.PointerDeviceKind.touch
    ]) {
      scrollbar.controller!.jumpTo(0);
      await tester.pump();
      final barRect = tester.getRect(bar);
      await tester.dragFrom(
        Offset(barRect.right - 1.5, barRect.top + 8),
        Offset(0, barRect.height + 40),
        kind: kind,
      );
      await tester.pump();
      expect(scrollbar.controller!.offset,
          closeTo(scrollbar.controller!.position.maxScrollExtent, .01));
      expect(
          painter.hitTestOnlyThumbInteractive(
            Offset(barRect.width - 1.5, barRect.height - 1),
            ui.PointerDeviceKind.mouse,
          ),
          isTrue);
      final render =
          tester.allRenderObjects.whereType<ExtendedRenderEditable>().single;
      final lastLine = render.getBoxesForSelection(TextSelection(
        baseOffset: input.controller!.text.lastIndexOf('\n') + 1,
        extentOffset: input.controller!.text.length,
      ));
      expect(lastLine, isNotEmpty);
      expect(lastLine.last.bottom, lessThanOrEqualTo(render.size.height + .1));
      expect(lastLine.first.top, greaterThanOrEqualTo(-.1));
    }
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(painter.fadeoutOpacityAnimation.value, 0);
    input.controller!.text = '短正文';
    await tester.pumpAndSettle();
    expect(scrollbar.controller!.position.maxScrollExtent, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑器与普通输入的图片和视频封面按显示物理像素的1.5倍解码', (tester) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final path = await _createVideoThumbnail(tester);
    await tester.runAsync(() async {
      // 使用真实大图验证解码结果，不能只断言缓存配置存在。
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
          const Rect.fromLTWH(0, 0, 1200, 1600), Paint()..color = Colors.blue);
      final picture = recorder.endRecording();
      final image = await picture.toImage(1200, 1600);
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File(path).writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
      image.dispose();
      picture.dispose();
    });
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Spacer(),
        MessageInput(conversationID: 'c2c_decode_size')
      ])),
    ));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    // 图片和视频封面共用同一文件。插入前先完成读取，避免预览异步读盘占用待清理的文件。
    await tester.runAsync(() => precacheImage(
          ResizeImage(FileImage(File(path)),
              width: 360, height: 480, policy: ResizeImagePolicy.fit),
          editor.context,
        ));
    for (final type in AlbumMediaType.values) {
      await editor.insertProcessedMedia(
          AlbumMedia(
              id: type.index + 10,
              mediaType: type,
              mediaPath: path,
              videoThumbnailPath: path),
          readSize: (_) async => const ImageSize(1200, 1600));
    }
    await tester.pump();
    ResizeImage imageProvider() => tester
        .widget<Image>(find.byKey(const Key('rich_content_inline_image_2')))
        .image as ResizeImage;
    final image = imageProvider();
    final video = tester
        .widget<RichContentVideoPreview>(find.byType(RichContentVideoPreview))
        .image as ResizeImage;
    for (final provider in [image, video]) {
      expect(provider.width, 360);
      expect(provider.height, 480);
      expect(provider.policy, ResizeImagePolicy.fit);
      expect(provider.allowUpscaling, isFalse);
    }
    final decodedSize = await tester.runAsync(() async {
      // 移除预加载结果，使用编辑器实际提供的图片配置重新解码并校验尺寸。
      await image.evict();
      final decoded = Completer<Size>();
      final stream = image.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener((info, _) {
        if (!decoded.isCompleted) {
          decoded.complete(
              Size(info.image.width.toDouble(), info.image.height.toDouble()));
        }
        info.dispose();
      },
          onError: (Object error, StackTrace? stack) =>
              decoded.completeError(error, stack));
      stream.addListener(listener);
      try {
        return await decoded.future;
      } finally {
        stream.removeListener(listener);
      }
    });
    expect(decodedSize, const Size(360, 480));
    final originalSize =
        await tester.runAsync(() => ImageSizeReader.read(path));
    expect(originalSize!.width, 1200);
    expect(originalSize.height, 1600);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    expect(imageProvider().width, 360);
    expect(imageProvider().height, 480);
    expect(tester.takeException(), isNull);
  });

  test('图片尺寸读取兼容空路径、不存在文件和损坏的图片', () async {
    final directory = await Directory.systemTemp.createTemp('rich_size_read_');
    addTearDown(() => directory.deleteSync(recursive: true));
    final broken = await File('${directory.path}/broken.png')
        .writeAsString('invalid image');
    expect(await ImageSizeReader.read(''), isNull);
    expect(await ImageSizeReader.read('${directory.path}/missing.png'), isNull);
    expect(await ImageSizeReader.read(broken.path), isNull);
  });

  testWidgets('视频时长角标在浅色和深色主题都使用白色图标与文字', (tester) async {
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
          brightness == Brightness.dark
              ? const AppDarkColorScheme()
              : const AppNormalColorScheme(),
          brightness,
        ),
        home: const Scaffold(
            body: RichContentVideoPreview(
          image: null,
          size: Size(120, 160),
          isEditing: true,
          durationMs: 232000,
        )),
      ));
      expect(tester.widget<Icon>(find.byIcon(AppIcons.cameraOn)).color,
          Colors.white);
      expect(tester.widget<Text>(find.text('3:52')).style!.color, Colors.white);
    }
  });

  testWidgets('媒体后的空行使用文字行高，继续输入和反复收起不会撑高', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final path = await _createVideoThumbnail(tester);
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Spacer(),
        MessageInput(conversationID: 'c2c_media_height'),
      ])),
    ));
    for (final sample in [
      (AlbumMediaType.image, 160),
      (AlbumMediaType.video, 160),
      (AlbumMediaType.image, 40),
      (AlbumMediaType.video, 40),
    ]) {
      await tester.tap(find.byKey(const Key('open_rich_content_editor')));
      await tester.pumpAndSettle();
      final editor = tester.state<RichContentEditorSheetState>(
          find.byType(RichContentEditorSheet));
      await editor.insertProcessedMedia(
        AlbumMedia(
            id: 41,
            mediaType: sample.$1,
            mediaPath: path,
            videoThumbnailPath: path),
        readSize: (_) async => ImageSize(120, sample.$2),
      );
      await tester.pump();
      await tester.tap(find.byTooltip('收起富文本编辑器'));
      await tester.pump();
      final field = find.byKey(const Key('message_input_text_field'));
      final inputRow = find.byKey(const Key('message_input_normal_input_row'));
      final height = tester.getSize(inputRow).height;
      expect(height, sample.$2 == 160 ? equals(140) : equals(100));
      final input = tester.widget<ExtendedTextField>(field);
      final original = input.controller!.text;
      final rendered =
          input.specialTextSpanBuilder!.build(original, textStyle: input.style);
      expect(ExtendedTextLibraryUtils.textSpanToActualText(rendered), original);
      expect(original, isNot(contains('\u200B')));
      // 空行的辅助字形只参与排版，不能进入输入连接或影响下一次输入与删除。
      input.focusNode!.requestFocus();
      await tester.pump();
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: '$original后',
        selection: TextSelection.collapsed(offset: original.length + 1),
      ));
      await tester.pump();
      expect(input.controller!.text, '$original后');
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: original,
        selection: TextSelection.collapsed(offset: original.length),
      ));
      await tester.pump();
      expect(input.controller!.text, original);
      expect(tester.getSize(inputRow).height, height);
      // 同一份媒体草稿重复展开、收起后保持相同高度。
      await tester.tap(find.byKey(const Key('open_rich_content_editor')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byTooltip('收起富文本编辑器'));
      await tester.pump();
      expect(tester.getSize(inputRow).height, height);
      expect(input.controller!.text, original);
      // 删除全部媒体后应恢复普通单行高度，不保留上一份媒体行高。
      input.controller!.clear();
      await tester.pumpAndSettle();
      expect(
          tester
              .getSize(find.byKey(const Key('message_input_normal_input_row')))
              .height,
          44);
    }
  });

  test('媒体尺寸同时约束宽高，保留比例、小图及窄输入区', () {
    for (final type in RichContentAttachmentType.values) {
      for (final sample in [
        (1200, 600, 300.0, const Size(120, 60)),
        (600, 1200, 300.0, const Size(80, 160)),
        (100, 100, 300.0, const Size(100, 100)),
        (1200, 600, 60.0, const Size(60, 30)),
        (0, 0, 300.0, const Size(120, 120)),
      ]) {
        final attachment = RichContentLocalAttachment(
          type: type,
          localPath: '/tmp/media',
          fileName: 'media',
          fileSize: 1,
          mimeType: type == RichContentAttachmentType.image
              ? 'image/png'
              : 'video/mp4',
          width: sample.$1,
          height: sample.$2,
        );
        expect(richContentEditorImageSize(attachment, sample.$3), sample.$4);
      }
    }
  });

  testWidgets('媒体插入首尾、选区及已有换行时独占一行，光标进入下一行', (tester) async {
    final thumbnailPath = await _createVideoThumbnail(tester);
    for (final sample in [
      ('前后', 1, 1, '前\n', '\n后'),
      ('前后', 0, 0, '', '\n前后'),
      ('前后', 2, 2, '前后\n', '\n'),
      ('前\n后', 2, 2, '前\n', '\n后'),
      ('前\n后', 1, 1, '前\n', '\n后'),
      ('前选中后', 1, 3, '前\n', '\n后'),
    ]) {
      final editorKey = GlobalKey<RichContentEditorSheetState>();
      await tester.pumpWidget(_testApp(
        RichContentDraft(blocks: [RichContentDraftTextBlock(1, sample.$1)]),
        editorKey: editorKey,
        onSend: (_) async => false,
      ));
      await tester.pump();
      final field = tester.widget<ExtendedTextField>(
          find.byKey(const Key('rich_content_text_1')));
      field.controller!.selection =
          TextSelection(baseOffset: sample.$2, extentOffset: sample.$3);
      await editorKey.currentState!.insertProcessedMedia(
        AlbumMedia(
            id: 1, mediaType: AlbumMediaType.image, mediaPath: thumbnailPath),
        readSize: (_) async => const ImageSize(1200, 600),
      );
      await tester.pump();
      final token = richContentAttachmentToken(2);
      expect(field.controller!.text, '${sample.$4}$token${sample.$5}');
      expect(field.controller!.selection.extentOffset,
          sample.$4.length + token.length + 1);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('图片与视频各侧间隔为8且连续媒体不重复叠加', (tester) async {
    final path = await _createVideoThumbnail(tester);
    RichContentDraftAttachmentBlock media(int id, bool video) =>
        RichContentDraftAttachmentBlock(
          id,
          attachment: RichContentLocalAttachment(
            type: video
                ? RichContentAttachmentType.file
                : RichContentAttachmentType.image,
            localPath: path,
            fileName: 'media',
            fileSize: 1,
            mimeType: video ? 'video/mp4' : 'image/png',
            thumbnailPath: video ? path : null,
            width: 120,
            height: 160,
          ),
        );
    await tester.pumpWidget(_testApp(
        RichContentDraft(blocks: [
          const RichContentDraftTextBlock(1, '前\n'),
          media(2, false),
          const RichContentDraftTextBlock(3, '\n'),
          media(4, true),
          const RichContentDraftTextBlock(5, '\n后'),
        ]),
        onSend: (_) async => false));
    await tester.pump();
    final image = find.byKey(const Key('rich_content_inline_image_2'));
    final video = find.byType(RichContentVideoPreview);
    expect(
        tester
            .widget<Padding>(
                find.byKey(const Key('rich_content_inline_video_4')))
            .padding,
        const EdgeInsets.only(bottom: 8));
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    final spans = _flattenInlineSpans(
            field.specialTextSpanBuilder!.build(field.controller!.text))
        .whereType<ExtendedWidgetSpan>()
        .toList();
    expect((spans.first.child as Container).padding,
        const EdgeInsets.symmetric(vertical: 8));
    expect((spans.last.child as Padding).padding,
        const EdgeInsets.only(bottom: 8));
    expect(tester.getRect(video).top - tester.getRect(image).bottom, 8,
        reason: '图片 ${tester.getRect(image)}，视频 ${tester.getRect(video)}');
  });

  testWidgets('竖屏视频收起后保持尺寸上限，封面及右下角时长可滚动查看', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final thumbnailPath = await _createVideoThumbnail(tester);
    const boundaryKey = Key('video_input_capture');
    const playIcon =
        AssetImage('assets/images/video_play.png', package: 'feature_tim');
    await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: const Scaffold(
            body: Column(children: [
          Expanded(child: SizedBox()),
          RepaintBoundary(
              key: boundaryKey,
              child: MessageInput(
                  conversationID: 'c2c_vertical_video',
                  config: ChatMessageInputConfig(videoPlayIcon: playIcon)))
        ]))));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    final editorContext = tester.element(find.byType(RichContentEditorSheet));
    // 提前完成真实封面解码，后续直接检查屏幕像素，避免只断言控件存在。
    await tester.runAsync(() async {
      await precacheImage(
        ResizeImage(FileImage(File(thumbnailPath)),
            width: 135, height: 240, policy: ResizeImagePolicy.fit),
        editorContext,
      );
    });
    await editor.insertProcessedMedia(
        AlbumMedia(
            id: 33,
            mediaType: AlbumMediaType.video,
            mediaPath: '/tmp/portrait.mp4',
            fileExtension: 'mp4',
            fileSize: 12,
            videoThumbnailPath: thumbnailPath),
        readSize: (_) async => const ImageSize(540, 960));
    await tester.pump();
    final text =
        tester.widget<ExtendedTextField>(_richBodyFields()).controller!;
    text.value = TextEditingValue(
        text: '${text.text}\n',
        selection: TextSelection.collapsed(offset: text.text.length + 1));
    await tester.pump();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('message_input_text_field'));
    final preview = find.byKey(const Key('rich_content_inline_video_2'));
    final scroll = tester.state<ScrollableState>(
        find.descendant(of: field, matching: find.byType(Scrollable)));
    final size = tester.getSize(preview);
    expect(size.height - 16, closeTo(size.width * 960 / 540, .1));
    expect(size.height, greaterThan(tester.getSize(field).height));
    final render =
        tester.allRenderObjects.whereType<ExtendedRenderEditable>().single;
    expect(tester.getRect(field).contains(render.localToGlobal(Offset.zero)),
        isTrue,
        reason: '文字滚动视口不能因媒体基线过高而被移出输入框');
    final boundary =
        tester.renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey));
    Future<void> expectCoverPainted() async {
      final count = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final rgba =
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
        var colored = 0;
        for (var i = 0; i < rgba.length; i += 4) {
          if (rgba[i] == 24 && rgba[i + 1] == 68 && rgba[i + 2] == 232) {
            colored++;
          }
        }
        image.dispose();
        return colored;
      });
      expect(count, greaterThan(1000), reason: '视频封面必须实际绘制，不能只有占位高度');
    }

    await expectCoverPainted();
    // 通过真实手势移动滚动偏移，完整封面保持尺寸，时长可以滚动到可视区域。
    scroll.position.jumpTo(0);
    await tester.pump();
    await tester.drag(field, const Offset(0, -100));
    await tester.pump();
    expect(scroll.position.pixels, greaterThan(0));
    await expectCoverPainted();
    final icon =
        find.descendant(of: preview, matching: find.byIcon(AppIcons.cameraOn));
    final paintedCenter =
        tester.getCenter(icon) - Offset(0, scroll.position.pixels);
    expect(tester.getRect(field).contains(paintedCenter), isTrue,
        reason:
            '视口 ${tester.getRect(field)}，图标 ${tester.getCenter(icon)}，滚动 ${scroll.position.pixels}');
    expect(tester.getSize(preview), size);
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    expect(tester.getSize(preview), size);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('收起及重开编辑器后视频封面仍使用普通输入框的同一原子令牌', (tester) async {
    final thumbnailPath = await _createVideoThumbnail(tester);
    await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: const Scaffold(
            body: Column(children: [
          Expanded(child: SizedBox()),
          MessageInput(conversationID: 'c2c_inline_video_test')
        ]))));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    await editor.insertProcessedMedia(
        AlbumMedia(
            id: 10,
            mediaType: AlbumMediaType.video,
            mediaPath: '/tmp/video.mp4',
            fileExtension: 'mp4',
            fileSize: 12,
            videoThumbnailPath: thumbnailPath),
        readSize: (_) async => const ImageSize(100, 60));
    await tester.pump();
    expect(videoDurationIcon, findsOneWidget);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    expect(videoDurationIcon, findsOneWidget);
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(richContentAttachmentTokenPattern.allMatches(field.controller!.text),
        hasLength(1));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    expect(videoDurationIcon, findsOneWidget);
    expect(find.byTooltip('删除附件'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('视频单独成行并在右下角显示时长，重开草稿保留且点击不播放', (tester) async {
    const playIcon =
        AssetImage('assets/images/video_play.png', package: 'feature_tim');
    final thumbnailPath = await _createVideoThumbnail(tester);
    final editorKey = GlobalKey<RichContentEditorSheetState>();
    RichContentDraft? current;
    await tester.pumpWidget(_testApp(
      const RichContentDraft(blocks: [RichContentDraftTextBlock(1, '前后')]),
      editorKey: editorKey,
      videoPlayIcon: playIcon,
      canUploadAttachments: true,
      onDraftChanged: (draft) => current = draft,
      onSend: (_) async => false,
    ));
    await tester.pump();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    field.controller!.selection = const TextSelection.collapsed(offset: 1);
    final media = AlbumMedia(
        id: 10,
        mediaType: AlbumMediaType.video,
        mediaPath: '/tmp/相册视频.mov',
        fileSize: 1024,
        fileExtension: 'MOV',
        duration: 232000,
        videoThumbnailPath: thumbnailPath);
    final insertion = editorKey.currentState!.insertProcessedMedia(media,
        readSize: (path) async {
      expect(path, thumbnailPath);
      return const ImageSize(100, 60);
    });
    await tester.pump();
    expect(await insertion, isTrue);
    expect(field.controller!.selection.extentOffset,
        field.controller!.text.length - 1);
    expect(_richBodyFields(), findsOneWidget);
    final preview = find.byKey(const Key('rich_content_inline_video_2'));
    expect(preview, findsOneWidget);
    final icon =
        find.descendant(of: preview, matching: find.byIcon(AppIcons.cameraOn));
    expect(find.byIcon(AppIcons.videoPlay), findsNothing);
    expect(find.text('3:52'), findsOneWidget);
    expect(
        tester.getCenter(icon).dx, greaterThan(tester.getRect(preview).left));
    expect(
        tester.getCenter(icon).dy, greaterThan(tester.getCenter(preview).dy));
    final clip = tester.widget<ClipRRect>(
        find.descendant(of: preview, matching: find.byType(ClipRRect)));
    expect(clip.borderRadius, BorderRadius.circular(4));
    final badge = tester.widget<Positioned>(
        find.descendant(of: preview, matching: find.byType(Positioned)));
    expect(badge.right, 4);
    expect(badge.bottom, 4);
    expect(tester.widget<Icon>(icon).size, 16);
    final badgeBox = tester.widget<Container>(
        find.descendant(of: preview, matching: find.byType(Container)));
    expect(badgeBox.constraints!.maxHeight, 18);
    expect((badgeBox.decoration! as BoxDecoration).borderRadius,
        BorderRadius.circular(4));
    expect(find.descendant(of: preview, matching: find.byType(GestureDetector)),
        findsNothing);
    final original = field.controller!.text;
    await tester.tap(preview, warnIfMissed: false);
    await tester.pump();
    expect(field.controller!.text, original);
    expect(await editorKey.currentState!.insertProcessedMedia(media), isFalse);
    expect(editorKey.currentState!.canSend, isTrue);
    expect(current!.canSend, isFalse);
    expect(current!.blocks, hasLength(3));
    expect((current!.blocks.first as RichContentDraftTextBlock).text, '前\n');
    expect((current!.blocks.last as RichContentDraftTextBlock).text, '\n后');
    final restored =
        RichContentDraft.tryParsePersisted(current!.toPersistedString())!;
    expect(restored.plainTextPreview, '前\n [视频] \n后');
    final video =
        restored.blocks.whereType<RichContentDraftAttachmentBlock>().single;
    expect(video.attachment.thumbnailPath, thumbnailPath);
    expect(video.attachment.durationMs, 232000);
    expect(video.thumbnailUrl, isNull);
    expect(video.status, RichContentAttachmentStatus.pending);
    expect(video.attachment.mimeType, 'video/quicktime');
    expect(restored.toMessage(), isNull);
    // 重开草稿继续使用同一正文和封面，不能退回文件卡片。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(_testApp(restored,
        videoPlayIcon: playIcon,
        canUploadAttachments: true,
        onSend: (_) async => false));
    await tester.pump();
    expect(_richBodyFields(), findsOneWidget);
    expect(
        find.byWidgetPredicate(
            (widget) => widget is Image && widget.image == playIcon),
        findsNothing);
    expect(find.text('3:52'), findsOneWidget);
    expect(find.byTooltip('删除附件'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('纯视频准备后可直接发送，也可整体删除', (tester) async {
    final thumbnailPath = await _createVideoThumbnail(tester);
    final editorKey = GlobalKey<RichContentEditorSheetState>();
    RichContentDraft? current;
    await tester.pumpWidget(_testApp(const RichContentDraft(),
        editorKey: editorKey,
        canUploadAttachments: true,
        onDraftChanged: (draft) => current = draft,
        onSend: (_) async => false));
    await tester.pump();
    AlbumMedia media(int id) => AlbumMedia(
        id: id,
        mediaType: AlbumMediaType.video,
        mediaPath: '/tmp/video.mp4',
        fileExtension: 'mp4',
        fileSize: 123,
        videoThumbnailPath: thumbnailPath);
    final insertion = editorKey.currentState!.insertProcessedMedia(media(21),
        readSize: (_) async => const ImageSize(100, 60));
    await tester.pump();
    await insertion;
    await tester.pump();
    expect(
        current!.blocks
            .whereType<RichContentDraftAttachmentBlock>()
            .single
            .status,
        RichContentAttachmentStatus.pending);
    expect(editorKey.currentState!.canSend, isTrue);
    final controller =
        tester.widget<ExtendedTextField>(_richBodyFields()).controller!;
    Future<void> backspaceVideo() async {
      final token =
          richContentAttachmentTokenPattern.firstMatch(controller.text)!;
      controller.selection = TextSelection.collapsed(offset: token.end);
      await tester.pump();
      tester.testTextInput.updateEditingValue(TextEditingValue(
          text: controller.text.replaceRange(token.end - 1, token.end, ''),
          selection: TextSelection.collapsed(offset: token.end - 1)));
      await tester.pump();
      expect(
          richContentAttachmentTokenPattern.hasMatch(controller.text), isFalse);
    }

    await backspaceVideo();
    expect(
        current!.blocks.whereType<RichContentDraftAttachmentBlock>(), isEmpty);
    final second = editorKey.currentState!.insertProcessedMedia(media(22),
        readSize: (_) async => const ImageSize(100, 60));
    await tester.pump();
    expect(videoDurationIcon, findsOneWidget);
    await backspaceVideo();
    await second;
    await tester.pump();
    expect(videoDurationIcon, findsNothing);
    expect(
        current!.blocks.whereType<RichContentDraftAttachmentBlock>(), isEmpty);
    expect(editorKey.currentState!.canSend, isFalse);
  });

  testWidgets('独立富文本编辑器隐藏通话和文件入口', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_testApp(
      const RichContentDraft(),
      onSend: (_) async => false,
    ));
    await tester.pump();
    expect(find.byTooltip('插入文件'), findsNothing);
    expect(find.byTooltip('视频通话'), findsNothing);
    expect(find.bySemanticsIdentifier('tim.rich_content_toolbar.file'),
        findsNothing);
    expect(find.bySemanticsIdentifier('tim.rich_content_toolbar.call'),
        findsNothing);
    expect(find.bySemanticsIdentifier('tim.rich_content_toolbar.album'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('富文本工具条随光标识别格式及末尾样式，主动关闭粗体仍可继续输入普通文字', (tester) async {
    const source = '**粗体** 普通 ~**~~*组合*~~**~';
    await tester.pumpWidget(_testApp(
        const RichContentDraft(blocks: [RichContentDraftTextBlock(1, source)]),
        initialShowFormatting: true,
        onSend: (_) async => false));
    await tester.pump();
    final controller = tester
        .widget<ExtendedTextField>(find.byKey(const Key('rich_content_text_1')))
        .controller!;
    bool selected(String label) =>
        tester
            .widget<IconButton>(find.ancestor(
                of: find.byTooltip(label), matching: find.byType(IconButton)))
            .isSelected ??
        false;
    for (final offset in [
      source.indexOf('粗') + 1,
      source.indexOf('体') + 1,
      source.indexOf(' ')
    ]) {
      controller.selection = TextSelection.collapsed(offset: offset);
      await tester.pump();
      expect(selected('粗体'), isTrue, reason: '光标 $offset');
      expect(selected('斜体'), isFalse);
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
    final offset = controller.selection.extentOffset;
    tester.testTextInput.updateEditingValue(TextEditingValue(
        text: controller.text.replaceRange(offset, offset, '新'),
        selection: TextSelection.collapsed(offset: offset + 1)));
    await tester.pump();
    expect(controller.text, '**粗体**新 普通 ~**~~*组合*~~**~');
    expect(selected('粗体'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已保存的嵌套富文本回车后仍正确渲染并保留发送内容', (tester) async {
    const source = '**前*甲乙*后**';
    final editorKey = GlobalKey<RichContentEditorSheetState>();
    RichContentDraft? sent;
    await tester.pumpWidget(_testApp(
      const RichContentDraft(blocks: [RichContentDraftTextBlock(1, source)]),
      editorKey: editorKey,
      onSend: (draft) async {
        sent = draft;
        return false;
      },
    ));
    await tester.pump();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    final offset = source.indexOf('乙');
    field.controller!.selection = TextSelection.collapsed(offset: offset);
    await tester.pump();
    // 使用输入连接提交真实回车，验证隐藏标签映射和格式器能共同维护原文。
    tester.testTextInput.updateEditingValue(TextEditingValue(
      text: source.replaceRange(offset, offset, '\n'),
      selection: TextSelection.collapsed(offset: offset + 1),
    ));
    await tester.pump();
    expect(field.controller!.text, '**前*甲***\n***乙*后**');
    final rendered = field.specialTextSpanBuilder!
        .build(field.controller!.text, textStyle: field.style);
    expect(rendered.toPlainText(), '前甲\n乙后');
    final offsetAfterNewline = field.controller!.selection.extentOffset;
    // 继续输入必须落在换行后的正文，不能写进重新打开的隐藏标签。
    tester.testTextInput.updateEditingValue(TextEditingValue(
      text: field.controller!.text
          .replaceRange(offsetAfterNewline, offsetAfterNewline, '新'),
      selection: TextSelection.collapsed(offset: offsetAfterNewline + 1),
    ));
    await tester.pump();
    expect(field.controller!.text, '**前*甲***\n***新乙*后**');
    await editorKey.currentState!.send();
    expect((sent!.blocks.single as RichContentDraftTextBlock).text,
        field.controller!.text);
    expect(sent!.characterCount, 6);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iOS 键盘已显示时双向切换富文本，接管连接且保留选区', (tester) async {
    addTearDown(tester.view.resetViewInsets);
    final chatScroll = ScrollController(initialScrollOffset: 80);
    addTearDown(chatScroll.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(
          body: Column(children: [
        Expanded(
          child: ListView.builder(
            key: const Key('chat_viewport'),
            controller: chatScroll,
            reverse: true,
            itemCount: 40,
            itemExtent: 40,
            itemBuilder: (_, index) => Text('消息 $index'),
          ),
        ),
        const MessageInput(conversationID: 'c2c_visible_keyboard_handoff'),
      ])),
    ));
    await tester.tap(find.text('发送给 c2c_visible_keyboard_handoff'));
    await tester.pumpAndSettle();
    final normal = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    const selection = TextSelection(baseOffset: 1, extentOffset: 2);
    normal.controller!.value =
        const TextEditingValue(text: '前中后', selection: selection);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(normal.focusNode!.hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    final chat = find.byKey(const Key('chat_viewport'));
    final chatRect = tester.getRect(chat);
    final chatOffset = chatScroll.offset;
    void expectChatUnchanged() {
      expect(tester.getRect(chat), chatRect);
      expect(chatScroll.offset, chatOffset);
    }

    tester.testTextInput.log.clear();

    // 旧连接先清理会让 iOS 移除原生输入视图，即使同一轮焦点切换也会闪动。
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pump();
    expectChatUnchanged();
    await tester.pumpAndSettle();
    expectChatUnchanged();
    final calls = tester.testTextInput.log.map((call) => call.method);
    expect(calls, contains('TextInput.setClient'));
    expect(calls, isNot(contains('TextInput.clearClient')));
    expect(calls, isNot(contains('TextInput.hide')));
    final rich = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    expect(rich.focusNode!.hasPrimaryFocus, isTrue);
    expect(rich.controller!.selection, selection);
    tester.testTextInput.enterText('继续编辑');
    await tester.pump();
    expect(rich.controller!.text, '继续编辑');
    expect(normal.controller!.text, '前中后');

    // 收起时用富文本最新正文和选区恢复普通输入，再移除编辑器。
    rich.controller!.selection = selection;
    await tester.pump();
    tester.testTextInput.log.clear();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expectChatUnchanged();
    final backdrop = tester.widget<Opacity>(
      find.byKey(const Key('rich_content_editor_backdrop_opacity')),
    );
    expect(backdrop.opacity, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expectChatUnchanged();
    expect(calls, contains('TextInput.setClient'));
    expect(calls, isNot(contains('TextInput.clearClient')));
    expect(calls, isNot(contains('TextInput.hide')));
    expect(find.byType(RichContentEditorSheet), findsNothing);
    expect(normal.focusNode!.hasPrimaryFocus, isTrue);
    expect(normal.controller!.text, '继续编辑');
    expect(normal.controller!.selection, selection);
    tester.testTextInput.enterText('普通输入');
    await tester.pump();
    expect(normal.controller!.text, '普通输入');

    // 同一编辑器的标题和正文都在键盘打开时直接接管输入连接。
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final titleFinder = find.byKey(const Key('rich_content_title'));
    tester.testTextInput.log.clear();
    await tester.tap(titleFinder);
    await tester.pumpAndSettle();
    expect(calls, contains('TextInput.setClient'));
    expect(calls, isNot(contains('TextInput.clearClient')));
    expect(calls, isNot(contains('TextInput.hide')));
    tester.testTextInput.log.clear();
    final bodyFinder = find.byKey(const Key('rich_content_text_1'));
    await tester.tap(bodyFinder);
    await tester.pumpAndSettle();
    expect(calls, contains('TextInput.setClient'));
    expect(calls, isNot(contains('TextInput.clearClient')));
    expect(calls, isNot(contains('TextInput.hide')));
    expect(
        tester.widget<ExtendedTextField>(bodyFinder).focusNode!.hasPrimaryFocus,
        isTrue);

    // 收起时从持有连接的标题回到普通正文，保留两处的草稿。
    await tester.tap(titleFinder);
    await tester.pumpAndSettle();
    final title = tester.widget<ExtendedTextField>(titleFinder);
    expect(title.focusNode!.hasPrimaryFocus, isTrue);
    tester.testTextInput.enterText('保留标题');
    await tester.pump();
    tester.testTextInput.log.clear();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    expect(calls, contains('TextInput.setClient'));
    expect(calls, isNot(contains('TextInput.clearClient')));
    expect(calls, isNot(contains('TextInput.hide')));
    expect(normal.focusNode!.hasPrimaryFocus, isTrue);
    expect(normal.controller!.text, '普通输入');
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    expect(
        tester.widget<ExtendedTextField>(titleFinder).controller!.text, '保留标题');
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('未弹键盘时直接展开，工具栏跟随键盘高度变化及收起且保留格式状态', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Expanded(child: SizedBox()),
        MessageInput(conversationID: 'c2c_direct_rich_keyboard'),
      ])),
    ));
    // iOS 先绘制面板入场，再建立输入连接，避免键盘启动打断面板位移。
    tester.testTextInput.log.clear();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(RichContentEditorSheet), findsOneWidget);
    expect(tester.testTextInput.log.map((call) => call.method),
        isNot(contains('TextInput.show')));
    await tester.pumpAndSettle();
    final field = tester.widget<ExtendedTextField>(
        find.byKey(const Key('rich_content_text_1')));
    expect(field.focusNode!.hasFocus, isTrue);
    final editorState = tester.state<RichContentEditorSheetState>(
        find.byType(RichContentEditorSheet));
    final overlayToolbar =
        find.byKey(const Key('rich_content_overlay_toolbar'));
    final normalToolbar = find.byKey(const Key('message_input_shared_toolbar'));
    final original = tester.getRect(overlayToolbar);
    expect(original, tester.getRect(normalToolbar));
    for (final inset in [180.0, 300.0, 220.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pumpAndSettle();
      final toolbar = tester.getRect(overlayToolbar);
      expect(toolbar, tester.getRect(normalToolbar), reason: '键盘高度 $inset');
      expect(toolbar.bottom, closeTo(844 - inset, .01));
      expect(
          tester
              .getRect(find.byKey(const Key('rich_content_editor_layer')))
              .bottom,
          closeTo(toolbar.top, .01));
      expect(
          tester.state<RichContentEditorSheetState>(
              find.byType(RichContentEditorSheet)),
          same(editorState));
      expect(field.focusNode!.hasFocus, isTrue);
    }
    // 收起后焦点可能仍在，先验证点击正文留白确实请求了键盘，再模拟高度恢复。
    tester.testTextInput.hide();
    await tester.tapAt(_bodyBlankPoint(tester));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await tester.tap(
        find.descendant(of: overlayToolbar, matching: find.byTooltip('文字格式')));
    await tester.pumpAndSettle();
    await tester.tap(
        find.descendant(of: overlayToolbar, matching: find.byTooltip('粗体')));
    await tester.pumpAndSettle();
    expect(editorState.activeFormats, contains('**'));
    field.controller!.value = const TextEditingValue(
      text: '选中文字',
      selection: TextSelection(baseOffset: 0, extentOffset: 4),
    );
    await tester.pumpAndSettle();
    await tester.tap(
        find.descendant(of: overlayToolbar, matching: find.byTooltip('删除线')));
    await tester.pumpAndSettle();
    expect(field.controller!.text, '~~选中文字~~');
    expect(
        field.controller!.selection.textInside(field.controller!.text), '选中文字');
    expect(field.focusNode!.hasFocus, isTrue);
    expect(tester.getRect(overlayToolbar), tester.getRect(normalToolbar));
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    expect(tester.getRect(overlayToolbar).bottom, closeTo(544, .01));
    // 尺寸回调已排队时销毁输入区，迟到回调也不能操作已移除的覆盖层。
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpWidget(const SizedBox());
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pump();
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('发送期间的新编辑不会随旧快照成功而关闭', (tester) async {
    final editorKey = GlobalKey<RichContentEditorSheetState>();
    final pending = Completer<bool>();
    var sends = 0;
    var closes = 0;
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(blocks: [RichContentDraftTextBlock(1, '旧内容')]),
        editorKey: editorKey,
        onSend: (_) {
          sends++;
          return pending.future;
        },
        onClose: (_) => closes++,
      ),
    );
    await tester.pump();
    final first = editorKey.currentState!.send();
    await editorKey.currentState!.send();
    expect(sends, 1);
    final input = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    input.controller!.text = '继续编辑的新内容';
    pending.complete(true);
    await first;
    await tester.pump();
    expect(closes, 0);
    expect(input.controller!.text, '继续编辑的新内容');
    expect(editorKey.currentState!.canSend, isTrue);
  });

  testWidgets('发送回调异常后释放编辑器忙碌态并保留草稿', (tester) async {
    final editorKey = GlobalKey<RichContentEditorSheetState>();
    var attempts = 0;
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(blocks: [RichContentDraftTextBlock(1, '待重试')]),
        editorKey: editorKey,
        onSend: (_) async {
          attempts++;
          throw StateError('模拟发送异常');
        },
      ),
    );
    await tester.pump();
    for (var attempt = 0; attempt < 2; attempt++) {
      await expectLater(editorKey.currentState!.send(), throwsStateError);
      await tester.pump();
      expect(editorKey.currentState!.canSend, isTrue);
    }
    expect(attempts, 2);
    final input = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    expect(input.controller!.text, '待重试');
  });

  testWidgets('编辑器展开后普通输入行保留但隐藏', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: const Scaffold(
          body: MessageInput(conversationID: 'c2c_rich_content_test'),
        ),
      ),
    );
    await tester.pump();

    const normalInputRowKey = Key('message_input_normal_input_row');
    const normalInputOffstageKey = Key('message_input_normal_input_offstage');
    final normalInputRow = tester.element(find.byKey(normalInputRowKey));
    expect(tester.widget<Offstage>(find.byKey(normalInputOffstageKey)).offstage,
        isFalse);
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pump();
    expect(find.byKey(normalInputRowKey), findsNothing);
    expect(find.byKey(normalInputRowKey, skipOffstage: false), findsOneWidget);
    expect(
      tester.element(find.byKey(normalInputRowKey, skipOffstage: false)),
      same(normalInputRow),
    );
    expect(
      tester
          .widget<Offstage>(
            find.byKey(normalInputOffstageKey, skipOffstage: false),
          )
          .offstage,
      isTrue,
    );
  });

  testWidgets('普通输入框保持单行高度并最多增长到三行', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: const Scaffold(
          body: MessageInput(
            conversationID: 'c2c_dynamic_input_height_test',
          ),
        ),
      ),
    );
    await tester.tap(find.text('发送给 c2c_dynamic_input_height_test'));
    await tester.pump();

    const inputRow = Key('message_input_normal_input_row');
    final input = tester.widget<ExtendedTextField>(
      find.byKey(const Key('message_input_text_field')),
    );
    // 单行沿用原输入高度，超过三行后仅在正文区域滚动。
    expect(tester.getSize(find.byKey(inputRow)).height, 44);

    input.controller!.text = '1\n2\n3';
    await tester.pump();
    final threeLineHeight = tester.getSize(find.byKey(inputRow)).height;
    expect(threeLineHeight, closeTo(92, .01));

    input.controller!.text = '1\n2\n3\n4\n5';
    await tester.pump();
    final fiveLineHeight = tester.getSize(find.byKey(inputRow)).height;
    expect(fiveLineHeight, threeLineHeight);

    input.controller!.text = '1\n2\n3\n4\n5\n6\n7';
    await tester.pump();
    expect(tester.getSize(find.byKey(inputRow)).height, fiveLineHeight);
  });

  testWidgets('收起编辑器后普通输入框保留富文本图片', (tester) async {
    late Directory directory;
    late File image;
    late int imageLength;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('inline_rich_image_');
      image = File('${directory.path}/selected.png');
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      imageLength = bytes.length;
      await image.writeAsBytes(bytes);
    });
    addTearDown(() => directory.deleteSync(recursive: true));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: const Scaffold(
          body: Column(
            children: [
              Spacer(),
              SizedBox(
                height: 220,
                child: MessageInput(
                  conversationID: 'c2c_inline_rich_image_test',
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pump();
    await tester.pumpAndSettle();
    final editor = tester.state<RichContentEditorSheetState>(
      find.byType(RichContentEditorSheet),
    );
    final editorInput = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    editorInput.controller!.value = const TextEditingValue(
      text: '前后',
      selection: TextSelection.collapsed(offset: 1),
    );
    expect(
      await editor.insertProcessedMedia(
        AlbumMedia(
          id: 8,
          mediaType: AlbumMediaType.image,
          mediaPath: image.path,
          fileExtension: 'png',
          fileSize: imageLength,
        ),
        readSize: (_) async => const ImageSize(100, 200),
      ),
      isTrue,
    );
    await tester.pump();
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pump();

    const token = '\uFFF92\uFFFA';
    final normalInput = tester.widget<ExtendedTextField>(
      find.byType(ExtendedTextField),
    );
    expect(normalInput.controller!.text, '前\n$token\n后');
    expect(
        find.byKey(const Key('rich_content_inline_image_2')), findsOneWidget);
    final inputField = find.byKey(const Key('message_input_text_field'));
    final expandButton = find.byKey(const Key('open_rich_content_editor'));
    final inputScrollable = tester.state<ScrollableState>(
      find.descendant(
        of: inputField,
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      find.descendant(
        of: inputField,
        matching: expandButton,
      ),
      findsNothing,
    );
    // 多行时展开入口锚定输入区顶部，不能随正文滚动或跟随高度居中。
    expect(
      tester.getTopLeft(expandButton).dy,
      closeTo(
          tester
              .getTopLeft(
                  find.byKey(const Key('message_input_normal_input_row')))
              .dy,
          0.1),
    );
    final buttonCenter = tester.getCenter(expandButton);
    expect(inputScrollable.position.maxScrollExtent, greaterThan(0));
    inputScrollable.position.jumpTo(0);
    await tester.drag(inputField, const Offset(0, -60));
    await tester.pump();
    expect(inputScrollable.position.pixels, greaterThan(0));
    expect(tester.getCenter(expandButton), buttonCenter);

    // 在收起态删除图片后的换行，核对普通输入框与再次展开后的同一行。
    normalInput.controller!.value = const TextEditingValue(
      text: '前\n$token后',
      selection: TextSelection.collapsed(offset: 6),
    );
    await tester.pump();
    _expectTextAtImageBottom(tester, inputField);
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
        find.byKey(const Key('rich_content_inline_image_2')), findsOneWidget);
    _expectTextAtImageBottom(tester, _richBodyFields());
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('覆盖层按普通输入框、编辑器、共享工具条的顺序绘制', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: RichContentEditorOverlayLayout(
          editorBottom: 600,
          toolbarRect: Rect.fromLTWH(10, 600, 380, 38),
          editor: ColoredBox(
            key: Key('test_editor'),
            color: Colors.white,
          ),
          toolbar: ColoredBox(
            key: Key('test_toolbar'),
            color: Colors.blue,
          ),
        ),
      ),
    );

    final stack = tester.widget<Stack>(
      find.descendant(
        of: find.byType(RichContentEditorOverlayLayout),
        matching: find.byType(Stack),
      ),
    );
    expect(stack.children.first.key, const Key('rich_content_editor_layer'));
    expect(stack.children.last.key, const Key('rich_content_toolbar_layer'));
    expect(
      tester.getSize(find.byKey(const Key('rich_content_editor_layer'))).height,
      600,
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: RichContentEditorOverlayLayout(
          editorBottom: 520,
          toolbarRect: Rect.fromLTWH(10, 520, 380, 44),
          editor: ColoredBox(color: Colors.white),
          toolbar: ColoredBox(color: Colors.blue),
        ),
      ),
    );
    expect(
      tester.getSize(find.byKey(const Key('rich_content_editor_layer'))).height,
      520,
    );
    expect(
      tester.getTopLeft(find.byKey(const Key('rich_content_toolbar_layer'))).dy,
      520,
    );
  });

  testWidgets('编辑器打开后默认聚焦正文', (tester) async {
    await tester.pumpWidget(
      _testApp(const RichContentDraft(), onSend: (_) async => false),
    );
    await tester.pump();

    final input = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    expect(input.focusNode!.hasFocus, isTrue);
    expect(find.byType(RichContentInputToolbar), findsOneWidget);
  });

  testWidgets('点击正文留白可在键盘隐藏或输入连接关闭后恢复光标与格式', (tester) async {
    final key = GlobalKey<RichContentEditorSheetState>();
    await tester.pumpWidget(_testApp(const RichContentDraft(),
        editorKey: key, onSend: (_) async => false));
    await tester.pumpAndSettle();
    final field = tester.widget<ExtendedTextField>(_richBodyFields());
    field.controller!.value = const TextEditingValue(
        text: '前后', selection: TextSelection.collapsed(offset: 1));
    key.currentState!.toggleFormat('**');
    await tester.pumpAndSettle();
    final value = field.controller!.value;
    final blank = _bodyBlankPoint(tester);

    // 保留输入连接时，单纯重复请求焦点无法再次显示系统键盘。
    tester.testTextInput.hide();
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.tapAt(blank);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(field.controller!.value, value);
    expect(key.currentState!.activeFormats, contains('**'));

    // 部分输入法收起时会断开连接，再次点击需要重新建立输入客户端。
    tester.testTextInput.hide();
    tester.testTextInput.closeConnection();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    tester.testTextInput.log.clear();
    await tester.tapAt(blank);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.log.map((call) => call.method),
        containsAllInOrder(['TextInput.setClient', 'TextInput.show']));
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(field.controller!.value, value);
    expect(key.currentState!.activeFormats, contains('**'));
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('从标题和表情面板点击正文留白均回到原正文位置', (tester) async {
    _configureEditorEmojis();
    final key = GlobalKey<RichContentEditorSheetState>();
    await tester.pumpWidget(_testApp(const RichContentDraft(),
        editorKey: key, onSend: (_) async => false));
    await tester.pumpAndSettle();
    final action = find.bySemanticsIdentifier('tim.rich.body_keyboard');
    expect(action, findsOneWidget);
    expect(
        tester
            .getSemantics(action)
            .getSemanticsData()
            .hasAction(ui.SemanticsAction.tap),
        isTrue);
    final field = tester.widget<ExtendedTextField>(_richBodyFields());
    const value = TextEditingValue(
        text: '前后', selection: TextSelection.collapsed(offset: 1));
    field.controller!.value = value;
    await tester.tap(find.byKey(const Key('rich_content_title')));
    await tester.pumpAndSettle();
    expect(key.currentState!.isTitleFocused, isTrue);
    tester.testTextInput.hide();
    await tester.tapAt(_bodyBlankPoint(tester));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
    expect(field.controller!.value, value);

    await tester.tap(find.byTooltip('表情'));
    await tester.pumpAndSettle();
    expect(key.currentState!.showEmojiPanel, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tapAt(_bodyBlankPoint(tester));
    await tester.pumpAndSettle();
    expect(key.currentState!.showEmojiPanel, isFalse);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(field.controller!.value, value);
  });

  testWidgets('长正文从侧边留白拖动只滚动列表，轻点才请求键盘', (tester) async {
    final text = List.filled(60, '长正文').join('\n');
    await tester.pumpWidget(_testApp(
        RichContentDraft(blocks: [RichContentDraftTextBlock(1, text)]),
        onSend: (_) async => false));
    await tester.pumpAndSettle();
    final body = find.byKey(const Key('rich_content_body'));
    final scrollable = tester.state<ScrollableState>(
        find.descendant(of: body, matching: find.byType(Scrollable)).first);
    final margin = tester.getRect(body).centerLeft + const Offset(8, 0);
    final before = scrollable.position.pixels;
    tester.testTextInput.hide();
    await tester.dragFrom(margin, Offset(0, before > 100 ? 100 : -100));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, isNot(before));
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.tapAt(margin);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('外部工具条模式不在编辑器内重复构建工具条', (tester) async {
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(),
        onSend: (_) async => false,
        showToolbar: false,
      ),
    );
    await tester.pump();

    expect(find.byType(RichContentInputToolbar), findsNothing);
    final input = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    expect(input.focusNode!.hasFocus, isTrue);
  });

  testWidgets('外部工具条模式下编辑器输入区域不显示边框', (tester) async {
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(),
        onSend: (_) async => false,
        showToolbar: false,
      ),
    );

    expect(find.byType(Divider), findsNothing);
    final title = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_title')),
    );
    final body = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    expect(title.decoration?.focusedBorder, InputBorder.none);
    expect(body.decoration?.focusedBorder, InputBorder.none);
    expect(
      tester
          .widget<ListView>(find.byKey(const Key('rich_content_body')))
          .padding,
      const EdgeInsets.fromLTRB(16, 12, 16, 20),
    );
  });

  testWidgets('外部工具条模式沿用切换前的 Markdown 状态', (tester) async {
    final editorKey = GlobalKey<RichContentEditorSheetState>();
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(),
        onSend: (_) async => false,
        showToolbar: false,
        editorKey: editorKey,
        initialShowFormatting: true,
        initialActiveFormats: const {'**', '*'},
      ),
    );

    expect(editorKey.currentState!.showFormatting, isTrue);
    expect(editorKey.currentState!.activeFormats, {'**', '*'});
  });

  testWidgets('外部工具条模式下面板上升且遮罩同步渐入', (tester) async {
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(),
        onSend: (_) async => false,
        showToolbar: false,
      ),
    );

    FractionalTranslation transition() => tester.widget<FractionalTranslation>(
          find.descendant(
            of: find.byKey(const Key('rich_content_editor_entrance')),
            matching: find.byType(FractionalTranslation),
          ),
        );
    Opacity backdrop() => tester.widget<Opacity>(
          find.byKey(const Key('rich_content_editor_backdrop_opacity')),
        );
    final panelPosition = tester.widget<Positioned>(
      find.byKey(const Key('rich_content_editor_panel_position')),
    );
    final backdropPosition = tester.widget<Positioned>(
      find.byKey(const Key('rich_content_editor_backdrop')),
    );

    expect(panelPosition.top, 57);
    expect(panelPosition.bottom, 0);
    expect(backdropPosition.top, 0);
    expect(backdropPosition.bottom, 0);
    expect(transition().translation.dy, 1);
    expect(backdrop().opacity, 0);
    await tester.pump(const Duration(milliseconds: 90));
    expect(transition().translation.dy, inExclusiveRange(0, 1));
    expect(backdrop().opacity, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(transition().translation.dy, 0);
    expect(backdrop().opacity, 1);
    // 只点击面板上方的遮罩，不能作为正文留白请求键盘。
    tester.testTextInput.hide();
    final mask = find.byKey(const Key('rich_content_editor_backdrop'));
    await tester.tapAt(tester.getTopLeft(mask) + const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('编辑器展示空态并可切换格式栏', (tester) async {
    await tester.pumpWidget(
      _testApp(const RichContentDraft(), onSend: (_) async => false),
    );

    expect(find.text('无标题'), findsOneWidget);
    expect(find.text('发送给 杨洋阳 (一只羊)'), findsOneWidget);
    await tester.tap(find.byTooltip('文字格式'));
    await tester.pump();
    expect(find.byTooltip('粗体'), findsOneWidget);
    final toolbarTransitions = find.descendant(
      of: find.byKey(const Key('rich_content_toolbar_switcher')),
      matching: find.byType(SlideTransition),
    );
    expect(toolbarTransitions, findsNWidgets(2));
    await tester.pumpAndSettle();
    expect(toolbarTransitions, findsOneWidget);

    await tester.tap(find.byTooltip('关闭文字格式'));
    await tester.pump();
    expect(toolbarTransitions, findsNWidgets(2));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('文字格式'));
    await tester.pumpAndSettle();

    await _enterExtendedText(
      tester,
      find.byKey(const Key('rich_content_text_1')),
      '正文',
    );
    await tester.pump();
    final sendButton = tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip('发送富文本消息'),
        matching: find.byType(IconButton),
      ),
    );
    expect(sendButton.onPressed, isNotNull);
  });

  testWidgets('图文气泡仅在宿主能接管本地附件时允许提交，等待上传的附件不丢失', (tester) async {
    const attachment = RichContentLocalAttachment(
      type: RichContentAttachmentType.file,
      localPath: '/tmp/test.pdf',
      fileName: 'test.pdf',
      fileSize: 12,
      mimeType: 'application/pdf',
    );
    const draft = RichContentDraft(
      blocks: [
        RichContentDraftTextBlock(1, '正文'),
        RichContentDraftAttachmentBlock(2, attachment: attachment),
      ],
    );
    final sent = <RichContentDraft>[];
    final sendButton = find.ancestor(
      of: find.byTooltip('发送富文本消息'),
      matching: find.byType(IconButton),
    );
    // 无上传能力的独立编辑器不能放行。本地文件已准备好且宿主可接管时直接交付草稿。
    for (final canUpload in [false, true]) {
      await tester.pumpWidget(_testApp(draft, canUploadAttachments: canUpload,
          onSend: (current) async {
        sent.add(current);
        return false;
      }));
      await tester.pumpAndSettle();
      expect(find.text('等待上传'), findsOneWidget);
      expect(tester.widget<IconButton>(sendButton).onPressed,
          canUpload ? isNotNull : isNull);
    }
    await tester.tap(sendButton);
    await tester.pump();
    expect(
        sent.single.blocks
            .whereType<RichContentDraftAttachmentBlock>()
            .single
            .attachment,
        same(attachment));
  });

  testWidgets('图片单行排版且尺寸不随编辑器高度变化', (tester) async {
    tester.view.physicalSize = const Size(390, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late Directory directory;
    late File image;
    late int imageLength;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('rich_image_test_');
      image = File('${directory.path}/selected.png');
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      imageLength = bytes.length;
      await image.writeAsBytes(bytes);
    });
    addTearDown(() => directory.deleteSync(recursive: true));
    final editorKey = GlobalKey<RichContentEditorSheetState>();
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(
          blocks: [RichContentDraftTextBlock(1, '前后')],
        ),
        onSend: (_) async => false,
        editorKey: editorKey,
      ),
    );
    // 排版断言需要等待真实滚动结束，先解码本地图片，避免同时等待持续转动的加载环。
    await tester.runAsync(() => precacheImage(
          ResizeImage(
            FileImage(image),
            width: 96,
            height: 240,
            policy: ResizeImagePolicy.fit,
          ),
          tester.element(find.byType(RichContentEditorSheet)),
        ));
    final firstInput = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    firstInput.controller!.selection = const TextSelection.collapsed(offset: 1);
    final media = AlbumMedia(
      id: 7,
      mediaType: AlbumMediaType.image,
      mediaPath: image.path,
      fileExtension: 'png',
      fileSize: imageLength,
    );

    expect(
      await editorKey.currentState!.insertProcessedMedia(
        media,
        readSize: (_) async => const ImageSize(100, 250),
      ),
      isTrue,
    );
    await tester.pump();
    final imageFinder = find.byKey(const Key('rich_content_inline_image_2'));
    expect(imageFinder, findsOneWidget);
    expect(_richBodyFields(), findsOneWidget);
    final bodyWidth =
        tester.getSize(find.byKey(const Key('rich_content_body'))).width;
    expect(tester.getSize(imageFinder).width, lessThanOrEqualTo(bodyWidth / 2));
    final initialImageSize = tester.getSize(imageFinder);
    expect(initialImageSize, const Size(64, 160));
    final clip = tester.widget<ClipRRect>(find
        .descendant(of: imageFinder, matching: find.byType(ClipRRect))
        .first);
    expect(clip.borderRadius, BorderRadius.circular(4));
    expect(tester.widget<Image>(imageFinder).fit, BoxFit.contain);
    tester.view.physicalSize = const Size(390, 800);
    await tester.pump();
    expect(tester.getSize(imageFinder), initialImageSize);

    final field = find.byKey(const Key('rich_content_text_1'));
    final input = tester.widget<ExtendedTextField>(field);
    const token = '\uFFF92\uFFFA';
    expect(input.controller!.text, '前\n$token\n后');
    final rendered = input.specialTextSpanBuilder!.build(
      input.controller!.text,
      textStyle: input.style,
    );
    expect(
      _flattenInlineSpans(rendered).whereType<WidgetSpan>().single.alignment,
      PlaceholderAlignment.bottom,
    );
    await tester.pumpAndSettle();
    var imageRect = tester.getRect(imageFinder);
    final bodyRect = tester.getRect(find.byKey(const Key('rich_content_body')));
    final bodyScrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const Key('rich_content_body')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(bodyScrollable.position.pixels, 0);
    final fieldRect = tester.getRect(field);
    expect(imageRect.top, greaterThanOrEqualTo(fieldRect.top));
    // 与旧草稿一样在图片右侧继续输入，文字对齐可见底边，图片保持原位。
    final standaloneRect = imageRect;
    input.controller!.value = const TextEditingValue(
      text: '前\n$token后',
      selection: TextSelection.collapsed(offset: 5),
    );
    await tester.pump();
    imageRect = tester.getRect(imageFinder);
    expect(imageRect, standaloneRect);
    _expectTextAtImageBottom(tester, field);
    await tester.tapAt(Offset(imageRect.right + 4, imageRect.center.dy));
    await tester.pump();
    expect(input.focusNode!.hasFocus, isTrue);
    expect(input.controller!.selection.extentOffset, greaterThan(token.length));
    final insertionOffset = input.controller!.selection.extentOffset;
    input.controller!.selection = const TextSelection.collapsed(offset: 5);
    await tester.pump();
    expect(
      tester.widget<ExtendedTextField>(field).cursorHeight,
      closeTo(imageRect.height, 0.01),
    );
    final renderEditable = tester
        .state<ExtendedEditableTextState>(find.descendant(
          of: field,
          matching: find.byType(ExtendedEditableText),
        ))
        .renderEditable as ExtendedRenderEditable;
    Rect globalCaretRect() {
      final localRect = renderEditable.getLocalRectForCaret(
        renderEditable.getActualSelection()!.extent,
      );
      return localRect.shift(renderEditable.localToGlobal(Offset.zero));
    }

    expect(
      globalCaretRect().center.dy,
      closeTo(imageRect.center.dy, 1),
    );
    input.controller!.selection = const TextSelection.collapsed(offset: 6);
    await tester.pump();
    expect(globalCaretRect().center.dy, closeTo(imageRect.center.dy, 1));
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '前\n$token后\n',
        selection: TextSelection.collapsed(offset: 7),
      ),
    );
    await tester.pump();
    expect(tester.widget<ExtendedTextField>(field).cursorHeight, isNull);
    expect(renderEditable.getActualSelection()!.extentOffset, 5);
    expect(globalCaretRect().top, greaterThanOrEqualTo(imageRect.bottom));
    expect(
      globalCaretRect().top - imageRect.bottom,
      lessThan(renderEditable.preferredLineHeight),
    );
    expect(
      globalCaretRect().height,
      closeTo(renderEditable.preferredLineHeight, 0.01),
    );
    final wrappedText = '前\n$token${List.filled(80, '换').join()}';
    input.controller!.value = TextEditingValue(
      text: wrappedText,
      selection: TextSelection.collapsed(offset: wrappedText.length),
    );
    await tester.pump();
    _expectTextAtImageBottom(tester, field);
    expect(
        globalCaretRect().top, greaterThan(tester.getRect(imageFinder).bottom));
    expect(globalCaretRect().height,
        closeTo(renderEditable.preferredLineHeight, 0.01));
    input.controller!.value = const TextEditingValue(
      text: '前\n$token后\n尾',
      selection: TextSelection.collapsed(offset: 7),
    );
    await tester.pump();
    expect(tester.widget<ExtendedTextField>(field).cursorHeight, isNull);
    expect(
      globalCaretRect().height,
      closeTo(renderEditable.preferredLineHeight, 0.01),
    );
    input.controller!.value = const TextEditingValue(
      text: '前\n$token后',
      selection: TextSelection.collapsed(offset: 5),
    );
    await tester.pump();
    expect(globalCaretRect().center.dy, closeTo(imageRect.center.dy, 1));
    input.controller!.selection = TextSelection.collapsed(
      offset: insertionOffset,
    );
    await tester.pump();
    final current = input.controller!.value;
    tester.testTextInput.updateEditingValue(
      current.copyWith(
        text: current.text.replaceRange(insertionOffset, insertionOffset, '新增'),
        selection: TextSelection.collapsed(offset: insertionOffset + 2),
        composing: TextRange.empty,
      ),
    );
    await tester.pump();
    expect(input.controller!.text, '前\n$token新增后');
    _expectTextAtImageBottom(tester, field);

    // 放大系统字体后再将文字移到图片左侧，图文顺序不应影响对齐。
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    _expectTextAtImageBottom(tester, field);
    input.controller!.value = const TextEditingValue(
      text: '前\n文字$token',
      selection: TextSelection.collapsed(offset: 4),
    );
    await tester.pump();
    _expectTextAtImageBottom(tester, field);
    tester.platformDispatcher.clearTextScaleFactorTestValue();

    final longText = List.filled(30, '滚动正文').join('\n');
    input.controller!.value = TextEditingValue(
      text: '$longText\n$token\n$longText',
      selection: const TextSelection.collapsed(offset: 0),
    );
    await tester.pump();
    expect(bodyScrollable.position.maxScrollExtent, greaterThan(0));
    await tester.dragFrom(bodyRect.center, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(bodyScrollable.position.pixels, greaterThan(0));

    input.controller!.value = const TextEditingValue(
      text: '前\n$token后',
      selection: TextSelection.collapsed(offset: 5),
    );
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '前\n\uFFF92后',
        selection: TextSelection.collapsed(offset: 4),
      ),
    );
    await tester.pump();
    expect(imageFinder, findsNothing);
    expect(_richBodyFields(), findsOneWidget);
    expect(input.controller!.text, '前\n后');

    expect(await editorKey.currentState!.insertProcessedMedia(media), isFalse);
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos}));

  testWidgets('持久化图片草稿通过本地路径恢复渲染', (tester) async {
    late Directory directory;
    late File image;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('draft_image_test_');
      image = File('${directory.path}/draft.png');
      await image.writeAsBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
      );
    });
    addTearDown(() => directory.deleteSync(recursive: true));
    final stored = RichContentDraft(
      blocks: [
        const RichContentDraftTextBlock(1, '正文\n'),
        RichContentDraftAttachmentBlock(
          2,
          attachment: RichContentLocalAttachment(
            type: RichContentAttachmentType.image,
            localPath: image.path,
            fileName: 'draft.png',
            fileSize: image.lengthSync(),
            mimeType: 'image/png',
            width: 100,
            height: 100,
          ),
        ),
      ],
    ).toPersistedString();

    await tester.pumpWidget(
      _testApp(
        RichContentDraft.tryParsePersisted(stored)!,
        onSend: (_) async => false,
      ),
    );
    await tester.pump();

    expect(
        find.byKey(const Key('rich_content_inline_image_2')), findsOneWidget);
    final input = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    expect(input.controller!.text, '正文\n\uFFF92\uFFFA');
  });

  testWidgets('格式按钮立即修改反向选区并保留选区供叠加和取消', (tester) async {
    await tester.pumpWidget(
      _testApp(const RichContentDraft(), onSend: (_) async => false),
    );

    await tester.tap(find.byTooltip('文字格式'));
    await tester.pumpAndSettle();
    await _enterExtendedText(
      tester,
      find.byKey(const Key('rich_content_text_1')),
      '前已有文字后',
    );
    final input = tester.widget<ExtendedTextField>(
      find.byKey(const Key('rich_content_text_1')),
    );
    input.controller!.selection = const TextSelection(
      baseOffset: 5,
      extentOffset: 1,
    );
    await tester.tap(find.byTooltip('粗体'), kind: ui.PointerDeviceKind.mouse);
    expect(input.controller!.text, '前**已有文字**后');
    await tester.tap(find.byTooltip('斜体'));
    await tester.pump();

    final boldButton = tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip('粗体'),
        matching: find.byType(IconButton),
      ),
    );
    final italicButton = tester.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip('斜体'),
        matching: find.byType(IconButton),
      ),
    );
    expect(boldButton.isSelected, isTrue);
    expect(italicButton.isSelected, isTrue);
    expect(input.controller!.text, '前***已有文字***后');
    expect(
      input.controller!.selection,
      const TextSelection(baseOffset: 8, extentOffset: 4),
    );
    await tester.tap(find.byTooltip('粗体'));
    await tester.pump();
    expect(input.controller!.text, '前*已有文字*后');
    expect(
        input.controller!.selection.textInside(input.controller!.text), '已有文字');
  });

  test('单选表情保持原样，反向混选取消和叠加格式只修改两侧文字', () {
    _configureEditorEmojis();
    const code = '[ZDEmoji_Like]';
    const source = '**前$code后**';
    final emoji = TextEditingValue(
      text: source,
      selection: TextSelection(
          baseOffset: source.indexOf(code), extentOffset: source.indexOf('后')),
    );
    expect(richContentSelectionFormats(emoji), isEmpty);
    expect(toggleSelectedMarkdownFormat(emoji, '~~').value, emoji);

    // 旧草稿可能用同一对标记包住文字和表情，取消粗体不能只给表情留下标记。
    final mixed = emoji.copyWith(
      selection: TextSelection(baseOffset: source.length - 2, extentOffset: 2),
    );
    final plain = toggleSelectedMarkdownFormat(mixed, '**').value;
    expect(plain.text, '前$code后');
    expect(plain.selection,
        TextSelection(baseOffset: plain.text.length, extentOffset: 0));

    // 沿用反向选区连续叠加格式，表情不参与工具栏的共同样式判断。
    final bold = toggleSelectedMarkdownFormat(plain, '**').value;
    final result = toggleSelectedMarkdownFormat(bold, '~~').value;
    expect(result.text, '**~~前~~**$code**~~后~~**');
    expect(richContentSelectionFormats(result), {'**', '~~'});
    expect(result.selection,
        TextSelection(baseOffset: result.text.length - 4, extentOffset: 4));
  });

  test('局部取消与多行添加保留选区外格式、链接地址和附件令牌', () {
    const source = '**前选后**\n[链接](https://example.test)\n\uFFF92\uFFFA\n正文';
    final partial = toggleSelectedMarkdownFormat(
      const TextEditingValue(
        text: source,
        selection: TextSelection(baseOffset: 3, extentOffset: 4),
      ),
      '**',
    ).value;
    expect(
        partial.text, '**前**选**后**${source.substring(source.indexOf('\n'))}');
    expect(partial.selection.textInside(partial.text), '选');
    final mixed = toggleSelectedMarkdownFormat(
      partial.copyWith(
          selection: TextSelection(
        baseOffset: partial.text.indexOf('链'),
        extentOffset: partial.text.length,
      )),
      '~',
    ).value;
    expect(mixed.text,
        '**前**选**后**\n[~链接~](https://example.test)\n\uFFF92\uFFFA\n~正文~');
    expect(richContentSelectionFormats(mixed), {'~'});
  });

  test('局部叠加不会把相邻样式合并或移动提及中的文字', () {
    const source = '**甲乙***丙*@同事 丁';
    final mentionStart = source.indexOf('@');
    final result = toggleSelectedMarkdownFormat(
      const TextEditingValue(
        text: source,
        selection: TextSelection(baseOffset: 2, extentOffset: 3),
      ),
      '*',
      mentionEnds: {mentionStart: mentionStart + '@同事 '.length},
    );
    final text = result.value.text;
    expect(richContentMarkdownToPlainText(text), '甲乙丙@同事 丁');
    expect(
        richContentMarkdownFormatsAt(text, text.indexOf('甲') + 1), {'**', '*'});
    expect(richContentMarkdownFormatsAt(text, text.indexOf('乙') + 1), {'**'});
    expect(richContentMarkdownFormatsAt(text, text.indexOf('丙') + 1), {'*'});
    expect(result.mentionOffsets[mentionStart], text.indexOf('@'));
  });

  test('格式选中态换行时结束当前段并在下一次输入恢复格式', () {
    final formatter = activeMarkdownFormatInputFormatter(
      () => <String>{'**', '*'},
    );
    const formatted = TextEditingValue(
      text: '***正文***',
      selection: TextSelection.collapsed(offset: 5),
    );
    final newline = formatter.formatEditUpdate(
      formatted,
      const TextEditingValue(
        text: '***正文\n***',
        selection: TextSelection.collapsed(offset: 6),
      ),
    );
    expect(newline.text, '***正文***\n');
    expect(newline.selection, const TextSelection.collapsed(offset: 9));

    final continued = formatter.formatEditUpdate(
      newline,
      const TextEditingValue(
        text: '***正文***\n下一行',
        selection: TextSelection.collapsed(offset: 12),
      ),
    );
    expect(continued.text, '***正文***\n***下一行***');
  });

  testWidgets('Markdown 在输入框中渲染样式并保留原文', (tester) async {
    late TextSpan rendered;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: Builder(
          builder: (context) {
            rendered = ChatSpecialTextSpanBuilder(
              onTapUrl: (_) {},
              colorScheme: SemanticColorScheme.of(context),
            ).build(
              '**粗体** ~~删除~~ *斜体* ~下划线~ [链接](https://example.com) ```code```',
              textStyle: const TextStyle(
                fontSize: 16,
                fontFamily: AppThemeFactory.fontFamily,
              ),
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(
      rendered.toPlainText(),
      '**粗体** ~~删除~~ *斜体* ~下划线~ [链接](https://example.com) ```code```',
    );
    final spans = _flattenTextSpans(rendered).toList();
    expect(
      spans.singleWhere((span) => span.text == '粗体').style?.fontWeight,
      FontWeight.bold,
    );
    expect(
      spans.singleWhere((span) => span.text == '删除').style?.decoration,
      TextDecoration.lineThrough,
    );
    expect(
      spans.singleWhere((span) => span.text == '斜体').style?.fontStyle,
      FontStyle.italic,
    );
    expect(
      spans.singleWhere((span) => span.text == '下划线').style?.decoration,
      TextDecoration.underline,
    );
    expect(
      spans.singleWhere((span) => span.text == 'code').style?.fontFamily,
      AppThemeFactory.fontFamily,
    );
  });

  testWidgets('普通文字沿用 ExtendedTextField 原始 span 结构', (tester) async {
    late TextSpan rendered;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: Builder(
          builder: (context) {
            rendered = ChatSpecialTextSpanBuilder(
              onTapUrl: (_) {},
              colorScheme: SemanticColorScheme.of(context),
              mapMarkdownMarkers: true,
            ).build('普通文字');
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(rendered.toPlainText(), '普通文字');
    expect(
        _flattenTextSpans(rendered).map((span) => span.text), contains('普通文字'));
  });

  testWidgets('Markdown 在输入框中叠加渲染多选格式', (tester) async {
    late TextSpan rendered;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: Builder(
          builder: (context) {
            rendered = ChatSpecialTextSpanBuilder(
              onTapUrl: (_) {},
              colorScheme: SemanticColorScheme.of(context),
            ).build(
              '**~~*~组合格式~*~~**',
              textStyle: const TextStyle(fontSize: 16),
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(rendered.toPlainText(), '**~~*~组合格式~*~~**');
    final style = _flattenTextSpans(
      rendered,
    ).singleWhere((span) => span.text == '组合格式').style!;
    expect(style.fontWeight, FontWeight.bold);
    expect(style.fontStyle, FontStyle.italic);
    expect(style.decoration!.contains(TextDecoration.lineThrough), isTrue);
    expect(style.decoration!.contains(TextDecoration.underline), isTrue);
  });

  testWidgets('Markdown 多层标签按任意顺序嵌套均能识别', (tester) async {
    late ChatSpecialTextSpanBuilder spanBuilder;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: Builder(
          builder: (context) {
            spanBuilder = ChatSpecialTextSpanBuilder(
              onTapUrl: (_) {},
              colorScheme: SemanticColorScheme.of(context),
              mapMarkdownMarkers: true,
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    for (final markers in _permutations(['**', '~~', '*', '~'])) {
      final source = '${markers.join()}任意顺序${markers.reversed.join()}';
      final rendered = spanBuilder.build(source);
      expect(rendered.toPlainText(), '任意顺序', reason: source);
      final style = _flattenTextSpans(
        rendered,
      ).singleWhere((span) => span.text == '任意顺序').style!;
      expect(style.fontWeight, FontWeight.bold, reason: source);
      expect(style.fontStyle, FontStyle.italic, reason: source);
      expect(
        style.decoration!.contains(TextDecoration.lineThrough),
        isTrue,
        reason: source,
      );
      expect(
        style.decoration!.contains(TextDecoration.underline),
        isTrue,
        reason: source,
      );
    }
  });

  testWidgets('连续退格跨格式段时直接删除可见正文', (tester) async {
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(
          blocks: [RichContentDraftTextBlock(1, '**甲****乙**')],
        ),
        onSend: (_) async => false,
      ),
    );
    final field = find.byKey(const Key('rich_content_text_1'));
    await tester.tap(field);
    await tester.pump();
    final controller = tester.widget<ExtendedTextField>(field).controller!;
    controller.selection = const TextSelection.collapsed(offset: 10);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '**甲****乙*',
        selection: TextSelection.collapsed(offset: 9),
      ),
    );
    await tester.pump();
    expect(controller.text, '**甲**');

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '**甲*',
        selection: TextSelection.collapsed(offset: 4),
      ),
    );
    await tester.pump();
    expect(controller.text, isEmpty);
  });

  testWidgets('四段混合内容从末尾删除时不显示 Markdown 标签', (tester) async {
    const source = '普通文字 **粗体文字** **~~粗体+删除线文字~~** 普通文字';
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(blocks: [RichContentDraftTextBlock(1, source)]),
        onSend: (_) async => false,
      ),
    );
    final field = find.byKey(const Key('rich_content_text_1'));
    await tester.tap(field);
    await tester.pump();
    final controller = tester.widget<ExtendedTextField>(field).controller!;
    controller.selection = const TextSelection.collapsed(offset: source.length);

    for (var remaining = ' 普通文字'.length; remaining > 0; remaining--) {
      final current = controller.value;
      tester.testTextInput.updateEditingValue(
        current.copyWith(
          text: current.text.substring(0, current.text.length - 1),
          selection: TextSelection.collapsed(offset: current.text.length - 1),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();
    }
    expect(controller.text, '普通文字 **粗体文字** **~~粗体+删除线文字~~**');

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '普通文字 **粗体文字** **~~粗体+删除线文',
        selection: TextSelection.collapsed(offset: 25),
      ),
    );
    await tester.pump();
    expect(controller.text, '普通文字 **粗体文字** **~~粗体+删除线文~~**');
  });

  testWidgets('普通输入框使用原文映射隐藏叠加格式标签', (tester) async {
    const source = '普通文字 **粗体文字** **~~粗体+删除线文字~~** 普通文字';
    final controller = TextEditingController(text: source);
    addTearDown(controller.dispose);
    final formatter = activeMarkdownFormatInputFormatter(() => <String>{});
    late TextSpan mappedText;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.create(
          const AppNormalColorScheme(),
          Brightness.light,
        ),
        home: Builder(
          builder: (context) {
            final spanBuilder = ChatSpecialTextSpanBuilder(
              onTapUrl: (_) {},
              colorScheme: SemanticColorScheme.of(context),
              mapMarkdownMarkers: true,
            );
            mappedText = spanBuilder.build(source);
            return Scaffold(
              body: ExtendedTextField(
                key: const Key('mapped_markdown_input'),
                controller: controller,
                inputFormatters: [formatter],
                specialTextSpanBuilder: spanBuilder,
              ),
            );
          },
        ),
      ),
    );
    final field = find.byKey(const Key('mapped_markdown_input'));
    await tester.tap(field);
    await tester.pump();
    controller.selection = const TextSelection.collapsed(offset: source.length);

    for (var remaining = ' 普通文字'.length; remaining > 0; remaining--) {
      final current = controller.value;
      tester.testTextInput.updateEditingValue(
        current.copyWith(
          text: current.text.substring(0, current.text.length - 1),
          selection: TextSelection.collapsed(offset: current.text.length - 1),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();
    }
    final current = controller.value;
    tester.testTextInput.updateEditingValue(
      current.copyWith(
        text: current.text.substring(0, current.text.length - 1),
        selection: TextSelection.collapsed(offset: current.text.length - 1),
        composing: TextRange.empty,
      ),
    );
    await tester.pump();

    expect(controller.text, '普通文字 **粗体文字** **~~粗体+删除线文~~**');
    expect(mappedText.toPlainText(), '普通文字 粗体文字 粗体+删除线文字 普通文字');
  });

  testWidgets('展开编辑器使用原文映射保持多层格式光标稳定', (tester) async {
    const source = '~**~~*四层格式*~~**~';
    await tester.pumpWidget(
      _testApp(
        const RichContentDraft(
          blocks: [RichContentDraftTextBlock(1, source)],
        ),
        onSend: (_) async => false,
      ),
    );

    final field = find.byKey(const Key('rich_content_text_1'));
    final input = tester.widget<ExtendedTextField>(field);
    final rendered = input.specialTextSpanBuilder!.build(source);
    expect(rendered.toPlainText(), '四层格式');

    await tester.tap(field);
    await tester.pump();
    input.controller!.selection = const TextSelection.collapsed(offset: 9);
    await tester.pump();
    expect(input.controller!.selection.extentOffset, 9);
  });
}

Iterable<List<String>> _permutations(List<String> values) sync* {
  if (values.isEmpty) {
    yield const [];
    return;
  }
  for (var index = 0; index < values.length; index++) {
    final remaining = [...values]..removeAt(index);
    for (final suffix in _permutations(remaining)) {
      yield [values[index], ...suffix];
    }
  }
}

Future<void> _enterExtendedText(
  WidgetTester tester,
  Finder field,
  String text,
) async {
  await tester.tap(field);
  await tester.pump();
  tester.testTextInput.enterText(text);
  await tester.pump();
}

Iterable<TextSpan> _flattenTextSpans(InlineSpan span) sync* {
  if (span is! TextSpan) return;
  yield span;
  for (final child in span.children ?? const <InlineSpan>[]) {
    yield* _flattenTextSpans(child);
  }
}

/// 图片渲染后只占一位，两种图文顺序的第 4 位均为与图片相邻的文字。
void _expectTextAtImageBottom(WidgetTester tester, Finder field) {
  final editable = tester
      .state<ExtendedEditableTextState>(
        find.descendant(of: field, matching: find.byType(ExtendedEditableText)),
      )
      .renderEditable;
  final box = editable
      .getBoxesForSelection(const TextSelection(baseOffset: 3, extentOffset: 4))
      .single;
  final bottom = editable.localToGlobal(Offset(box.left, box.bottom)).dy;
  final image = tester.getRect(find.descendant(
    of: field,
    matching: find.byKey(const Key('rich_content_inline_image_2')),
  ));
  // 文字选框已包含滚动偏移，行内图片只在绘制阶段应用该偏移。
  final paintedBottom = image.bottom - editable.offset.pixels;
  expect(bottom - paintedBottom, closeTo(0, 1));
}

Iterable<InlineSpan> _flattenInlineSpans(InlineSpan span) sync* {
  yield span;
  if (span is! TextSpan) return;
  for (final child in span.children ?? const <InlineSpan>[]) {
    yield* _flattenInlineSpans(child);
  }
}

/// 打开离线测试会话的普通输入框，剪贴板回归无需登录或发送消息。
Future<void> _openInlineClipboardInput(
    WidgetTester tester, String conversation, String text) async {
  await tester.pumpWidget(MaterialApp(
    theme:
        AppThemeFactory.create(const AppNormalColorScheme(), Brightness.light),
    home: Scaffold(
      body: Column(children: [
        const Spacer(),
        MessageInput(
          conversationID: conversation,
          conversationDisplayName: '目标会话',
          sdkAvailable: false,
          connectionUnavailable: true,
          offlineAccountId: 'fixture',
          onOfflineFailure: (_) {},
          onOfflineFailureHandedOff: (_) {},
        ),
      ]),
    ),
  ));
  await tester.tap(find.text('发送给 目标会话'));
  await tester.pump();
  tester.testTextInput.enterText(text);
  await tester.pumpAndSettle();
}

/// 用实际选区工具栏的语义标识点击动作，覆盖菜单到剪贴板的完整调用链。
Future<void> _tapClipboardMenu(WidgetTester tester,
    ExtendedEditableTextState editor, String action) async {
  await tester.pump();
  expect(editor.showToolbar(), isTrue);
  await tester.pumpAndSettle();
  await tester.tap(find.bySemanticsIdentifier('tim.input.clipboard.$action'));
  await tester.pumpAndSettle();
}

Widget _testApp(
  RichContentDraft draft, {
  required Future<bool> Function(RichContentDraft) onSend,
  bool showToolbar = true,
  GlobalKey<RichContentEditorSheetState>? editorKey,
  bool initialShowFormatting = false,
  ValueChanged<RichContentEditorResult>? onClose,
  Set<String> initialActiveFormats = const {},
  bool canUploadAttachments = false,
  ValueChanged<RichContentDraft>? onDraftChanged,
  ImageProvider? videoPlayIcon,
}) {
  return MaterialApp(
    theme: AppThemeFactory.create(
      const AppNormalColorScheme(),
      Brightness.light,
    ),
    home: Scaffold(
      // 独立编辑器自行处理系统遮挡，宿主不能重复缩减一次高度。
      resizeToAvoidBottomInset: false,
      body: RichContentEditorSheet(
        key: editorKey,
        conversationName: '杨洋阳 (一只羊)',
        initialDraft: draft,
        onSend: onSend,
        onClose: onClose,
        showToolbar: showToolbar,
        initialShowFormatting: initialShowFormatting,
        initialActiveFormats: initialActiveFormats,
        canUploadAttachments: canUploadAttachments,
        onDraftChanged: onDraftChanged,
        videoPlayIcon: videoPlayIcon,
      ),
    ),
  );
}

/// 为视频封面预览提供可解码的本地像素，避免测试请求真实相册或网络。
Future<String> _createVideoThumbnail(WidgetTester tester) async {
  late Directory directory;
  await tester.runAsync(() async {
    directory = await Directory.systemTemp.createTemp('rich_video_cover_');
    await File('${directory.path}/cover.png').writeAsBytes(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGOQcHnxHwAEAAJEfJjuTwAAAABJRU5ErkJggg=='));
  });
  addTearDown(() => directory.deleteSync(recursive: true));
  return '${directory.path}/cover.png';
}

/// 点击和输入测试借用依赖包内已有PNG作为目录夹具，不复制或替换业务资源。
void _configureEditorEmojis() {
  EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
    EmojiPickerModelItem(
        name: '[ZDEmoji_Like]',
        label: '点赞',
        path: 'call_assets/handsfree_on.png'),
  ]);
}

/// 取最后一个输入框下方的正文留白，避免误点到输入框自带的空行。
Offset _bodyBlankPoint(WidgetTester tester) {
  final body = tester.getRect(find.byKey(const Key('rich_content_body')));
  final fieldBottom = tester.getBottomLeft(_richBodyFields().last).dy;
  expect(fieldBottom, lessThan(body.bottom));
  return Offset(body.center.dx, (fieldBottom + body.bottom) / 2);
}

/// 标题也使用 ExtendedTextField，正文断言只查正文列表。
Finder _richBodyFields() => find.descendant(
      of: find.byKey(const Key('rich_content_body')),
      matching: find.byType(ExtendedTextField),
    );

/// 按实际语义节点定位表情操作，避免顶部常用项与网格图片重名。
Finder _emojiControl(String identifier) => find.byWidgetPredicate((widget) =>
    widget is Semantics && widget.properties.identifier == identifier);
