import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'call_kit_method_channel.dart';

/// 约定通话组件与各端插件之间的设备操作和通话、IM 生命周期事件。
abstract class TUICallKitPlatform extends PlatformInterface {
  TUICallKitPlatform() : super(token: _token);
  static final Object _token = Object();
  static TUICallKitPlatform _instance = MethodChannelTUICallKit();
  static TUICallKitPlatform get instance => _instance;
  static set instance(TUICallKitPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  void startVibration() {
    instance.startVibration();
  }

  void stopVibration() {
    instance.stopVibration();
  }

  void openAndroidNotificationView(
    String name,
    String avatar,
    CallMediaType mediaType,
  ) {
    instance.openAndroidNotificationView(name, avatar, mediaType);
  }

  void closeAndroidNotificationView() {
    instance.closeAndroidNotificationView();
  }

  void startForegroundService(bool isVideo) {
    instance.startForegroundService(isVideo);
  }

  void stopForegroundService() {
    instance.stopForegroundService();
  }

  Future<bool> isScreenLocked() {
    return instance.isScreenLocked();
  }

  void imSDKInitSuccess() {
    instance.imSDKInitSuccess();
  }

  /// 将宿主已登录的 IM 账号同步给 iOS VoIP 扩展，触发设备 token 上报。
  void imLoginSuccess(String userId) {
    instance.imLoginSuccess(userId);
  }

  /// 将 SDK 已结束的通话 ID 交给 iOS 系统通话界面收尾。
  void finishVoIPCall(String callId) {}

  /// Android 在已接通的语音场次观察系统电话；空值撤销监听。
  void observeSystemPhoneDuring(String? callId) {}
}
