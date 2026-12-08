import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';

/// 通话菜单只返回媒体类型，关闭浮层后由原入口执行权限与呼叫流程。
class CallSelectionSheet extends StatelessWidget {
  const CallSelectionSheet({super.key, required this.name, this.title})
      : _groupLayout = false;

  /// 按群聊设计展示加高的媒体选项，群名已在聊天导航栏展示。
  const CallSelectionSheet.group({super.key})
      : name = '',
        title = '',
        _groupLayout = true;

  /// 当前单聊的独立展示名称，不拼接机构字段。
  final String name;

  /// 独立标题；null 沿用单聊名称，空字符串隐藏标题区。
  final String? title;

  /// 群聊的媒体选项使用独立行高及图标间距，取消行仍与其他入口等高。
  final bool _groupLayout;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final text = AppLocalization.of(context);
    return Material(
      color: colors.surface,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // 群聊和临时多人都省略标题及其分隔线，单聊保留呼叫对象。
        if (title != '') ...[
          SizedBox(
            height: 44,
            width: double.infinity,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  title ??
                      text.resolve('chat.uikit.callPeerTitle', '呼叫{name}',
                          namedArgs: {'name': name}),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      height: 20 / 13,
                      fontWeight: FontWeight.w400,
                      color: colors.sheetCaption),
                ),
              ),
            ),
          ),
          Divider(
              height: 1,
              thickness: 1,
              color: colors.outline.withValues(alpha: .5)),
        ],
        _option(context, 'audio', text.audioCall, AppIcons.phone3,
            CallMediaType.audio),
        _option(context, 'video', text.videoCall, AppIcons.cameraOn,
            CallMediaType.video),
        // 组间留白属于浮板浅灰背景，不能让聊天遮罩透出或给菜单底部加圆角。
        ColoredBox(
            color: colors.groupedPageBackground,
            child: const SizedBox(height: 8, width: double.infinity)),
        _action(context, 'cancel', text.cancel, () => AppDialog.dismiss()),
      ]),
    );
  }

  /// 媒体选项关闭浮板并返回媒体类型，由呼叫入口继续后续流程。
  Widget _option(BuildContext context, String id, String label, IconData icon,
          CallMediaType type) =>
      DecoratedBox(
        decoration: BoxDecoration(
            border: Border(
                bottom: BorderSide(
                    color: context.appColors.outline.withValues(alpha: .5)))),
        child: _action(
            context, id, label, () => AppDialog.dismiss(result: type),
            icon: icon),
      );

  /// 标识合并到实际按钮语义，媒体行与取消行都可整行点击。
  Widget _action(
          BuildContext context, String id, String label, VoidCallback onTap,
          {IconData? icon}) =>
      SizedBox(
        height: _groupLayout && icon != null ? 56 : 48,
        width: double.infinity,
        child: TextButton(
          style: TextButton.styleFrom(
            foregroundColor: context.appColors.dialogForeground,
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: const RoundedRectangleBorder(),
          ),
          onPressed: onTap,
          child: Semantics(
            identifier: 'call.select.$id',
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              if (icon != null) ...[
                Icon(icon,
                    size: _groupLayout ? 24 : 20,
                    color: context.appColors.dialogForeground),
                SizedBox(width: _groupLayout ? 12 : 8),
              ],
              Text(label,
                  style: TextStyle(
                      fontSize: 16,
                      height: 20 / 16,
                      fontWeight: FontWeight.w400,
                      color: context.appColors.dialogForeground)),
            ]),
          ),
        ),
      );
}
