import 'package:app_ui/app_ui.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'permission_method_channel.dart';

/// Permission types supported by the plugin.
enum PermissionType {
  /// Camera permission
  camera('camera'),

  /// Microphone/audio recording permission
  microphone('microphone'),

  /// Photo library/gallery permission
  /// - iOS: Photos permission
  /// - Android 14+: READ_MEDIA_IMAGES, READ_MEDIA_VIDEO (full access)
  ///                READ_MEDIA_VISUAL_USER_SELECTED (limited access)
  /// - Android 13: READ_MEDIA_IMAGES, READ_MEDIA_VIDEO
  /// - Android <13: READ_EXTERNAL_STORAGE
  photos('photos'),

  /// Storage permission (file/external storage)
  /// - iOS: Not applicable
  /// - Android 13+: READ_EXTERNAL_STORAGE
  /// - Android <13: READ_EXTERNAL_STORAGE, WRITE_EXTERNAL_STORAGE
  storage('storage'),

  /// Notifications permission
  notification('notification'),

  /// 鸿蒙登录读取设备标识时所需的系统跟踪授权。
  tracking('tracking'),

  /// System alert window permission (overlay/floating window)
  /// - iOS: Not applicable (always granted)
  /// - Android: SYSTEM_ALERT_WINDOW permission
  ///   Required for displaying floating windows over other apps
  systemAlertWindow('systemAlertWindow'),

  /// Display over other apps permission (same as systemAlertWindow)
  /// - iOS: Not applicable (always granted)
  /// - Android: SYSTEM_ALERT_WINDOW permission
  ///   Required for bringing app to foreground from background
  displayOverOtherApps('displayOverOtherApps');

  const PermissionType(this.identifier);

  /// Permission identifier
  final String identifier;

  /// Get platform-specific permission string
  /// Note: For Android, actual permissions are determined by OS version
  String get platformValue => identifier;
}

/// 平台权限状态，用于区分系统可继续询问与需要手动开启的情况。
enum PermissionStatus {
  /// Fully granted — the feature is available.
  granted('granted'),

  /// Denied or unauthorized — the feature is unavailable. Covers both
  /// retryable denials and system-restricted states (Restricted / Unknown).
  denied('denied'),

  /// Permanently denied — the feature is unavailable and the user must be
  /// guided to the system Settings to re-enable it.
  permanentlyDenied('permanentlyDenied'),

  /// Partially granted — the feature works with reduced scope.
  /// - iOS: Photos limited access (iOS 14+); provisional / ephemeral
  ///   notifications.
  /// - Android: Photos partial access (Android 14+, "Allow access to
  ///   selected photos and videos only").
  limited('limited'),

  /// Not yet determined — the user has never been asked for this permission.
  /// - iOS: Maps to the native `notDetermined` / `undetermined` state.
  ///   The OS will surface its native prompt the next time the permission
  ///   is requested (or, for some APIs, when the underlying resource is
  ///   first accessed by the SDK).
  /// - Android: Currently unused (Android distinguishes the first-ask state
  ///   via `shouldShowRationale` plus a persisted flag and does not expose
  ///   this value).
  ///
  /// Callers deciding whether to send the user to the system Settings should
  /// EXCLUDE this state — `notDetermined` is not a refusal, just an absence
  /// of prior interaction.
  notDetermined('notDetermined');

  const PermissionStatus(this.value);

  /// String value of the status
  final String value;

  /// 完整授权和系统允许的部分授权均可使用相应功能。
  bool get isUsable => this == granted || this == limited;

  /// Parse status from string
  static PermissionStatus fromString(String value) {
    switch (value.toLowerCase()) {
      case 'granted':
        return PermissionStatus.granted;
      case 'permanentlydenied':
      case 'permanently_denied':
        return PermissionStatus.permanentlyDenied;
      case 'limited':
        return PermissionStatus.limited;
      case 'notdetermined':
      case 'not_determined':
      case 'undetermined':
        return PermissionStatus.notDetermined;
      case 'denied':
      case 'restricted':
      case 'unknown':
      default:
        return PermissionStatus.denied;
    }
  }
}

/// 通过平台桥接读取系统权限，并为无法再弹出系统授权的入口提供公共设置提示。
class Permission {
  Permission._(); // Private constructor to prevent instantiation

  /// 与各端共享同一个系统权限通道，查询和请求使用相同的权限标识。
  static final PermissionMethodChannel _channel = PermissionMethodChannel();

  /// 全屏原生相册在自己的窗口中显示引导，沿用 Flutter 的本地化文案和语义颜色。
  static Map<String, String> albumCameraPrompt(BuildContext context) {
    final text = AppLocalization.of(context);
    final colors = context.appColors;
    String colorValue(Color color) =>
        '#${color.toARGB32().toRadixString(16).padLeft(8, '0')}';
    return {
      'title': text.resolve(
          'chat.uikit.callPermissionTitle.camera', '摄像头权限未开启'),
      'message': text.resolve('chat.uikit.albumCameraPermissionMessage',
          '无法拍照，请前往系统设置开启摄像头权限。'),
      'cancel': text.resolve('chat.uikit.callPermissionLater', '暂不开启'),
      'confirm': text.resolve('chat.uikit.permissionOpenSettings', '前往设置'),
      'surface': colorValue(colors.dialogBackground),
      'foreground': colorValue(colors.dialogForeground),
      'secondary': colorValue(colors.outline),
      'secondaryText': colorValue(colors.textPrimary),
      'primary': colorValue(colors.primary),
      'primaryText': colorValue(colors.onPrimary),
      'scrim': colorValue(colors.scrim.withValues(alpha: .4)),
    };
  }

  /// Check permission status
  static Future<PermissionStatus> check(PermissionType permission) async {
    try {
      final result = await _channel.invokeMethod<String>(
        'checkPermissionStatus',
        {'permission': permission.platformValue},
      );
      return PermissionStatus.fromString(result ?? 'denied');
    } catch (e) {
      return PermissionStatus.denied;
    }
  }

  /// Request permissions
  static Future<Map<PermissionType, PermissionStatus>> request(
    List<PermissionType> permissions,
  ) async {
    try {
      final permissionStrings =
          permissions.map((p) => p.platformValue).toList();
      final result = await _channel.invokeMethod<Map>(
        'requestPermissions',
        {'permissions': permissionStrings},
      );

      if (result == null) return {};

      final Map<PermissionType, PermissionStatus> statusMap = {};
      for (var permission in permissions) {
        final statusString = result[permission.platformValue]?.toString();
        if (statusString != null) {
          statusMap[permission] = PermissionStatus.fromString(statusString);
        }
      }
      return statusMap;
    } catch (e) {
      return {};
    }
  }

  /// Navigate to app settings
  static Future<bool> openAppSettings() async {
    try {
      final result = await _channel.invokeMethod<bool>('openAppSettings');
      return result ?? false;
    } catch (e) {
      return false;
    }
  }

  /// 优先使用系统授权；仅把此轮无法弹出系统询问的拒绝交给设置引导。
  /// 锁屏接听可关闭安卓已拒绝状态的探测，避免等待一个不会弹出的授权窗口。
  static Future<PermissionStatus> authorize(
    PermissionType type, {
    PermissionStatus? initialStatus,
    Future<bool> Function()? beforeRequest,
    bool retryBlockedOnAndroid = true,
  }) async {
    if (kIsWeb) return PermissionStatus.granted;
    final previous = initialStatus ?? await check(type);
    if (previous.isUsable) return previous;

    // iOS 可直接确认已拒绝；安卓前台入口仍可探测一次，避免厂商返回不准确的状态。
    if (previous == PermissionStatus.permanentlyDenied &&
        (defaultTargetPlatform == TargetPlatform.iOS || !retryBlockedOnAndroid)) {
      return previous;
    }
    if (beforeRequest != null && !await beforeRequest()) {
      return PermissionStatus.denied;
    }
    final requested = (await request([type]))[type] ?? PermissionStatus.denied;
    if (requested.isUsable) return requested;
    // 鸿蒙回包明确给出系统弹窗是否出现；其他平台本次刚拒绝时不叠加说明。
    if (requested == PermissionStatus.permanentlyDenied &&
        (previous == PermissionStatus.permanentlyDenied ||
            defaultTargetPlatform == TargetPlatform.ohos)) {
      return requested;
    }
    return PermissionStatus.denied;
  }

  /// 按调用顺序核对功能所需的权限，缺少任一权限时不继续开启设备。
  static Future<bool> checkAndRequest(
    BuildContext context,
    List<PermissionType> permissionTypes, {
    PermissionStatus? initialStatus,
    bool Function()? isCurrent,
  }) async {
    bool active() => context.mounted && (isCurrent?.call() ?? true);
    for (final (index, type) in permissionTypes.indexed) {
      if (!active()) return false;
      final status = await authorize(
        type,
        initialStatus: index == 0 ? initialStatus : null,
        beforeRequest: () async => active(),
      );
      if (!context.mounted || isCurrent?.call() == false) return false;
      if (status.isUsable) continue;
      if (status == PermissionStatus.permanentlyDenied) {
        await showSettingsPrompt(context, type, isCurrent: isCurrent);
      }
      return false;
    }
    return true;
  }

  /// 已确认系统无法继续询问时展示设置入口，只有明确点击才打开系统设置。
  static Future<void> showSettingsPrompt(
    BuildContext context,
    PermissionType type, {
    bool Function()? isCurrent,
  }) async {
    if (!context.mounted || isCurrent?.call() == false) return;
    final confirmed = await showPermissionDialog(context, type);
    if (confirmed && context.mounted && isCurrent?.call() != false) {
      await openAppSettings();
    }
  }

  /// 弹窗关闭、返回及取消均按未授权处理，设置跳转由调用方决定。
  static Future<bool> showPermissionDialog(
    BuildContext context,
    PermissionType permissionType,
  ) async =>
      await showDialog<bool>(
        context: context,
        barrierColor: context.appColors.scrim.withValues(alpha: .4),
        barrierDismissible: false,
        builder: (dialogContext) => buildSettingsPrompt(
          dialogContext,
          permissionType,
          onCancel: () => Navigator.of(dialogContext).pop(false),
          onConfirm: () => Navigator.of(dialogContext).pop(true),
        ),
      ) ??
      false;

  /// 供普通对话框和通话浮层共用的权限说明布局及操作文案。
  static Widget buildSettingsPrompt(
    BuildContext context,
    PermissionType type, {
    required VoidCallback onCancel,
    required VoidCallback onConfirm,
    String semanticsIdentifier = 'app.permission',
  }) {
    final text = AppLocalization.of(context);
    final (title, content) = switch (type) {
      PermissionType.camera => (
          text.resolve('chat.uikit.callPermissionTitle.camera', '摄像头权限未开启'),
          text.resolve('chat.uikit.callPermissionContent.camera',
              '无法使用视频功能，请前往系统设置开启摄像头权限。'),
        ),
      PermissionType.microphone => (
          text.resolve('chat.uikit.callPermissionTitle.microphone', '麦克风权限未开启'),
          text.resolve('chat.uikit.callPermissionContent.microphone',
              '无法使用语音功能，请前往系统设置开启麦克风权限。'),
        ),
      PermissionType.photos => (
          text.resolve('chat.uikit.permissionPhotosTitle', '相册权限未开启'),
          text.permissionDeniedPhotos,
        ),
      PermissionType.storage => (
          text.resolve('chat.uikit.permissionStorageTitle', '存储权限未开启'),
          text.permissionDeniedStorage,
        ),
      PermissionType.notification => (
          text.resolve('chat.uikit.permissionNotificationTitle', '通知权限未开启'),
          text.permissionDeniedNotification,
        ),
      PermissionType.tracking => (
          text.resolve('auth.devicePermissionTitle', '设备标识权限未开启'),
          text.resolve('auth.devicePermissionSettings', '请前往系统设置开启设备标识权限后再登录。'),
        ),
      PermissionType.systemAlertWindow || PermissionType.displayOverOtherApps => (
          text.resolve('chat.uikit.callOverlayPermissionTitle', '悬浮窗权限未开启'),
          text.resolve('chat.uikit.callOverlayPermissionContent', '请前往系统设置开启悬浮窗权限。'),
        ),
    };
    return AppAlertDialog(
      title: title,
      content: content,
      semanticsIdentifier: semanticsIdentifier,
      cancelText: text.resolve('chat.uikit.callPermissionLater', '暂不开启'),
      confirmText: text.resolve('chat.uikit.permissionOpenSettings', '前往设置'),
      onCancel: onCancel,
      onConfirm: onConfirm,
    );
  }
}
