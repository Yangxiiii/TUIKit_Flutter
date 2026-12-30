import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 让 iOS 转发确认、待发预览和已发合并记录共用边缘返回，其他平台由系统分发。
final class ChatForwardSheetBackGesture extends StatefulWidget {
  const ChatForwardSheetBackGesture({required this.child, super.key});

  /// 当前面板的正文，不接管后续叠加的图片、视频或其他弹窗。
  final Widget child;

  @override
  State<ChatForwardSheetBackGesture> createState() =>
      _ChatForwardSheetBackGestureState();
}

/// 手势区域只随当前面板存在，提交时仍由弹窗自己的返回守卫决定是否关闭。
final class _ChatForwardSheetBackGestureState
    extends State<ChatForwardSheetBackGesture> {
  /// 边缘区域与当前弹窗共享浮层顺序，下一层预览会自然覆盖它。
  late final _edge = OverlayPortalController()..show();

  /// 按下时锁定返回目标，滑动中弹窗被替换时不能关闭新面板。
  VoidCallback? _back;

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform != TargetPlatform.iOS) return widget.child;
    return OverlayPortal(
      controller: _edge,
      // 只占用屏幕前缘 16 个逻辑像素，手势从遮罩或面板内开始均可返回。
      overlayChildBuilder: (_) => PositionedDirectional(
        start: 0,
        top: 0,
        bottom: 0,
        width: 16,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          // 屏蔽遮罩原有的抬手关闭，避免短滑取消时被当作一次点击。
          onTapUp: (details) {
            final panel = context.findRenderObject() as RenderBox;
            if (details.globalPosition.dy <
                panel.localToGlobal(Offset.zero).dy) {
              AppDialog.prepareBack()?.call();
            }
          },
          onHorizontalDragDown: (_) => _back = AppDialog.prepareBack(),
          onHorizontalDragCancel: () => _back = null,
          onHorizontalDragEnd: _finishSwipe,
        ),
      ),
      child: widget.child,
    );
  }

  /// 参照 iOS 页面返回，快速滑动按方向提交，慢速滑动需越过屏幕中线。
  void _finishSwipe(DragEndDetails details) {
    final back = _back;
    _back = null;
    final width = MediaQuery.sizeOf(context).width;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final velocity = details.velocity.pixelsPerSecond.dx * (rtl ? -1 : 1);
    final x = details.globalPosition.dx;
    final distance = rtl ? width - x : x;
    if (velocity.abs() >= width ? velocity > 0 : distance > width / 2) {
      back?.call();
    }
  }
}
