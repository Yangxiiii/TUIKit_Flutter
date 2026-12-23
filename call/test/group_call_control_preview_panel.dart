import 'dart:async';

import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';
import 'package:tencent_calls_uikit/src/state/group_control_state.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_member.dart';
import 'package:tencent_calls_uikit/src/view/callview/public/multi/group_call_members_sheet.dart';

import 'group_call_control_preview_session.dart';

/// 为离线预览创建会控会话，复用生产成员列表和逐人设备操作。
Future<void> showGroupControlPreview(
        BuildContext context, List<GroupCallMember> members) =>
    showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
        backgroundColor: context.appColors.surface,
        builder: (_) => FractionallySizedBox(
            heightFactor: 1, child: _ControlPreviewPanel(members: members)));

/// 控制器只在管理预览打开期间存续，关闭后释放所有替身传输与计时器。
class _ControlPreviewPanel extends StatefulWidget {
  const _ControlPreviewPanel({required this.members});

  /// 仅姓名、机构和邀请状态是固定样例，已加入成员的设备来自替身端。
  final List<GroupCallMember> members;
  @override
  State<_ControlPreviewPanel> createState() => _ControlPreviewPanelState();
}

/// 预览使用实际控制器的状态通知，不通过本地bool伪造成功或等待回执。
class _ControlPreviewPanelState extends State<_ControlPreviewPanel> {
  /// 本面板唯一的离线控制会话，销毁时统一取消回执等待并释放端点。
  late final GroupControlPreviewSession _session;
  @override
  void initState() {
    super.initState();
    _session = GroupControlPreviewSession(widget.members);
    unawaited(_session.start());
  }

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: _session,
      builder: (_, _) => GroupCallMembersSheet(
          members: _session.members,
          selfId: 'self',
          ended: false,
          controlState: _session.host.value,
          onMicrophone: () => _device('self', GroupControlDevice.microphone,
              !_session.host.value.microphoneOn),
          onCamera: () => _device(
              'self', GroupControlDevice.camera, !_session.host.value.cameraOn),
          onMemberDevice: _device,
          onRetry: (_) => _notice('离线预览不发送通话邀请')));

  Future<void> _device(
      String id, GroupControlDevice device, bool enabled) async {
    await _session.execute('device/$id', _session.host.value,
        () => _session.host.setMemberDevice(id, device, enabled));
  }

  void _notice(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}
