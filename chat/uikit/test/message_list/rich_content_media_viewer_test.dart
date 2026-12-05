import 'dart:async';
import 'dart:io';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart' show Toast;
import 'package:tencent_chat_uikit/src/image_viewer/image_element.dart';
import 'package:tencent_chat_uikit/src/image_viewer/image_viewer_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/big_file_message.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/custom_message_widget.dart';
import 'package:tencent_chat_uikit/src/video_player/video_player_widget.dart';
import 'package:tencent_chat_uikit/src/video_player/video_player.dart';
import 'package:app_ui/app_ui.dart' show AppVideoLoadingIndicator;

const image1 = 'https://example.com/one.png';
const image2 = 'https://example.com/two.png';
const cover = 'https://example.com/cover.png';
const video = 'https://example.com/movie.mp4';
const content = RichContentMessage([
  RichTextBlock('媒体说明'),
  RichImageBlock(image1, 160, 90),
  RichFileBlock(video, 'movie.mp4', 123, 'video/mp4',
      thumbnailUrl: cover, width: 160, height: 90),
  RichFileBlock('https://example.com/a.pdf', 'a.pdf', 12, 'application/pdf'),
  RichImageBlock(image2, 160, 90),
]);

void main() {
  Future<void> mount(WidgetTester tester,
      {Future<String> Function(BigFileMessage)? download,
      Future<String?> Function(BigFileMessage)? findCachedVideo,
      RichContentMessage messageContent = content}) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
    });
    for (final url in [image1, image2, cover]) {
      final image =
          await tester.runAsync(() => createTestImage(width: 160, height: 90));
      cache.putIfAbsent(
          CachedNetworkImageProvider(url),
          () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: image!))));
      // 气泡使用缩小解码缓存，全屏预览仍单独保留原尺寸缓存。
      final scale = tester.view.devicePixelRatio * 1.5;
      final thumbnail = ResizeImage(CachedNetworkImageProvider(url),
          width: (200 * scale).ceil(),
          height: (112.5 * scale).ceil(),
          policy: ResizeImagePolicy.fit);
      cache.putIfAbsent(
          await thumbnail.obtainKey(ImageConfiguration.empty),
          () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: image!.clone()))));
    }
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CustomMessageWidget(
      message: MessageInfo(
          msgID: 'rich',
          messageType: MessageType.custom,
          messagePayload:
              CustomMessagePayload(customData: messageContent.toCustomData())),
      isSelf: false,
      maxWidth: 320,
      config: ChatMessageListConfig(
          fileDownloader: download, findCachedVideo: findCachedVideo),
    ))));
    await tester.pumpAndSettle();
  }

  test('预览资源标识往返兼容普通媒体，缺省时仍按原封面路径处理', () {
    const original = ImageElement(type: 1, imagePath: '/tmp/cover.jpg');
    expect(original.toMap().containsKey('mediaId'), isFalse);
    expect(
        ImageElement.fromMap(original.toMap()).resourceKey, '/tmp/cover.jpg');
    const rich = ImageElement(type: 1, imagePath: '', mediaId: video);
    final restored = ImageElement.fromMap(rich.toMap());
    expect(restored, rich);
    expect(restored.resourceKey, video);
    const fallback =
        ImageElement(type: 0, imagePath: image1, fallbackImagePaths: [image2]);
    expect(ImageElement.fromMap(fallback.toMap()), fallback);
  });

  testWidgets('选中图片已有预览地址时，等待相邻媒体期间不显示历史加载提示', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(cache.clear);
    final image = (await tester.runAsync(createTestImage))!;
    cache.putIfAbsent(
      const CachedNetworkImageProvider(image1),
      () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image))),
    );

    for (final waitingForImage in [false, true]) {
      final updates = StreamController<List<ImageElement>>();
      await tester.pumpWidget(MaterialApp(
        home: ImageViewerWidget(
          key: ValueKey(waitingForImage),
          imageElements: [
            ImageElement(
              type: 0,
              mediaId: 'selected-image',
              imagePath: waitingForImage ? '' : image1,
            ),
          ],
          imageUpdates: updates.stream,
          onEventTriggered: (_, complete) => complete(null),
        ),
      ));
      await tester.pump();
      expect(find.text('loading...'),
          waitingForImage ? findsOneWidget : findsNothing);

      updates.add(const [
        ImageElement(type: 0, imagePath: image1, mediaId: 'selected-image'),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('loading...'), findsNothing);
      await updates.close();
    }
  });

  testWidgets('本机大图缺失时显示备用图，左右滑动定位其他照片', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(cache.clear);
    for (final url in [image1, image2]) {
      final image = await tester.runAsync(() => createTestImage());
      cache.putIfAbsent(
          CachedNetworkImageProvider(url),
          () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: image!))));
    }
    await tester.pumpWidget(MaterialApp(
        home: ImageViewerWidget(
      imageElements: const [
        ImageElement(type: 0, imagePath: '', fallbackImagePaths: [image1]),
        ImageElement(type: 0, imagePath: image2),
      ],
      onEventTriggered: (_, complete) => complete(null),
    )));
    await tester.pumpAndSettle();
    Finder picture(String url) => find.byWidgetPredicate((widget) =>
        widget is Image && widget.image == CachedNetworkImageProvider(url));
    expect(picture(image1).hitTestable(), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(picture(image2).hitTestable(), findsOneWidget);
  });

  testWidgets('多个无封面视频按资源区分，下载失败可重试且关闭后的失败不再提示', (tester) async {
    const second = 'https://example.com/second.mp4';
    final requested = <String>[];
    final pending = Completer<String>();
    await mount(tester,
        findCachedVideo: (_) async => null,
        messageContent: const RichContentMessage([
          RichFileBlock(video, 'one.mp4', 1, 'video/mp4',
              width: 160, height: 90),
          RichFileBlock(second, 'second.mp4', 2, 'video/mp4',
              width: 160, height: 90),
        ]),
        download: (file) {
          requested.add(file.url);
          if (requested.length == 1) return Future.error(StateError('下载失败'));
          return pending.future;
        });
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.video.${second.hashCode}'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.download).hitTestable());
    await tester.pumpAndSettle();
    expect(requested, [second]);
    expect(find.text('视频下载失败，请重试'), findsOneWidget);
    Toast.hide();
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.download).hitTestable());
    await tester.pump();
    expect(requested, [second, second]);
    Navigator.of(tester.element(find.byType(ImageViewerWidget))).pop();
    await tester.pumpAndSettle();
    pending.completeError(StateError('迟到的失败'));
    await tester.pump();
    expect(find.text('视频下载失败，请重试'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击富文本中的第二张图片进入共用预览器，顺序忽略文字文件且支持双击缩放', (tester) async {
    await mount(tester);
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.image.${image2.hashCode}'));
    await tester.pumpAndSettle();
    final viewer =
        tester.widget<ImageViewerWidget>(find.byType(ImageViewerWidget));
    expect(viewer.initialIndex, 2);
    expect(viewer.imageElements.map((e) => e.type), [0, 1, 0]);
    expect(
        viewer.imageElements.map((e) => e.imagePath), [image1, cover, image2]);
    final picture = find.descendant(
        of: find.byType(ImageViewerWidget),
        matching: find.byWidgetPredicate((widget) =>
            widget is Image &&
            widget.image == const CachedNetworkImageProvider(image2)));
    expect(picture, findsOneWidget);
    final before = tester.getRect(picture).width;
    await tester.tap(picture);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(picture);
    await tester.pumpAndSettle();
    expect(tester.getRect(picture).width, greaterThan(before));
    await tester.tap(picture);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerWidget), findsNothing);
    expect(find.text('媒体说明', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('双指放大和拖动图片后，单点仍能关闭预览', (tester) async {
    final semantics = tester.ensureSemantics();
    await mount(tester);
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.image.${image2.hashCode}'));
    await tester.pumpAndSettle();

    final dismiss = find.bySemanticsIdentifier('tim.image_viewer.dismiss');
    final picture = find.descendant(
        of: dismiss,
        matching: find.byWidgetPredicate((widget) =>
            widget is Image &&
            widget.image == const CachedNetworkImageProvider(image2)));
    final before = tester.getRect(picture).width;
    final center = tester.getCenter(dismiss);
    // 两个指针先越过缩放阈值，再继续拉开，确保实际触发缩放更新。
    final left = await tester.startGesture(center - const Offset(40, 0));
    final right = await tester.startGesture(center + const Offset(40, 0));
    await left.moveBy(const Offset(-40, 0));
    await right.moveBy(const Offset(40, 0));
    await left.moveBy(const Offset(-50, 0));
    await right.moveBy(const Offset(50, 0));
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(picture).width, greaterThan(before));

    await tester.dragFrom(center, const Offset(0, 70));
    await tester.pumpAndSettle();
    expect(dismiss, findsOneWidget);
    expect(
      tester
          .getSemantics(dismiss)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );

    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerWidget), findsNothing);
    semantics.dispose();
  });

  testWidgets('点击富文本视频进入同一预览器，下载成功交给单独视频消息的播放器', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final directory = Directory.systemTemp.createTempSync('rich-video-test-');
    addTearDown(() => directory.deleteSync(recursive: true));
    // 此处走不依赖原生解码的测试平台，写入实际文件覆盖下载结果校验。
    final local = File('${directory.path}/downloaded-video.mp4')
      ..writeAsBytesSync(List.filled(123, 1));
    final pending = Completer<String>();
    BigFileMessage? requested;
    await mount(tester, download: (file) {
      requested = file;
      return pending.future;
    });
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.video.${video.hashCode}'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<ImageViewerWidget>(find.byType(ImageViewerWidget))
            .initialIndex,
        1);
    await tester.tap(find.byIcon(Icons.download));
    await tester.pump();
    expect(find.byType(AppVideoLoadingIndicator), findsOneWidget);
    expect((requested!.url, requested!.name, requested!.size),
        (video, 'movie.mp4', 123));
    pending.complete(local.path);
    await tester.pumpAndSettle();
    final player =
        tester.widget<VideoPlayerWidget>(find.byType(VideoPlayerWidget));
    expect(player.video.localPath, local.path);
    expect(player.video.snapshotUrl, cover);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('已下载的富文本视频查询缓存时保留封面，命中后直接进入自动播放', (tester) async {
    final cached = Completer<String?>();
    final checked = <BigFileMessage>[];
    var downloads = 0;
    await mount(tester, findCachedVideo: (file) {
      checked.add(file);
      return cached.future;
    }, download: (_) async {
      downloads++;
      return '';
    });
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.video.${video.hashCode}'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(AppVideoLoadingIndicator), findsNothing);
    expect(find.byIcon(Icons.download), findsNothing);
    expect(find.byType(VideoPlayerWidget), findsNothing);
    expect(checked.single.url, video);
    expect(checked.single.requirePlayableVideo, isTrue);

    cached.complete('/tmp/cached-video.mp4');
    await tester.pumpAndSettle();
    final player =
        tester.widget<VideoPlayerWidget>(find.byType(VideoPlayerWidget));
    expect(player.video.localPath, '/tmp/cached-video.mp4');
    expect(player.autoPlay, isTrue);
    expect(player.isActive, isTrue);
    expect(find.byIcon(Icons.download), findsNothing);
    expect(downloads, 0);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

  testWidgets('预览补齐前面的历史媒体后，当前视频继续使用同一个播放器', (tester) async {
    final updates = StreamController<List<ImageElement>>();
    addTearDown(updates.close);
    const selected = ImageElement(
      type: 1,
      imagePath: '',
      videoPath: '/tmp/cached-video.mp4',
      mediaId: 'selected-video',
    );
    await tester.pumpWidget(MaterialApp(
      home: ImageViewerWidget(
        imageElements: const [selected],
        imageUpdates: updates.stream,
        onEventTriggered: (_, complete) => complete(null),
      ),
    ));
    final player = find.byType(VideoPlayerWidget);
    final original = tester.state(player);

    // 历史窗口异步补齐后，选中视频从第一个移到第二个位置。
    updates.add(const [
      ImageElement(type: 0, imagePath: '', mediaId: 'older-image'),
      selected,
    ]);
    await tester.pumpAndSettle();
    expect(tester.state(player), same(original));
    expect(tester.widget<VideoPlayerWidget>(player).isActive, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

  testWidgets('当前页的平台播放器接通后自动播放一次，滑离后暂停', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    MethodChannel? player;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (call) async {
      if (call.method == 'create') {
        final id = (call.arguments as Map)['id'];
        player = MethodChannel('tencent_chat_uikit/inline_video_player_$id');
        messenger.setMockMethodCallHandler(player!, (call) async {
          calls.add(call.method);
          return null;
        });
        return 1;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      if (player != null) messenger.setMockMethodCallHandler(player!, null);
    });

    Widget preview({required bool active}) => MaterialApp(
          home: VideoPlayerWidget(
            video: VideoData(localPath: '/tmp/cached-video.mp4'),
            autoPlay: true,
            isActive: active,
          ),
        );
    await tester.pumpWidget(preview(active: false));
    await tester.pump();
    expect(player, isNotNull);
    expect(calls, isEmpty);
    expect(find.byType(AppVideoLoadingIndicator), findsNothing);
    await tester.pumpWidget(preview(active: true));
    expect(calls, ['play']);
    expect(find.byType(AppVideoLoadingIndicator), findsOneWidget);
    await messenger.handlePlatformMessage(
      player!.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onReady', {'duration': 1000}),
      ),
      (_) {},
    );
    await tester.pump();
    expect(find.byType(AppVideoLoadingIndicator), findsNothing);
    await tester.pumpWidget(preview(active: false));
    expect(calls, ['play', 'pause']);
    await tester.pumpWidget(preview(active: true));
    expect(calls, ['play', 'pause']);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('下载过程中关闭预览，迟到结果不得触发已销毁页面更新', (tester) async {
    final pending = Completer<String>();
    await mount(tester, download: (_) => pending.future);
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.video.${video.hashCode}'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.download));
    await tester.pump();
    Navigator.of(tester.element(find.byType(ImageViewerWidget))).pop();
    await tester.pumpAndSettle();
    pending.complete('/tmp/late.mp4');
    await tester.pump();
    expect(find.byType(ImageViewerWidget), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
