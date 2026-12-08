import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import '../manager/call_manager.dart';
import '../state/global_state.dart';
import '../tui_call_kit.dart' show GroupCallPickerContact;

/// 复用宿主选人，在原场次仍有效时返回符合人数限制的可编辑名单。
Future<List<String>?> pickHarmonyGroupInvitees(
  BuildContext context, {
  required String groupId,
  required List<GroupCallPickerContact> contacts,
  required bool Function() isCurrent,
}) async {
  final text = AppLocalization.of(context);
  final lockedIds = {for (final contact in contacts) if (contact.locked) contact.id};
  final previousIds = {for (final contact in contacts) contact.id};
  final limit = (CallManager.maxParticipants - lockedIds.length).clamp(0, 8);
  final picker = GlobalState.instance.groupMemberPicker;
  final unavailable = text.resolve(
    'chat.uikit.groupCallPickerUnavailable',
    '暂时无法添加成员，请稍后重试',
  );
  if (picker == null) {
    AppToast.show(unavailable, context: context);
    return null;
  }
  try {
    final selected = await picker(
      context,
      groupId.isEmpty ? null : groupId,
      List.unmodifiable(contacts),
      limit,
    );
    // 选人期间可能挂断或换号，过期回包不能写入下次重呼名单。
    if (!context.mounted || !isCurrent() || selected == null) return null;
    final editable = selected.toSet().difference(lockedIds);
    if (editable.difference(previousIds).isEmpty ||
        editable.length > limit ||
        editable.any((id) => id.trim().isEmpty || id.trim() != id)) {
      return null;
    }
    return editable.toList(growable: false);
  } catch (_) {
    if (context.mounted && isCurrent()) {
      AppToast.show(unavailable, context: context);
    }
    return null;
  }
}
