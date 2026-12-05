import 'package:app_service/app_service.dart' show appLogger;
import 'package:app_ui/app_ui.dart';

import '../../../../state/global_state.dart';

/// 只替仍在当前场次的发起方提交录制请求，换场后丢弃旧场次提示。
Future<void> toggleGroupCallRecording({
  required String callId,
  required String roomId,
  required int? connectedAtMs,
  required bool Function() isCurrentInitiator,
  String? reservationKey,
}) async {
  final recording = GlobalState.instance.groupCallRecording;
  // 点击回调可能来自上一帧，提交前重新校验发起身份和录制状态。
  if (!isCurrentInitiator() ||
      !recording.canToggle(
        callId,
        roomId,
        connectedAtMs,
        reservationKey: reservationKey,
      )) {
    return;
  }
  final stopping = recording.isRecording(callId);
  try {
    final finished = await recording.toggle(
      callId: callId,
      roomId: roomId,
      connectedAtMs: connectedAtMs,
      reservationKey: reservationKey,
    );
    if (finished && isCurrentInitiator()) {
      AppToast.show('录制完成');
    }
  } catch (error, stack) {
    appLogger.error('保存云端录制片段失败', error: error, stackTrace: stack);
    if (isCurrentInitiator()) {
      AppToast.show(stopping ? '结束录制失败，请重试' : '开始录制失败，请重试');
    }
  }
}
