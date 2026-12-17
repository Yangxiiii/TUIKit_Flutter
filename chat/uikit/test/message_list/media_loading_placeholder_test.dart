import 'dart:async';
import 'dart:io';

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/chat_media_placeholder.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/image_viewer_manager.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/custom_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/image_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/video_message_widget.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_input/widget/rich_content_editor_sheet.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text_field/extended_text_field.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('同一历史预览窗口中表情先使用原图，普通图片仍优先标准大图', () async {
    MessageInfo image(String id) => MessageInfo(
          msgID: id,
          messageType: MessageType.image,
          messagePayload: ImageMessagePayload(
            originalImageURL: 'https://img.test/$id.webp',
            largeImageURL: 'https://img.test/$id.jpg',
          ),
        );
    final ordinary = image('picture');
    final manager = ImageViewerDataManager(
      currentMessage: ordinary,
      conversationID: 'test',
      presetMediaMessages: [ordinary, image('sticker')],
      stickerImageExtent: (msg) => msg.msgID == 'sticker' ? 96 : null,
    );
    addTearDown(manager.dispose);
    final media = (await manager.loadInitialData()).mediaElements;
    expect(media.first.imagePath, 'https://img.test/picture.jpg');
    expect(media.last.imagePath, 'https://img.test/sticker.webp');
    expect(media.last.fallbackImagePaths,
        contains('https://img.test/sticker.jpg'));
  });

  testWidgets('编辑器图片和视频均使用灰底进度环，并支持整体删除', (tester) async {
    for (final type in AlbumMediaType.values) {
      final key = GlobalKey<RichContentEditorSheetState>();
      await tester.pumpWidget(MaterialApp(
        theme: AppThemeFactory.create(
            const AppNormalColorScheme(), Brightness.light),
        home: Scaffold(
            body: RichContentEditorSheet(
                key: key,
                conversationName: '测试',
                initialDraft: const RichContentDraft(),
                canUploadAttachments: true,
                onSend: (_) async => false)),
      ));
      await tester.pump();
      key.currentState!
          .beginMediaPreparation(AlbumMedia(id: 1, mediaType: type));
      await tester.pump();
      final placeholder = find.byType(ChatMediaPlaceholder);
      expect(placeholder, findsOneWidget);
      expect(tester.widget<ChatMediaPlaceholder>(placeholder).image, isNull);
      expect(find.byType(AppImageLoadingPlaceholder), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(key.currentState!.canSend, isFalse);
      final rect = tester.getRect(placeholder);
      expect(rect.width, lessThanOrEqualTo(120));
      expect(rect.height, lessThanOrEqualTo(160));
      tester
          .widget<ExtendedTextField>(
              find.byKey(const Key('rich_content_text_1')))
          .controller!
          .clear();
      await tester.pump();
      expect(placeholder, findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('图片和视频首帧前显示同款灰底，视频保留播放入口', (tester) async {
    final decoded =
        (await tester.runAsync(() => createTestImage(width: 64, height: 32)))!;
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
      decoded.dispose();
    });
    const config =
        ChatMessageListConfig(alignment: 'right', enableReadReceipt: false);
    for (final kind in [
      'plain_image',
      'plain_video',
      'rich_image',
      'rich_video'
    ]) {
      final video = kind.endsWith('video');
      final rich = kind.startsWith('rich');
      final url = 'https://example.com/$kind.png';
      final path = '/tmp/$kind.png';
      final scale = tester.view.devicePixelRatio * 1.5;
      final ImageProvider provider = rich
          ? ResizeImage(CachedNetworkImageProvider(url),
              width: (256 * scale).ceil(),
              height: (128 * scale).ceil(),
              policy: ResizeImagePolicy.fit)
          : video
              ? NetworkImage(url)
              : FileImage(File(path));
      final frame = Completer<ImageInfo>();
      // 缓存中预置尚未完成的首帧，避免真实网络或文件 IO 干扰加载状态。
      cache.putIfAbsent(await provider.obtainKey(ImageConfiguration.empty),
          () => OneFrameImageStreamCompleter(frame.future));
      final message = MessageInfo(
          msgID: kind,
          messageType: rich
              ? MessageType.custom
              : video
                  ? MessageType.video
                  : MessageType.image,
          messagePayload: rich
              ? CustomMessagePayload(
                  customData: RichContentMessage([
                  if (video)
                    RichFileBlock('https://example.com/video.mp4', 'video.mp4',
                        1, 'video/mp4',
                        thumbnailUrl: url, width: 64, height: 32)
                  else
                    RichImageBlock(url, 64, 32),
                ]).toCustomData())
              : video
                  ? VideoMessagePayload(
                      videoSnapshotURL: url,
                      videoSnapshotWidth: 64,
                      videoSnapshotHeight: 32)
                  : ImageMessagePayload(
                      originalImagePath: path,
                      originalImageWidth: 64,
                      originalImageHeight: 32));
      final Widget bubble = rich
          ? CustomMessageWidget(
              message: message, isSelf: false, maxWidth: 400, config: config)
          : video
              ? VideoMessageWidget(
                  message: message,
                  conversationID: 'c2c_test',
                  isSelf: false,
                  maxWidth: 400,
                  config: config)
              : ImageMessageWidget(
                  message: message,
                  conversationID: 'c2c_test',
                  isSelf: false,
                  maxWidth: 400,
                  config: config);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));
      await tester.pump();
      final loading = find.byType(ChatMediaPlaceholder);
      expect(loading, findsOneWidget, reason: kind);
      expect(tester.widget<ChatMediaPlaceholder>(loading).image, isNull,
          reason: kind);
      final rect = tester.getRect(loading);
      expect(rect.width, greaterThan(0));
      expect(rect.height, greaterThan(0));
      final spinner = find.descendant(
        of: loading,
        matching: find.byType(CircularProgressIndicator),
      );
      final fill = find.descendant(
        of: loading,
        matching: find.byType(ColoredBox),
      );
      expect(tester.widget<ColoredBox>(fill).color, const Color(0xFF8E8E99));
      if (video) {
        expect(spinner, findsNothing);
        expect(find.byIcon(rich ? AppIcons.videoPlay : Icons.play_arrow),
            findsOneWidget);
      } else {
        expect(tester.getRect(spinner).center, rect.center);
        expect(tester.widget<CircularProgressIndicator>(spinner).color,
            Colors.white);
      }
      frame.complete(ImageInfo(image: decoded.clone()));
      await tester.pumpAndSettle();
      expect(loading, findsNothing, reason: kind);
      expect(find.byType(RawImage), findsWidgets);
      if (video) {
        expect(find.byIcon(rich ? AppIcons.videoPlay : Icons.play_arrow),
            findsOneWidget);
      } else {
        expect(tester.getRect(find.byType(RawImage)), rect);
      }
      expect(tester.takeException(), isNull, reason: kind);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('本机与远端媒体展示失败时，灰底尺寸不变且居中显示对应字形', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
    });
    const config = ChatMessageListConfig(enableReadReceipt: false);
    for (final (kind, local, rich, video) in [
      ('local_image', true, false, false),
      ('remote_image', false, false, false),
      ('rich_image', false, true, false),
      ('remote_video', false, false, true),
    ]) {
      final url = 'https://example.com/$kind.png';
      final path = '/tmp/$kind.png';
      final scale = tester.view.devicePixelRatio * 1.5;
      final ImageProvider provider = rich
          ? ResizeImage(CachedNetworkImageProvider(url),
              width: (256 * scale).ceil(),
              height: (128 * scale).ceil(),
              policy: ResizeImagePolicy.fit)
          : local
              ? FileImage(File(path))
              : NetworkImage(url);
      // 由测试控制首帧失败，覆盖断网和坏文件而无需真实网络或缓存文件。
      final frame = Completer<ImageInfo>();
      cache.putIfAbsent(await provider.obtainKey(ImageConfiguration.empty),
          () => OneFrameImageStreamCompleter(frame.future));
      final message = MessageInfo(
        msgID: kind,
        messageType: rich
            ? MessageType.custom
            : video
                ? MessageType.video
                : MessageType.image,
        messagePayload: rich
            ? CustomMessagePayload(
                customData: RichContentMessage([RichImageBlock(url, 64, 32)])
                    .toCustomData(),
              )
            : video
                ? VideoMessagePayload(
                    videoSnapshotURL: url,
                    videoSnapshotWidth: 64,
                    videoSnapshotHeight: 32,
                  )
                : ImageMessagePayload(
                    originalImagePath: local ? path : null,
                    originalImageURL: local ? null : url,
                    originalImageWidth: 64,
                    originalImageHeight: 32,
                  ),
      );
      final bubble = rich
          ? CustomMessageWidget(
              message: message, isSelf: false, maxWidth: 400, config: config)
          : video
              ? VideoMessageWidget(
                  message: message,
                  conversationID: 'c2c_test',
                  isSelf: false,
                  maxWidth: 400,
                  config: config,
                )
              : ImageMessageWidget(
                  message: message,
                  conversationID: 'c2c_test',
                  isSelf: false,
                  maxWidth: 400,
                  config: config,
                  localOnly: local,
                );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));
      final placeholder = find.byType(ChatMediaPlaceholder);
      final bounds = tester.getRect(placeholder);
      final failure =
          find.byIcon(video ? AppIcons.videoLoadFail : AppIcons.imgLoadFail);
      expect(failure, findsNothing, reason: kind);

      // 失败图标接替加载指示或播放图标，气泡和灰底占用相同区域。
      frame.completeError(StateError('模拟媒体无法解码'));
      await tester.pumpAndSettle();
      expect(failure, findsOneWidget, reason: kind);
      expect(tester.getRect(placeholder), bounds, reason: kind);
      expect(tester.getCenter(failure), bounds.center, reason: kind);
      final background = find.descendant(
        of: placeholder,
        matching: find.byType(ColoredBox),
      );
      expect(
          tester.widget<ColoredBox>(background).color, const Color(0xFFE5E5EA));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.play_arrow), findsNothing);
      expect(tester.takeException(), isNull, reason: kind);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  testWidgets('视频本地封面解码失败后，仍可回退到远端封面', (tester) async {
    final directory = Directory.systemTemp.createTempSync('chat-broken-cover-');
    final file = File('${directory.path}/cover.png')..writeAsBytesSync([1]);
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
      directory.deleteSync(recursive: true);
    });
    const url = 'https://example.com/video-recovery.png';
    final frame = Completer<ImageInfo>();
    const provider = NetworkImage(url);
    // 保持远端封面加载中，直到确认本机文件的重试已进入回退分支。
    cache.putIfAbsent(await provider.obtainKey(ImageConfiguration.empty),
        () => OneFrameImageStreamCompleter(frame.future));
    final message = MessageInfo(
      msgID: 'recover-cover',
      messageType: MessageType.video,
      messagePayload: VideoMessagePayload(
        videoSnapshotPath: file.path,
        videoSnapshotURL: url,
        videoSnapshotWidth: 64,
        videoSnapshotHeight: 32,
      ),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: VideoMessageWidget(
          message: message,
          conversationID: 'c2c_test',
          isSelf: false,
          maxWidth: 400,
          config: const ChatMessageListConfig(enableReadReceipt: false),
        ),
      ),
    ));
    final remote = find.byWidgetPredicate(
      (widget) => widget is Image && widget.image == provider,
    );
    // 真实文件与引擎解码在测试时钟之外完成，逐帧等待回退的图片组件。
    for (var attempt = 0;
        attempt < 50 && remote.evaluate().isEmpty;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(remote, findsOneWidget);
    final failure = find.byIcon(AppIcons.videoLoadFail);
    expect(failure, findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);

    final decoded =
        (await tester.runAsync(() => createTestImage(width: 64, height: 32)))!;
    frame.complete(ImageInfo(image: decoded));
    await tester.pumpAndSettle();
    expect(failure, findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
