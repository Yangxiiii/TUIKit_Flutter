import 'package:app_ui/app_ui.dart' show AppUserAvatarScope;
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:tencent_calls_uikit/src/state/global_state.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/float/call_float_widget.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/call_grid_widget.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/pip/call_pip_widget.dart';

import 'public/multi/android_group_call_window.dart';

/// 依据真实通话形态选择单聊、群聊或系统画中画。
class CallView extends StatefulWidget {
  /// 系统画中画按 iOS 的成员区域合成，不跟随音量切换主画面。
  final bool isPipMode;

  /// 宿主转写配置，不改变媒体生命周期。
  final bool enableAITranscriber;

  /// 将当前通话浮层身份透传给群管理，避免等待阶段的空 ID 混淆场次。
  final bool Function()? isCurrentPresentation;

  /// 全屏群通话的选人入口，单聊和系统画中画不挂载。
  final VoidCallback? onGroupInvite;

  const CallView({
    super.key,
    this.enableAITranscriber = false,
    this.isPipMode = false,
    this.isCurrentPresentation,
    this.onGroupInvite,
  });

  @override
  State<CallView> createState() => _CallViewState();
}

/// 路由存续期间持有 SDK 布局控制器，结束快照仅影响页面选择。
class _CallViewState extends State<CallView> {
  late final CallCoreController controller;

  @override
  void initState() {
    controller = CallCoreController.create();
    super.initState();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      child: SizedBox(
        width: double.infinity,
        height: double.infinity,
        child: ListenableBuilder(
          listenable: Listenable.merge([
            CallStore.shared.state.activeCall,
            GlobalState.instance.groupCall,
          ]),
          builder: (context, child) {
            final activeCall = CallStore.shared.state.activeCall.value;
            final groupCall = GlobalState.instance.groupCall.value;
            if (widget.isPipMode) {
              return const CallPipWidget();
            }

            if (groupCall != null ||
                activeCall.chatGroupId.isNotEmpty ||
                activeCall.inviteeIds.length > 1) {
              controller.setLayoutTemplate(CallLayoutTemplate.grid);
              final groupId = activeCall.chatGroupId.isNotEmpty
                  ? activeCall.chatGroupId
                  : groupCall?.groupId;
              final grid = AppUserAvatarScope.withGroupNames(
                context,
                groupId,
                CallGridWidget(
                  controller: controller,
                  onInvite: widget.onGroupInvite,
                  enableAITranscriber: widget.enableAITranscriber,
                  isCurrentPresentation: widget.isCurrentPresentation,
                ),
              );
              // 原路由继续持有视频纹理；结束页只释放窗口方向，保留通话结果。
              if (defaultTargetPlatform == TargetPlatform.android) {
                return AndroidGroupCallWindow(
                  enabled:
                      groupCall?.ended != true &&
                      (widget.isCurrentPresentation?.call() ?? true),
                  child: grid,
                );
              }
              return grid;
            }

            controller.setLayoutTemplate(CallLayoutTemplate.float);
            return CallFloatWidget(
              controller: controller,
              enableAITranscriber: widget.enableAITranscriber,
            );
          },
        ),
      ),
    );
  }
}
