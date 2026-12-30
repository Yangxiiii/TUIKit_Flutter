import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/widgets.dart';
import 'package:rtc_room_engine/rtc_room_engine.dart';
import '../../../../state/global_state.dart';

/// 将安卓通话页的本机预览交给系统画中画，切换时保留已绑定的原生视图。
class AndroidCallPreview extends InheritedWidget {
  const AndroidCallPreview({
    super.key,
    required this.previewKey,
    required super.child,
  });

  /// 仅同一浮层在系统画中画进出时共用，其他路由各自持有。
  final GlobalKey previewKey;

  @override
  bool updateShouldNotify(AndroidCallPreview oldWidget) =>
      previewKey != oldWidget.previewKey;
}

/// 将单个参与者绑定到腾讯原生视频视图，由外层根据摄像头状态切换可见性。
class CallVideoView extends StatelessWidget {
  const CallVideoView({
    super.key,
    required this.userId,
    required this.local,
    this.groupCallId,
  });

  /// 桌面组件测试替换移动端原生视图，沿用实际创建和销毁回调。
  @visibleForTesting
  static Widget Function(String userId, VideoView view)? debugVideoBuilder;

  /// 纹理对应的参与者，关闭摄像头期间仍保留该绑定。
  final String userId;

  /// 本端绑定现有预览，远端绑定已接通的订阅。
  final bool local;

  /// 群通话的本端视图绑定真实场次，可用作开启摄像头的原生参数。
  final String? groupCallId;

  @override
  Widget build(BuildContext context) {
    final preview = local
        ? context.dependOnInheritedWidgetOfExactType<AndroidCallPreview>()
        : null;
    // 本机账号未变也可能已重拨。只在同一通话内移动原生视图，换场必须重新绑定。
    final callId =
        groupCallId ??
        (preview == null
            ? null
            : CallStore.shared.state.activeCall.value.callId);
    final view = VideoView(
      key: ValueKey((callId, userId, groupCallId != null)),
      onViewCreated: (viewId) {
        // 腾讯异步返回原生视图句柄。无效句柄及已移除的页面不再订阅或绑定视频。
        if (!context.mounted || viewId == 0) return;
        if (!local) {
          TUICallEngine.instance.startRemoteView(userId, viewId);
          return;
        }
        // 等待原生句柄期间可能发生换场或切号，迟到的视图不得覆盖新通话的预览。
        if (callId != null) {
          final state = CallStore.shared.state;
          if (state.activeCall.value.callId != callId ||
              state.selfInfo.value.id != userId) {
            return;
          }
        }
        if (groupCallId case final groupId?) {
          GlobalState.instance.groupLocalVideoView.value = (
            callId: groupId,
            userId: userId,
            viewId: viewId,
          );
        }
        // 仅更新本机预览的渲染目标，开关摄像头仍由通话控制层决定。
        TUICallEngine.instance.callExperimentalAPI({
          'api': 'setLocalView',
          'params': {'videoView': viewId},
        });
      },
      onViewDisposed: (viewId) {
        // 旧视图迟到销毁不能清除同一场次刚创建的新纹理。
        final global = GlobalState.instance;
        if (global.groupLocalVideoView.value ==
            (callId: groupCallId, userId: userId, viewId: viewId)) {
          global.groupLocalVideoView.value = null;
        }
      },
    );
    final video = debugVideoBuilder?.call(userId, view) ?? view;
    // 在同一帧把已绑定的原生节点移到目标页，保留外层各自的成员布局和手势。
    return IgnorePointer(
      child: preview == null
          ? video
          : KeyedSubtree(key: preview.previewKey, child: video),
    );
  }
}
