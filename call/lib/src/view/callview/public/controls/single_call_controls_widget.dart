import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:tencent_calls_uikit/src/manager/call_manager.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'single_call_controls.dart';

/// 按 SDK 的媒体、主被叫与设备事实绘制单聊操作区，不维护另一份开关状态。
class SingleCallControlsWidget extends StatelessWidget {
  const SingleCallControlsWidget({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([
          CallStore.shared.state.activeCall,
          CallStore.shared.state.selfInfo,
          GlobalState.instance.systemConnectingCallId,
          GlobalState.instance.answeringCallId,
          DeviceStore.shared.state.microphoneStatus,
          DeviceStore.shared.state.currentAudioRoute,
          DeviceStore.shared.state.cameraStatus,
          CallManager.instance.localCameraSelectionChanges,
          CallManager.instance.backgroundBlur,
        ]),
        builder: (context, _) {
          final call = CallStore.shared.state.activeCall.value;
          final self = CallStore.shared.state.selfInfo.value;
          if (call.mediaType == null ||
              self.status == CallParticipantStatus.none) {
            return const SizedBox.shrink();
          }
          final accepted = self.status == CallParticipantStatus.accept;
          final incoming = !accepted && self.id != call.inviterId;
          final systemConnecting = incoming &&
              call.callId.isNotEmpty &&
              GlobalState.instance.systemConnectingCallId.value == call.callId;
          final answering = incoming &&
              !systemConnecting &&
              call.callId.isNotEmpty &&
              GlobalState.instance.answeringCallId.value == call.callId;
          final video = call.mediaType == CallMediaType.video;
          final manager = CallManager.instance;
          return SingleCallControls(
            video: video,
            incoming: incoming,
            accepted: accepted,
            accepting: answering,
            microphoneOn: DeviceStore.shared.state.microphoneStatus.value ==
                DeviceStatus.on,
            speakerOn: DeviceStore.shared.state.currentAudioRoute.value ==
                AudioRoute.speakerphone,
            cameraOn: manager.localCameraOn,
            backgroundBlur: video && !incoming && manager.supportsBackgroundBlur
                ? (
                    selected: manager.backgroundBlur.value,
                    onTap: () => manager.toggleBackgroundBlur(
                      call.callId,
                      singleVideo: true,
                    ),
                  )
                : null,
            onEnd: () {
              // 调试包区分按钮是否命中、SDK 是否已提交，日志不携带场次和账号。
              if (kDebugMode) {
                debugPrint(incoming ? 'OA 单聊页点击拒接' : 'OA 单聊页点击挂断');
              }
              if (incoming) {
                CallManager.instance.reject();
              } else {
                CallManager.instance.hangup();
              }
            },
            onAccept: systemConnecting ? null : CallManager.instance.accept,
            onMicrophone: CallManager.instance.toggleMicrophone,
            onSpeaker: CallManager.instance.toggleSpeaker,
            onCamera: CallManager.instance.toggleCamera,
            onFlip: CallManager.instance.flipCamera,
          );
        },
      );
}
