import 'dart:math' as math;

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 在单聊导航栏下方展示机构与岗位，浮层随标题销毁并保留输入框焦点。
final class ChatOrganizationMenu extends StatefulWidget {
  const ChatOrganizationMenu({
    super.key,
    required this.subtitle,
    required this.organizations,
  });

  /// 收起时仍留在导航栏的主职机构文案。
  final Widget subtitle;

  /// 按现有资料顺序展示的机构与岗位文案。
  final List<String> organizations;

  @override
  State<ChatOrganizationMenu> createState() => _ChatOrganizationMenuState();
}

/// 负责浮层显隐、返回键优先收起及菜单相对于导航栏的位置。
final class _ChatOrganizationMenuState extends State<ChatOrganizationMenu> {
  /// 设计节点 1638:118332 的宽度，窄屏按安全边距缩小。
  static const _panelWidth = 263.0;

  /// 导航栏与浮层复用同一个显隐状态。
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) => RawMenuAnchor(
        controller: _menu,
        consumeOutsideTaps: true,
        overlayBuilder: _buildOverlay,
        builder: (context, controller, child) {
          final open = MenuController.maybeIsOpenOf(context) ?? false;
          // 展开时返回键先关闭列表，标题仍可点击收起。
          return PopScope(
            canPop: !open,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && controller.isOpen) controller.close();
            },
            child: Semantics(
              identifier: 'tim.chat.organizations',
              button: true,
              expanded: open,
              child: InkWell(
                onTap: () => open ? controller.close() : controller.open(),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: child!),
                  const SizedBox(width: 4),
                  RotatedBox(
                    quarterTurns: open ? 2 : 0,
                    child: Icon(AppIcons.expand,
                        size: 10, color: context.appColors.textSecondary),
                  ),
                ]),
              ),
            ),
          );
        },
        child: widget.subtitle,
      );

  /// 以整个聊天视口居中，下方空间扣除键盘和安全区后再限制滚动高度。
  Widget _buildOverlay(BuildContext context, RawMenuOverlayInfo info) {
    final colors = context.appColors;
    final media = MediaQuery.of(context);
    final safe = media.viewPadding;
    final margin = math.max(16.0, math.max(safe.left, safe.right));
    final width = math.min(_panelWidth, info.overlaySize.width - margin * 2);
    final top = info.anchorRect.bottom;
    final available = info.overlaySize.height -
        math.max(media.viewInsets.bottom, safe.bottom) -
        top -
        8;
    return TapRegion(
      groupId: info.tapRegionGroupId,
      onTapOutside: (_) => _menu.close(),
      child: width <= 0 || available <= _OrganizationBubble.pointerHeight
          ? const SizedBox.shrink()
          : Padding(
              padding: EdgeInsets.only(top: top),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: width,
                    maxWidth: width,
                    maxHeight: available,
                  ),
                  // 尖角和卡片以同一轮廓投影，避免阴影覆盖白色尖角。
                  child: CustomPaint(
                    key: const ValueKey('tim.chat.organizations.bubble'),
                    painter: _OrganizationBubble(colors.surface, colors.scrim),
                    child: Padding(
                      padding: const EdgeInsets.only(
                        top: _OrganizationBubble.pointerHeight,
                      ),
                      child: ClipRRect(
                        key: const ValueKey('tim.chat.organizations.panel'),
                        borderRadius: _OrganizationBubble.borderRadius,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // 常规字号每行高 30；大字号时允许长机构名换行。
                              for (final organization in widget.organizations)
                                ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(minHeight: 30),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 6),
                                    child: Align(
                                      alignment:
                                          AlignmentDirectional.centerStart,
                                      child: Text(organization,
                                          style: TextStyle(
                                            color: colors.chatMessageSecondary,
                                            fontSize: 12,
                                            height: 16 / 12,
                                            fontWeight: FontWeight.w400,
                                            letterSpacing: 0,
                                          )),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// 一次绘制机构浮层的圆角卡片和尖角，阴影取两者的外轮廓。
final class _OrganizationBubble extends CustomPainter {
  const _OrganizationBubble(this.color, this.shadowColor);

  /// 顶部尖角的设计高度，卡片正文从其下沿开始布局。
  static const pointerHeight = 6.0;

  /// 正文裁剪与绘制共用圆角，滚动时文字不会溢出卡片。
  static const borderRadius = BorderRadius.all(Radius.circular(8));

  /// 卡片和尖角共用的主题承载面颜色。
  final Color color;

  /// 依据当前主题计算的两层浮层阴影基色。
  final Color shadowColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.width / 2;
    final halfWidth = math.min(6.0, center);
    final body = Path()
      ..addRRect(borderRadius.toRRect(
        Rect.fromLTRB(0, pointerHeight, size.width, size.height),
      ));
    // 尖角底边伸入卡片一个逻辑像素，合并路径后交界处不会出现抗锯齿缝隙。
    final point = Path()
      ..moveTo(center, 0)
      ..lineTo(center + halfWidth, pointerHeight)
      ..lineTo(center + halfWidth, pointerHeight + 1)
      ..lineTo(center - halfWidth, pointerHeight + 1)
      ..lineTo(center - halfWidth, pointerHeight)
      ..close();
    final outline = Path.combine(PathOperation.union, body, point);

    canvas.drawPath(
      outline.shift(const Offset(0, 4)),
      BoxShadow(color: shadowColor.withValues(alpha: .1), blurRadius: 19)
          .toPaint(),
    );
    canvas.drawPath(
      outline,
      BoxShadow(color: shadowColor.withValues(alpha: .05), blurRadius: 10)
          .toPaint(),
    );
    canvas.drawPath(outline, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_OrganizationBubble oldDelegate) =>
      oldDelegate.color != color || oldDelegate.shadowColor != shadowColor;
}
