import 'dart:async';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:tencent_chat_uikit/src/message_input/message_clipboard.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_message_edit.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/message_edit_composer.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';

void main() {
  const file = RichFileBlock(
      'https://example.com/file', '报告.pdf', 18, 'application/pdf');
  const inline = Key('message_input_text_field');
  const expand = Key('open_rich_content_editor');
  Finder action(String id) => find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.identifier == 'tim.message.$id');
  const platforms = TargetPlatformVariant(
      {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.ohos});

  testWidgets('底部编辑框恢复附件，展开改标题再收起，确认时保留图文类型和附件顺序', (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final saves = <String>[];
    var cancelled = false;
    final data = const RichContentMessage(
        [RichTextBlock('原文'), file, RichTextBlock('尾段')]).toCustomData();
    await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
            body: Align(
          alignment: Alignment.bottomCenter,
          child: MessageEditComposer(
            conversationID: 'group_test',
            text: '',
            richData: data,
            onBounds: (_) {},
            onCancel: () => cancelled = true,
            onSave: (value, mentions) async {
              saves.add(value);
              return '模拟失败';
            },
          ),
        ))));
    await tester.pumpAndSettle();
    expect(find.byType(MessageInput), findsOneWidget);
    expect(find.byIcon(AppIcons.speak), findsNothing);
    expect(find.byIcon(AppIcons.a), findsNothing);
    expect(find.byIcon(AppIcons.send1), findsNothing);
    expect(find.byIcon(AppIcons.photo), findsOneWidget);
    expect(find.byIcon(AppIcons.flile), findsNothing);
    final field = tester.widget<ExtendedTextField>(find.byKey(inline));
    expect(field.controller!.text, '原文${richContentAttachmentToken(1)}尾段');
    tester.testTextInput.enterText('修改${richContentAttachmentToken(1)}尾段');
    await tester.pump();
    await tester.tap(find.byKey(expand));
    await tester.pumpAndSettle();
    expect(find.byIcon(AppIcons.flile), findsNothing);
    await tester.tap(find.byKey(const Key('rich_content_title')));
    await tester.pumpAndSettle();
    tester.testTextInput.enterText('新标题');
    await tester.pump();
    // 展开态确认失败后面板继续保留，收起再次确认应交付相同正文。
    await tester.tap(action('editSave').hitTestable().last);
    await tester.pumpAndSettle();
    expect(saves, hasLength(1));
    expect(find.byKey(const Key('rich_content_title')), findsOneWidget);
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pumpAndSettle();
    await tester.tap(action('editSave'));
    await tester.pumpAndSettle();
    expect(saves, hasLength(2));
    expect(find.byIcon(AppIcons.flile), findsNothing);
    expect(saves.first, saves.last);
    final result = RichContentMessage.tryParse(saves.last)!;
    expect(result.title, '新标题');
    expect(result.plainTextPreview, contains('修改'));
    expect((result.blocks[1] as RichFileBlock).url, file.url);
    expect((result.blocks.last as RichTextBlock).text, '尾段');
    expect(find.byKey(inline), findsOneWidget);
    await tester.tap(action('editCancel'));
    expect(cancelled, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: platforms);

  testWidgets('图文删至仅剩图片和视频后，确认仍修改同一条图文且不重传', (tester) async {
    const image = RichImageBlock('https://example.com/a.jpg', 120, 60);
    const video = RichFileBlock(
        'https://example.com/b.mp4', '片段.mp4', 20, 'video/mp4',
        width: 120, height: 60, videoDuration: 5);
    final saves = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: MessageEditComposer(
            conversationID: 'c2c_peer',
            text: '',
            richData: const RichContentMessage(
                [image, video, file, RichTextBlock('说明')]).toCustomData(),
            config: ChatMessageInputConfig(
                richContentAttachmentUploader: (_) async => fail('已有媒体无需上传')),
            onBounds: (_) {},
            onCancel: () {},
            onSave: (value, mentions) async {
              saves.add(value);
              return null;
            },
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final controller =
        tester.widget<ExtendedTextField>(find.byKey(inline)).controller!;
    final media = richContentAttachmentToken(0) + richContentAttachmentToken(1);
    expect(controller.text, '$media${richContentAttachmentToken(2)}说明');
    tester.testTextInput.enterText(media);
    await tester.pump();
    await tester.tap(action('editSave'));
    await tester.pumpAndSettle();
    final blocks = RichContentMessage.tryParse(saves.single)!.blocks;
    expect(blocks, hasLength(2));
    expect((blocks.first as RichImageBlock).url, image.url);
    expect((blocks.last as RichFileBlock).url, video.url);
    expect((blocks.last as RichFileBlock).videoDuration, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑时可粘贴替换原文件，连点确认与失败重试均不重传', (tester) async {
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
    final saves = <String>[];
    final gate = Completer<String?>();
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      home: Scaffold(
          body: Align(
        alignment: Alignment.bottomCenter,
        child: MessageEditComposer(
          conversationID: 'c2c_peer',
          text: '',
          richData: const RichContentMessage([RichTextBlock('原文'), file])
              .toCustomData(),
          config: ChatMessageInputConfig(
              isShowFile: true,
              richContentAttachmentUploader: (_) async => fail('粘贴远端文件无需上传')),
          onBounds: (_) {},
          onCancel: () {},
          onSave: (value, mentions) async {
            saves.add(value);
            return gate.future;
          },
        ),
      )),
    ));
    await tester.pumpAndSettle();
    // 即使宿主允许普通聊天选择文件，编辑时也只能通过正文操作替换已有附件。
    expect(find.byIcon(AppIcons.flile), findsNothing);
    final controller =
        tester.widget<ExtendedTextField>(find.byKey(inline)).controller!;
    controller.selection =
        TextSelection(baseOffset: 2, extentOffset: controller.text.length);
    await tester.pump();
    final copied = CopiedChatMessage.fromRichSelection(
        const RichContentMessage([
          RichFileBlock(
              'https://example.com/new.pdf', '新.pdf', 12, 'application/pdf'),
        ]),
        '[文件]新.pdf');
    await MessageClipboard.copy(copied, 'c2c_peer');
    tester.testTextInput.enterText('原文${copied.preview}');
    await tester.pumpAndSettle();
    expect(find.text('新.pdf'), findsOneWidget);
    expect(saves, isEmpty);
    await tester.tap(action('editSave'));
    await tester.tap(action('editSave'));
    await tester.pump();
    expect(saves, hasLength(1));
    gate.complete('模拟修改失败');
    await tester.pumpAndSettle();
    await tester.tap(action('editSave'));
    await tester.pumpAndSettle();
    expect(saves, hasLength(2));
    expect(saves.first, saves.last);
    final files = RichContentMessage.tryParse(saves.last)!
        .blocks
        .whereType<RichFileBlock>();
    expect(files.single.url, 'https://example.com/new.pdf');
    expect(files.single.mimeType, 'application/pdf');
    expect(tester.takeException(), isNull);
  });

  test('附件整体删除可以提交，截断标记不能当作正文保存', () {
    TextEditingValue value(String text) => TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
    final token = richContentAttachmentToken(12);
    final original = value('旧正文$token');
    expect(protectRichEditAttachments(original, value('旧正文')), value('旧正文'));
    expect(
        protectRichEditAttachments(
            original, value('残缺$richContentAttachmentTokenEnd')),
        original);
    expect(
        protectRichEditAttachments(
            original, value('新${richContentAttachmentTokenStart}1')),
        value('新$token'));
    final tail = richContentAttachmentToken(13);
    expect(
        protectRichEditAttachments(value('旧正文$token$tail'),
            value('改后$richContentAttachmentTokenStart$tail')),
        TextEditingValue(
            text: '改后$token$tail',
            selection: TextSelection.collapsed(offset: 2 + token.length)));
  });

  test('旧媒体原址保留，新增附件失败重试只上传未完成项', () async {
    final uploads = RichMessageEditUploads();
    final original = RichContentDraft.fromMessage(const RichContentMessage([
      RichImageBlock('https://example.com/i'),
      RichFileBlock('https://example.com/v', '视频.mp4', 20, 'video/mp4',
          videoDuration: 11, thumbnailUrl: 'https://example.com/cover'),
      file,
    ]));
    final draft = RichContentDraft(blocks: [
      ...original.blocks,
      for (final id in [3, 4])
        RichContentDraftAttachmentBlock(id,
            attachment: RichContentLocalAttachment(
                type: RichContentAttachmentType.file,
                localPath: '/tmp/$id.pdf',
                fileName: '$id.pdf',
                fileSize: 25,
                mimeType: 'application/pdf')),
    ]);
    final calls = <String>[];
    Future<RichContentDraft> submit() =>
        uploads.prepare(draft, (attachment) async {
          calls.add(attachment.fileName);
          if (calls.length == 2) throw StateError('断网');
          return 'https://example.com/${attachment.fileName}';
        }, checkCurrent: () {});
    await expectLater(submit(), throwsStateError);
    final ready = await submit();
    expect(calls, ['3.pdf', '4.pdf', '4.pdf']);
    final result = ready.toMessage()!;
    expect((result.blocks.first as RichImageBlock).width, isNull);
    final video = result.blocks[1] as RichFileBlock;
    expect(video.videoDuration, 11);
    expect(video.thumbnailUrl, 'https://example.com/cover');
    expect(
        (result.blocks.last as RichFileBlock).url, 'https://example.com/4.pdf');
    expect(result.toCustomData(preserveLegacyDimensions: true),
        isNot(contains('/tmp/')));
  });

  test('编辑会话失效后停止后续附件上传', () async {
    final gate = Completer<String>();
    var active = true;
    var calls = 0;
    final draft = RichContentDraft(blocks: [
      for (final i in [1, 2])
        RichContentDraftAttachmentBlock(i,
            attachment: RichContentLocalAttachment(
                type: RichContentAttachmentType.file,
                localPath: '/tmp/$i',
                fileName: '$i',
                fileSize: 1,
                mimeType: 'text/plain')),
    ]);
    final pending = RichMessageEditUploads().prepare(draft, (_) {
      calls++;
      return gate.future;
    }, checkCurrent: () {
      if (!active) throw StateError('编辑已结束');
    });
    active = false;
    gate.complete('https://example.com/uploaded');
    await expectLater(pending, throwsStateError);
    expect(calls, 1);
  });
}
