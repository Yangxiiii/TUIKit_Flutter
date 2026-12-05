import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/foundation.dart';

import 'rich_content_draft.dart';

typedef _DraftScope = ({
  int sdkAppId,
  LoginStatus loginStatus,
  String? userId,
  String conversationId,
});
typedef _PreparedMedia = void Function(
  RichContentDraftAttachmentBlock original,
  RichContentDraftAttachmentBlock result,
);

/// 把相册处理结果交给当前会话输入框，离开会话时暂管仍在处理的富文本草稿。
final class RichContentMediaPreparation {
  /// 仅保留没有输入框接管且仍有相册结果待处理或待保存的草稿。
  static final _detached = <_DraftScope, RichContentMediaPreparation>{};

  /// 会话、SDK 应用和登录状态共同限定草稿归属。
  final _DraftScope _scope;
  final ConversationListStore _store;

  /// 由当前输入框接收结果，销毁时解除引用以释放页面。
  _PreparedMedia? _onPrepared;

  /// 输入框销毁后才接管草稿，重新打开时交还原始附件身份。
  RichContentDraft? _detachedDraft;

  /// 先等待退出会话时的占位草稿保存，再写入完成态。
  Future<CompletionHandler>? _departureSave;

  RichContentMediaPreparation._(this._scope, this._store);

  static _DraftScope _currentScope(String conversationId) {
    final login = LoginStore.shared;
    final state = login.loginState;
    return (
      sdkAppId: login.sdkAppID,
      loginStatus: state.loginStatus,
      userId: state.loginUserInfo?.userID,
      conversationId: conversationId,
    );
  }

  /// 重新进入同一会话时接回尚未结束或尚未写入 SDK 的草稿。
  static (RichContentMediaPreparation, RichContentDraft?) attach(
    String conversationId,
    ConversationListStore store,
    void Function(
            RichContentDraftAttachmentBlock, RichContentDraftAttachmentBlock)
        onPrepared,
  ) {
    final scope = _currentScope(conversationId);
    final preparation =
        _detached[scope] ?? RichContentMediaPreparation._(scope, store);
    final draft = preparation._detachedDraft;
    preparation._releaseDraft();
    preparation._onPrepared = onPrepared;
    return (preparation, draft);
  }

  /// 释放旧输入框的回调，仅在相册仍处理当前草稿中的附件时接管草稿。
  void detach(String conversationId, RichContentDraft draft,
      Future<CompletionHandler>? departureSave) {
    _onPrepared = null;
    if (_currentScope(conversationId) != _scope || !_isPreparing(draft)) {
      return;
    }
    _detachedDraft = draft;
    _departureSave = departureSave;
    _detached[_scope] = this;
    LoginStore.shared.addListener(_onLoginChanged);
  }

  /// 接收原生相册及本地尺寸读取的终态，已删除的占位不能被迟到结果恢复。
  void publish(RichContentDraftAttachmentBlock original,
      RichContentDraftAttachmentBlock result) {
    if (_currentScope(_scope.conversationId) != _scope) return;
    if (_onPrepared case final onPrepared?) {
      onPrepared(original, result);
      return;
    }
    final draft = _detachedDraft;
    if (draft == null) return;
    // 草稿块 ID 可以复用，只有原附件仍在草稿中才替换对应位置。
    final blocks = draft.blocks.toList();
    final index = blocks.indexWhere((block) =>
        block is RichContentDraftAttachmentBlock &&
        block.id == original.id &&
        identical(block.attachment, original.attachment));
    if (index < 0) return;
    blocks[index] = result;
    final updated = RichContentDraft(title: draft.title, blocks: blocks);
    _detachedDraft = updated;
    // 处理结束后只写入一份完整草稿；期间重开可立即取得最近一次结果。
    if (!_isPreparing(updated)) unawaited(_saveCompletedDraft(updated));
  }

  static bool _isPreparing(RichContentDraft draft) => draft.blocks
      .whereType<RichContentDraftAttachmentBlock>()
      .any((block) => block.status == RichContentAttachmentStatus.preparing);

  /// 保留完成态直到 SDK 确认，重开接管后由当前输入框负责后续保存。
  Future<void> _saveCompletedDraft(RichContentDraft draft) async {
    try {
      // 等待旧占位写入结束；如果新页面已接管，此快照不能再写回。
      await _departureSave;
      if (!identical(_detachedDraft, draft)) return;
      final result = await _store.setConversationDraft(
        conversationID: _scope.conversationId,
        draft: draft.toPersistedString(),
      );
      if (result.isSuccess && identical(_detachedDraft, draft)) _releaseDraft();
    } on Object catch (error) {
      debugPrint('保存相册处理结果失败: $error');
    }
  }

  /// 退出登录或切换账号后清理快照，后续相册回调不能写入其他账号。
  void _onLoginChanged() {
    if (_currentScope(_scope.conversationId) != _scope) _releaseDraft();
  }

  /// 移交、保存成功或退出登录后注销监听并清理暂存草稿。
  void _releaseDraft() {
    if (_detachedDraft == null) return;
    _detachedDraft = null;
    _departureSave = null;
    if (identical(_detached[_scope], this)) _detached.remove(_scope);
    LoginStore.shared.removeListener(_onLoginChanged);
  }
}
