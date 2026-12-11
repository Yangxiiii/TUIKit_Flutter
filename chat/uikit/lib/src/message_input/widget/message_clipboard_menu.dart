import 'package:app_ui/app_ui.dart' show AppToast;
import 'package:atomic_x_core/atomicxcore.dart' show LoginStore;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart' show Toast;

import '../../message_list/utils/rich_content_markdown_format.dart';
import '../../third_party/extended_text_field/extended_text_field.dart';
import '../message_clipboard.dart';
import '../rich_content_draft.dart';

/// 普通输入和展开编辑器共用的选区剪贴板操作，剪切成功后才修改当前草稿。
final class MessageClipboardSelection {
  /// 同一个编辑器一次只处理一笔写入，避免异步回读期间重复剪切。
  bool _isWriting = false;

  /// 写入当前选区。带格式或附件的剪切仅在原片段可恢复且编辑上下文未变时提交。
  Future<void> write(
    ExtendedEditableTextState editor, {
    required Map<int, RichContentDraftAttachmentBlock> attachments,
    required String conversation,
    required bool cut,
    required bool Function() isActive,
  }) async {
    if (_isWriting || !editor.mounted || !isActive()) return;
    final field = editor.widget;
    final controller = field.controller;
    final focus = field.focusNode;
    if (!focus.hasFocus || field.obscureText || (cut && field.readOnly)) return;
    final original = controller.value;
    final selection = original.selection;
    if (!selection.isValid ||
        selection.isCollapsed ||
        selection.end > original.text.length) {
      return;
    }

    // 富文本选区可能从隐藏标记内侧开始，分别补齐复制片段和剩余正文的格式。
    final parts = splitRichContentMarkdownSelection(
        original.text, selection.start, selection.end);
    final copied =
        CopiedChatMessage.fromEditorSelection(parts.selected, attachments);
    final failure = cut ? '剪切失败，请稍后重试' : '复制失败，请稍后重试';
    if (copied == null) {
      Toast.error(editor.context, failure);
      return;
    }

    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    _isWriting = true;
    var written = false;
    try {
      if (copied.richDraft == null && copied.text == copied.preview) {
        // 无需还原的选区使用系统纯文本，后续粘贴仍走输入框原有的格式和长度校验。
        await Clipboard.setData(ClipboardData(text: copied.preview));
        written = true;
      } else {
        await MessageClipboard.copy(copied, conversation);
        // 平台可能只保存可见文本，剪切前回读以确认格式、表情和附件能够还原。
        written = !cut ||
            identical(
                (await MessageClipboard.read(conversation))?.message, copied);
      }
    } on Exception {
      // 系统拒绝写入时保留草稿和选区，用户可以直接重试。
    } finally {
      _isWriting = false;
    }

    // 等待系统期间可能换号、切换会话或继续输入，迟到的操作不能覆盖新选区。
    if (!editor.mounted ||
        !isActive() ||
        !identical(editor.widget.controller, controller) ||
        !identical(editor.widget.focusNode, focus) ||
        !focus.hasFocus ||
        (cut && editor.widget.readOnly) ||
        controller.value != original ||
        LoginStore.shared.loginState.loginUserInfo?.userID != account) {
      return;
    }
    if (!written) {
      Toast.error(editor.context, failure);
      return;
    }
    editor.clipboardStatus.update();
    if (cut) {
      // 格式补齐可能改写原选区前方的隐藏标记，用未改写的前缀定位光标。
      var caret = 0;
      while (caret < selection.start &&
          caret < parts.remaining.length &&
          parts.remaining.codeUnitAt(caret) ==
              original.text.codeUnitAt(caret)) {
        caret++;
      }
      controller.value = TextEditingValue(
        text: parts.remaining,
        selection: TextSelection.collapsed(offset: caret),
      );
      editor.hideToolbar();
      return;
    }

    // 沿用系统复制后的选区行为，Android 风格菜单会收起选择手柄。
    editor.bringIntoView(selection.extent);
    editor.hideToolbar(false);
    if (switch (defaultTargetPlatform) {
      TargetPlatform.iOS ||
      TargetPlatform.macOS ||
      TargetPlatform.linux ||
      TargetPlatform.windows =>
        false,
      _ => true,
    }) {
      controller.selection = TextSelection.collapsed(offset: selection.end);
    }
  }
}

/// 两个输入框在同一次粘贴截掉多个媒体时共用一次数量提示。
void showMessageClipboardMediaLimit(BuildContext context) {
  AppToast.show(
    '最多只能选择${RichContentDraft.maxMedia}个',
    semanticsIdentifier: 'tim.input.clipboard.media_limit',
    context: context,
  );
}

/// 保留平台风格和默认可用动作，并将聊天输入区接管的剪贴板操作绑定到当前输入区。
Widget buildMessageClipboardMenu(
  BuildContext context,
  ExtendedEditableTextState editor,
  VoidCallback onPaste, {
  required VoidCallback onCopy,
  required VoidCallback onCut,
}) {
  final actions = {
    ContextMenuButtonType.paste: onPaste,
    ContextMenuButtonType.copy: onCopy,
    ContextMenuButtonType.cut: onCut,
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
