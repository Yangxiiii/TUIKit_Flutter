import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart'
    show EmojiManager, EmojiPickerModelItem;
import 'package:tencent_chat_uikit/src/message_input/message_clipboard.dart';
import 'package:tencent_chat_uikit/src/message_input/message_input_config.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('可见选区按原文位置补齐嵌套格式和链接，未选中的标记及文字不带出', () {
    const source = '🙂**甲~乙丙~丁**和[官网](https://example.org) ~~删除~~';
    expect(selectedMessageMarkdown(source, 3, '乙丙丁和官'),
        '**~乙丙~丁**和[官](https://example.org)');
    expect(selectedMessageMarkdown(source, 10, '删'), '~~删~~');
    expect(selectedMessageMarkdown('**重复** *重复*', 3, '重复'), '*重复*');
    expect(selectedMessageMarkdown('**粗体**', 0, '不同'), '不同');
    expect(selectedMessageMarkdown('未闭合**文字', 3, '**文字'), '**文字');
  });

  test('复制图文只写可见文字，保留原文、媒体顺序及封面', () async {
    final source = RichContentMessage(const [
      RichTextBlock('**文字** [官网](https://example.com)'),
      RichImageBlock('https://example.com/image.png', 200, 100),
      RichFileBlock(
        'https://example.com/video.mp4',
        'video.mp4',
        10,
        'video/mp4',
        thumbnailUrl: 'https://example.com/cover.png',
        width: 200,
        height: 100,
        videoDuration: 232,
      ),
    ]);
    final copied = CopiedChatMessage.fromMessage(MessageInfo(
      messagePayload: CustomMessagePayload(customData: source.toCustomData()),
    ))!;
    expect(copied.preview, '文字 官网\n[图片]\n[视频]');
    final attachments = <int, RichContentDraftAttachmentBlock>{};
    var id = 5;
    final fragment = richContentClipboardFragment(
        copied.richDraft!, () => ++id, attachments);
    expect(
        fragment,
        '**文字** [官网](https://example.com)'
        '${richContentAttachmentToken(6)}${richContentAttachmentToken(7)}');
    expect(attachments[6]!.remoteUrl, 'https://example.com/image.png');
    expect(attachments[7]!.thumbnailUrl, 'https://example.com/cover.png');
    expect(attachments[7]!.attachment.durationMs, 232000);
    expect(copied.richDraft!.canSend, isTrue);
  });

  test('腾讯历史媒体缺少尺寸时保留附件，系统预览使用媒体占位', () {
    final photo = CopiedChatMessage.fromMessage(MessageInfo(
      messagePayload:
          ImageMessagePayload(originalImageURL: 'https://example.com/a.png'),
    ))!;
    final video = CopiedChatMessage.fromMessage(MessageInfo(
      messagePayload: VideoMessagePayload(
        videoURL: 'https://example.com/v.mp4',
        videoDuration: 232,
      ),
    ))!;
    expect(photo.preview, '[图片]');
    expect(video.preview, '[视频]');
    expect(photo.richDraft!.toMessage()!.blocks.single, isA<RichImageBlock>());
    final restored = RichContentDraft.tryParsePersisted(
        photo.richDraft!.toPersistedString());
    expect(restored?.canSend, isTrue);
    final copiedVideo =
        video.richDraft!.toMessage()!.blocks.single as RichFileBlock;
    expect(copiedVideo.videoDuration, 232);
  });

  test('复制预览里的富文本媒体后只恢复选中的附件及其元数据', () {
    const photo = RichImageBlock('https://example.com/selected.png', 220, 110);
    const video = RichFileBlock(
      'https://example.com/selected.mp4',
      'selected.mp4',
      10,
      'video/mp4',
      thumbnailUrl: 'https://example.com/cover.png',
      videoDuration: 42,
    );
    const source = RichContentMessage([
      RichTextBlock('保留在原消息的正文'),
      RichImageBlock('https://example.com/other.png', 100, 100),
      photo,
      video,
    ]);
    final message = MessageInfo(
      messagePayload: CustomMessagePayload(
          customData: source.toCustomData(preserveLegacyDimensions: true)),
    );

    for (final (selected, visible) in [(photo, '[图片]'), (video, '[视频]')]) {
      final copied =
          CopiedChatMessage.fromMessage(message, selectedBlock: selected)!;
      expect(copied.preview, visible);
      expect(copied.atUserIds, isEmpty);
      final attachments = <int, RichContentDraftAttachmentBlock>{};
      final pasted =
          richContentClipboardFragment(copied.richDraft!, () => 1, attachments);
      expect(pasted, richContentAttachmentToken(1));
      final attachment = attachments.values.single;
      if (selected is RichImageBlock) {
        expect(attachment.remoteUrl, selected.url);
        expect((attachment.attachment.width, attachment.attachment.height),
            (220, 110));
      } else {
        expect(attachment.remoteUrl, video.url);
        expect(attachment.thumbnailUrl, video.thumbnailUrl);
        expect(attachment.attachment.durationMs, 42000);
      }
    }
  });

  test('编辑器选区只向系统写入可见文字和标签，应用内按顺序重建图片与视频', () {
    EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: const [
      EmojiPickerModelItem(
          name: '[ZDEmoji_Like]',
          label: '点赞',
          path: 'call_assets/handsfree_on.png'),
    ]);
    addTearDown(() =>
        EmojiManager.configure(assetPackage: 'tuikit_atomic_x', emojis: []));
    const source = RichContentMessage([
      RichTextBlock('**前**[ZDEmoji_Like]'),
      RichImageBlock('https://example.com/image.png', 160, 100),
      RichTextBlock('[官网](https://example.com)'),
      RichFileBlock('https://example.com/video.mp4', 'a.mp4', 10, 'video/mp4',
          thumbnailUrl: 'https://example.com/cover.jpg', videoDuration: 42),
    ]);
    final draft = RichContentDraft.fromMessage(source);
    final original = <int, RichContentDraftAttachmentBlock>{};
    var id = 1;
    final selection = richContentClipboardFragment(draft, () => ++id, original);
    final copied = CopiedChatMessage.fromEditorSelection(selection, original)!;
    expect(copied.preview, '前[点赞]\n[图片]\n官网\n[视频]');
    final pasted = <int, RichContentDraftAttachmentBlock>{};
    id = 20;
    final restored =
        richContentClipboardFragment(copied.richDraft!, () => ++id, pasted);
    expect(
        restored,
        '**前**[ZDEmoji_Like]${richContentAttachmentToken(21)}'
        '[官网](https://example.com)${richContentAttachmentToken(22)}');
    expect(pasted[21]!.remoteUrl, 'https://example.com/image.png');
    expect(pasted[22]!.thumbnailUrl, 'https://example.com/cover.jpg');
    expect(pasted[22]!.attachment.durationMs, 42000);
    expect(
      CopiedChatMessage.fromEditorSelection(selection, {
        ...original,
        2: original[2]!.copyWith(status: RichContentAttachmentStatus.preparing),
      }),
      isNull,
    );

    const localImage = RichContentDraftAttachmentBlock(5,
        attachment: RichContentLocalAttachment(
          type: RichContentAttachmentType.image,
          localPath: '/draft/image.png',
          fileName: 'image.png',
          fileSize: 10,
          mimeType: 'image/png',
          width: 160,
          height: 100,
        ));
    final local = CopiedChatMessage.fromEditorSelection(
        richContentAttachmentToken(5), {5: localImage})!;
    expect(local.preview, '[图片]');
    expect(local.richDraft!.blocks.single, same(localImage));
    expect(CopiedChatMessage.fromEditorSelection(' 前后  ', {})!.preview,
        ' 前后  ');
  });

  testWidgets('视频信息超时后可重新粘贴，尺寸缺一项时保留原比例', (tester) async {
    const channel = MethodChannel('tencent_chat_uikit/video_frame');
    final messenger = tester.binding.defaultBinaryMessenger;
    final timedOut = Completer<Map<String, int>>();
    var requests = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      requests++;
      if (requests == 1) return timedOut.future;
      return {'width': 1080, 'durationMs': 65000};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const content = RichContentMessage([
      RichFileBlock('https://example.com/a.mp4', 'a.mp4', 10, 'video/mp4',
          width: 320, height: 240, videoDuration: 20),
    ]);
    final draft = RichContentDraft.fromMessage(content);
    final attachments = <int, RichContentDraftAttachmentBlock>{};
    final results = <RichContentDraftAttachmentBlock>[];
    var nextId = 0;
    void paste() {
      final text = richContentClipboardFragment(
          draft, () => ++nextId, attachments);
      refreshPastedVideoMetadata(text, attachments, (_, result) {
        results.add(result);
      });
    }

    paste();
    await tester.pump(const Duration(seconds: 9));
    // 第一次读取超时后才返回，迟到的数据不能写入草稿。
    timedOut.complete({'width': 1080, 'height': 1920, 'durationMs': 5000});
    await tester.pump();
    expect(results, isEmpty);

    paste();
    await tester.pump();
    expect(requests, 2);
    final video = results.single.attachment;
    expect((video.width, video.height, video.durationMs), (320, 240, 65000));
  });

  test('只匹配完整的纯富文本预览，并替换格式工具条新增的标签', () async {
    const channel = MethodChannel('tencent_chat_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final message = CopiedChatMessage.fromMessage(MessageInfo(
      messagePayload: TextMessagePayload(text: '*斜体*'),
    ))!;
    await MessageClipboard.copy(message, 'c2c_test');

    const before = TextEditingValue(
      text: '前删后',
      selection: TextSelection(baseOffset: 1, extentOffset: 2),
    );
    const submitted = TextEditingValue(
      text: '前斜体后',
      selection: TextSelection.collapsed(offset: 3),
    );
    const applied = TextEditingValue(
      text: '前**斜体**后',
      selection: TextSelection.collapsed(offset: 5),
    );
    final range =
        MessageClipboard.richPreviewSelection(before, submitted, applied);
    expect(range?.textInside(applied.text), '**斜体**');
    expect(
      MessageClipboard.richPreviewSelection(
        before,
        submitted.copyWith(composing: const TextRange(start: 1, end: 3)),
        applied,
      ),
      isNull,
    );
  });

  test('同名外部剪贴板条目无法还原先前复制的附件', () async {
    const channel = MethodChannel('tencent_chat_uikit');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    String? token;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'writeMessageClipboard') {
        expect(call.arguments['text'], '[图片]');
        expect(
            (call.arguments as Map).keys, unorderedEquals(['text', 'token']));
        token = call.arguments['token'] as String;
        return null;
      }
      return token;
    });

    final copied = CopiedChatMessage.fromMessage(MessageInfo(
      messagePayload:
          ImageMessagePayload(originalImageURL: 'https://example.com/a.png'),
    ))!;
    await MessageClipboard.copy(copied, 'group_example');
    expect((await MessageClipboard.read('group_example'))!.sameConversation,
        isTrue);
    expect((await MessageClipboard.read('group_other'))!.sameConversation,
        isFalse);
    token = null;
    expect(await MessageClipboard.read('group_example'), isNull);
  });

  test('成员匹配支持空格昵称和末尾提及，同名成员降级为普通文本', () {
    expect(
        matchCopiedMentions('请找 @Alex Chen', {
          'alex': {'Alex Chen'},
        }).single.startIndex,
        3);
    expect(
        matchCopiedMentions('@小明 ', {
          'a': {'小明'},
          'b': {'小明'},
        }),
        isEmpty);
  });
}
