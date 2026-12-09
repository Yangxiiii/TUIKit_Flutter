import 'package:flutter/material.dart';

import '../../third_party/extended_text_field/extended_text_field.dart';

/// 保留平台风格和默认可用动作，并将聊天输入区接管的剪贴板操作绑定到当前输入区。
Widget buildMessageClipboardMenu(
  BuildContext context,
  ExtendedEditableTextState editor,
  VoidCallback onPaste, {
  VoidCallback? onCopy,
  VoidCallback? onCut,
}) {
  final actions = {
    ContextMenuButtonType.paste: onPaste,
    if (onCopy != null) ContextMenuButtonType.copy: onCopy,
    if (onCut != null) ContextMenuButtonType.cut: onCut,
  };
  final items = [
    for (final item in editor.contextMenuButtonItems)
      item.copyWith(onPressed: actions[item.type]),
  ];
  final buttons =
      AdaptiveTextSelectionToolbar.getAdaptiveButtons(context, items).toList();
  return AdaptiveTextSelectionToolbar(
    anchors: editor.contextMenuAnchors,
    children: [
      for (var i = 0; i < buttons.length; i++)
        if (actions.containsKey(items[i].type))
          // 浮层位于输入框外，剪贴板动作仍属于原输入区，点击不能先清掉焦点和选区。
          TextFieldTapRegion(
            groupId: editor.widget.groupId,
            child: Semantics(
              container: true,
              identifier: 'tim.input.clipboard.${items[i].type.name}',
              child: buttons[i],
            ),
          )
        else
          buttons[i],
    ],
  );
}
