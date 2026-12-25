import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import 'callview/core/common/widget/controls_button.dart';
import 'callview/public/float/call_scene.dart';
import 'callview/public/hint/call_hint_messages.dart';
import 'callview/public/multi/group_call_member.dart';
import 'callview/public/multi/group_call_scene.dart';
import 'outgoing_call_preparation.dart';

/// 呼叫浮层的准备阶段复用单聊与多人布局，真实场次建立前不创建视频纹理。
class OutgoingCallScene extends StatelessWidget {
  const OutgoingCallScene({super.key, required this.preview});

  /// 本轮邀请名单和仅在提交前有效的取消操作。
  final OutgoingCallPreview preview;

  @override
  Widget build(BuildContext context) {
    final target = preview.target;
    final text = AppLocalization.of(context);
    final status = text.resolve(LocaleKeys.chat_uikit_callPreparing, '正在准备通话…');
    // 保持红色圆钮的位置，提交后暂时置灰，避免用本地取消假装撤回已发信令。
    final controls = Opacity(
      opacity: preview.cancel == null ? .4 : 1,
      child: ControlsButton(
        semanticsIdentifier: 'tim.call.preparing.cancel',
        imgUrl: 'call_assets/hangup.png',
        dimension: 60,
        imgHeight: 60,
        backgroundColor: Colors.transparent,
        textColor: context.appColors.onScrim,
        tips: text.callCancel,
        onTap: preview.cancel,
      ),
    );
    // 群内仅邀请一人仍使用群布局，临时多人按实际名单展示。
    return Material(
      child: target.groupId.isNotEmpty || target.invitees.length > 1
          ? _group(context, target, status, controls)
          : CallScene(
              self: _user(context, target.selfId),
              remote: target.invitees.isEmpty
                  ? null
                  : _user(context, target.invitees.first),
              video: target.video,
              accepted: false,
              localInMainView: false,
              onSwap: () {},
              videoBuilder: (_) => const SizedBox.shrink(),
              controls: controls,
              hint: CallHintMessages(messages: [status], waiting: true),
              timer: const SizedBox.shrink(),
            ),
    );
  }

  /// 准备阶段只有用户标识，复用会话列表的个人头像，缺图时由原组件显示姓名。
  String _avatar(BuildContext context, String id) =>
      AppUserAvatarScope.avatarUrlFor(context, id, null) ?? '';

  /// 单聊姓名仍由通话布局解析，读取头像不等待资料请求或提前打开镜头。
  CallSceneUser _user(BuildContext context, String id) => (
    id: id,
    name: '',
    avatarUrl: _avatar(context, id),
    subtitle: '',
    cameraOn: false,
  );

  /// 群成员仅用于准备阶段的头像预览，不标为已加入或已响铃。
  Widget _group(
    BuildContext context,
    OutgoingCallTarget target,
    String status,
    Widget controls,
  ) {
    final ids = {target.selfId, ...target.invitees}..remove('');
    return GroupCallScene(
      title: target.groupId.isEmpty ? '多人通话' : '群通话',
      status: Text(
        status,
        style: TextStyle(
          fontSize: 12,
          color: context.appColors.onScrimSecondary,
        ),
      ),
      members: [
        for (final id in ids)
          GroupCallMember(
            id: id,
            // 群名片只参与姓名显示，宫格头像始终按个人标识读取。
            avatarUrl: _avatar(context, id),
            name: AppUserAvatarScope.personName(
              context,
              id,
              groupId: target.groupId,
            ),
            status: GroupCallMemberStatus.preparing,
          ),
      ],
      inviterId: target.selfId,
      selfId: target.selfId,
      incoming: false,
      video: target.video,
      controls: controls,
      videoBuilder: (_) => const SizedBox.shrink(),
    );
  }
}
