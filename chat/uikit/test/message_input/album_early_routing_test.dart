import 'dart:convert';
import 'dart:io';

import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_chat_uikit/src/message_input/album_picker_media_send_manager.dart';
import 'package:tencent_chat_uikit/src/message_input/chat_media_sender.dart';
import 'package:tencent_chat_uikit/src/message_input/message_input.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('atomic_x/permission'),
          (_) async => 'granted',
        );
  });

  testWidgets('聊天和富文本相册均支持拍照，只有 iOS 在打开时传入最近项目类型', (tester) async {
    const method = MethodChannel('atomic_x/album_picker');
    const events = MethodChannel('atomic_x/album_picker_events');
    final messenger = tester.binding.defaultBinaryMessenger;
    final cameraFlags = <bool?>[];
    final initialAlbums = <String?>[];
    final originalLimits = <int?>[];
    final checkedPermissions = <String?>[];
    final permissionChannel = const MethodChannel('atomic_x/permission');
    messenger.setMockMethodCallHandler(permissionChannel, (call) async {
      expect(call.method, 'checkPermissionStatus');
      checkedPermissions.add(call.arguments['permission'] as String?);
      return 'granted';
    });
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(method, (call) async {
      expect(call.method, 'pickMedia');
      cameraFlags.add(call.arguments['showsCameraItem'] as bool?);
      final prompt = call.arguments['cameraPermissionPrompt'] as Map;
      expect(prompt['title'], '摄像头权限未开启');
      expect(prompt['message'], contains('无法拍照'));
      expect(prompt['cancel'], '暂不开启');
      expect(prompt['confirm'], '前往设置');
      initialAlbums.add(call.arguments['iosInitialAlbum'] as String?);
      originalLimits.add(call.arguments['originalPreflightLimitBytes'] as int?);
      expect(call.arguments.containsKey('preferRecentAlbum'), isFalse);
      return null;
    });
    addTearDown(() async {
      await AlbumPickerPlatform.dispose();
      messenger.setMockMethodCallHandler(method, null);
      messenger.setMockMethodCallHandler(events, null);
    });

    final chat = Scaffold(
      body: Column(
        children: [
          const Spacer(),
          MessageInput(
            conversationID: 'c2c_album_camera',
            config: ChatMessageInputConfig(
              mediaSender: (_) async => CompletionHandler(),
            ),
          ),
        ],
      ),
    );
    final richAlbum =
        find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.album');
    await tester.pumpWidget(MaterialApp(home: chat));
    await tester
        .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.album'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    await tester.tap(richAlbum);
    await tester.pumpAndSettle();
    expect(cameraFlags, [true, true]);
    final expected = defaultTargetPlatform == TargetPlatform.iOS
        ? 'smartAlbumRecentlyAdded'
        : null;
    expect(initialAlbums, [expected, expected]);

    // 保留桌面测试的模拟通道，用鸿蒙主题验证富文本传入的拍摄开关。
    await tester.pumpWidget(MaterialApp(
      key: const ValueKey('ohos_album_app'),
      theme: ThemeData(platform: TargetPlatform.ohos),
      home: chat,
    ));
    await tester.tap(find.byKey(const Key('open_rich_content_editor')));
    await tester.pumpAndSettle();
    await tester.tap(richAlbum);
    await tester.pumpAndSettle();
    expect(cameraFlags, [true, true, true]);
    expect(originalLimits, List.filled(3, ChatMediaKind.video.nativeLimitBytes));
    // 打开相册只核对图库权限，摄像头权限留给网格内点击。
    expect(checkedPermissions, ['photos', 'photos', 'photos']);
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('鸿蒙富文本视频确认后收起编辑器，迟到的失败事件仍结束占位', (tester) async {
    const method = MethodChannel('atomic_x/album_picker');
    const events = MethodChannel('atomic_x/album_picker_events');
    final messenger = tester.binding.defaultBinaryMessenger;
    late String sessionId;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(method, (call) async {
      sessionId = call.arguments['sessionId'] as String;
      return null;
    });
    addTearDown(() async {
      await AlbumPickerPlatform.dispose();
      messenger.setMockMethodCallHandler(method, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    Future<void> emit(String type, Map<String, Object?> fields) =>
        messenger.handlePlatformMessage(
            events.name,
            const StandardMethodCodec().encodeSuccessEnvelope({
              'sessionId': sessionId,
              'type': type,
              ...fields,
            }),
            (_) {});

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.ohos),
      home: const Scaffold(
          body: Column(children: [
        Spacer(),
        MessageInput(conversationID: 'c2c_deferred_video'),
      ])),
    ));
    final expand = find.byKey(const Key('open_rich_content_editor'));
    await tester.tap(expand);
    await tester.pumpAndSettle();
    await tester.tap(
        find.bySemanticsIdentifier('tim.rich_content_overlay_toolbar.album'));
    await tester.pumpAndSettle();
    const video = {'id': 7, 'mediaType': 1, 'fileExtension': 'mp4'};
    await emit('onPickConfirm', {
      'pickedAlbumMedias': [video]
    });
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // 原编辑页销毁后才收到原生终态；重开时应恢复失败标记，不能一直显示加载。
    await tester.tap(find.byTooltip('收起富文本编辑器'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byTooltip('收起富文本编辑器'), findsNothing);
    await emit(
        'onMediaProcessing', {'data': video, 'progress': 1.0, 'error': true});
    await emit('onMediaProcessed', {});
    await tester.pump();
    await tester.tap(expand);
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相册媒体确定转文件时提示实际类型，混选保留两条文案', (tester) async {
    const method = MethodChannel('atomic_x/album_picker');
    const events = MethodChannel('atomic_x/album_picker_events');
    final messenger = tester.binding.defaultBinaryMessenger;
    late String sessionId;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(method, (call) async {
      sessionId = call.arguments['sessionId'] as String;
      return null;
    });
    addTearDown(() async {
      AppToast.dismiss();
      await AlbumPickerPlatform.dispose();
      messenger.setMockMethodCallHandler(method, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    Future<void> emit(String type, Map<String, Object?> fields) =>
        messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            'sessionId': sessionId,
            'type': type,
            ...fields,
          }),
          (_) {},
        );

    final routed = <MessageType>[];
    final group = defaultTargetPlatform == TargetPlatform.iOS;
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeFactory.create(
          const AppNormalColorScheme(), Brightness.light),
      builder: (_, child) => AppToast.host(child!),
      home: Scaffold(
        body: Column(children: [
          const Spacer(),
          MessageInput(
            conversationID: group ? 'group_album_files' : 'c2c_album_files',
            config: ChatMessageInputConfig(mediaSender: (request) async {
              // 模拟宿主接管导出占位，发布实际要上传的文件卡片。
              expect(request.albumUploadPlaceholder, isNotNull);
              routed.add(request.message.messageType);
              request.showLocalMessage(request.albumUploadPlaceholder!);
              return CompletionHandler();
            }),
          ),
        ]),
      ),
    ));
    await tester
        .tap(find.bySemanticsIdentifier('tim.message_input_toolbar.album'));
    await tester.pumpAndSettle();
    final image = {
      'id': 1,
      'mediaType': 0,
      'isOriginal': true,
      'sourceFileSize': ChatMediaKind.image.nativeLimitBytes + 1,
    };
    final video = {
      'id': 2,
      'mediaType': 1,
      'isOriginal': true,
      'sourceFileSize': ChatMediaKind.video.nativeLimitBytes + 1,
    };
    final failedImage = {...image, 'id': 3};
    await emit('onPickConfirm', {
      'pickedAlbumMedias': [image, video, failedImage],
    });
    await tester.pump();
    final toast = find.bySemanticsIdentifier('tim.album.send_as_file');
    expect(toast, findsNothing);
    expect(routed, isEmpty);
    await emit('onMediaProcessing', {
      'data': failedImage,
      'progress': 1.0,
      'error': true,
    });
    await tester.pump();
    expect(toast, findsNothing);
    expect(routed, isEmpty);

    const imageText = '图片超过28MB，将以文件形式发送';
    const videoText = '视频超过100MB，将以文件形式发送';
    final ordered = group
        ? [(video, '/above.mp4', videoText), (image, '/above.jpg', imageText)]
        : [(image, '/above.jpg', imageText), (video, '/above.mp4', videoText)];
    for (final (asset, path, text) in ordered) {
      await emit('onMediaProcessing', {
        'data': {
          ...asset,
          'mediaPath': path,
          'fileSize': asset['sourceFileSize'],
        },
        'progress': 1.0,
      });
      await tester.pumpAndSettle();
      expect(toast, findsOneWidget);
      expect(find.text(routed.length == 1 ? text : '$imageText\n$videoText'),
          findsOneWidget);
    }
    await emit('onMediaProcessed', {});
    expect(
        routed,
        group
            ? [MessageType.video, MessageType.image]
            : [MessageType.image, MessageType.video]);
    await tester.pumpWidget(const SizedBox.shrink());
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }));

  test('压缩时先显示文件占位，导出后按实际大小移交或清理', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const method = MethodChannel('atomic_x/album_picker');
    const events = MethodChannel('atomic_x/album_picker_events');
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() async {
      await AlbumPickerPlatform.dispose();
      messenger.setMockMethodCallHandler(method, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    final directory = await Directory.systemTemp.createTemp('album-original-');
    addTearDown(() => directory.delete(recursive: true));
    final small = await File('${directory.path}/small.mp4').writeAsBytes([1]);
    final large = await File('${directory.path}/export.mp4').writeAsBytes([2]);
    final cover = await File('${directory.path}/portrait.png').writeAsBytes(
      base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAAECAYAAACk7+45AAAAEUlE'
          'QVR4nGP4z8DwH4QZcDMAHxMP8b9IbMkAAAAASUVORK5CYII='),
    );
    final limit = ChatMediaKind.video.nativeLimitBytes;
    final compressedAboveLimit = File('${directory.path}/above.mp4');
    final handle = await compressedAboveLimit.open(mode: FileMode.write);
    await handle.truncate(limit + 1);
    await handle.close();
    final listener = _Listener();
    var offline = true;

    messenger.setMockMethodCallHandler(method, (call) async {
      final args = call.arguments as Map;
      expect(args['includeSourceMetadata'], isTrue);
      expect(args.containsKey('exportOriginalFiles'), isFalse);
      Future<void> emit(String type, Map<String, Object?> fields) =>
          messenger.handlePlatformMessage(
            events.name,
            codec.encodeSuccessEnvelope({
              'sessionId': args['sessionId'],
              'type': type,
              ...fields,
            }),
            (_) {},
          );

      await emit('onPickConfirm', {
        'pickedAlbumMedias': [
          {
            'id': 1,
            'mediaType': 1,
            'isOriginal': true,
            'sourceFileName': '原视频.mp4',
            'sourceFileSize': limit + 1,
          },
          {
            'id': 2,
            'mediaType': 1,
            'isOriginal': true,
            'sourceFileSize': limit,
            'videoThumbnailPath': '/cover.jpg',
          },
          {
            'id': 3,
            'mediaType': 1,
            'isOriginal': false,
            'sourceFileSize': limit + 1,
            'fileSize': limit + 1,
          },
          {'id': 4, 'mediaType': 1, 'sourceFileSize': limit + 1},
          {'id': 5, 'mediaType': 1, 'isOriginal': false},
        ],
      });
      // 回调时已经恢复连接，仍须按点确认时的离线状态处理。
      offline = false;
      // 压缩占位立即可见，原文件大小不能提前锁定压缩后的上传通道。
      expect(listener.messages, isEmpty);
      expect(listener.placeholders.map((m) => m.messageType), [
        MessageType.file,
        MessageType.video,
        MessageType.file,
        MessageType.file,
        MessageType.file,
      ]);
      final file =
          listener.placeholders.first.messagePayload as FileMessagePayload;
      expect(file.fileName, '原视频.mp4');
      expect(file.fileSize, limit + 1);
      expect(
          (listener.placeholders[2].messagePayload as FileMessagePayload)
              .fileSize,
          0);
      await emit('onMediaProcessing', {
        'data': {'id': 3, 'mediaType': 1},
        'progress': .5,
      });
      expect(listener.messages, isEmpty);
      expect(listener.removed, isEmpty);
      for (final (id, file, size, thumbnail) in [
        (1, large, 1, null),
        (2, small, 1, cover.path),
        (3, small, 1, cover.path),
        (4, compressedAboveLimit, limit + 1, null),
      ]) {
        await emit('onMediaProcessing', {
          'data': {
            'id': id,
            'mediaType': 1,
            'mediaPath': file.path,
            'fileSize': size,
            'videoThumbnailPath': thumbnail,
          },
          'progress': 1.0,
        });
      }
      await emit('onMediaProcessing', {
        'data': {'id': 5, 'mediaType': 1},
        'progress': 1.0,
        'error': true,
      });
      await emit('onMediaProcessed', {});
      return null;
    });

    await AlbumPickerMediaSendManager.shared.pickAlbumMedia(
      conversationID: 'c2c_peer',
      listener: listener,
      config: const AlbumPickerConfig(includeSourceMetadata: true),
      isOfflineAtConfirmation: () => offline,
    );
    expect(listener.offlineSubmissions, List<bool>.filled(4, true));
    final videos = listener.messages
        .map((message) => message.messagePayload as VideoMessagePayload)
        .toList();
    expect(videos.map((video) => video.videoPath),
        [large.path, small.path, small.path, compressedAboveLimit.path]);
    expect(videos.first.videoSnapshotPath, isEmpty);
    for (final video in videos.sublist(1, 3)) {
      expect(video.videoSnapshotPath, cover.path);
      expect(video.videoSnapshotWidth, 2);
      expect(video.videoSnapshotHeight, 4);
    }
    expect(videos.last.videoSnapshotPath, isEmpty);
    expect(listener.uploadPlaceholders, [
      same(listener.placeholders.first),
      isNull,
      isNull,
      same(listener.placeholders[3]),
    ]);
    expect((await ChatLocalMedia.read(videos[2]))!.needsDirectUpload, isFalse);
    expect((await ChatLocalMedia.read(videos[3]))!.needsDirectUpload, isTrue);
    expect(
        listener.removed,
        unorderedEquals([
          same(listener.placeholders[1]),
          same(listener.placeholders[2]),
          same(listener.placeholders[4]),
        ]));
    expect(listener.preparationFailures, 1);
  });
}

final class _Listener implements AlbumPickerMediaSendListener {
  final messages = <MessageInfo>[];
  final placeholders = <MessageInfo>[];
  final uploadPlaceholders = <MessageInfo?>[];
  final offlineSubmissions = <bool>[];
  final removed = <MessageInfo>[];
  int preparationFailures = 0;

  @override
  void onSendMessage(MessageInfo messageInfo,
      {MessageInfo? albumUploadPlaceholder,
      VoidCallback? onFileFallback,
      bool submittedOffline = false}) {
    messages.add(messageInfo);
    uploadPlaceholders.add(albumUploadPlaceholder);
    offlineSubmissions.add(submittedOffline);
  }

  @override
  void onSendPlaceholderMessage(MessageInfo placeholder) =>
      placeholders.add(placeholder);

  @override
  void onRemovePlaceholderMessage(MessageInfo placeholder) =>
      removed.add(placeholder);

  @override
  void onMediaPreparationFailed() => preparationFailures++;
}
