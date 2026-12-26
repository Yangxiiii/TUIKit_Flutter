import 'dart:async';
import 'dart:ui' as ui;

import 'package:app_ui/app_ui.dart';
import 'package:flutter/cupertino.dart'
    show cupertinoTextSelectionHandleControls;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/src/message_input/message_clipboard.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_action_sheet.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_actions_scope.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/file_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_message_selectable_attachment.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/rich_message_text_selection.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/rendering/paragraph.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/widgets/rich_text.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

void main() {
  final mobilePlatforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.ohos,
  });

  testWidgets('普通和图文气泡长按折行中的任意一行都默认全选', (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    const text = '甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳午未申酉戌亥一二三四五六七八九十';
    for (final rich in [false, true]) {
      final payload = rich
          ? CustomMessagePayload(
              customData: const RichContentMessage([RichTextBlock(text)])
                  .toCustomData(),
            )
          : TextMessagePayload(text: text);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(builder: (context) {
            return MessageActionsScope(
              config: null,
              onMessagesChanged: (_) {},
              showActions: _showMenu(context),
              showSelectionActions: _showSelectionMenu(context),
              child: Center(
                child: MessageBubble(
                  key: ValueKey(rich),
                  message: MessageInfo(
                    msgID: 'soft-wrap',
                    conversationType: ConversationType.c2c,
                    messageType: rich ? MessageType.custom : MessageType.text,
                    messagePayload: payload,
                    status: MessageStatus.sendSuccess,
                  ),
                  conversationID: 'c2c_wrap',
                  isSelf: false,
                  maxWidth: 245,
                  messageListStore: null,
                  config: const ChatMessageListConfig(isSupportCopy: true),
                ),
              ),
            );
          }),
        ),
      ));
      await tester.pumpAndSettle();

      // 按各字实际绘制坐标识别折行，避免依赖测试字体的固定每行字数。
      final RenderBox paragraph;
      final List<ui.TextBox> Function(TextSelection) getBoxes;
      if (rich) {
        final render = tester.renderObject<RenderParagraph>(
          find.byWidgetPredicate((widget) =>
              widget is RichText && widget.text.toPlainText() == text),
        );
        paragraph = render;
        getBoxes = render.getBoxesForSelection;
      } else {
        final render = tester.renderObject<ExtendedRenderParagraph>(
            find.byType(ExtendedRichText));
        paragraph = render;
        getBoxes = render.getBoxesForSelection;
      }
      final glyphs = List.generate(text.length, (index) {
        final box = getBoxes(
          TextSelection(baseOffset: index, extentOffset: index + 1),
        ).first;
        return paragraph.localToGlobal(box.toRect().center);
      });
      final secondLine =
          glyphs.firstWhere((glyph) => glyph.dy > glyphs.first.dy);
      final first = glyphs.indexOf(secondLine);
      final last = glyphs.lastIndexWhere((glyph) => glyph.dy == secondLine.dy);
      expect(last, greaterThan(first));

      final hold = await tester.startGesture(glyphs[first + 1]);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
      expect(find.byType(MessageActionSheet), findsOneWidget);
      expect(_selectionHandles, findsNWidgets(2));
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      await hold.up();
      await tester.pumpAndSettle();
      expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
      await tester.tap(find.bySemanticsIdentifier('tim.message.action.copy'));
      await tester.pumpAndSettle();
      expect(copied, text);
      expect(_selectionHandles, findsNothing);

      // 平台复制也读取默认全选，选择工具条与消息菜单分别关闭。
      final toolbarCopy =
          find.bySemanticsIdentifier('tim.message.selectionToolbar.copy');
      final selectAll =
          find.bySemanticsIdentifier('tim.message.selectionToolbar.selectAll');
      copied = null;
      await tester.longPressAt(glyphs[first + 1]);
      await tester.pumpAndSettle();
      expect(toolbarCopy.hitTestable(), findsOneWidget);
      expect(selectAll.hitTestable(), findsOneWidget);
      await tester.tap(toolbarCopy);
      await tester.pumpAndSettle();
      expect(copied, text);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      expect(_selectionHandles, findsNothing);
      expect(find.byType(MessageActionSheet), findsOneWidget);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();

      // 全选跨越折行，随后通过同一个平台入口复制完整正文。
      await tester.longPressAt(glyphs[first + 1]);
      await tester.pumpAndSettle();
      await tester.tap(selectAll);
      await tester.pumpAndSettle();
      await tester.tap(toolbarCopy);
      await tester.pumpAndSettle();
      expect(copied, text);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();

      await tester.longPressAt(glyphs[first + 1]);
      await tester.pumpAndSettle();
      // 从系统手柄实际命中区域开始拖动，验证遮罩未拦截手柄。
      await _dragHandle(
          tester, _selectionHandles.first, glyphs[first + 3] - glyphs.first);
      await _dragHandle(
          tester, _selectionHandles.last, glyphs[last - 3] - glyphs.last);
      expect(find.byType(MessageActionSheet), findsOneWidget);
      await tester.tap(find.bySemanticsIdentifier('tim.message.action.copy'));
      await tester.pumpAndSettle();
      expect(copied, text.substring(first + 3, last - 2),
          reason: rich ? '富文本选区' : '普通正文选区');

      // 从折行末尾向下一行拖动手柄，遮罩仍应保留菜单并复制跨行选区。
      await tester.longPressAt(glyphs[first + 1]);
      await tester.pumpAndSettle();
      final target = glyphs[last + 3];
      final charWidth = glyphs[first + 1].dx - glyphs[first].dx;
      await _dragHandle(
          tester, _selectionHandles.first, glyphs[first] - glyphs.first);
      await _dragHandle(tester, _selectionHandles.last,
          target - glyphs.last - Offset(charWidth - 1, 0));
      expect(find.byType(MessageActionSheet), findsOneWidget);
      await tester.tap(find.bySemanticsIdentifier('tim.message.action.copy'));
      await tester.pumpAndSettle();
      expect(copied, text.substring(first, last + 3));

      // 系统返回只关闭同页菜单，同时清除两个浮层手柄。
      await tester.longPressAt(glyphs[first + 1]);
      await tester.pumpAndSettle();
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(MessageBubble), findsOneWidget);
      expect(find.byType(MessageActionSheet), findsNothing);
      expect(_selectionHandles, findsNothing);
    }
  }, variant: mobilePlatforms);

  for (final video in [false, true]) {
    testWidgets('收起菜单后可用两端手柄单独复制${video ? '视频' : '图片'}', (tester) async {
      SharedPreferences.setMockInitialValues({});
      const channel = MethodChannel('tencent_chat_uikit');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? preview;
      String? token;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'writeMessageClipboard') {
          final arguments = call.arguments as Map;
          preview = arguments['text'] as String;
          token = arguments['token'] as String;
          return null;
        }
        return token;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const conversation = 'c2c_media_range';
      const before = '前面的正文';
      const after = '后面的正文';
      const image =
          RichImageBlock('https://example.test/selection.png', 96, 60);
      const movie = RichFileBlock(
          'https://example.test/selection.mp4', '片段.mp4', 1024, 'video/mp4',
          width: 96, height: 60, videoDuration: 3);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: (context) {
          return MessageActionsScope(
            config: null,
            onMessagesChanged: (_) {},
            showActions: _showMenu(context),
            showSelectionActions: _showSelectionMenu(context),
            child: Center(
              child: MessageBubble(
                message: MessageInfo(
                  msgID: 'media_range',
                  conversationType: ConversationType.c2c,
                  messageType: MessageType.custom,
                  messagePayload: CustomMessagePayload(
                    customData: const RichContentMessage([
                      RichTextBlock(before),
                      image,
                      movie,
                      RichTextBlock(after),
                    ]).toCustomData(),
                  ),
                  status: MessageStatus.sendSuccess,
                ),
                conversationID: conversation,
                isSelf: false,
                maxWidth: 300,
                messageListStore: null,
                config: const ChatMessageListConfig(isSupportCopy: true),
              ),
            ),
          );
        })),
      ));
      // 测试中的远端媒体保持占位，只等待面板与选区绘制，不等待下载结束。
      await _pumpMediaSelection(tester);

      Finder textBlock(String text) => find.byWidgetPredicate(
          (widget) => widget is RichText && widget.text.toPlainText() == text);
      final first = textBlock(before);
      final last = textBlock(after);
      final media = find.byType(RichMessageSelectableAttachment);
      final selected = video ? media.last : media.first;
      final other = video ? media.first : media.last;
      final endPoint = tester.getCenter(selected);
      // 从媒体开始长按同样全选，两个原附件都应显示独立的高亮。
      await tester.longPressAt(endPoint);
      await _pumpMediaSelection(tester);
      for (final block in [selected, other]) {
        expect(
            tester
                .renderObject<RenderRichMessageAttachment>(block)
                .getSelectedContent(),
            isNotNull);
      }
      final sheet = find.byType(MessageActionSheet);
      await tester.dragFrom(const Offset(760, 180), const Offset(0, 60));
      await _pumpMediaSelection(tester);
      expect(sheet, findsNothing);
      expect(_selectionHandles, findsNWidgets(2));

      // 两个手柄从首尾文字移到同一媒体块，复制结果只包含原附件。
      await _dragHandle(tester, _selectionHandles.first,
          endPoint - tester.getRect(first).centerLeft,
          media: true);
      await _dragHandle(tester, _selectionHandles.last,
          endPoint - tester.getRect(last).centerRight,
          media: true);
      expect(
          tester
              .renderObject<RenderRichMessageAttachment>(other)
              .getSelectedContent(),
          isNull);
      await tester
          .tap(find.bySemanticsIdentifier('tim.message.selectionToolbar.copy'));
      await _pumpMediaSelection(tester);
      expect(preview, video ? '[视频]' : '[图片]');
      final restored = await MessageClipboard.read(conversation);
      final block = restored!.message.richDraft!.toMessage()!.blocks.single;
      if (video) {
        final file = block as RichFileBlock;
        expect((file.url, file.videoDuration), (movie.url, 3));
      } else {
        expect((block as RichImageBlock).url, image.url);
      }
    }, variant: mobilePlatforms);
  }

  for (final (offline, text) in [
    (false, null),
    (false, '图片和视频'),
    (true, null),
    (true, '图片和视频'),
  ]) {
    testWidgets(
      '${offline ? '离线' : '在线'}富文本混排可长按图片和视频（正文 ${text ?? '空'}）',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        const imageUrl = 'https://example.test/collage.jpg';
        const videoUrl = 'https://example.test/collage.mp4';
        const coverUrl = 'https://example.test/collage-cover.jpg';
        final content = RichContentMessage([
          if (text != null) RichTextBlock(text),
          const RichImageBlock(imageUrl, 160, 90),
          const RichFileBlock(videoUrl, '视频.mp4', 1024, 'video/mp4',
              thumbnailUrl: coverUrl, width: 160, height: 90),
        ]);
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(MaterialApp(
          navigatorKey: navigator,
          home: Scaffold(body: Builder(builder: (context) {
            return MessageActionsScope(
              config: null,
              onMessagesChanged: (_) {},
              showActions: (_, __, ___, items, ____) => unawaited(
                MessageActionSheet.show(context,
                    items: items, onBounds: (_) {}),
              ),
              child: Center(
                child: MessageBubble(
                  message: MessageInfo(
                    msgID: 'mixed-media',
                    conversationType: ConversationType.c2c,
                    messageType: MessageType.custom,
                    messagePayload: CustomMessagePayload(
                        customData: content.toCustomData()),
                    status: MessageStatus.sendSuccess,
                  ),
                  conversationID: 'c2c_mixed',
                  isSelf: false,
                  maxWidth: 300,
                  messageListStore: offline ? null : _RichSelectionStore(),
                  config: const ChatMessageListConfig(isSupportCopy: true),
                ),
              ),
            );
          })),
        ));

        for (final (type, url) in [('image', imageUrl), ('video', videoUrl)]) {
          final id = 'tim.rich.mixed-media.$type.${url.hashCode}';
          final media = find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.identifier == id,
          );
          final center = tester.getCenter(media);
          if (offline) {
            await tester.tapAt(center);
            await tester.pump();
            expect(navigator.currentState!.canPop(), isFalse);
          }
          // 从实际封面位置长按，离线附件自身不参与手势识别。
          await tester.longPressAt(center);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(MessageActionSheet), findsOneWidget);
          for (final id in ['reply', 'forward', 'copy']) {
            final action = find.bySemanticsIdentifier('tim.message.action.$id');
            expect(action, findsOneWidget);
            expect(tester.widget<Semantics>(action).properties.enabled,
                id == 'copy' || !offline);
          }
          navigator.currentState!.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }
      },
      variant: mobilePlatforms,
    );
  }

  const text = '前缀甲乙**丙丁**后缀\n第二行结束';
  testWidgets('纯文字富文本全选与局部复制保留格式，重复正文按实际选区恢复', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const channel = MethodChannel('tencent_chat_uikit');
    final messenger = tester.binding.defaultBinaryMessenger;
    String? token;
    String? preview;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'writeMessageClipboard') {
        preview = call.arguments['text'] as String;
        token = call.arguments['token'] as String;
        return null;
      }
      return token;
    });
    // 工具条通过系统通道查询是否有文字，实际内容仍由聊天通道验证条目后读取。
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return call.method == 'Clipboard.hasStrings'
          ? {'value': preview != null}
          : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    const source = '相同 **相同加粗** 和 ~下划~ ~~删除~~ *斜体*';
    const conversation = 'c2c_formatted';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Builder(
              builder: (context) => MessageActionsScope(
                    config: null,
                    onMessagesChanged: (_) {},
                    showActions: _showMenu(context),
                    showSelectionActions: _showSelectionMenu(context),
                    child: Center(
                        child: MessageBubble(
                      message: MessageInfo(
                        msgID: 'formatted',
                        conversationType: ConversationType.c2c,
                        messageType: MessageType.custom,
                        messagePayload: CustomMessagePayload(
                          customData:
                              const RichContentMessage([RichTextBlock(source)])
                                  .toCustomData(),
                        ),
                        status: MessageStatus.sendSuccess,
                      ),
                      conversationID: conversation,
                      isSelf: false,
                      maxWidth: 500,
                      messageListStore: null,
                      config: const ChatMessageListConfig(isSupportCopy: true),
                    )),
                  ))),
    ));
    await tester.pumpAndSettle();
    final paragraph = tester.renderObject<RenderParagraph>(
        find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().contains('相同加粗')));
    final base = paragraph.text.toPlainText().indexOf('相同加粗');
    final box = paragraph
        .getBoxesForSelection(
            TextSelection(baseOffset: base, extentOffset: base + 2))
        .first
        .toRect();
    final start = paragraph.localToGlobal(box.centerLeft + const Offset(1, 0));
    final end = paragraph.localToGlobal(box.centerRight - const Offset(1, 0));

    // 从第二处同名文字拖选，不应误取第一处的无格式片段。
    final hold = await tester.startGesture(start);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
    await hold.moveTo(end);
    await hold.up();
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.message.action.copy'));
    await tester.pumpAndSettle();
    expect(preview, '相同');
    expect(await _pastedText(conversation), '**相同**');

    // 系统工具条也应使用同一份原文，但系统预览不暴露格式标记。
    await tester.longPressAt(start);
    await tester.pumpAndSettle();
    await tester
        .tap(find.bySemanticsIdentifier('tim.message.selectionToolbar.copy'));
    await tester.pumpAndSettle();
    expect(preview, '相同 相同加粗 和 下划 删除 斜体');
    expect(await _pastedText(conversation), source);

    // 在另一会话用系统键盘粘贴，再展开编辑器通过菜单粘贴同一条消息。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: const Scaffold(
          body: Column(children: [
        Spacer(),
        MessageInput(
          conversationID: 'group_target',
          conversationDisplayName: '目标会话',
          sdkAvailable: false,
          connectionUnavailable: true,
          offlineAccountId: 'fixture',
        ),
      ])),
    ));
    await tester.tap(find.text('发送给 目标会话'));
    await tester.pump();
    tester.testTextInput.enterText(preview!);
    await tester.pumpAndSettle();
    final normal = tester.widget<ExtendedTextField>(
        find.byKey(const Key('message_input_text_field')));
    expect(normal.controller!.text, source);
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    final body = find.byKey(const Key('rich_content_text_1'));
    await tester.tap(body);
    await tester.pump();
    final controller = tester.widget<ExtendedTextField>(body).controller!;
    final editor = tester.state<ExtendedEditableTextState>(
      find.descendant(of: body, matching: find.byType(ExtendedEditableText)),
    );
    editor.requestKeyboard();
    await tester.pump();
    controller.selection =
        TextSelection.collapsed(offset: controller.text.length);
    editor.clipboardStatus.value = ClipboardStatus.pasteable;
    await tester.pump();
    expect(editor.showToolbar(), isTrue);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsIdentifier('tim.input.clipboard.paste'));
    await tester.pumpAndSettle();
    expect(controller.text, '$source$source');
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mobilePlatforms);

  for (final type in [ConversationType.c2c, ConversationType.group]) {
    testWidgets('${type.name} 长按拖动跨行选字，复制后仍可长按打开消息菜单', (tester) async {
      SharedPreferences.setMockInitialValues({});
      String? copied;
      const channel = MethodChannel('tencent_chat_uikit');
      final messenger = tester.binding.defaultBinaryMessenger;
      String? token;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'writeMessageClipboard') {
          copied = call.arguments['text'] as String;
          token = call.arguments['token'] as String;
          return null;
        }
        return token;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      final conversation =
          '${type == ConversationType.group ? 'group' : 'c2c'}_select';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: (context) {
          return MessageActionsScope(
            config: null,
            onMessagesChanged: (_) {},
            showActions: _showMenu(context),
            showSelectionActions: _showSelectionMenu(context),
            child: Center(
                child: MessageBubble(
              message: MessageInfo(
                msgID: 'selection',
                conversationType: type,
                messageType: MessageType.text,
                messagePayload: TextMessagePayload(text: text),
                status: MessageStatus.sendSuccess,
              ),
              conversationID: conversation,
              isSelf: type == ConversationType.c2c,
              maxWidth: 300,
              messageListStore: null,
              config: const ChatMessageListConfig(isSupportCopy: true),
            )),
          );
        })),
      ));
      // 从实际段落的字形边界按住并跨行拖动，不直接设置控制器选区。
      final paragraph = tester
          .renderObject<ExtendedRenderParagraph>(find.byType(ExtendedRichText));
      Offset point(int offset) {
        final box = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: offset, extentOffset: offset + 1),
            )
            .first
            .toRect();
        return paragraph.localToGlobal(box.centerLeft + const Offset(1, 0));
      }

      final originalText = paragraph.text.toPlainText();
      final bubble = find.bySemanticsIdentifier('tim.chat.message.selection');
      final originalBounds = tester.getRect(bubble);
      final from = point(originalText.indexOf('乙'));
      final to = point(originalText.indexOf('行'));
      // 群聊从下往上拖，验证选区顺序也适用于反向手势。
      final reverse = type == ConversationType.group;
      final gesture = await tester.startGesture(reverse ? to : from);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
      expect(tester.getRect(bubble), originalBounds);
      await gesture.moveTo(reverse ? from : to);
      await tester.pump();
      // 拖动中继续使用同一个富文本段落，气泡位置与换行沿用原布局。
      expect(
          tester.renderObject(find.byType(ExtendedRichText)), same(paragraph));
      expect(tester.getRect(bubble), originalBounds);
      expect(point(originalText.indexOf('乙')), from);
      expect(point(originalText.indexOf('行')), to);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(MessageActionSheet), findsOneWidget);
      expect(_selectionHandles, findsNWidgets(2));
      expect(tester.getRect(bubble), originalBounds);
      final copy = find.bySemanticsIdentifier('tim.message.action.copy');
      expect(copy, findsOneWidget);
      expect(
          tester
              .getSemantics(copy)
              .getSemanticsData()
              .hasAction(ui.SemanticsAction.tap),
          isTrue);

      // 松手后重新按住起始手柄，沿第一行把选区再向左扩两个字。
      final firstBox = paragraph
          .getBoxesForSelection(TextSelection(
            baseOffset: originalText.indexOf('乙'),
            extentOffset: originalText.indexOf('行'),
          ))
          .first;
      final start =
          paragraph.localToGlobal(Offset(firstBox.start, firstBox.bottom));
      final platform = Theme.of(tester.element(bubble)).platform;
      final controls = cupertinoTextSelectionHandleControls;
      final height = firstBox.bottom - firstBox.top;
      // iOS 的起始手柄位于端点上方，鸿蒙的手柄从端点向左下方伸出。
      final handle = platform == TargetPlatform.iOS
          ? start -
              controls.getHandleAnchor(TextSelectionHandleType.left, height) +
              controls.getHandleSize(height).center(Offset.zero)
          : start + const Offset(-1, 1);
      final targetX = point(1).dx;
      final adjust = await tester.startGesture(handle);
      await adjust.moveTo(Offset(targetX, handle.dy));
      await adjust.moveTo(Offset(targetX + 1, handle.dy));
      await tester.pump();
      await adjust.up();
      await tester.pumpAndSettle();
      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(copied, '缀甲乙丙丁后缀\n第二');
      expect(await _pastedText(conversation), '缀甲乙**丙丁**后缀\n第二');
      expect(tester.getRect(bubble), originalBounds);
      expect(copy, findsNothing);

      // 保持底部消息面板，在原复制入口核对默认选中的全部正文。
      await tester.longPressAt(from);
      await tester.pumpAndSettle();
      expect(find.byType(MessageActionSheet), findsOneWidget);
      final highlight = find.descendant(
        of: bubble,
        matching: find.byWidgetPredicate((widget) =>
            widget is CustomPaint && widget.foregroundPainter != null),
      );
      expect(highlight, findsOneWidget);
      final menuCopy = find.bySemanticsIdentifier('tim.message.action.copy');
      expect(menuCopy, findsOneWidget);
      await tester.tap(menuCopy);
      await tester.pumpAndSettle();
      expect(copied, '前缀甲乙丙丁后缀\n第二行结束');
      expect(await _pastedText(conversation), text);
      expect(highlight, findsNothing);
    }, variant: mobilePlatforms);

    for (final offline in [false, true]) {
      testWidgets('${type.name} ${offline ? '离线' : '在线'}图文气泡可跨段拖选',
          (tester) async {
        SharedPreferences.setMockInitialValues({});
        String? copied;
        const chatClipboard = MethodChannel('tencent_chat_uikit');
        final messenger = tester.binding.defaultBinaryMessenger;
        String? token;
        messenger.setMockMethodCallHandler(chatClipboard, (call) async {
          if (call.method == 'writeMessageClipboard') {
            final arguments = call.arguments as Map;
            copied = arguments['text'] as String;
            token = arguments['token'] as String;
            return null;
          }
          return token;
        });
        addTearDown(
            () => messenger.setMockMethodCallHandler(chatClipboard, null));
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String;
            }
            return null;
          },
        );
        final conversation =
            '${type == ConversationType.group ? 'group' : 'c2c'}_rich_select';
        final firstBlock = offline
            ? '[开头](https://example.test)\n \n **重点**'
            : '[开头](https://example.test) **重点**';
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: Builder(builder: (context) {
            return MessageActionsScope(
              config: null,
              onMessagesChanged: (_) {},
              showActions: _showMenu(context),
              showSelectionActions: _showSelectionMenu(context),
              child: Center(
                child: MessageBubble(
                  message: MessageInfo(
                    msgID: 'rich-selection',
                    conversationType: type,
                    messageType: MessageType.custom,
                    messagePayload: CustomMessagePayload(
                      customData: RichContentMessage([
                        RichTextBlock(firstBlock),
                        const RichFileBlock('https://example.test/demo.pdf',
                            '附件.pdf', 1024, 'application/pdf'),
                        const RichTextBlock('结尾 后记'),
                      ]).toCustomData(),
                    ),
                    status: MessageStatus.sendSuccess,
                  ),
                  conversationID: conversation,
                  isSelf: type == ConversationType.c2c,
                  maxWidth: 300,
                  messageListStore: offline ? null : _RichSelectionStore(),
                  config: const ChatMessageListConfig(isSupportCopy: true),
                ),
              ),
            );
          })),
        ));

        await tester.pumpAndSettle();
        RenderParagraph paragraphFor(String word) =>
            tester.renderObject<RenderParagraph>(
              find.byWidgetPredicate(
                  (w) => w is RichText && w.text.toPlainText().contains(word)),
            );

        Offset textPoint(String word, {bool atEnd = false}) {
          final paragraph = paragraphFor(word);
          final index = paragraph.text.toPlainText().indexOf(word);
          final box = paragraph
              .getBoxesForSelection(
                TextSelection(
                    baseOffset: index, extentOffset: index + word.length),
              )
              .first
              .toRect();
          // 选择词的两端，避免落在两字之间时由字形亲和性决定是否包含首字。
          final x = atEnd ? box.right - 1 : box.left + 1;
          return paragraph.localToGlobal(Offset(x, box.center.dy));
        }

        final bubble =
            find.bySemanticsIdentifier('tim.chat.message.rich-selection');
        final bounds = tester.getRect(bubble);
        expect(find.byType(RichMessageTextSelection), findsOneWidget);
        // 离线图文允许选择附件，附件预览仍由原约束拦截点击。
        expect(
          find.ancestor(
            of: find.byType(FileMessageWidget),
            matching: find.byWidgetPredicate(
                (widget) => widget is IgnorePointer && widget.ignoring),
          ),
          offline ? findsOneWidget : findsNothing,
        );
        final start = textPoint('重点');
        final end = textPoint('结尾', atEnd: true);
        final link = paragraphFor('开头').text;
        final linkSpan = link.getSpanForPosition(
            TextPosition(offset: link.toPlainText().indexOf('开头') + 1));
        expect((linkSpan as TextSpan).recognizer, offline ? isNull : isNotNull);
        final reverse = type == ConversationType.group;
        final gesture = await tester.startGesture(reverse ? end : start);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
        expect(find.byType(MessageActionSheet), findsOneWidget);
        await gesture.moveTo(reverse ? start : end);
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        // 拖选按正文顺序经过两段 Markdown，位置和尺寸仍由原气泡决定。
        expect(find.byType(MessageActionSheet), findsOneWidget);
        expect(_selectionHandles, findsNWidgets(2));
        expect(tester.getRect(bubble), bounds);
        expect(textPoint('重点'), start);
        expect(textPoint('结尾', atEnd: true), end);
        final copy = find.bySemanticsIdentifier('tim.message.action.copy');
        expect(
          tester
              .getSemantics(copy)
              .getSemanticsData()
              .hasAction(ui.SemanticsAction.tap),
          isTrue,
        );
        await tester.tap(copy);
        await tester.pumpAndSettle();
        expect(copied, '重点\n附件.pdf\n结尾');
        final partial = await MessageClipboard.read(conversation);
        final fragment = partial!.message.richDraft!.toMessage()!.blocks;
        expect((fragment.first as RichTextBlock).text, '**重点**');
        expect((fragment[1] as RichFileBlock).name, '附件.pdf');
        expect((fragment.last as RichTextBlock).text, '结尾');

        final hold = await tester.startGesture(start);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
        expect(find.byType(MessageActionSheet), findsOneWidget);
        expect(_selectionHandles, findsNWidgets(2));
        await hold.up();
        await tester.pumpAndSettle();
        // 长按默认覆盖所有文字和夹在中间的附件。
        expect(paragraphFor('开头').selections, isNotEmpty);
        expect(paragraphFor('重点').selections, isNotEmpty);
        expect(paragraphFor('结尾').selections, isNotEmpty);
        final menuCopy = find.bySemanticsIdentifier('tim.message.action.copy');
        expect(menuCopy, findsOneWidget);
        await tester.tap(menuCopy);
        await tester.pumpAndSettle();
        final fullPreview =
            offline ? '开头\n \n 重点\n附件.pdf\n结尾 后记' : '开头 重点\n附件.pdf\n结尾 后记';
        expect(copied, fullPreview);
        expect(paragraphFor('重点').selections, isEmpty);

        // 平台工具条全选的范围和底部菜单复制的范围一致。
        await tester.longPressAt(start);
        await tester.pumpAndSettle();
        await tester.tap(find
            .bySemanticsIdentifier('tim.message.selectionToolbar.selectAll'));
        await tester.pumpAndSettle();
        if (offline) {
          final selected = paragraphFor('重点');
          expect(selected.text.toPlainText(), '开头\n \n 重点');
          expect(
              selected.selections.single
                  .textInside(selected.text.toPlainText()),
              '开头\n \n 重点');
        }
        await tester.tap(
            find.bySemanticsIdentifier('tim.message.selectionToolbar.copy'));
        await tester.pumpAndSettle();
        expect(copied, fullPreview);
        expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);

        if (find.byType(MessageActionSheet).evaluate().isNotEmpty) {
          tester.state<NavigatorState>(find.byType(Navigator).first).pop();
          await tester.pumpAndSettle();
        }
        // 长按文件卡片使用整条消息的复制入口，系统只接收可见文件名。
        await tester
            .longPressAt(tester.getCenter(find.byType(FileMessageWidget)));
        await tester.pumpAndSettle();
        final whole = find.bySemanticsIdentifier('tim.message.action.copy');
        expect(whole, findsOneWidget);
        await tester.tap(whole);
        await tester.pumpAndSettle();
        expect(copied, contains('附件.pdf\n结尾 后记'));
        expect(copied, isNot(contains('demo.pdf')));
        final paste = await MessageClipboard.read(conversation);
        final blocks = paste!.message.richDraft!.toMessage()!.blocks;
        expect(blocks.map((block) => block.runtimeType),
            [RichTextBlock, RichFileBlock, RichTextBlock]);
        final file = blocks[1] as RichFileBlock;
        expect((
          file.url,
          file.name,
          file.size,
          file.mimeType
        ), (
          'https://example.test/demo.pdf',
          '附件.pdf',
          1024,
          'application/pdf',
        ));
      }, variant: mobilePlatforms);
    }
  }
}

/// 按聊天输入框的两种粘贴来源检查正文，避免只校验系统预览。
Future<String?> _pastedText(String conversation) async {
  final entry = await MessageClipboard.read(conversation);
  if (entry == null) return null;
  expect(entry.sameConversation, isTrue);
  final message = entry.message;
  return message.richDraft == null
      ? message.text
      : (message.richDraft!.toMessage()!.blocks.single as RichTextBlock).text;
}

ShowMessageActions _showMenu(BuildContext context) =>
    (_, __, ___, items, ____) => MessageActionSheet.show(
          context,
          items: items,
          onBounds: (_) {},
        );

ShowMessageSelectionActions _showSelectionMenu(BuildContext context) =>
    (_, __, ___, items, ____, clearSelection, keepSelection) =>
        MessageActionSheet.show(
          context,
          items: items,
          onBounds: (_) {},
          keepSelectionGesture: true,
          onDismissByDrag: (origin) {
            if (origin != null) keepSelection();
          },
        );

// 系统手柄为 Flutter 私有组件，使用组件名称定位后按真实命中坐标拖动。
final _selectionHandles = find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString() == '_SelectionHandleOverlay');

/// 从手柄真实触摸区域开始拖动，覆盖浮层遮罩与当前平台手柄样式。
Future<void> _dragHandle(WidgetTester tester, Finder handle, Offset delta,
    {bool media = false}) async {
  final target = find.descendant(
    of: handle,
    matching: find.byWidgetPredicate((widget) =>
        widget is RawGestureDetector &&
        widget.gestures.containsKey(PanGestureRecognizer)),
  );
  final gesture = await tester.startGesture(tester.getCenter(target));
  await gesture.moveBy(delta);
  await gesture.up();
  if (media) {
    await _pumpMediaSelection(tester);
  } else {
    await tester.pumpAndSettle();
  }
}

/// 等待手柄和面板动画，媒体占位仍可持续绘制。
Future<void> _pumpMediaSelection(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

final class _RichSelectionStore extends Fake implements MessageListStore {}
