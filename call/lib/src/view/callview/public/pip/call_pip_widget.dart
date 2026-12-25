import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';

import '../../../../manager/call_manager.dart';
import '../../../../state/global_state.dart';
import '../participant/call_video_view.dart';

/// 系统小窗只跟随本场成员和镜头状态，不使用按发言音量切换的单人模板。
class CallPipWidget extends StatelessWidget {
  const CallPipWidget({super.key});

  @override
  Widget build(BuildContext context) {
    final state = CallStore.shared.state;
    return ListenableBuilder(
      listenable: Listenable.merge([
        state.activeCall,
        GlobalState.instance.groupCall,
        state.selfInfo,
        state.allParticipants,
        DeviceStore.shared.state.cameraStatus,
        CallManager.instance.localCameraSelectionChanges,
      ]),
      builder: (context, _) {
        final self = state.selfInfo.value;
        final call = state.activeCall.value;
        final group =
            GlobalState.instance.groupCall.value != null ||
            call.chatGroupId.isNotEmpty ||
            call.inviteeIds.length > 1;
        // 结束事件与系统退窗可能跨帧到达，等待期间不再绑定视频。
        if (call.callId.isEmpty ||
            GlobalState.instance.groupCall.value?.ended == true ||
            self.id.isEmpty ||
            self.status != CallParticipantStatus.accept) {
          return const ColoredBox(color: AppColors.gray950);
        }
        return CallPipCanvas(
          key: ValueKey(call.callId),
          self: self,
          participants: state.allParticipants.value,
          localCameraOn: CallManager.instance.localCameraOn,
          videoBuilder: (id) => CallVideoView(
            userId: id,
            local: id == self.id,
            groupCallId: group && id == self.id ? call.callId : null,
          ),
        );
      },
    );
  }
}

/// 按 iOS 画中画的比例定位成员，窗口大小变化时复用同一成员的原生纹理。
class CallPipCanvas extends StatelessWidget {
  const CallPipCanvas({
    super.key,
    required this.self,
    required this.participants,
    required this.localCameraOn,
    required this.videoBuilder,
  });

  /// 本机资料单独更新，成员列表缺少本人时追加到末尾。
  final CallParticipantInfo self;

  /// 保留 SDK 成员顺序，最多展示前九人。
  final List<CallParticipantInfo> participants;

  /// 本机以实际采集状态为准，避免使用延迟的远端通知。
  final bool localCameraOn;

  /// 由当前通话提供本机预览和远端订阅。
  final Widget Function(String id) videoBuilder;

  @override
  Widget build(BuildContext context) {
    final members = <String, CallParticipantInfo>{};
    for (final member in participants) {
      if (member.id.isNotEmpty) members[member.id] = member;
    }
    if (self.id.isNotEmpty) members[self.id] = self;
    // 双人时先绘制远端，再叠加本机。多人时更新本人资料不改变原有顺序。
    if (members.length == 2 && members.containsKey(self.id)) {
      members.remove(self.id);
      members[self.id] = self;
    }
    final visible = members.values.take(9).toList();
    // 与 iOS 的腾讯画中画画布协议一致，背景固定为 #111111，不随宿主主题变化。
    return ColoredBox(
      color: AppColors.gray950,
      child: LayoutBuilder(
        builder: (context, bounds) => Stack(
          fit: StackFit.expand,
          children: [
            for (var i = 0; i < visible.length; i++)
              Positioned.fromRect(
                key: ValueKey(visible[i].id),
                rect: _region(bounds.biggest, visible.length, i),
                child: ClipRect(child: _picture(visible[i])),
              ),
          ],
        ),
      ),
    );
  }

  /// 双人采用右上角小窗，三人底排居中，单人及五人以上沿用九宫格。
  Rect _region(Size size, int count, int index) {
    final w = size.width;
    final h = size.height;
    if (count == 2) {
      return index == 0
          ? Offset.zero & size
          : Rect.fromLTWH(w * .65, h * .05, w / 3, h / 3);
    }
    if (count == 3 && index == 2) {
      return Rect.fromLTWH(w / 4, h / 2, w / 2, h / 2);
    }
    final columns = count == 3 || count == 4 ? 2 : 3;
    return Rect.fromLTWH(
      (index % columns) * w / columns,
      (index ~/ columns) * h / columns,
      w / columns,
      h / columns,
    );
  }

  /// 关闭镜头时只显示该成员头像，地址为空或加载失败时沿用 iOS 的默认头像。
  Widget _picture(CallParticipantInfo member) {
    if (member.id == self.id ? localCameraOn : member.isCameraOpened) {
      return videoBuilder(member.id);
    }
    final fallback = Image.asset(
      'assets/images/user_icon.png',
      package: 'tencent_calls_uikit',
      fit: BoxFit.cover,
    );
    return member.avatarURL.isEmpty
        ? fallback
        : Image.network(
            member.avatarURL,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => fallback,
          );
  }
}
