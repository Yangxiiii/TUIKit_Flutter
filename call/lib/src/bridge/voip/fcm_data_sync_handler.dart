import 'dart:async';

import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/common/utils/logger.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

/// 同一通话 ID 只在当前登录账号内有效。
typedef AndroidCallIdentity = ({String callId, String userId});

/// 从 SDK 当前场次读取的被叫快照，通知本身不持有通话状态。
typedef AndroidIncomingCall = ({
  AndroidCallIdentity identity,
  String inviterId,
  CallMediaType mediaType,
  bool waiting,
});

/// 将 Android 系统通知绑定到 SDK 被叫邀请，并协调前台接听与后台拒接。
class FcmDataSyncHandler {
  FcmDataSyncHandler({
    required AndroidIncomingCall? Function() readCall,
    required Future<({String name, String avatar})?> Function(String)
    loadCaller,
    required void Function(String) openCallPage,
    required Future<bool> Function() accept,
    required Future<bool> Function() reject,
    required void Function(String) silenceIncomingRing,
  }) : _readCall = readCall,
       _loadCaller = loadCaller,
       _openCallPage = openCallPage,
       _accept = accept,
       _reject = reject,
       _silenceIncomingRing = silenceIncomingRing;

  final AndroidIncomingCall? Function() _readCall;
  final Future<({String name, String avatar})?> Function(String) _loadCaller;
  final void Function(String) _openCallPage;
  final Future<bool> Function() _accept;
  final Future<bool> Function() _reject;
  final void Function(String) _silenceIncomingRing;

  /// 已发给原生的场次。隐藏通知后仍需校验已交付的按钮，直到场次结束。
  AndroidCallIdentity? _presentation;

  /// 当前通知可见期间才接受异步头像更新，回前台或换场都使更新作废。
  AndroidCallIdentity? _visible;

  /// 再次进后台会创建新请求，前一次资料回包即使同场也不能覆盖当前通知。
  Object? _contactRequest;

  /// 通知接听需等 App 可交互后再进入现有 Android 权限和媒体流程。
  AndroidCallIdentity? _pendingAccept;

  /// 同场只消费一次通知接听或拒接。失败时用户可在通话页重试。
  AndroidCallIdentity? _submittedAction;

  /// 通话状态和 App 前后台变化共用同一个同步入口，避免重复发布通知。
  void sync({required bool foreground}) {
    final call = _readCall();
    final identity = call?.identity;
    final presented = _presentation;
    if (presented != null && presented != identity) endCall(presented.callId);
    if (call == null) return;

    if (!call.waiting || foreground) {
      _hideNotification();
      if (_pendingAccept == identity) {
        _pendingAccept = null;
        if (call.waiting) unawaited(_submit(_accept));
      }
      return;
    }
    if (_visible == identity || _submittedAction == identity) return;

    _presentation = _visible = identity;
    final request = _contactRequest = Object();
    // 冷启动时 IM 资料可能尚未返回，先展示可操作的来电，再尝试补充资料。
    _show(call, '', '');
    unawaited(_updateCaller(call, request));
  }

  /// 仅接收原通知对应账号的在振铃邀请。Android 的接听使用 App 自己的音频会话。
  void handleAction(
    String action,
    AndroidCallIdentity identity, {
    required bool foreground,
  }) {
    final call = _readCall();
    if (_presentation != identity ||
        call?.identity != identity ||
        call?.waiting != true ||
        _submittedAction == identity) {
      return;
    }
    switch (action) {
      case 'show':
        _openCallPage(identity.callId);
      case 'accept':
        _submittedAction = identity;
        _pendingAccept = identity;
        _silenceIncomingRing(identity.callId);
        _openCallPage(identity.callId);
        sync(foreground: foreground);
      case 'reject':
        _submittedAction = identity;
        _silenceIncomingRing(identity.callId);
        _hideNotification();
        unawaited(_submit(_reject));
    }
  }

  /// 接听或拒接失败时由通话页保留现有错误提示，迟到的回包不能恢复旧通知。
  Future<void> _submit(Future<bool> Function() action) async {
    try {
      await action();
    } catch (_) {
      Logger.error('处理 Android 通知里的来电操作失败');
    }
  }

  void _show(AndroidIncomingCall call, String name, String avatar) {
    TUICallKitPlatform.instance.openAndroidNotificationView(
      name,
      avatar,
      call.mediaType,
      callId: call.identity.callId,
      userId: call.identity.userId,
    );
  }

  /// 资料回包不能覆盖新邀请，也不能重新发布已被前台或取消动作撤下的通知。
  Future<void> _updateCaller(AndroidIncomingCall call, Object request) async {
    try {
      final caller = await _loadCaller(call.inviterId);
      if (caller != null &&
          _contactRequest == request &&
          _visible == call.identity &&
          _readCall() == call) {
        _show(call, caller.name, caller.avatar);
      }
    } catch (_) {
      Logger.info('Android 来电资料暂不可用');
    }
  }

  void _hideNotification() {
    final visible = _visible;
    if (visible == null) return;
    _visible = null;
    _contactRequest = null;
    TUICallKitPlatform.instance.closeAndroidNotificationView(
      callId: visible.callId,
      hideOnly: true,
    );
  }

  /// 主叫取消、超时、其他设备接听或 SDK 换场时，只撤销原邀请的系统通知。
  void endCall(String callId) {
    if (_presentation?.callId != callId) return;
    _visible = _presentation = _pendingAccept = _submittedAction = null;
    _contactRequest = null;
    TUICallKitPlatform.instance.closeAndroidNotificationView(callId: callId);
  }

  /// 账号失效或登出时作废仍在等待前台的通知动作。
  void clear() {
    final presented = _presentation;
    if (presented != null) endCall(presented.callId);
  }
}
