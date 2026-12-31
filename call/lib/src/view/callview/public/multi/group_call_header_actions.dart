import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 管理和邀请共用标题栏的纵向中心，标题随字号增高时两个入口一起移动。
class GroupCallHeaderActions extends StatelessWidget {
  const GroupCallHeaderActions({
    super.key,
    required this.onManage,
    required this.onInvite,
    required this.inviteEnabled,
  });

  /// 两个按钮保留独立的点击区域，标题两侧按相同宽度避让。
  static const double buttonSize = 48;

  /// 准备页尚无可管理的场次，不传回调时隐藏入口。
  final VoidCallback? onManage;

  /// 没有选人入口时隐藏按钮，主叫重呼时由宿主暂存名单。
  final VoidCallback? onInvite;

  /// 已展示的邀请入口能否点击，由当前场次决定。
  final bool inviteEnabled;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      // 管理入口只依赖当前场次，不能随邀请权限一起禁用。
      if (onManage != null)
        SizedBox.square(
          dimension: buttonSize,
          child: Semantics(
            identifier: 'call.group.manageMembers',
            child: IconButton(
              tooltip: '管理成员',
              onPressed: onManage,
              icon: Icon(
                AppIcons.memberManage,
                size: 24,
                color: context.appColors.onScrim,
              ),
            ),
          ),
        ),
      if (onInvite != null)
        SizedBox.square(
          dimension: buttonSize,
          child: Semantics(
            identifier: 'call.group.invite',
            child: IconButton(
              tooltip: '添加成员',
              onPressed: inviteEnabled ? onInvite : null,
              icon: Icon(
                AppIcons.userRoundPlus,
                size: 24,
                color: context.appColors.onScrim,
              ),
            ),
          ),
        ),
    ],
  );
}

/// 左上角小窗入口独立于标题栏，被叫等待接听时也可缩小通话。
class GroupCallMinimizeButton extends StatelessWidget {
  const GroupCallMinimizeButton({
    super.key,
    required this.incoming,
    required this.onMinimize,
  });

  /// 来电使用重叠窗口图标，其他阶段使用收缩箭头。
  final bool incoming;

  /// 浮窗权限和当前场次由宿主复核。
  final VoidCallback onMinimize;

  @override
  Widget build(BuildContext context) => Positioned(
    // 继续使用全屏浮层的安全区，避免待接听页因没有标题栏丢失入口。
    left: 12,
    top: MediaQuery.paddingOf(context).top + 8,
    width: 40,
    height: 40,
    child: Semantics(
      identifier: 'call.minimize',
      child: IconButton(
        tooltip: '最小化通话',
        onPressed: onMinimize,
        icon: Icon(
          incoming ? AppIcons.copy : AppIcons.collapseModal,
          size: 24,
          color: context.appColors.onScrim,
        ),
      ),
    ),
  );
}
