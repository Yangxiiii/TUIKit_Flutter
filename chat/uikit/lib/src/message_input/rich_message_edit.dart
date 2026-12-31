import 'package:flutter/services.dart';

import 'message_input_config.dart';
import 'rich_content_attachment_upload.dart';
import 'rich_content_draft.dart';

/// 每次原地编辑独占上传结果。按附件对象复用已登记的地址，删除后重选不会误用旧块编号。
final class RichMessageEditUploads {
  /// 保存中途失败时也保留已上传的视频封面，退出编辑后随编辑框一起释放。
  final _uploaded = Expando<RichContentDraftAttachmentBlock>();

  /// 只补齐本地附件，整份草稿就绪后才允许提交。任一失败都不创建消息或发送占位。
  Future<RichContentDraft> prepare(
    RichContentDraft draft,
    RichContentAttachmentUploader? uploader, {
    required void Function() checkCurrent,
  }) async {
    if (!draft.canSubmit) throw StateError('附件尚未就绪或内容过长');
    final blocks = <RichContentDraftBlock>[];
    for (final block in draft.blocks) {
      if (block is! RichContentDraftAttachmentBlock || block.isReadyToSend) {
        blocks.add(block);
        continue;
      }
      // 同次编辑重试可能只剩视频本体需要上传，已经完成的附件直接复用。
      final attachment = block.attachment;
      final previous = _uploaded[attachment] ?? block;
      if (!previous.isReadyToSend) {
        if (uploader == null) throw StateError('附件上传不可用');
        await uploadRichContentAttachment(previous, uploader,
            checkCurrent: checkCurrent,
            onProgress: (result) => _uploaded[attachment] = result);
      }
      blocks.add(_uploaded[attachment]!);
    }
    // 真实地址可能长于输入时的估值，编码前按最终字节数再校验一次。
    checkCurrent();
    return RichContentDraft(title: draft.title, blocks: blocks);
  }
}

/// 输入法整段替换时，旧光标范围可能把向前移动的附件误判为退格，留下半个令牌。
/// 仅在原附件和后文都能唯一核对时恢复边界，其他不完整输入保留上一份有效草稿。
TextEditingValue protectRichEditAttachments(
    TextEditingValue before, TextEditingValue next) {
  final text = next.text;
  bool hasBoundary(String value) =>
      value.contains(richContentAttachmentTokenStart) ||
      value.contains(richContentAttachmentTokenEnd);
  if (!hasBoundary(text) ||
      !hasBoundary(text.replaceAll(richContentAttachmentTokenPattern, ''))) {
    return next;
  }

  // 输入组件会二次校正光标，按旧附件起点和完整后文核对被截断的令牌。
  if (!next.selection.isCollapsed || text.length >= before.text.length) {
    return before;
  }
  for (final old in richContentAttachmentTokenPattern.allMatches(before.text)) {
    if (old.start == 0 ||
        old.start > text.length ||
        before.text.length - old.end != text.length - old.start ||
        !text.endsWith(before.text.substring(old.end))) {
      continue;
    }
    final start =
        text.lastIndexOf(richContentAttachmentTokenStart, old.start - 1);
    final token = old.group(0)!;
    if (start < 0 || !token.startsWith(text.substring(start, old.start))) {
      continue;
    }
    final restored = text.replaceRange(start, old.start, token);
    if (hasBoundary(
        restored.replaceAll(richContentAttachmentTokenPattern, ''))) {
      return before;
    }
    return TextEditingValue(
      text: restored,
      selection: TextSelection.collapsed(offset: start + token.length),
    );
  }
  return before;
}
