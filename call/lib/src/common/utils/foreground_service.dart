import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/common/utils/logger.dart';

/// 锁屏窗口和 Flutter 通话页共用同一个 Android 媒体前台服务。
class ForegroundService {
  /// 服务启动请求和通话生命周期绑定，通话结束后丢弃迟到的权限回包。
  static Object? _owner;

  /// 权限检查时已占用启动名额，但原生服务尚未收到请求，此时只缓存文案。
  static bool _serviceRequested = false;

  /// 接通回调可能早于通话页或权限回包。只缓存当前场次实际接通的媒体类型。
  static ({String callId, bool video})? _connected;

  /// 相机权限只决定服务能力。接通场次与当前通话一致后，才更新通知。
  static void syncCall({
    required String callId,
    required String? connectedCallId,
    required CallMediaType? mediaType,
  }) {
    if (_connected?.callId != callId) _connected = null;
    if (callId.isEmpty || callId != connectedCallId || mediaType == null) {
      return;
    }
    final video = mediaType == CallMediaType.video;
    if (_connected?.video == video) return;
    _connected = (callId: callId, video: video);
    if (_serviceRequested) {
      TUICallKitPlatform.instance.updateForegroundNotification(video);
    }
  }

  /// 普通通话页按已授予的媒体权限启动服务。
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
        await _startService(video);
      } else {
        _owner = null;
      }
    } catch (_) {
      stop(owner: owner);
      Logger.error('启动通话媒体前台服务失败');
    }
  }

  /// 锁屏和普通入口都在发出请求时读取最新的接通状态。
  static Future<void> _startService(bool video) {
    _serviceRequested = true;
    return TUICallKitPlatform.instance.startForegroundService(
      video,
      connectedVideo: _connected?.video,
    );
  }

  /// 只在可见的锁屏页发起。失败回收本次申请，避免影响后来接管的场次。
  static Future<bool> startForLockedCall(
    Object owner, {
    required bool video,
  }) async {
    // 通话页在锁屏前可能已请求服务，此时由可见的锁屏窗口接过同一服务的所有权。
    _owner = owner;
    try {
      await _startService(video);
      return _owner == owner;
    } catch (_) {
      stop(owner: owner);
      Logger.error('启动锁屏通话媒体前台服务失败');
      return false;
    }
  }

  /// 锁屏尝试失败时只能停止自己启动的服务；通话结束可统一清理。
  static void stop({Object? owner}) {
    if (owner != null && owner != _owner) return;
    if (owner == null) _connected = null;
    if (_owner == null) return;
    _owner = null;
    _serviceRequested = false;
    TUICallKitPlatform.instance.stopForegroundService();
  }
}
