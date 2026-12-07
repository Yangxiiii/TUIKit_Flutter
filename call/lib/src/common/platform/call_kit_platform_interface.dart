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

  /// 应用内接听成功后，请求 iOS 撤下匹配的来电横幅。
  void dismissIncomingVoIP(String callId) {}

  /// 请求加入匹配的 iOS 系统来电；空值表示当前通话不受系统管理。
  Future<bool?> joinIncomingVoIP(String callId) async => null;

  /// SDK 接听失败时释放匹配的系统接听动作，允许原邀请重试。
  void failVoIPAnswer(String callId) {}

  /// SDK 接听成功后，将对应的 iOS 系统会话同步为已接通。
  void confirmVoIPAnswer(String callId) {}

  /// 等待对应 iOS 系统通话的音频激活，其他平台可直接准备媒体。
  Future<bool> waitForVoIPAudio(String callId) async => true;

  /// 在符合平台条件的已接通场次观察系统电话，传空值撤销监听。
  void observeSystemPhoneDuring(String? callId) {}
}
