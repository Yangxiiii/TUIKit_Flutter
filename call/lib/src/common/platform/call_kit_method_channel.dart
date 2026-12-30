import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import '../../feature/calling_bell_feature.dart';
import '../../manager/call_manager.dart';
import 'package:tencent_calls_uikit/tencent_calls_uikit.dart';
import 'call_kit_platform_interface.dart';

/// 在 Flutter 和原生插件之间转发通话平台事件。
class MethodChannelTUICallKit extends TUICallKitPlatform {
  /// 通话插件使用的通道，负责转发原生 IM 生命周期和平台通话事件。
  final methodChannel = const MethodChannel('tencent_calls_uikit');

  /// 系统来电提示、接听与结束独立排队，冷启动时保留其对应的通话 ID。
  static const _voipActionChannel = MethodChannel(
    'tencent_calls_uikit/voip_actions',
  );

  MethodChannelTUICallKit() {
    methodChannel.setMethodCallHandler(_handleNativeCall);
    _voipActionChannel.setMethodCallHandler((call) async {
      final callId = call.arguments;
      if (callId is! String || callId.isEmpty) return;
      final kit = TUICallKitImpl.instance;
      switch (call.method) {
        case 'voipIncoming':
          kit.prepareSystemIncomingPage(callId);
        case 'voipHangup':
          kit.voIPDataSyncHandler.handleVoipHangup(callId);
        case 'voipAccept':
          kit.voIPDataSyncHandler.handleVoipAccept(callId);
      }
    });
  }

  @override
  void startVibration() {
    if (kIsWeb) return;
    methodChannel.invokeMethod('startVibration', {});
  }

  @override
  void stopVibration() {
    if (kIsWeb) return;
    methodChannel.invokeMethod('stopVibration', {});
  }

  /// 将当前邀请及展示资料交给原生层。没有已加载的应用文案时由原生资源兜底。
  @override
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
    if (kIsWeb) return;

    if (Platform.isAndroid) {
      methodChannel.invokeMethod<void>('openNotificationView', {
        "callId": callId,
        "userId": userId,
        "name": name,
        "avatar": avatar,
        "isVideo": mediaType == CallMediaType.video,
        "multi": multi,
        "callKind": callKind,
        "subtitle": subtitle,
        "memberAvatars": memberAvatars,
        "memberCount": memberCount,
      }).ignore();
    }
  }

  @override
  void updateAndroidLockedControls(Map<String, Object?> state) {
    if (!kIsWeb && Platform.isAndroid) {
      methodChannel.invokeMethod<void>('updateLockedCallControls', state).ignore();
    }
  }

  @override
  void closeAndroidNotificationView({String? callId, bool hideOnly = false}) {
    if (kIsWeb) return;

    if (Platform.isAndroid) {
      methodChannel.invokeMethod<void>('closeNotificationView', {
        'callId': callId,
        'hideOnly': hideOnly,
      }).ignore();
    }
  }

  @override
  Future<void> startForegroundService(
    bool isVideo, {
    bool? connectedVideo,
  }) async {
    if (kIsWeb) return;

    if (Platform.isAndroid) {
      await methodChannel.invokeMethod<void>('startForegroundService', {
        "isVideo": isVideo,
        "connectedVideo": connectedVideo,
      });
    }
  }

  @override
  void updateForegroundNotification(bool connectedVideo) {
    if (kIsWeb || !Platform.isAndroid) return;
    // 通知不可用时仍保留已接通的媒体服务。
    methodChannel
        .invokeMethod<void>('updateForegroundNotification', connectedVideo)
        .ignore();
  }

  @override
  void stopForegroundService() {
    if (kIsWeb) return;

    if (Platform.isAndroid) {
      methodChannel.invokeMethod('stopForegroundService', {});
    }
  }

  @override
  Future<bool> isScreenLocked() async {
    if (kIsWeb) return false;
    if (Platform.isAndroid) {
      final result = await methodChannel.invokeMethod<bool>('isScreenLocked');
      return result ?? false;
    }
    return false;
  }

  @override
  void imSDKInitSuccess() {
    if (kIsWeb) return;
    if (Platform.isAndroid) {
      // 原生端转发初始化事件，新荣耀同时准备来电渠道。设置准备失败不应阻断通话登录。
      methodChannel.invokeMethod<void>('imSDKInitSuccess').ignore();
    }
  }

  @override
  void imLoginSuccess(String userId) {
    if (!kIsWeb && Platform.isIOS) {
      // iOS 校验账号后补发登录事件，VoIP 扩展自行上报 PushKit token。
      methodChannel.invokeMethod<void>('imLoginSuccess', userId).ignore();
    }
  }

  /// 系统通话结束请求仅发往 iOS，原生会按通话 ID 核对当前会话。
  @override
  void finishVoIPCall(String callId) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS || callId.isEmpty) {
      return;
    }
    methodChannel.invokeMethod<void>('finishVoIPCall', callId).ignore();
  }

  /// iOS 按场次撤下横幅，SDK 通话及其外部电话观察继续运行。
  @override
  void dismissIncomingVoIP(String callId) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS || callId.isEmpty) {
      return;
    }
    methodChannel.invokeMethod<void>('dismissIncomingVoIP', callId).ignore();
  }

  /// 原生确认同一场的接听动作已开始后，Flutter 才能提交 SDK 信令。
  @override
  Future<bool?> joinIncomingVoIP(String callId) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS || callId.isEmpty) {
      return null;
    }
    try {
      return await methodChannel.invokeMethod<bool>('joinIncomingVoIP', callId);
    } on MissingPluginException {
      // 旧原生插件没有此入口，沿用普通应用内接听。
      return null;
    }
  }

  /// 释放本场未完成的系统动作，系统界面的结束回调仍独立处理。
  @override
  void failVoIPAnswer(String callId) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS || callId.isEmpty) {
      return;
    }
    methodChannel.invokeMethod<void>('failVoIPAnswer', callId).ignore();
  }

  /// 仅向 iOS 发送当前接通的通话 ID，由系统会话桥同时处理 SDK 的原生回调。
  @override
  void confirmVoIPAnswer(String callId) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS || callId.isEmpty) {
      return;
    }
    methodChannel.invokeMethod<void>('confirmVoIPAnswer', callId).ignore();
  }

  /// 最多等十秒。系统未激活时保留已接通的通话与手动设备入口。
  @override
  Future<bool> waitForVoIPAudio(String callId) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return true;
    if (callId.isEmpty) return false;
    return await methodChannel.invokeMethod<bool>('waitForVoIPAudio', callId)
            .timeout(const Duration(seconds: 10), onTimeout: () => false) ??
        false;
  }

  /// 原生只回传开始观察时的场次标识，以便拒绝迟到的接听事件。
  @override
  void observeSystemPhoneDuring(String? callId) {
    if (!kIsWeb &&
        (Platform.isAndroid || defaultTargetPlatform == TargetPlatform.iOS)) {
      methodChannel
          .invokeMethod<void>('observeSystemPhoneDuring', callId)
          .ignore();
    }
  }

  /// 只同步已接通场次，旧插件不支持任务移除监听时不影响正常通话。
  @override
  void observeTaskRemovalDuring(String? callId) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    methodChannel
        .invokeMethod<void>('observeTaskRemovalDuring', callId)
        .ignore();
  }

  /// Android 和 iOS 共用前台常亮开关，旧插件不支持时不阻断通话。
  @override
  void setCallScreenOn(bool enabled) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    methodChannel.invokeMethod<void>('setCallScreenOn', enabled).ignore();
  }

  /// 按发送顺序切换远端播放。旧插件缺少该方法或未回包时，挂断和下一场通话仍能继续。
  @override
  void setRemoteCallMuted(bool muted) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    final restore = onAndroidRemotePlaybackChanged;
    final result = methodChannel.invokeMethod<void>(
      'setRemoteCallMuted',
      muted,
    );
    if (defaultTargetPlatform == TargetPlatform.android && restore != null) {
      // 原生获取通话引擎时可能切换回调接收方，后续静音失败也要恢复原 Dart 端口。
      result.whenComplete(restore).ignore();
    } else {
      result.ignore();
    }
  }

  /// 系统接听回调等待挂断处理结束，iOS 收到回执后才释放后台执行时间。
  Future<Object?> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case "videoAudioRoutePickerOpened":
        // iOS 系统面板独立切换蓝牙路由，接通时须保留用户在振铃阶段的选择。
        CallManager.instance.preserveAudioRouteSelection();
        break;
      case "voipMute":
        _handleVoipChangeMute(call);
        break;
      case "voipAudioPlaybackDevice":
        _handleVoipChangeAudioPlaybackDevice(call);
        break;
      case "androidIncomingScreenOff":
      case "iosIncomingScreenOff":
        // 仅接受原生监听回传的振铃序号，避免无效广播影响当前来电。
        final generation = call.arguments;
        if (generation is int &&
            ((call.method == 'androidIncomingScreenOff' &&
                    defaultTargetPlatform == TargetPlatform.android) ||
                (call.method == 'iosIncomingScreenOff' &&
                    defaultTargetPlatform == TargetPlatform.iOS))) {
          CallingBellFeature.instance.silenceIncomingRing(generation);
        }
        break;
      case "systemPhoneConnected":
        final callId = call.arguments;
        if (callId is String && callId.isNotEmpty) {
          await CallManager.instance.endForSystemPhone(callId);
        }
        break;
      case "androidIncomingCallAction":
        _handleAndroidIncomingCallAction(call.arguments);
        break;
      case "androidLockedCallAction":
        return _handleAndroidLockedCallAction(call.arguments);
      default:
        break;
    }
    return null;
  }

  /// Android 锁屏窗口等待明确回执。两个视频引用只能成对提交。
  Future<bool> _handleAndroidLockedCallAction(Object? arguments) async {
    if (kIsWeb || !Platform.isAndroid || arguments is! Map<Object?, Object?>) {
      return false;
    }
    final action = arguments['action'];
    final callId = arguments['callId'];
    final userId = arguments['userId'];
    final local = arguments['localView'];
    final remote = arguments['remoteView'];
    if (action is! String ||
        callId is! String ||
        callId.isEmpty ||
        userId is! String ||
        userId.isEmpty) {
      return false;
    }
    final video = local is int && local > 0 && remote is int && remote > 0
        ? (local: local, remote: remote)
        : null;
    if (video == null && (local != null || remote != null)) return false;
    return TUICallKitImpl.instance.handleAndroidLockedCallAction(action, (
      callId: callId,
      userId: userId,
    ), video);
  }

  /// 仅转发具备完整场次和账号标识的 Android 通知动作。
  void _handleAndroidIncomingCallAction(Object? arguments) {
    if (kIsWeb || !Platform.isAndroid || arguments is! Map<Object?, Object?>) {
      return;
    }
    final action = arguments['action'];
    final callId = arguments['callId'];
    final userId = arguments['userId'];
    if (action is String && callId is String && userId is String) {
      TUICallKitImpl.instance.handleAndroidIncomingCallAction(
        action,
        callId,
        userId,
      );
    }
  }

  void _handleVoipChangeMute(MethodCall call) {
    bool mute = call.arguments['mute'];
    TUICallKitImpl.instance.voIPDataSyncHandler.handleVoipChangeMute(mute);
  }

  void _handleVoipChangeAudioPlaybackDevice(MethodCall call) {
    AudioRoute audioDevice = call.arguments['audioPlaybackDevice'] == 0
        ? AudioRoute.speakerphone
        : AudioRoute.earpiece;
    TUICallKitImpl.instance.voIPDataSyncHandler
        .handleVoipChangeAudioPlaybackDevice(audioDevice);
  }
}
