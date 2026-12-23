import 'dart:async';

import 'package:app_core/app_core.dart';
import 'package:app_service/app_service.dart';
import 'package:tuikit_atomic_x/atomicx.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:tencent_calls_uikit/src/common/platform/call_kit_platform_interface.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';

/// 等待对应的腾讯通话邀请就绪，再转发 iOS 系统通话操作。
class VoIPDataSyncHandler {
  VoIPDataSyncHandler({
    required ({String id, CallParticipantStatus status, bool incoming})
    Function()
    readCall,
    required Future<bool> Function() accept,
    required Future<bool> Function() reject,
    required Future<bool> Function() hangup,
    required void Function(String callId) silenceIncomingRing,
  }) : _readCall = readCall,
       _accept = accept,
       _reject = reject,
       _hangup = hangup,
       _silenceIncomingRing = silenceIncomingRing;

  /// 从通话 Store 读取同一场次的标识、方向与接听状态。
  final ({String id, CallParticipantStatus status, bool incoming}) Function()
  _readCall;

  final Future<bool> Function() _accept;
  final Future<bool> Function() _reject;
  final Future<bool> Function() _hangup;
  final void Function(String callId) _silenceIncomingRing;

  /// 系统界面可先于引擎展示。仅保留最近的动作，结束动作覆盖尚未执行的接听。
  ({String callId, bool accept})? _pendingAction;

  /// 仅本轮系统接听有权在异步失败后恢复按钮，同场再次邀请重新分配标记。
  Object? _answerAttempt;

  void handleVoipChangeMute(bool mute) {
    if (mute) {
      CallManager.instance.closeLocalMicrophone();
    } else {
      CallManager.instance.openLocalMicrophone();
    }
  }

  void handleVoipChangeAudioPlaybackDevice(AudioRoute audioDevice) {
    CallManager.instance.setAudioRoute(audioDevice);
  }

  /// 用户结束系统通话后，先禁止对应场次重新响铃，再按引擎状态结束通话。
  void handleVoipHangup(String callId) {
    if (callId.isEmpty) return;
    clearConnectingCall(callId);
    _silenceIncomingRing(callId);
    _pendingAction = (callId: callId, accept: false);
    _applyPendingAction();
  }

  /// 引擎确认同一个来电后，复用应用内接听流程及媒体权限校验。
  void handleVoipAccept(String callId) {
    if (callId.isEmpty) return;
    final call = _readCall();
    final connecting = GlobalState.instance.systemConnectingCallId;
    if (connecting.value == callId ||
        (call.id == callId && call.status == CallParticipantStatus.accept)) {
      return;
    }
    connecting.value = callId;
    // 系统接听可能先于 IM 邀请，回到 App 等待权限时也避免重新响铃。
    _silenceIncomingRing(callId);
    _pendingAction = (callId: callId, accept: true);
    _applyPendingAction();
  }

  /// 场次或本人状态更新后，复核先到的系统动作。
  void handleCallStateChanged() {
    if (_pendingAction == null) return;
    // SDK 分步写入场次、本人状态并通知来电；等来电回调完成设备代次切换后再接听。
    scheduleMicrotask(_applyPendingAction);
  }

  /// 丢弃该场次的待处理动作，同步关闭匹配的 iOS 系统通话界面。
  void handleCallEnded(String callId) {
    clearConnectingCall(callId);
    if (_pendingAction?.callId == callId) _pendingAction = null;
    // 复用 App 收到的结束事件，覆盖原生观察者漏掉的挂断。
    TUICallKitPlatform.instance.finishVoIPCall(callId);
  }

  /// SDK 已接通或已结束时，清除原场次的接通过渡提示。
  void clearConnectingCall(String callId) {
    final connecting = GlobalState.instance.systemConnectingCallId;
    if (connecting.value == callId) {
      _answerAttempt = null;
      connecting.value = null;
    }
  }

  /// 登出时释放尚未处理的系统操作。
  void clear() {
    _pendingAction = null;
    _answerAttempt = null;
    GlobalState.instance.systemConnectingCallId.value = null;
  }

  /// 接听和拒接接口操作引擎当前场次，必须先核对来电 ID 和状态。
  void _applyPendingAction() {
    final action = _pendingAction;
    if (action == null) return;
    final call = _readCall();
    if (call.id != action.callId || !call.incoming) return;

    if (call.status == CallParticipantStatus.waiting) {
      _pendingAction = null;
      unawaited(_perform(action.accept ? () => _acceptCall(call.id) : _reject));
    } else if (!action.accept && call.status == CallParticipantStatus.accept) {
      _pendingAction = null;
      unawaited(_perform(_hangup));
    }
  }

  /// 权限或接听失败后恢复当前邀请的接听入口，允许用户重试。
  Future<bool> _acceptCall(String callId) async {
    final attempt = _answerAttempt = Object();
    var accepted = false;
    try {
      accepted = await _accept();
      return accepted;
    } finally {
      if (!accepted && _answerAttempt == attempt) clearConnectingCall(callId);
    }
  }

  /// 系统按钮没有 Flutter 调用方等候结果，失败时保留可查的诊断日志。
  Future<void> _perform(Future<bool> Function() operation) async {
    final logger = AppServiceLocator.maybeGet<AppLogger>();
    try {
      if (!await operation()) logger?.warning('iOS 系统通话操作失败');
    } catch (error, stackTrace) {
      logger?.error('iOS 系统通话操作异常', error: error, stackTrace: stackTrace);
    }
  }
}
