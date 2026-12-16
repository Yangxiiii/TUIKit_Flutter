import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:tencent_calls_uikit/src/common/utils/app_lifecycle.dart';
import 'package:tencent_calls_uikit/src/tui_call_kit_impl.dart';
import 'package:tencent_cloud_uikit_core/tencent_cloud_uikit_core.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/bridge/chat/deprecated/call_service.dart';
import 'package:tencent_calls_uikit/src/bridge/chat/deprecated/call_ui_extension.dart';
import 'package:tencent_calls_uikit/src/bridge/chat/event_bus_handler.dart';

/// 注册 CallKit 的宿主集成，并维护被通话浮层覆盖的 Android 根路由。
class Bootloader extends NavigatorObserver {
  static Bootloader get instance => _instance;
  static final Bootloader _instance = Bootloader();

  /// Android 预测性返回先检查宿主路由的弹出资格，再分发提交事件。
  final _callPopEntry = _CoveredHostPopEntry();

  /// 通话层能处理返回时，暂时关掉被覆盖页面的预测性弹出。
  void setCallHandlesBack(bool handlesBack) {
    _callPopEntry.canPopNotifier.value = !handlesBack;
  }

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (previousTopRoute is PageRoute<dynamic>) {
      previousTopRoute.unregisterPopEntry(_callPopEntry);
    }
    if (topRoute is PageRoute<dynamic>) {
      topRoute.registerPopEntry(_callPopEntry);
    }
    if (!kIsWeb && Platform.isAndroid) {
      // 冷启动时宿主 Navigator 可能晚于 resumed。路由可绘制后补一次通话接管。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        TUICallKitImpl.instance.restoreAndroidLockedCallPresentation();
      });
    }
  }

  Bootloader() {
    _bootstrap();
  }

  ITUINotificationCallback loginSuccessCallBack = (arg) {
    TUICallKitImpl.instance.handleLoginSuccess(
      arg['sdkAppId'],
      arg['userId'],
      arg['userSig'],
    );
  };

  ITUINotificationCallback logoutSuccessCallBack = (arg) {
    TUICallKitImpl.instance.handleLogoutSuccess();
  };

  ITUINotificationCallback imSDKInitSuccessCallBack = (arg) {
    TUICallKitPlatform.instance.imSDKInitSuccess();
  };

  void _bootstrap() {
    AppLifecycle.instance;
    EventBusHandler.instance;
    TUICallKitPlatform.instance;

    TUICore.instance.registerService(
      TUICALLKIT_SERVICE_NAME,
      CallService.instance,
    );
    TUICore.instance.registerExtension(
      TUIExtensionID.joinInGroup,
      CallUIExtension.instance,
    );

    TUICore.instance.registerEvent(loginSuccessEvent, loginSuccessCallBack);
    TUICore.instance.registerEvent(logoutSuccessEvent, logoutSuccessCallBack);

    TUICore.instance.registerEvent(
      imSDKInitSuccessEvent,
      imSDKInitSuccessCallBack,
    );
  }
}

/// 将预测性返回留给覆盖宿主页面的通话层，宿主弹窗仍可独立处理返回。
final class _CoveredHostPopEntry extends PopEntry<Object?> {
  @override
  final ValueNotifier<bool> canPopNotifier = ValueNotifier<bool>(true);
}
