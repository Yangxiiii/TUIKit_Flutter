import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/common/utils/foreground_service.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final original = TUICallKitPlatform.instance;
  late _Platform platform;

  setUp(() {
    platform = _Platform();
    TUICallKitPlatform.instance = platform;
  });
  tearDown(() {
    ForegroundService.stop();
    TUICallKitPlatform.instance = original;
  });

  test('普通页等待相机权限时已接通语音，启动时带上文案且不提前刷新', () async {
    const channel = MethodChannel('atomic_x/permission');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final permission = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (_) => permission.future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    ForegroundService.start();
    _sync('a', 'a', CallMediaType.audio);
    permission.complete('granted');
    await Future<void>.delayed(Duration.zero);
    expect(platform.starts, [(true, false)]);
    expect(platform.updates, isEmpty);
  });

  test('锁屏先启动相机服务，语音接通只更新通知，同场重复回调去重', () async {
    await ForegroundService.startForLockedCall(Object(), video: true);
    _sync('a', null, CallMediaType.audio);
    _sync('a', 'old', CallMediaType.video);
    _sync('a', 'a', null);
    expect(platform.starts, [(true, null)]);
    expect(platform.updates, isEmpty);
    _sync('a', 'a', CallMediaType.audio);
    _sync('a', 'a', CallMediaType.audio);
    expect(platform.starts, hasLength(1));
    expect(platform.updates, [false]);
  });

  test('视频先接通，启动时传入实际类型，后续切为语音刷新同一通知', () async {
    _sync('b', 'b', CallMediaType.video);
    await ForegroundService.startForLockedCall(Object(), video: false);
    expect(platform.starts, [(false, true)]);
    expect(platform.updates, isEmpty);
    _sync('b', 'b', CallMediaType.audio);
    expect(platform.updates, [false]);
  });

  test('挂断重呼不继承旧文案，旧锁屏页不能停止新场服务', () async {
    final old = Object();
    await ForegroundService.startForLockedCall(old, video: false);
    _sync('a', 'a', CallMediaType.audio);
    ForegroundService.stop();
    await ForegroundService.startForLockedCall(Object(), video: true);
    ForegroundService.stop(owner: old);
    _sync('b', 'a', CallMediaType.audio);
    _sync('b', 'b', CallMediaType.video);
    expect(platform.starts, [(false, null), (true, null)]);
    expect(platform.updates, [false, true]);
    expect(platform.stops, 1);
  });
}

/// 分别模拟通话状态和本机接通回调的到达顺序。
void _sync(String id, String? connected, CallMediaType? media) {
  ForegroundService.syncCall(
    callId: id,
    connectedCallId: connected,
    mediaType: media,
  );
}

/// 记录服务所需权限与通知的实际媒体类型，验证二者互不影响。
class _Platform extends TUICallKitPlatform {
  /// 每次启动所需的相机能力和已接通的媒体类型。
  final starts = <(bool, bool?)>[];
  /// 已运行服务收到的文案刷新请求。
  final updates = <bool>[];
  /// 用于核对过期的锁屏操作不能停止新服务。
  int stops = 0;

  @override
  Future<void> startForegroundService(
    bool isVideo, {
    bool? connectedVideo,
  }) async {
    starts.add((isVideo, connectedVideo));
  }

  @override
  void updateForegroundNotification(bool connectedVideo) {
    updates.add(connectedVideo);
  }

  @override
  void stopForegroundService() {
    stops++;
  }
}
