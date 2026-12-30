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
import 'package:tencent_chat_uikit/src/image_viewer/image_viewer.dart';
import 'package:tencent_chat_uikit/src/image_viewer/image_viewer_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/big_file_message.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_types/custom_message_widget.dart';
import 'package:tencent_chat_uikit/src/video_player/inline_video_player.dart';
import 'package:tencent_chat_uikit/src/video_player/video_player_widget.dart';
import 'package:tencent_chat_uikit/src/video_player/video_player.dart';
import 'package:app_ui/app_ui.dart' show AppDialog, AppVideoLoadingIndicator;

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
      ChatImagePreviewToolbarBuilder? previewToolbar,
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
    final message = MessageInfo(
        msgID: 'rich',
        messageType: MessageType.custom,
        messagePayload:
            CustomMessagePayload(customData: messageContent.toCustomData()));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CustomMessageWidget(
      message: message,
      isSelf: false,
      maxWidth: 320,
      conversationMedia: previewToolbar == null
          ? null
          : (
              conversationId: 'c2c_peer',
              presetMessages: [message],
              loadOlderMedia: null,
            ),
      config: ChatMessageListConfig(
          fileDownloader: download,
          findCachedVideo: findCachedVideo,
          imagePreviewToolbar: previewToolbar),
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

  for (final fromSheet in [false, true]) {
    final source = fromSheet ? '转发浮层' : '聊天窗口';
    testWidgets('$source · 媒体预览仅原地淡入一次，关闭后保留原入口', (tester) async {
      // 固定图片首帧，避免网络和解码耗时干扰转场采样。
      final cache = PaintingBinding.instance.imageCache;
      addTearDown(cache.clear);
      final image = (await tester.runAsync(createTestImage))!;
      cache.putIfAbsent(
        const CachedNetworkImageProvider(image1),
        () =>
            OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image))),
      );
      await tester.pumpWidget(MaterialApp(
        builder: AppDialog.init(),
        navigatorObservers: [AppDialog.observer],
        home: const Scaffold(body: Text('聊天窗口')),
      ));

      // 全局转发浮层在应用导航栈外，须通过真实入口验证外层没有附加滑入。
      if (fromSheet) {
        unawaited(AppDialog.showSheet<void>(child: Text(source)));
        await tester.pumpAndSettle();
      }
      final origin = tester.element(find.text(source));
      expect(Navigator.maybeOf(origin) == null, fromSheet);
      final closed = ImageViewer.view(
        origin,
        imageElements: const [ImageElement(type: 0, imagePath: image1)],
        initialIndex: 0,
        onEventTriggered: (_, complete) => complete(null),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 只统计仍在改变透明度的祖先，避免将已完全显示的宿主路由计入转场。
      final viewer = find.byType(ImageViewerWidget);
      final fades =
          find.ancestor(of: viewer, matching: find.byType(FadeTransition));
      Iterable<double> fading() => tester
          .widgetList<FadeTransition>(fades)
          .map((fade) => fade.opacity.value)
          .where((opacity) => opacity < 1);
      expect(fading(), [closeTo(.5, .01)]);
      final halfway = tester.getRect(viewer);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(viewer), halfway);
      expect(fading(), isEmpty);

      // 等待单击判定完成，确保只关闭媒体，外层转发内容仍可操作。
      await tester.tap(find.bySemanticsIdentifier('tim.image_viewer.dismiss'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(viewer, findsNothing);
      await closed;
      expect(find.text(source).hitTestable(), findsOneWidget);
      if (fromSheet) {
        unawaited(AppDialog.dismiss<void>());
        await tester.pumpAndSettle();
      }
    });
  }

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
          actionBarBuilder: (_, __) => const Text('图片操作'),
          onEventTriggered: (_, complete) => complete(null),
        ),
      ));
      await tester.pump();
      expect(find.text('loading...'),
          waitingForImage ? findsOneWidget : findsNothing);
      expect(find.text('加载失败，稍后重试'), findsNothing);
      if (waitingForImage) expect(find.text('图片操作'), findsNothing);

      updates.add(const [
        ImageElement(type: 0, imagePath: image1, mediaId: 'selected-image'),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('loading...'), findsNothing);
      expect(find.text('图片操作'), findsOneWidget);
      await updates.close();
    }
  });

  testWidgets('首张图片未取得地址时等待查询结束，空结果或错误只保留失败提示', (tester) async {
    for (final result in ['无地址', '空列表', '异常', '无结果结束']) {
      final updates = StreamController<List<ImageElement>>();
      const initial = ImageElement(type: 0, imagePath: '', mediaId: 'pending');
      await tester.pumpWidget(MaterialApp(
        home: ImageViewerWidget(
          key: ValueKey(result),
          imageElements: const [initial],
          imageUpdates: updates.stream,
          actionBarBuilder: (_, __) => const Text('图片操作'),
          onEventTriggered: (_, complete) => complete(null),
        ),
      ));
      await tester.pump();
      expect(find.text('loading...'), findsOneWidget);
      expect(find.byIcon(Icons.image), findsNothing);
      expect(find.text('加载失败，稍后重试'), findsNothing);
      expect(find.text('图片操作'), findsNothing);

      // SDK 可能只回填消息标识，也可能在返回任何地址之前结束。
      switch (result) {
        case '无地址':
          updates.add(const [initial]);
        case '空列表':
          updates.add(const []);
        case '异常':
          updates.addError(const SocketException('离线'));
        case '无结果结束':
          await updates.close();
      }
      await tester.pumpAndSettle();
      expect(find.text('loading...'), findsNothing);
      expect(find.text('图片操作'), findsNothing);
      expect(find.text('加载失败，稍后重试'), findsOneWidget);
      if (!updates.isClosed) await updates.close();
    }
  });

  testWidgets('同一消息换图后等待新首帧，迟到的旧图和相邻图不能恢复工具栏', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
    });
    final updates = StreamController<List<ImageElement>>();
    addTearDown(updates.close);
    final first = Completer<ImageInfo>();
    final second = Completer<ImageInfo>();
    cache.putIfAbsent(const CachedNetworkImageProvider(image1),
        () => OneFrameImageStreamCompleter(first.future));
    cache.putIfAbsent(const CachedNetworkImageProvider(image2),
        () => OneFrameImageStreamCompleter(second.future));
    const old = ImageElement(type: 0, imagePath: image1, mediaId: 'photo');
    const current = ImageElement(type: 0, imagePath: image2, mediaId: 'photo');
    const missing = ImageElement(type: 0, imagePath: '', mediaId: 'missing');
    var loadingHistory = false;
    await tester.pumpWidget(MaterialApp(
      home: ImageViewerWidget(
        imageElements: const [old],
        imageUpdates: updates.stream,
        actionBarBuilder: (_, item) => Text('操作 ${item.mediaId}'),
        onEventTriggered: (event, _) {
          loadingHistory = event['event'] == 'onLoadMore';
        },
      ),
    ));
    await tester.pump();
    expect(find.text('操作 photo'), findsNothing);
    expect(find.text('加载失败，稍后重试'), findsNothing);
    updates.add(const [current, missing]);
    await tester.pump();
    await tester.pump();
    first.complete(ImageInfo(image: (await tester.runAsync(createTestImage))!));
    await tester.pump();
    await tester.pump();
    expect(find.text('操作 photo'), findsNothing);
    second
        .complete(ImageInfo(image: (await tester.runAsync(createTestImage))!));
    await tester.pumpAndSettle();
    expect(find.text('操作 photo'), findsOneWidget);

    // 补齐历史只改变页号，销毁工具栏会中断尚未完成的操作。
    final toolbar = tester.element(find.text('操作 photo'));
    updates.add(const [missing, current]);
    await tester.pumpAndSettle();
    expect(toolbar.mounted, isTrue);
    expect(find.text('操作 photo'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(600, 0));
    await tester.pumpAndSettle();
    // 到达历史边缘后，慢分页的延时进度不能遮住当前图片的失败提示。
    expect(loadingHistory, isTrue);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('loading...'), findsNothing);
    expect(find.text('操作 photo'), findsNothing);
    expect(find.text('操作 missing'), findsNothing);
    expect(find.text('加载失败，稍后重试'), findsOneWidget);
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

  testWidgets('断网进入视频预览并切到相邻坏图后可以退出', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
    });
    const videoCover = CachedNetworkImageProvider(cover);
    const photo = CachedNetworkImageProvider(image1);
    final coverFrame = Completer<ImageInfo>();
    final photoFrame = Completer<ImageInfo>();
    cache.putIfAbsent(
        videoCover, () => OneFrameImageStreamCompleter(coverFrame.future));
    cache.putIfAbsent(
        photo, () => OneFrameImageStreamCompleter(photoFrame.future));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => ImageViewer.view(
              context,
              initialIndex: 0,
              imageElements: const [
                ImageElement(
                    type: 1, imagePath: cover, mediaId: 'offline-video'),
                ImageElement(
                    type: 0, imagePath: image1, mediaId: 'offline-photo'),
              ],
              actionBarBuilder: (_, media) =>
                  Text(media.isVideo ? '视频操作' : '图片操作'),
              onEventTriggered: (_, complete) => complete(<String>[]),
            ),
            child: const Text('打开视频'),
          ),
        ),
      ),
    ));

    // 模拟断网时视频下载未取得文件，预览仍能显示重试入口并允许浏览相邻项。
    await tester.tap(find.text('打开视频'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    cache.evict(videoCover);
    coverFrame.completeError(const SocketException('视频封面下载失败'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.download), findsOneWidget);
    expect(find.text('视频操作'), findsOneWidget);
    expect(find.text('加载失败，稍后重试'), findsNothing);

    // 图片加载器失败时会驱逐缓存，让最后一个监听移除后真正释放图片流。
    tester.widget<PageView>(find.byType(PageView)).controller!.jumpToPage(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
        find.bySemanticsIdentifier('tim.image_viewer.dismiss'), findsOneWidget);
    expect(find.text('视频操作'), findsNothing);
    expect(find.text('图片操作'), findsNothing);
    expect(find.text('加载失败，稍后重试'), findsNothing);
    cache.evict(photo);
    photoFrame.completeError(const SocketException('相邻图片下载失败'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.image), findsOneWidget);
    expect(find.text('加载失败，稍后重试'), findsOneWidget);
    expect(find.text('图片操作'), findsNothing);

    // 退出会销毁图片页，仍必须回到原入口且无重复释放异常。
    await tester.tap(find.text('加载失败，稍后重试'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('打开视频'), findsOneWidget);
    expect(find.byType(ImageViewerWidget), findsNothing);
    expect(tester.takeException(), isNull);
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.ohos,
      }));

  for (final canDecode in [true, false]) {
    testWidgets(canDecode ? '预览主图的图片流失败后仍可解码备用图' : '原图下载失败且备用图无法解码时只保留失败占位',
        (tester) async {
      final cache = PaintingBinding.instance.imageCache;
      addTearDown(() {
        cache.clear();
        cache.clearLiveImages();
      });
      const main = CachedNetworkImageProvider(image1);
      const fallback = CachedNetworkImageProvider(image2);
      final mainFrame = Completer<ImageInfo>();
      final backupFrame = Completer<ImageInfo>();
      cache.putIfAbsent(
          main, () => OneFrameImageStreamCompleter(mainFrame.future));
      cache.putIfAbsent(
          fallback, () => OneFrameImageStreamCompleter(backupFrame.future));
      await tester.pumpWidget(MaterialApp(
        home: ImageViewerWidget(
          imageElements: const [
            ImageElement(
                type: 0, imagePath: image1, fallbackImagePaths: [image2]),
          ],
          actionBarBuilder: (_, __) => const Text('图片操作'),
          onEventTriggered: (_, complete) => complete(null),
        ),
      ));

      // 原图下载失败，备用图加载期间不应闪现失败提示或操作栏。
      cache.evict(main);
      mainFrame.completeError(const SocketException('原图下载失败'));
      await tester.pump();
      await tester.pump();
      expect(find.text('加载失败，稍后重试'), findsNothing);
      expect(find.text('图片操作'), findsNothing);
      if (!canDecode) {
        cache.evict(fallback);
        backupFrame.completeError(const FormatException('图片数据损坏'));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.image), findsOneWidget);
        expect(find.text('加载失败，稍后重试'), findsOneWidget);
        expect(find.text('图片操作'), findsNothing);
        return;
      }
      final backupImage = (await tester
          .runAsync(() => createTestImage(width: 96, height: 48)))!;
      backupFrame.complete(ImageInfo(image: backupImage));
      await tester.pumpAndSettle();
      expect(find.text('图片操作'), findsOneWidget);
      expect(find.text('加载失败，稍后重试'), findsNothing);
      final picture = find.byWidgetPredicate(
          (widget) => widget is Image && widget.image == fallback);
      expect(picture.hitTestable(), findsOneWidget);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 96);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }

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

    await tester.dragFrom(center, const Offset(0, 180));
    await tester.pumpAndSettle();
    await tester.dragFrom(center, const Offset(0, -180));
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

  const pinchPlatforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.ohos,
  });

  testWidgets('双指小幅拉开时第一段移动就放大图片', (tester) async {
    final semantics = tester.ensureSemantics();
    await mount(tester);
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.image.${image1.hashCode}'));
    await tester.pumpAndSettle();

    final picture = find.descendant(
      of: find.bySemanticsIdentifier('tim.image_viewer.dismiss'),
      matching: find.byWidgetPredicate((widget) =>
          widget is Image &&
          widget.image == const CachedNetworkImageProvider(image1)),
    );
    final before = tester.getRect(picture);
    final left = await tester.startGesture(before.center - const Offset(40, 0));
    final right =
        await tester.startGesture(before.center + const Offset(40, 0));
    await left.moveBy(const Offset(-8, 0));
    await tester.pump();
    expect(tester.getRect(picture).width, greaterThan(before.width * 1.04));
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    // 鸿蒙引擎的滚动采样定时器会在画面静止后完成。
    await tester.pump(const Duration(milliseconds: 600));
    semantics.dispose();
  }, variant: pinchPlatforms);

  for (final (direction, drift) in [
    ('下拉', const Offset(0, 28)),
    ('横滑', const Offset(-30, 0)),
  ]) {
    testWidgets('第一指已经开始$direction，第二指落下仍能接续缩放', (tester) async {
      final semantics = tester.ensureSemantics();
      await mount(tester);
      await tester.tap(
          find.bySemanticsIdentifier('tim.rich.rich.image.${image1.hashCode}'));
      await tester.pumpAndSettle();

      final dismiss = find.bySemanticsIdentifier('tim.image_viewer.dismiss');
      final picture = find.descendant(
        of: dismiss,
        matching: find.byWidgetPredicate((widget) =>
            widget is Image &&
            widget.image == const CachedNetworkImageProvider(image1)),
      );
      final before = tester.getRect(picture);
      final left =
          await tester.startGesture(before.center - const Offset(40, 0));
      await left.moveBy(drift);
      await tester.pump();
      final right =
          await tester.startGesture(before.center + const Offset(40, 0));
      await right.moveBy(const Offset(30, 0));
      await left.moveBy(const Offset(-20, 0));
      await tester.pumpAndSettle();
      expect(tester.getRect(picture).width, greaterThan(before.width * 1.25));
      final controller =
          tester.widget<PageView>(find.byType(PageView)).controller;
      expect(controller!.page, controller.initialPage.toDouble());
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
      expect(picture, findsOneWidget);
      semantics.dispose();
    }, variant: pinchPlatforms);
  }

  testWidgets('图片上下滑都跟随进度缩向原缩略图，短滑和取消会回弹', (tester) async {
    final semantics = tester.ensureSemantics();
    await mount(tester);
    final tile =
        find.bySemanticsIdentifier('tim.rich.rich.image.${image2.hashCode}');
    final origin = tester.getRect(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();

    final dismiss = find.bySemanticsIdentifier('tim.image_viewer.dismiss');
    final page = find.byType(PageView);
    final fade = find.ancestor(of: page, matching: find.byType(Opacity)).first;
    final before = tester.getRect(page);
    final center = tester.getCenter(dismiss);
    final shortDrag = await tester.startGesture(center);
    await shortDrag.moveBy(const Offset(0, 52));
    await tester.pump();
    final firstFrame = tester.getRect(page);
    final firstOpacity = tester.widget<Opacity>(fade).opacity;
    final towardOrigin = origin.center - before.center;
    final movement = firstFrame.center - before.center;
    expect((firstFrame.center - origin.center).distance,
        lessThan(towardOrigin.distance));
    expect(movement.dx, isNot(closeTo(0, .01)));
    expect(movement.dx * towardOrigin.dy - movement.dy * towardOrigin.dx,
        closeTo(0, .1));
    expect(firstFrame.width, lessThan(before.width));
    expect(firstOpacity, lessThan(1));
    expect(find.text('媒体说明', findRichText: true), findsOneWidget);
    await shortDrag.moveBy(const Offset(0, 30));
    await tester.pump();
    expect((tester.getCenter(page) - origin.center).distance,
        lessThan((firstFrame.center - origin.center).distance));
    expect(tester.widget<Opacity>(fade).opacity, lessThan(firstOpacity));
    await shortDrag.moveBy(const Offset(0, -30));
    await tester.pump();
    expect(tester.getRect(page), firstFrame);
    await shortDrag.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(page), before);

    // 同样的上滑距离应得到同位置、大小和透明度，短滑松手仍停留在预览。
    final shortUpwardDrag = await tester.startGesture(center);
    await shortUpwardDrag.moveBy(const Offset(0, -52));
    await tester.pump();
    expect(tester.getRect(page), firstFrame);
    expect(tester.widget<Opacity>(fade).opacity, firstOpacity);
    await shortUpwardDrag.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(page), before);

    final canceledDrag = await tester.startGesture(center);
    await canceledDrag.moveBy(const Offset(0, 155));
    await tester.pump();
    await canceledDrag.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(page), before);

    // 上甩距离未过普通阈值，仍应沿原轨迹收回。
    await tester.flingFrom(center, const Offset(0, -78), 1400);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect((tester.getCenter(page) - origin.center).distance, lessThan(12));
    final opacity = tester.widget<Opacity>(
      find.ancestor(of: page, matching: find.byType(Opacity)).first,
    );
    expect(opacity.opacity, inExclusiveRange(0, .3));
    await tester.pumpAndSettle();
    expect(dismiss, findsNothing);
    expect(find.text('媒体说明', findRichText: true), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('点击富文本视频自动下载，成功后交给同一预览器播放', (tester) async {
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
    }, previewToolbar: (_, element, message, index, __) {
      return Text('${message.msgID}:$index:${element.type}');
    });
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.video.${video.hashCode}'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
        tester
            .widget<ImageViewerWidget>(find.byType(ImageViewerWidget))
            .initialIndex,
        1);
    expect(find.text('rich:2:1'), findsOneWidget);
    expect(find.byType(AppVideoLoadingIndicator), findsOneWidget);
    expect(find.byIcon(Icons.download), findsNothing);
    expect((requested!.url, requested!.name, requested!.size),
        (video, 'movie.mp4', 123));
    pending.complete(local.path);
    await tester.pumpAndSettle();
    final player =
        tester.widget<VideoPlayerWidget>(find.byType(VideoPlayerWidget));
    expect(player.video.localPath, local.path);
    expect(player.video.snapshotUrl, cover);
    expect(player.autoPlay, isTrue);
    expect(player.isActive, isTrue);
    await tester.drag(find.byType(PageView), const Offset(550, 0));
    await tester.pumpAndSettle();
    expect(find.text('rich:1:0'), findsOneWidget);
    expect(find.text('rich:2:1'), findsNothing);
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

  testWidgets('普通视频切页只准备可见项，迟到视频不播放且返回时复用', (tester) async {
    final directory = Directory.systemTemp.createTempSync('sdk-video-preview-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final firstFile = File('${directory.path}/first.mp4')
      ..writeAsBytesSync([1]);
    final secondFile = File('${directory.path}/second.mp4')
      ..writeAsBytesSync([2]);
    final pending = <String, void Function(dynamic)>{};
    final requests = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: ImageViewerWidget(
        imageElements: const [
          ImageElement(type: 1, imagePath: '', mediaId: 'sdk-first'),
          ImageElement(type: 1, imagePath: '', mediaId: 'sdk-second'),
        ],
        onEventTriggered: (event, complete) {
          if (event['event'] != 'onDownloadVideo') {
            complete(null);
            return;
          }
          final id = (event['param'] as Map)['mediaId'] as String;
          requests.add(id);
          pending[id] = complete;
        },
      ),
    ));
    await tester.pump();
    expect(requests, ['sdk-first']);
    await tester.drag(find.byType(PageView), const Offset(-700, 0));
    // 加载动画会持续转动，只推进翻页动画，不等待全局空闲。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(requests, ['sdk-first', 'sdk-second']);
    pending['sdk-first']!([firstFile.path]);
    await tester.pump();
    final activePlayer = find.byWidgetPredicate(
        (widget) => widget is VideoPlayerWidget && widget.isActive);
    expect(activePlayer, findsNothing);
    pending['sdk-second']!([secondFile.path]);
    await tester.pumpAndSettle();
    expect(tester.widget<VideoPlayerWidget>(activePlayer).video.localPath,
        secondFile.path);

    await tester.drag(find.byType(PageView), const Offset(700, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<VideoPlayerWidget>(activePlayer).video.localPath,
        firstFile.path);
    expect(requests, ['sdk-first', 'sdk-second']);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

  for (final compact in [false, true]) {
    testWidgets('视频双指缩放仅改变画面，放大可拖动，复原可翻页（紧凑控件 $compact）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: ImageViewerWidget(
          reserveActionBar: compact,
          imageElements: const [
            ImageElement(type: 1, imagePath: '', videoPath: '/tmp/video.mp4'),
            ImageElement(type: 0, imagePath: '', mediaId: 'next'),
          ],
          onEventTriggered: (_, complete) => complete(null),
        ),
      ));
      await tester.pumpAndSettle();
      final picture = find.byType(InlineVideoPlayer);
      final player = tester.state(picture);
      final progress = find.bySemanticsIdentifier(compact
          ? 'tim.history.preview.progress'
          : 'tim.mediaViewer.progress');
      final controls = tester.getRect(progress);
      final viewport = tester.getRect(picture);
      final focus = viewport.center - const Offset(50, 80);

      // 双指在非中心位置开合，抬手后再检查实际画面，避免只验证手势回调。
      Future<void> pinch(double from, double to) async {
        final left = await tester.startGesture(focus - Offset(from, 0));
        final right = await tester.startGesture(focus + Offset(from, 0));
        await left.moveTo(focus - Offset(to, 0));
        await right.moveTo(focus + Offset(to, 0));
        await left.up();
        await right.up();
        await tester.pumpAndSettle();
      }

      await pinch(40, 120);
      final zoomed = tester.getRect(picture);
      expect(zoomed.width, greaterThan(viewport.width));
      expect(tester.getRect(progress), controls);

      // 放大后两个方向的拖动都只平移视频，不翻页、不下拉退出。
      await tester.dragFrom(focus, const Offset(-120, 0));
      await tester.pumpAndSettle();
      await tester.dragFrom(focus, const Offset(0, 100));
      await tester.pumpAndSettle();
      final moved = tester.getRect(picture);
      expect(moved.left, lessThan(zoomed.left));
      expect(moved.top, greaterThan(zoomed.top));
      expect(tester.state(picture), same(player));
      expect(tester.getRect(progress), controls);

      await pinch(160, 10);
      expect(tester.getRect(picture), viewport);
      await tester.dragFrom(focus, const Offset(-700, 0));
      await tester.pumpAndSettle();
      expect(find.bySemanticsIdentifier('tim.image_viewer.dismiss'),
          findsOneWidget);
    }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

    testWidgets('视频封面和播放器共用随屏幕变化的画面区（紧凑控件 $compact）', (tester) async {
      final directory = Directory.systemTemp.createTempSync('video-viewport-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final local = File('${directory.path}/video.mp4')..writeAsBytesSync([1]);
      final image = (await tester
          .runAsync(() => createTestImage(width: 90, height: 160)))!;
      final cache = PaintingBinding.instance.imageCache;
      addTearDown(cache.clear);
      cache.putIfAbsent(
        const CachedNetworkImageProvider(cover),
        () => OneFrameImageStreamCompleter(
          Future.value(ImageInfo(image: image)),
        ),
      );
      late void Function(dynamic) download;
      const toolbar = ValueKey('video-toolbar');
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: 48, bottom: 34);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: ImageViewerWidget(
          reserveActionBar: compact,
          imageElements: const [
            ImageElement(type: 1, imagePath: cover, mediaId: 'viewport'),
          ],
          onEventTriggered: (_, complete) => download = complete,
          actionBarBuilder: (_, __) =>
              const SizedBox(key: toolbar, height: 36, width: 130),
        ),
      ));
      await tester.pump();
      final thumbnail = find.byWidgetPredicate((widget) =>
          widget is Image &&
          widget.image == const CachedNetworkImageProvider(cover));
      final portrait = tester.getRect(thumbnail);
      expect(portrait, const Rect.fromLTWH(0, 0, 390, 844));
      expect(tester.widget<Image>(thumbnail).fit, BoxFit.cover);
      download([local.path]);
      await tester.pumpAndSettle();
      final player = find.byType(InlineVideoPlayer);
      expect(tester.getRect(player), portrait);
      expect(tester.getRect(thumbnail), portrait);

      // 横屏画面也铺满上下边缘，工具按钮仍避开开孔和系统手势区。
      tester.view.physicalSize = const Size(844, 390);
      tester.view.padding =
          const FakeViewPadding(left: 48, right: 48, bottom: 21);
      await tester.pumpAndSettle();
      final landscape = tester.getRect(player);
      expect(landscape, const Rect.fromLTWH(0, 0, 844, 390));
      expect(tester.getRect(thumbnail), landscape);
      expect(tester.getTopRight(find.byKey(toolbar)).dx, 844 - 48 - 16);
      final progress = find.bySemanticsIdentifier(compact
          ? 'tim.history.preview.progress'
          : 'tim.mediaViewer.progress');
      final gap = tester.getTopLeft(find.byKey(toolbar)).dy -
          tester.getBottomLeft(progress).dy;
      expect(gap, inInclusiveRange(8, 20));
      expect(landscape.contains(tester.getCenter(progress)), isTrue);
      expect(tester.getBottomLeft(find.byKey(toolbar)).dy, 390 - 21 - 16);
    }, variant: const TargetPlatformVariant({TargetPlatform.linux}));
  }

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

  for (final frameFirst in [false, true]) {
    testWidgets('安卓长屏视频首帧前保持封面和视口不变（首帧先到：$frameFirst）', (tester) async {
      // 三星内屏与现场视频的比例不同，解码尺寸到达时不能触发平台视图二次缩放。
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1080, 2640);
      addTearDown(tester.view.reset);
      const provider = CachedNetworkImageProvider(cover);
      final cache = PaintingBinding.instance.imageCache;
      final image =
          await tester.runAsync(() => createTestImage(width: 72, height: 156));
      cache.putIfAbsent(
          provider,
          () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: image!))));
      final messenger = tester.binding.defaultBinaryMessenger;
      late MethodChannel player;
      final commands = <String>[];
      final params = <Object?, Object?>{};
      messenger.setMockMethodCallHandler(SystemChannels.platform_views,
          (call) async {
        if (call.method == 'resize') {
          final args = call.arguments as Map;
          return {'width': args['width'], 'height': args['height']};
        }
        if (call.method != 'create') return null;
        final args = call.arguments as Map;
        params.addAll(const StandardMessageCodec().decodeMessage(
            ByteData.sublistView(args['params'] as Uint8List)) as Map);
        player = MethodChannel(
            'tencent_chat_uikit/inline_video_player_${args["id"]}');
        messenger.setMockMethodCallHandler(player, (call) async {
          commands.add(call.method);
          return null;
        });
        return 1;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
        messenger.setMockMethodCallHandler(player, null);
        cache.evict(provider);
      });
      Future<void> emit(String method, [Object? value]) async {
        await messenger.handlePlatformMessage(
            player.name,
            const StandardMethodCodec()
                .encodeMethodCall(MethodCall(method, value)),
            (_) {});
        await tester.pump();
      }

      await tester.pumpWidget(MaterialApp(
        home: VideoPlayerWidget(
          video: VideoData(localPath: '/tmp/portrait.mp4', snapshotUrl: cover),
          autoPlay: true,
        ),
      ));
      await tester.pump();
      final thumbnail = find.byWidgetPredicate(
          (widget) => widget is Image && widget.image == provider);
      final surface = find.byType(AndroidView);
      final viewport = tester.getRect(surface);
      expect(viewport.size, const Size(360, 880));
      expect(commands, ['play']);
      const size = {'width': 720, 'height': 1558};
      if (!frameFirst) await emit('onVideoSizeChanged', size);
      // 解码器可能在播放前预先渲染，也可能先报告播放状态。
      if (frameFirst) {
        await emit('onRenderedFirstFrame', size);
      } else {
        await emit('onPlayingChanged', true);
      }
      expect(thumbnail, findsOneWidget);
      // 纹理缓冲区尺寸不变，裁切后的画面覆盖整个长屏，切换前后使用同一比例。
      final decoded = tester.getRect(surface);
      expect(tester.getSize(surface), viewport.size);
      expect(decoded.width, closeTo(880 * 720 / 1558, .01));
      expect(decoded.height, closeTo(880, .01));
      expect(decoded.center.dx, closeTo(viewport.center.dx, .01));
      expect(params['cover'], isTrue);
      if (frameFirst) {
        await emit('onPlayingChanged', true);
      } else {
        await emit('onRenderedFirstFrame');
      }
      expect(thumbnail, findsNothing);
      expect(tester.getRect(surface), decoded);
      expect(tester.getSize(surface), viewport.size);
      await tester.pumpWidget(const SizedBox.shrink());
    }, variant: const TargetPlatformVariant({TargetPlatform.android}));
  }

  testWidgets('无封面视频播完回到首帧，播放和暂停按钮与画面同心', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    final frameCalls = <MethodCall>[];
    const frameChannel = MethodChannel('tencent_chat_uikit/video_frame');
    messenger.setMockMethodCallHandler(frameChannel, (call) async {
      frameCalls.add(call);
      return null;
    });
    final rewind = Completer<void>();
    var created = 0;
    late MethodChannel player;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views,
        (call) async {
      if (call.method == 'resize') {
        // Android 纹理调整视口后会回报实际缓冲区尺寸。
        final args = call.arguments as Map;
        return {'width': args['width'], 'height': args['height']};
      }
      if (call.method != 'create') return null;
      created++;
      final id = (call.arguments as Map)['id'];
      player = MethodChannel('tencent_chat_uikit/inline_video_player_$id');
      messenger.setMockMethodCallHandler(player, (call) async {
        calls.add(call);
        if (call.method == 'seekTo' && call.arguments == 0) await rewind.future;
        return null;
      });
      return defaultTargetPlatform == TargetPlatform.android ? 1 : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      messenger.setMockMethodCallHandler(player, null);
      messenger.setMockMethodCallHandler(frameChannel, null);
    });

    Future<void> emit(String method, [Object? arguments]) async {
      await messenger.handlePlatformMessage(
        player.name,
        const StandardMethodCodec()
            .encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );
      await tester.pump();
    }

    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(padding: const EdgeInsets.only(top: 44, bottom: 34)),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => ImageViewer.view(context,
                  imageElements: const [
                    ImageElement(
                        type: 1,
                        imagePath: '',
                        videoPath: '/tmp/video-without-cover.mp4'),
                  ],
                  initialIndex: 0,
                  onEventTriggered: (_, complete) => complete(null)),
              child: const Text('打开视频'),
            ),
          ),
        ),
      ),
    ));
    final openVideo = find.widgetWithText(TextButton, '打开视频');
    final origin = tester.getCenter(openVideo);
    await tester.tap(openVideo);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    await emit('onReady', {
      'duration': 5000,
      'videoWidth': 1080,
      'videoHeight': 1920,
    });
    final centerButton =
        find.bySemanticsIdentifier('tim.mediaViewer.playPause');
    final picture = find.byType(InlineVideoPlayer);
    final platformPicture = find.descendant(
      of: picture,
      matching: defaultTargetPlatform == TargetPlatform.android
          ? find.byType(AndroidView)
          : find.byType(UiKitView),
    );
    final viewport = tester.getRect(picture);
    final portraitVideo = tester.getRect(platformPicture);
    final android = defaultTargetPlatform == TargetPlatform.android;
    if (android) expect(tester.getSize(platformPicture), viewport.size);
    expect(portraitVideo.width, viewport.width);
    expect(portraitVideo.height, closeTo(viewport.width * 1920 / 1080, .01));
    expect(portraitVideo.center, viewport.center);
    expect(
      find.ancestor(of: platformPicture, matching: find.byType(ClipRect)),
      findsWidgets,
    );
    // 横视频等比铺满高度并居中裁去两侧，原生播放器不用重新创建。
    await emit('onVideoSizeChanged', {'width': 1920, 'height': 1080});
    final landscapeVideo = tester.getRect(platformPicture);
    if (android) {
      expect(tester.getSize(platformPicture), viewport.size);
      await emit('onRenderedFirstFrame');
    }
    expect(landscapeVideo.height, viewport.height);
    expect(landscapeVideo.width, closeTo(viewport.height * 1920 / 1080, .01));
    expect(landscapeVideo.center, viewport.center);
    expect(created, 1);
    await emit('onPlayingChanged', true);
    final pauseCenter = tester.getCenter(centerButton);
    await emit('onPositionChanged', 3000);
    await tester.tap(centerButton);
    await emit('onPlayingChanged', false);
    expect(calls.last.method, 'pause');
    expect(find.text('00:03'), findsOneWidget);
    expect(find.byIcon(Icons.videocam), findsNothing);
    expect(frameCalls, isEmpty);

    // 播放条覆盖在视频上时仍接收横向拖动，不触发退场手势。
    final progress = find.bySemanticsIdentifier('tim.mediaViewer.progress');
    await tester.drag(progress, const Offset(45, 0));
    await tester.pump();
    expect(calls.last.method, 'seekTo');
    expect(find.byType(VideoPlayerWidget), findsOneWidget);

    await tester.tap(centerButton);
    await emit('onPlayingChanged', true);
    await tester.pump(const Duration(seconds: 3));
    expect(centerButton, findsNothing);
    await emit('onCompleted');
    expect(find.byIcon(Icons.videocam), findsNothing);
    expect(find.text('00:00'), findsOneWidget);
    expect((calls.last.method, calls.last.arguments), ('seekTo', 0));
    if (defaultTargetPlatform == TargetPlatform.android) {
      final frame = frameCalls.single;
      expect((frame.method, frame.arguments),
          ('readLocalFirstFrame', '/tmp/video-without-cover.mp4'));
    } else {
      expect(frameCalls, isEmpty);
    }
    expect(pauseCenter, tester.getCenter(picture));
    expect(tester.getCenter(centerButton), tester.getCenter(picture));
    expect(
      tester.getSemantics(centerButton).getSemanticsData().hasAction(
            SemanticsAction.tap,
          ),
      isTrue,
    );
    // 原生播放器尚未回复定位请求时，点重播也必须等复位完成。
    await tester.tap(centerButton);
    await tester.pump();
    expect(calls.last.method, 'seekTo');
    rewind.complete();
    await tester.pump();
    expect(calls.last.method, 'play');
    final beforeDrag = tester.getCenter(picture);
    final drag = await tester.startGesture(beforeDrag + const Offset(80, 0));
    await drag.moveBy(const Offset(0, 50));
    await tester.pump();
    final firstDistance = (tester.getCenter(picture) - origin).distance;
    expect(firstDistance, lessThan((beforeDrag - origin).distance));
    await drag.moveBy(const Offset(0, 100));
    await tester.pump();
    final beforeRelease = tester.getRect(picture);
    expect((beforeRelease.center - origin).distance, lessThan(firstDistance));
    await drag.up();
    await tester.pump();
    expect(tester.getRect(picture), beforeRelease);
    await tester.pump(const Duration(milliseconds: 180));
    expect((tester.getCenter(picture) - origin).distance, lessThan(15));
    await tester.pumpAndSettle();
    expect(find.byType(VideoPlayerWidget), findsNothing);
    expect(calls.last.method, 'pause');
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('下载过程中关闭预览，迟到结果不得触发已销毁页面更新', (tester) async {
    final directory = Directory.systemTemp.createTempSync('closing-video-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final local = File('${directory.path}/video.mp4')
      ..writeAsBytesSync(List.filled(123, 1));
    final pending = Completer<String>();
    await mount(tester, download: (_) => pending.future);
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich.rich.video.${video.hashCode}'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(AppVideoLoadingIndicator), findsOneWidget);
    Navigator.of(tester.element(find.byType(ImageViewerWidget))).pop();
    // 模拟退出动画尚未结束时下载成功，不能挂载播放器或启动播放。
    pending.complete(local.path);
    await tester.pump();
    expect(find.byType(VideoPlayerWidget, skipOffstage: false), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerWidget), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));
}
