import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugPrint, kDebugMode, listEquals;
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/common/utils/logger.dart';
import 'package:tuikit_atomic_x/atomicx.dart';

/// 同一通话 ID 只在当前登录账号内有效。
typedef AndroidCallIdentity = ({String callId, String userId});

/// 当前锁屏窗口交给通话引擎的视频控件地址。
typedef AndroidLockedVideo = ({int local, int remote});

/// 群聊以 SDK 群 ID 为准，临时多人保留独立类型。
enum AndroidCallKind {
  single,
  group,
  temporaryMulti;

  /// 群成员资料可能迟到，真实群属性以该次邀请的群 ID 为准。
  static AndroidCallKind fromInvitation({
    required String chatGroupId,
    required int inviteeCount,
    required bool hasGroupSnapshot,
  }) {
    if (chatGroupId.isNotEmpty) return group;
    return inviteeCount > 1 || hasGroupSnapshot ? temporaryMulti : single;
  }
}

/// 原生窗口的设备按钮，只向匹配的已接通场次交付。
enum AndroidLockedDevice { microphone, speaker, camera, flip }

/// 从 SDK 当前场次读取的被叫快照，通知本身不持有通话状态。
typedef AndroidIncomingCall = ({
  AndroidCallIdentity identity,
  String inviterId,
  CallMediaType mediaType,
  bool waiting,
  AndroidCallKind kind,
  String? subtitle,
  List<String> memberAvatars,
  int memberCount,
});

/// 将 Android 系统通知和锁屏窗口绑定到同一个 SDK 被叫邀请。
class FcmDataSyncHandler {
  FcmDataSyncHandler({
    required AndroidIncomingCall? Function() readCall,
    required Future<({String name, String avatar})?> Function(String)
    loadCaller,
    required void Function(String) openCallPage,
    required Future<bool> Function() accept,
    required Future<bool> Function() reject,
    required Future<bool> Function(AndroidIncomingCall) acceptLocked,
    required Future<bool> Function() hangup,
    required Future<bool> Function(AndroidIncomingCall, AndroidLockedDevice)
    changeDevice,
    required void Function(AndroidIncomingCall, AndroidLockedVideo) bindVideo,
    required void Function(String) silenceIncomingRing,
  }) : _readCall = readCall,
       _loadCaller = loadCaller,
       _openCallPage = openCallPage,
       _accept = accept,
       _reject = reject,
       _acceptLocked = acceptLocked,
       _hangup = hangup,
       _changeDevice = changeDevice,
       _bindVideo = bindVideo,
       _silenceIncomingRing = silenceIncomingRing;

  final AndroidIncomingCall? Function() _readCall;
  final Future<({String name, String avatar})?> Function(String) _loadCaller;
  final void Function(String) _openCallPage;
  final Future<bool> Function() _accept;
  final Future<bool> Function() _reject;
  final Future<bool> Function(AndroidIncomingCall) _acceptLocked;
  final Future<bool> Function() _hangup;

  /// 只转交当前已接通窗口的操作，设备状态以通话引擎更新为准。
  final Future<bool> Function(AndroidIncomingCall, AndroidLockedDevice)
  _changeDevice;
  final void Function(AndroidIncomingCall, AndroidLockedVideo) _bindVideo;
  final void Function(String) _silenceIncomingRing;

  /// 结束场次与再邀轮次各自最多保留的条数，避免随登录时间持续增长。
  static const _retainedEndCount = 16;

  /// 当前登录期间保留最近的结束场次，防止迟到的 Store 快照恢复来电。
  final _endedCalls =
      <AndroidCallIdentity, ({String? attemptId, int idleGeneration})>{};

  /// 保留当前登录最近的再邀轮次，避免恢复来电后清除结束记录时丢失去重依据。
  final _recentInvites = <(AndroidCallIdentity, String)>{};

  /// 同场群邀请可复用请求标识，旧端也可能没有标识。以 SDK 回到空闲区分前后两次参与。
  int _idleGeneration = 0;

  /// SDK 的真实邀请事件携带的请求标识，结束时与当前账号和场次一起登记。
  ({AndroidCallIdentity identity, String? attemptId})? _latestInvitation;

  /// 已发给原生的场次。隐藏通知后仍需校验已交付的按钮，直到场次结束。
  AndroidCallIdentity? _presentation;

  /// 当前通知可见期间才接受异步头像更新，回前台或换场都使更新作废。
  AndroidCallIdentity? _visible;

  /// 只记当前可见通知的展示资料，以便更新成员时保留已到达的联系人资料。
  AndroidIncomingCall? _displayed;
  ({String name, String avatar})? _caller;

  /// 再次进后台会创建新请求，前一次资料回包即使同场也不能覆盖当前通知。
  Object? _contactRequest;

  /// 通知接听需等 App 可交互后再进入现有 Android 权限和媒体流程。
  AndroidCallIdentity? _pendingAccept;

  /// 同场只消费一次通知接听或拒接。失败时用户可在通话页重试。
  AndroidCallIdentity? _submittedAction;

  /// 锁屏窗口从提交接听到交回 OA 期间独占该场。使用独立标记区分同一场的重试。
  ({AndroidCallIdentity identity, Object attempt})? _lockedCall;

  /// 收到接听成功后才允许同一个锁屏窗口请求挂断和更新视频控件。
  bool _lockedConnected = false;

  /// 挂断等待 SDK 时合并重复点击，失败后允许重试。
  bool _lockedHangingUp = false;

  /// Android 引擎后台运行时，整个接听过程由可见的原生窗口处理。
  bool get hasLockedCall => _lockedCall != null;

  /// 权限或前台服务等待期间，用本次锁屏接听标记区分同场重试和主动取消。
  Object? get lockedAttempt => _lockedCall?.attempt;

  /// 通话页首帧仅可接管已成功接听的原场次。
  AndroidCallIdentity? get connectedLockedCall =>
      _lockedConnected ? _lockedCall?.identity : null;

  /// 前台横幅、铃声和系统来电共用同一个结束判断。
  bool hasEnded(AndroidCallIdentity identity) =>
      _endedCalls.containsKey(identity);

  /// 只记录本机已经离场，空闲状态本身不能恢复来电。
  void observeIdle() => _idleGeneration++;

  /// 主动重入没有新邀请。仅在引擎确认群通话再次接通后解除上一次离场记录。
  bool resumeGroupCall(AndroidCallIdentity identity) {
    final ended = _endedCalls[identity];
    if (ended == null || ended.idleGeneration == _idleGeneration) return false;
    _endedCalls.remove(identity);
    return true;
  }

  /// 仅由 SDK 邀请事件登记。整场请求标识用于兼容旧端，再邀轮次只用于本机去重。
  bool recordInvitation(
    AndroidCallIdentity identity,
    String? attemptId, {
    bool isGroupInvitation = false,
    String? inviteAttempt,
  }) {
    // 同一轮可能重复送达，等待接听时也不能重置已经提交的按钮操作。
    final round = inviteAttempt == null ? null : (identity, inviteAttempt);
    if (round != null && _recentInvites.contains(round)) return false;

    final ended = _endedCalls[identity];
    if (ended != null) {
      // 新请求可直接放行。群聊和临时多人复用整场标识时，必须先观察到本机空闲。
      final newAttempt = attemptId != null && attemptId != ended.attemptId;
      final reinvited = _idleGeneration != ended.idleGeneration &&
          (isGroupInvitation || round != null || attemptId == null);
      if (!newAttempt && !reinvited) return false;
      _endedCalls.remove(identity);
    }
    // 仅登记已放行的轮次，避免早于空闲回调的事件吞掉随后有效的邀请。
    if (round != null) {
      // 漏收上轮结束时，原通知的待接听、拒接和锁屏凭据不能接管同场新批次。
      if (isGroupInvitation && ended == null && _latestInvitation?.identity == identity) {
        _closePresentation(identity);
      }
      _recentInvites.add(round);
      if (_recentInvites.length > _retainedEndCount) {
        _recentInvites.remove(_recentInvites.first);
      }
    }
    _latestInvitation = (identity: identity, attemptId: attemptId);
    return true;
  }

  /// 通话状态和 App 前后台变化共用同一个同步入口，避免重复发布通知。
  void sync({required bool foreground}) {
    final call = _readCall();
    final identity = call?.identity;
    final presented = _presentation;
    if (presented != null && presented != identity) {
      _closePresentation(presented);
    }
    if (call == null || hasEnded(call.identity)) return;

    if (_lockedCall?.identity == identity) return;
    if (!call.waiting || foreground) {
      _hideNotification();
      if (_pendingAccept == identity) {
        _pendingAccept = null;
        if (call.waiting) unawaited(_submit(_accept));
      }
      return;
    }
    if (_submittedAction == identity) return;
    if (_visible == identity) {
      final previous = _displayed;
      if (previous == null ||
          previous.mediaType != call.mediaType ||
          previous.kind != call.kind ||
          previous.subtitle != call.subtitle ||
          previous.memberCount != call.memberCount ||
          !listEquals(previous.memberAvatars, call.memberAvatars)) {
        _show(call);
      }
      return;
    }

    _presentation = _visible = identity;
    _caller = null;
    final request = _contactRequest = Object();
    // 冷启动时 IM 资料可能尚未返回，先展示可操作的来电，再尝试补充资料。
    if (kDebugMode) debugPrint('OA来电诊断 Dart 提交系统来电');
    _show(call);
    unawaited(_updateCaller(call, request));
  }

  /// OA 确认画出原通话后关闭锁屏窗口。迟到的首帧不得影响已切换的邀请。
  bool completeLockedHandoff(AndroidCallIdentity identity) {
    if (connectedLockedCall != identity || _readCall()?.identity != identity) {
      return false;
    }
    _clearLockedCall();
    _hideNotification();
    return true;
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
        _lockedCall != null ||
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

  /// 原生已校验该窗口的凭据和可见性，这里再次核对 SDK 当前邀请与已登录账号。
  Future<bool> handleLockedAction(
    String action,
    AndroidCallIdentity identity,
    AndroidLockedVideo? video,
  ) async {
    final call = _readCall();
    if (call == null ||
        call.identity != identity ||
        _presentation != identity) {
      return false;
    }
    final locked = _lockedCall;
    if (action == 'accept' &&
        video == null &&
        call.waiting &&
        locked == null &&
        _visible == identity &&
        _submittedAction != identity) {
      final attempt = (identity: identity, attempt: Object());
      _lockedCall = attempt;
      try {
        if (!await _acceptLocked(call) ||
            _lockedCall != attempt ||
            _readCall()?.identity != identity) {
          return false;
        }
        _lockedConnected = true;
        return true;
      } catch (_) {
        Logger.error('Android 锁屏接听失败');
        return false;
      } finally {
        // 结束和换场可在回包前到达，迟到的失败只允许清理自己的接听尝试。
        if (_lockedCall == attempt && !_lockedConnected) _clearLockedCall();
      }
    }
    // 接听信令未确认时用户仍能主动结束。先作废接听尝试，迟到成功不得重新展示锁屏。
    if (action == 'cancelAnswer' && locked?.identity == identity && video == null) {
      _clearLockedCall();
      try {
        return await (call.waiting ? _reject() : _hangup());
      } catch (_) {
        Logger.error('Android 锁屏取消接听失败');
        return false;
      }
    }
    if (locked?.identity != identity || !_lockedConnected) return false;
    if (action == 'video' && video != null) {
      _bindVideo(call, video);
      return true;
    }
    if (video == null && !_lockedHangingUp) {
      final device = AndroidLockedDevice.values
          .where((device) => device.name == action)
          .firstOrNull;
      if (device != null) {
        try {
          return await _changeDevice(call, device);
        } catch (_) {
          Logger.error('Android 锁屏设备操作失败');
          return false;
        }
      }
    }
    if (action != 'hangup' || video != null || _lockedHangingUp) return false;
    _lockedHangingUp = true;
    try {
      return await _hangup();
    } catch (_) {
      Logger.error('Android 锁屏挂断失败');
      return false;
    } finally {
      if (_lockedCall == locked) _lockedHangingUp = false;
    }
  }

  /// 归还窗口操作权后，旧锁屏按钮不能影响 OA 内已接通的页面。
  void _clearLockedCall() {
    _lockedCall = null;
    _lockedConnected = _lockedHangingUp = false;
  }

  /// 接听或拒接失败时由通话页保留现有错误提示，迟到的回包不能恢复旧通知。
  Future<void> _submit(Future<bool> Function() action) async {
    try {
      await action();
    } catch (_) {
      Logger.error('处理 Android 通知里的来电操作失败');
    }
  }

  /// 使用同一邀请更新展示，系统按钮和到期时间继续由 Android 管理。
  void _show(AndroidIncomingCall call) {
    _displayed = call;
    TUICallKitPlatform.instance.openAndroidNotificationView(
      _caller?.name ?? '',
      _caller?.avatar ?? '',
      call.mediaType,
      callId: call.identity.callId,
      userId: call.identity.userId,
      multi: call.kind != AndroidCallKind.single,
      callKind: call.kind.name,
      subtitle: call.subtitle,
      memberAvatars: call.memberAvatars,
      memberCount: call.memberCount,
    );
  }

  /// 资料回包不能覆盖新邀请，也不能重新发布已被前台或取消动作撤下的通知。
  Future<void> _updateCaller(AndroidIncomingCall call, Object request) async {
    try {
      final caller = await _loadCaller(call.inviterId);
      final latest = _readCall();
      if (caller != null &&
          _contactRequest == request &&
          _lockedCall == null &&
          _visible == call.identity &&
          latest != null &&
          latest.identity == call.identity &&
          latest.inviterId == call.inviterId &&
          latest.waiting) {
        // 联系人回包只补名字和头像，成员和文案应取此时的最新快照。
        _caller = caller;
        _show(latest);
      }
    } catch (_) {
      Logger.info('Android 来电资料暂不可用');
    }
  }

  void _hideNotification() {
    final visible = _visible;
    if (visible == null) return;
    _visible = null;
    _displayed = null;
    _caller = null;
    _contactRequest = null;
    TUICallKitPlatform.instance.closeAndroidNotificationView(
      callId: visible.callId,
      hideOnly: true,
    );
  }

  /// 主叫取消、超时或其他设备接听时，即使还在前台也先登记结束，再撤掉原邀请。
  void endCall(AndroidCallIdentity identity) {
    if (identity.callId.isEmpty || identity.userId.isEmpty) return;
    if (!hasEnded(identity)) {
      final invitation = _latestInvitation;
      _endedCalls[identity] = (
        attemptId: invitation?.identity == identity
            ? invitation?.attemptId
            : null,
        idleGeneration: _idleGeneration,
      );
      if (_endedCalls.length > _retainedEndCount) {
        _endedCalls.remove(_endedCalls.keys.first);
      }
    }
    _closePresentation(identity);
  }

  /// 只撤下匹配账号和场次的窗口，换场与前后台切换不代表 SDK 已结束通话。
  void _closePresentation(AndroidCallIdentity identity) {
    if (_presentation != identity) return;
    _visible = _presentation = _pendingAccept = _submittedAction = null;
    _clearLockedCall();
    _displayed = null;
    _caller = null;
    _contactRequest = null;
    TUICallKitPlatform.instance.closeAndroidNotificationView(
      callId: identity.callId,
    );
  }

  /// 账号失效或登出时作废仍在等待前台的通知动作。
  void clear() {
    final presented = _presentation;
    if (presented != null) _closePresentation(presented);
    _endedCalls.clear();
    _recentInvites.clear();
    _latestInvitation = null;
    _idleGeneration = 0;
  }
}
