import 'dart:convert';
import 'dart:async';
import 'dart:ui' as ui;
import 'package:app_ui/app_ui.dart' show AppIcons;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tencent_chat_uikit/src/conversation_list/rich_content_preview.dart';
import 'package:tencent_chat_uikit/src/message_input/rich_content_draft.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/rich_content_message.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/chat_media_placeholder.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';

const _url = 'https://example.com/rich-content.png';
const _videoFrameChannel = MethodChannel('tencent_chat_uikit/video_frame');

/// 复现接收到的文字、换行、无尺寸图片和后续文字结构，资源地址使用测试值。
String _customData({Map<String, Object?> dimensions = const {}}) => jsonEncode({
      'businessID': 'oa_rich_content',
      'version': 1,
      'payload': {
        'blocks': [
          {'type': 'text', 'text': '空行验证文字A'},
          {'type': 'text', 'text': '\n'},
          {'type': 'image', 'url': _url, ...dimensions},
          {'type': 'text', 'text': '\n'},
          {'type': 'text', 'text': '\n'},
          {'type': 'text', 'text': '空行验证文字B'},
        ],
      },
    });

void main() {
  testWidgets('接收端视频显示首帧封面且播放图标位于封面中央', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var frameRequests = 0;
    messenger.setMockMethodCallHandler(_videoFrameChannel, (_) async {
      frameRequests++;
      return null;
    });
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      messenger.setMockMethodCallHandler(_videoFrameChannel, null);
      cache.clear();
      cache.clearLiveImages();
    });
    const cover = 'https://example.com/first-frame.jpg';
    final image =
        await tester.runAsync(() => createTestImage(width: 160, height: 90));
    final scale = tester.view.devicePixelRatio * 1.5;
    final provider = ResizeImage(const CachedNetworkImageProvider(cover),
        width: (256 * scale).ceil(),
        height: (144 * scale).ceil(),
        policy: ResizeImagePolicy.fit);
    cache.putIfAbsent(
        await provider.obtainKey(ImageConfiguration.empty),
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image!))));
    const content = RichContentMessage([
      RichFileBlock(
          'https://example.com/video.mp4', 'video.mp4', 123, 'video/mp4',
          thumbnailUrl: cover, width: 160, height: 90),
    ]);
    final message = MessageInfo(
        msgID: 'video_message',
        messageType: MessageType.custom,
        messagePayload:
            CustomMessagePayload(customData: content.toCustomData()));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CustomMessageWidget(
      message: message,
      isSelf: false,
      maxWidth: 400,
    ))));
    await tester.pumpAndSettle();
    final frame = find.byType(Image);
    expect(frame, findsOneWidget);
    expect((tester.widget<Image>(frame).image as ResizeImage).imageProvider,
        const CachedNetworkImageProvider(cover));
    expect(tester.getCenter(find.byIcon(AppIcons.videoPlay)),
        tester.getCenter(frame));
    expect(
        find.bySemanticsIdentifier(
            'tim.rich.video_message.video.${'https://example.com/video.mp4'.hashCode}'),
        findsOneWidget);
    expect(frameRequests, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('远端封面缺失或失效后取视频首帧，取帧失败显示视频失败图标', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    final messenger = tester.binding.defaultBinaryMessenger;
    debugDefaultTargetPlatformOverride = TargetPlatform.ohos;
    addTearDown(() {
      messenger.setMockMethodCallHandler(_videoFrameChannel, null);
      debugDefaultTargetPlatformOverride = null;
      cache.clear();
      cache.clearLiveImages();
    });
    final bytes = (await tester.runAsync(() async {
      final image = await createTestImage(width: 32, height: 18);
      try {
        return (await image.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
      } finally {
        image.dispose();
      }
    }))!;

    for (final (id, hasCover, canDecode, legacyHarmony) in [
      ('missing', false, true, false),
      ('broken', true, true, false),
      ('unavailable', false, false, false),
      ('harmony_cached', false, true, true),
      ('harmony_uncached', false, false, true),
    ]) {
      final video = 'https://example.com/$id.mp4?signature=value';
      final cover = hasCover ? 'https://example.com/$id.jpg' : null;
      const cachedPath = '/cache/harmony-video.mp4';
      var cacheRequests = 0;
      final requests = <MethodCall>[];
      messenger.setMockMethodCallHandler(_videoFrameChannel, (call) async {
        requests.add(call);
        if (legacyHarmony && call.method == 'readFirstFrame') {
          throw PlatformException(code: 'REMOTE_VIDEO_REQUIRES_CACHE');
        }
        return canDecode ? bytes : null;
      });
      final brokenCover = Completer<ImageInfo>();
      if (cover != null) {
        final scale = tester.view.devicePixelRatio * 1.5;
        final provider = ResizeImage(CachedNetworkImageProvider(cover),
            width: (256 * scale).ceil(),
            height: (144 * scale).ceil(),
            policy: ResizeImagePolicy.fit);
        // 用缓存控制远端封面的失败时机，验证等待封面时不会提前取帧。
        cache.putIfAbsent(await provider.obtainKey(ImageConfiguration.empty),
            () => OneFrameImageStreamCompleter(brokenCover.future));
      }
      final message = MessageInfo(
        msgID: id,
        messageType: MessageType.custom,
        messagePayload: CustomMessagePayload(
          customData: RichContentMessage([
            RichTextBlock('视频说明'),
            RichFileBlock(video, '$id.mp4', 123, 'video/mp4',
                thumbnailUrl: cover,
                width: hasCover ? 160 : null,
                height: hasCover ? 90 : null),
          ]).toCustomData(preserveLegacyDimensions: true),
        ),
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CustomMessageWidget(
            message: message,
            isSelf: false,
            maxWidth: 400,
            config: ChatMessageListConfig(findCachedVideo: (file) async {
              cacheRequests++;
              expect(file.url, video);
              expect(file.requirePlayableVideo, isTrue);
              return canDecode ? cachedPath : null;
            }),
          ),
        ),
      ));
      final play = find.byIcon(AppIcons.videoPlay);
      expect(play, findsOneWidget);
      final center = tester.getCenter(play);
      if (cover != null) {
        expect(requests, isEmpty);
        brokenCover.completeError(StateError('封面已失效'));
      }

      // 图片在真实引擎线程解码，逐帧处理消息回调直至静态画面出现在气泡中。
      if (canDecode) {
        for (var frame = 0;
            frame < 50 && find.byType(RawImage).evaluate().isEmpty;
            frame++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
      }
      await tester.pumpAndSettle();
      expect(requests.map((call) => (call.method, call.arguments)), [
        ('readFirstFrame', video),
        if (legacyHarmony && canDecode) ('readLocalFirstFrame', cachedPath),
      ]);
      expect(cacheRequests, legacyHarmony ? 1 : 0);
      if (canDecode) {
        expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 32);
        expect(tester.getCenter(play), center);
        expect(find.byIcon(AppIcons.videoLoadFail), findsNothing);
      } else {
        expect(find.byType(ChatMediaPlaceholder), findsOneWidget);
        final failure = find.byIcon(AppIcons.videoLoadFail);
        expect(tester.getCenter(failure), center);
        expect(play, findsNothing);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('富文本视频复用文件协议并显示播放图标，回填和置顶摘要仍识别为视频', (tester) async {
    const content = RichContentMessage([
      RichTextBlock('视频说明'),
      RichFileBlock(
          'https://example.com/video.mp4', '相册视频.mp4', 123, 'video/mp4',
          width: 160, height: 90),
    ]);
    final parsed = RichContentMessage.tryParse(content.toCustomData())!;
    final restored = RichContentDraft.fromMessage(parsed);
    expect(restored.canSend, isTrue);
    expect(restored.plainTextPreview, '视频说明 [视频]');
    expect(restored.toMessage()!.toCustomData(), content.toCustomData());
    final message = MessageInfo(
        messageType: MessageType.custom,
        messagePayload:
            CustomMessagePayload(customData: content.toCustomData()));
    expect(ChatStickyPreview.fromMessage(message).text, '视频说明[视频]相册视频.mp4');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CustomMessageWidget(
      message: message,
      isSelf: false,
      maxWidth: 400,
    ))));
    expect(find.byIcon(AppIcons.videoPlay), findsOneWidget);
    expect(find.text('相册视频.mp4'), findsNothing);
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('历史无尺寸图片仍可解析及持久化，新图片发送协议必传宽高', () {
    final content = RichContentMessage.tryParse(_customData())!;
    expect(content.blocks, hasLength(6));
    final image = content.blocks[2] as RichImageBlock;
    expect(image.width, isNull);
    expect(image.height, isNull);
    expect(content.blocks.whereType<RichTextBlock>().map((b) => b.text),
        ['空行验证文字A', '\n', '\n', '\n', '空行验证文字B']);

    final draft = RichContentDraft.fromMessage(content);
    expect(draft.canSend, isFalse);
    expect(draft.canSubmit, isFalse);
    final restored =
        RichContentDraft.tryParsePersisted(draft.toPersistedString())!;
    expect(restored.canSend, isFalse);
    expect(restored.toMessage(), isNull);
    final encoded = jsonDecode(const RichContentMessage([
      RichImageBlock(_url, 640, 360),
    ]).toCustomData());
    expect(encoded['payload']['blocks'], [
      {'type': 'image', 'url': _url, 'width': 640, 'height': 360},
    ]);
  });

  test('兼容旧图片尺寸和空尺寸，仍拒绝非法地址及错误尺寸类型', () {
    for (final dimensions in <Map<String, Object?>>[
      {'width': 640, 'height': 360},
      {'width': 640},
      {'width': null, 'height': null},
    ]) {
      expect(RichContentMessage.tryParse(_customData(dimensions: dimensions)),
          isNotNull);
    }
    for (final dimensions in <Map<String, Object?>>[
      {'width': 0},
      {'height': -1},
      {'width': '640'},
      {'height': []},
    ]) {
      expect(RichContentMessage.tryParse(_customData(dimensions: dimensions)),
          isNull);
    }
    expect(
        RichContentMessage.tryParse(
            _customData().replaceAll(_url, 'javascript:alert(1)')),
        isNull);
  });

  testWidgets('竖屏图片和视频按协议尺寸预先布局，首帧加载前后盒子大小一致', (tester) async {
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
    });
    for (final video in [false, true]) {
      final url = 'https://example.com/portrait-$video.png';
      final frame = Completer<ImageInfo>();
      final scale = tester.view.devicePixelRatio * 1.5;
      final provider = ResizeImage(CachedNetworkImageProvider(url),
          width: (135 * scale).ceil(),
          height: (240 * scale).ceil(),
          policy: ResizeImagePolicy.fit);
      cache.putIfAbsent(await provider.obtainKey(ImageConfiguration.empty),
          () => OneFrameImageStreamCompleter(frame.future));
      final content = RichContentMessage([
        if (video)
          RichFileBlock('https://example.com/portrait.mp4', 'portrait.mp4', 1,
              'video/mp4',
              thumbnailUrl: url, width: 1080, height: 1920)
        else
          RichImageBlock(url, 1080, 1920),
      ]);
      final identifier = video
          ? 'tim.rich.portrait.video.${'https://example.com/portrait.mp4'.hashCode}'
          : 'tim.rich.portrait.image.${url.hashCode}';
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: CustomMessageWidget(
        message: MessageInfo(
            msgID: 'portrait',
            messageType: MessageType.custom,
            messagePayload:
                CustomMessagePayload(customData: content.toCustomData())),
        isSelf: false,
        maxWidth: 400,
      ))));
      await tester.pump();
      final media = find.bySemanticsIdentifier(identifier);
      final before = tester.getRect(media);
      expect(before.size, const Size(135, 240));
      expect(tester.getRect(find.byType(ChatMediaPlaceholder)), before);
      final image = (await tester
          .runAsync(() => createTestImage(width: 108, height: 192)))!;
      frame.complete(ImageInfo(image: image));
      await tester.pumpAndSettle();
      expect(find.byType(ChatMediaPlaceholder), findsNothing);
      expect(tester.getRect(media), before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('无尺寸图文显示正文及图片，列表展示图片占位，长图保持比例且限制高度', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final cache = PaintingBinding.instance.imageCache;
    addTearDown(() {
      cache.clear();
      cache.clearLiveImages();
    });
    final message = MessageInfo(
      messageType: MessageType.custom,
      messagePayload: CustomMessagePayload(customData: _customData()),
    );
    for (final size in [const Size(400, 200), const Size(100, 600)]) {
      await tester.pumpWidget(const SizedBox());
      cache.clear();
      cache.clearLiveImages();
      final image = await tester.runAsync(() => createTestImage(
          width: size.width.toInt(), height: size.height.toInt()));
      final scale = tester.view.devicePixelRatio * 1.5;
      final provider = ResizeImage(const CachedNetworkImageProvider(_url),
          width: (256 * scale).ceil(),
          height: (240 * scale).ceil(),
          policy: ResizeImagePolicy.fit);
      // 使用已解码的内存图片验证真实布局，测试不请求网络资源。
      cache.putIfAbsent(
        await provider.obtainKey(ImageConfiguration.empty),
        () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image!))),
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: CustomMessageWidget(
          message: message,
          isSelf: false,
          maxWidth: 400,
        ))),
      ));
      await tester.pumpAndSettle();
      expect(find.text('空行验证文字A', findRichText: true), findsOneWidget);
      expect(find.text('空行验证文字B', findRichText: true), findsOneWidget);
      final cached = tester.widget<Image>(find.byType(Image));
      expect(cached.height, isNull);
      final raw = tester.widget<RawImage>(find.byType(RawImage));
      expect(raw.image!.width, size.width.toInt());
      expect(raw.fit, BoxFit.contain);
      final displayed = tester.getSize(find.byType(RawImage));
      expect(displayed.height, lessThanOrEqualTo(240));
      if (size.width > size.height) {
        expect(displayed.width / displayed.height,
            closeTo(size.width / size.height, 0.01));
      }
      final context = tester.element(find.byType(CustomMessageWidget));
      final preview =
          richContentConversationPreview(context, message, const TextStyle())!
              .toPlainText();
      expect(preview, contains('[图片]'));
      expect(preview, contains('空行验证文字B'));
      expect(tester.takeException(), isNull);
    }
    // 失败占位不依赖图片尺寸，也不能使气泡布局抛出异常。
    final cached = tester.widget<Image>(find.byType(Image));
    final context = tester.element(find.byType(CustomMessageWidget));
    final error = cached.errorBuilder!(context, StateError('测试图片不可用'), null);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: error)));
    expect(find.byIcon(AppIcons.imgLoadFail), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
