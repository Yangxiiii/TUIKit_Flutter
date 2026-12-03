import 'dart:async';
import 'package:app_ui/app_ui.dart';
import 'package:flutter/material.dart';

import 'message_types/system_message_widget.dart';

/// 在原消息位置显示撤回人及名片入口，局部计时器负责隐藏到期的重新编辑操作。
class MessageRecallNotice extends StatefulWidget {
  const MessageRecallNotice(
      {super.key,
      required this.messageId,
      required this.text,
      this.operator,
      this.onOperatorTap,
      this.editableUntil,
      this.onReedit});

  /// 原消息标识，只用于稳定语义定位，不创建新的系统消息ID。
  final String messageId;

  /// 当前用户视角下的本人或他人撤回提示。
  final String text;

  /// 群聊撤回人身份和名称，历史消息的名称沿用原有回退规则。
  final ({String id, String name})? operator;

  /// 由宿主按撤回人 ID 打开个人名片。
  final void Function(BuildContext, String)? onOperatorTap;

  /// 宿主已经确认的原设备回填截止时间；null时只显示提示。
  final DateTime? editableUntil;

  /// 点击后仍由宿主复核截止时间，Timer不授予回填资格。
  final VoidCallback? onReedit;

  @override
  State<MessageRecallNotice> createState() => _MessageRecallNoticeState();
}

/// 只管理链接的到期重绘，不缓存原文或改变消息列表状态。
class _MessageRecallNoticeState extends State<MessageRecallNotice> {
  /// 仅负责当前链接到期的重绘，销毁或收到新截止时间时取消。
  Timer? _timer;

  /// 到期后不可因组件重建重新显示链接，只有新截止时间才会重新调度。
  bool _expired = true;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(MessageRecallNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.editableUntil != widget.editableUntil) _schedule();
  }

  /// 截止时间来自宿主，重新挂载也不能重开五分钟窗口。
  void _schedule() {
    _timer?.cancel();
    final remaining = widget.editableUntil?.difference(DateTime.now());
    _expired = remaining == null || remaining <= Duration.zero;
    if (!_expired) {
      _timer = Timer(remaining!, () {
        if (mounted) setState(() => _expired = true);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = chatSystemMessageTextStyle(context).copyWith(height: 16 / 12);
    // 本人原设备才附带重新编辑，和提示正文同行并允许自然换行。
    final reedit = !_expired && widget.onReedit != null
        ? Semantics(
            identifier: 'tim.message.reedit.${widget.messageId}',
            button: true,
            child: GestureDetector(
              onTap: widget.onReedit,
              child: Text(' 重新编辑',
                  style: style.copyWith(color: context.appColors.chatMention)),
            ),
          )
        : null;
    final operator = widget.operator;
    if (operator != null &&
        operator.id.isNotEmpty &&
        widget.onOperatorTap != null &&
        widget.text.startsWith(operator.name)) {
      // 群系统通知的姓名和正文共用段落，名片链接只覆盖姓名。
      return ConversationPeopleNotice(
        parts: [
          (text: operator.name, userId: operator.id),
          (text: widget.text.substring(operator.name.length), userId: null),
        ],
        semanticsPrefix: 'tim.message.recall.${widget.messageId}',
        onPersonTap: widget.onOperatorTap,
        trailing: reedit,
      );
    }
    return Center(
        child: Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(widget.text, style: style),
        if (reedit != null) reedit,
      ],
    ));
  }
}
