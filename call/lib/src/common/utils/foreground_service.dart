import 'package:tuikit_atomic_x/permission/permission.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/common/utils/logger.dart';

/// 锁屏窗口和 Flutter 通话页共用同一个 Android 媒体前台服务。
class ForegroundService {
  /// 服务启动请求和通话生命周期绑定，通话结束后丢弃迟到的权限回包。
  static Object? _owner;

  static void start() async {
    if (_owner != null) return;
    final owner = _owner = Object();
    try {
      final camera = await Permission.check(PermissionType.camera);
      final video = camera == PermissionStatus.granted;
      final audio =
          video ||
          await Permission.check(PermissionType.microphone) ==
              PermissionStatus.granted;
      if (_owner != owner) return;
      if (audio) {
        await TUICallKitPlatform.instance.startForegroundService(video);
      } else {
        _owner = null;
      }
    } catch (_) {
      stop(owner: owner);
      Logger.error('启动通话媒体前台服务失败');
    }
  }

  /// 只在可见的锁屏页发起。失败回收本次申请，避免影响后来接管的场次。
  static Future<bool> startForLockedCall(
    Object owner, {
    required bool video,
  }) async {
    // 通话页在锁屏前可能已请求服务，此时由可见的锁屏窗口接过同一服务的所有权。
    _owner = owner;
    try {
      await TUICallKitPlatform.instance.startForegroundService(video);
      return _owner == owner;
    } catch (_) {
      stop(owner: owner);
      Logger.error('启动锁屏通话媒体前台服务失败');
      return false;
    }
  }

  /// 锁屏尝试失败时只能停止自己启动的服务；通话结束可统一清理。
  static void stop({Object? owner}) {
    if (_owner == null || (owner != null && owner != _owner)) return;
    _owner = null;
    TUICallKitPlatform.instance.stopForegroundService();
  }
}
