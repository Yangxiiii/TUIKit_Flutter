import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import '../manager/call_manager.dart';
import '../state/global_state.dart';

/// 复用宿主选人，在原场次仍有效时返回符合人数限制的新增成员。
Future<List<String>?> pickHarmonyGroupInvitees(
  BuildContext context, {
  required String groupId,
  required Set<String> occupied,
  required bool Function() isCurrent,
}) async {
  final picker = GlobalState.instance.groupMemberPicker;
  final text = AppLocalization.of(context);
  final unavailable = text.resolve(
    'chat.uikit.groupCallPickerUnavailable',
    '暂时无法添加成员，请稍后重试',
  );
  if (picker == null) {
    AppToast.show(unavailable, context: context);
    return null;
  }
  final remaining = CallManager.maxParticipants - occupied.length;
  if (remaining <= 0) {
    AppToast.show(
      text.resolve('chat.uikit.groupCallFull', '通话人数已达9人上限'),
      context: context,
    );
    return null;
  }
  try {
    final selected = await picker(
      context,
      groupId.isEmpty ? null : groupId,
      Set.unmodifiable(occupied),
      remaining,
    );
    // 选人期间可能挂断或换号，过期回包不能写入下次重呼名单。
    if (!context.mounted || !isCurrent() || selected == null) return null;
    final added = selected.toSet().difference(occupied);
    if (added.isEmpty ||
        added.length > remaining ||
        added.any((id) => id.trim().isEmpty || id.trim() != id)) {
      return null;
    }
    return added.toList(growable: false);
  } catch (_) {
    if (context.mounted && isCurrent()) {
      AppToast.show(unavailable, context: context);
    }
    return null;
  }
}
