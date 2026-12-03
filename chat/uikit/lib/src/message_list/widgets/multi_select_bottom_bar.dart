import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

/// 消息多选时提供合并转发与逐条转发，选中状态由消息列表维护。
class MultiSelectBottomBar extends StatelessWidget {
  const MultiSelectBottomBar(
      {super.key,
      required this.selectedCount,
      required this.onCancel,
      required this.onForward,
      this.onMergedForward,
      this.onSeparateForward,
      this.isForwardEnabled = true});

  /// 有效选择数量；空选时动作仍可见但禁用。
  final int selectedCount;

  /// 保留旧调用契约，取消由导航或系统返回执行。
  final VoidCallback onCancel;

  /// 未提供独立方式时保留原转发类型选择器。
  final VoidCallback onForward;

  /// 已明确方式的合并入口，不再二次选择转发类型。
  final VoidCallback? onMergedForward;

  /// 已明确方式的逐条入口，与合并使用同一选择集合。
  final VoidCallback? onSeparateForward;

  /// 宿主能力控制；空选仍额外禁用。
  final bool isForwardEnabled;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Container(
      height: 142 + bottom,
      color: context.appColors.surface,
      padding: EdgeInsets.fromLTRB(4, 24, 4, 38 + bottom),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _action(context, 'merged', '合并转发', AppIcons.mergeForward,
            isForwardEnabled ? onMergedForward ?? onForward : null),
        _action(context, 'separate', '逐条转发', AppIcons.forward,
            isForwardEnabled ? onSeparateForward ?? onForward : null),
      ]),
    );
  }

  /// 标识落在有点击动作的节点上；禁用时只保留名称与图形，避免误触副作用。
  Widget _action(BuildContext context, String id, String text, IconData icon,
      VoidCallback? action) {
    final enabled = selectedCount > 0 && action != null;
    final color = enabled
        ? context.appColors.textPrimary
        : context.appColors.textTertiary;
    return Expanded(
        child: Semantics(
            identifier: 'tim.forward.toolbar.$id',
            button: true,
            enabled: enabled,
            child: InkWell(
              onTap: enabled ? action : null,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                        color: context.appColors.controlBackground,
                        borderRadius: BorderRadius.circular(8)),
                    child: Icon(icon, size: 24, color: color)),
                const SizedBox(height: 12),
                Text(text,
                    maxLines: 1,
                    style:
                        TextStyle(fontSize: 14, height: 20 / 14, color: color)),
              ]),
            )));
  }
}
