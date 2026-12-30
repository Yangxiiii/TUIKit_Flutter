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

  /// 展示和更新同一账号下的 Android 来电。成员头像按展示顺序传入，最多三项。
  void openAndroidNotificationView(
    String name,
    String avatar,
    CallMediaType mediaType, {
    required String callId,
    required String userId,
    bool multi = false,
    String? callKind,
    String? subtitle,
    List<String> memberAvatars = const [],
    int memberCount = 0,
  }) {
    instance.openAndroidNotificationView(
      name,
      avatar,
      mediaType,
      callId: callId,
      userId: userId,
      multi: multi,
      callKind: callKind,
      subtitle: subtitle,
      memberAvatars: memberAvatars,
      memberCount: memberCount,
    );
  }

  /// 将当前 SDK 场次及设备状态投影到 Android 锁屏页。
  void updateAndroidLockedControls(Map<String, Object?> state) {}

  /// 前台接管时隐藏系统展示，原场次结束后再作废已交付的通知按钮。
  void closeAndroidNotificationView({String? callId, bool hideOnly = false}) {
    instance.closeAndroidNotificationView(callId: callId, hideOnly: hideOnly);
  }

  /// 等待 Android 接受前台服务请求后，才使用锁屏窗口的媒体权限。
  /// isVideo 决定服务权限，connectedVideo 为空表示尚未确认本机接通。
  Future<void> startForegroundService(bool isVideo, {bool? connectedVideo}) =>
      instance.startForegroundService(isVideo, connectedVideo: connectedVideo);

  /// 接通或切换媒体时仅刷新当前服务的通知。
  void updateForegroundNotification(bool connectedVideo) {
    instance.updateForegroundNotification(connectedVideo);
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

  /// Android 仅在本机接通期间监听主任务移除，传空撤销监听。
  void observeTaskRemovalDuring(String? callId) {}

  /// 前台通话申请常亮，结束或退到后台时只释放通话申请的常亮。
  void setCallScreenOn(bool enabled) {}

  /// 挂断时传 true 停止本机播放远端音视频，下一场传 false 恢复，不改系统音量。
  void setRemoteCallMuted(bool muted) {}

  /// Android 原生播放操作完成后，由提交指令时的登录会话恢复通话回调。
  void Function()? onAndroidRemotePlaybackChanged;
}
