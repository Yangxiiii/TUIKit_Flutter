import 'package:app_ui/app_ui.dart' show AppColorBuildContext, AppThemeFactory;
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:tencent_chat_uikit/src/common/utils/uikit_util.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/conversation_notice.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_utils.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';

/// 聊天系统消息共用主题辅助文字色和 Inter 常规字形，姓名可单独着色。
TextStyle chatSystemMessageTextStyle(BuildContext context) => TextStyle(
      fontFamily: AppThemeFactory.fontFamily,
      fontSize: 12,
      fontWeight: FontWeight.w400,
      color: context.appColors.textSecondary,
    );

/// 居中展示原生与后端系统提示，群资料变更和转让的姓名可打开名片。
class SystemMessageWidget extends StatelessWidget {
  /// 原生提示、撤回原消息或后端提示对应的 SDK 消息。
  final MessageInfo? message;

  /// 后端业务协议解析后生成的纯文本。
  final String? customContent;

  /// 后端资料变更事件中已经解析好的操作人。
  final ({String id, String name})? operator;

  /// 宿主提供的群资料变更操作人名片入口。
  final void Function(BuildContext, String)? onOperatorTap;

  /// 只读聊天保留群名变更的姓名样式，其他未接入名片的窗口沿用原排版。
  final bool previewOnly;

  /// 纯文字通知可关闭默认底色，仍使用同样的正文排版与留白。
  final bool showBackground;

  const SystemMessageWidget({
    super.key,
    this.message,
    this.customContent,
    this.operator,
    this.onOperatorTap,
    this.previewOnly = false,
    this.showBackground = true,
  }) : assert(message != null || customContent != null,
            'Either message or customContent must be provided');

  @override
  Widget build(BuildContext context) {
    final colorsTheme = SemanticColorScheme.of(context);
    final style = chatSystemMessageTextStyle(context);
    final payload = message?.messagePayload;
    // 单条群提示可合并多种变更，只移除聊天窗口中需要隐藏的部分。
    final tips = payload is TipsMessagePayload
        ? payload.groupTips
                ?.where(
                    (tip) => !ConversationNotice.isHiddenInChatWindowTip(tip))
                .toList() ??
            const <GroupTipsInfo>[]
        : const <GroupTipsInfo>[];
    if (customContent == null &&
        message?.status != MessageStatus.revoked &&
        tips.any((tip) => tip is ChangeGroupOwner)) {
      return _buildOwnerTransferNotice(context, tips);
    }
    final systemContent = customContent ??
        (message?.status == MessageStatus.revoked
            ? MessageUtil.getRevokeDisplayString(message!, context)
            : MessageUtil.getSystemInfoDisplayString(tips, context));
    if (systemContent.isEmpty) return const SizedBox.shrink();
    final actor = operator ?? _groupInfoOperator(context, tips.firstOrNull);
    final onTap = onOperatorTap;

    // 群改名的排版取决于可确认的操作人，封禁只去掉名片动作，保留姓名颜色和留白。
    if (actor != null &&
        (onTap != null || previewOnly) &&
        (message?.status != MessageStatus.revoked) &&
        systemContent.startsWith(actor.name)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: Text.rich(
            TextSpan(children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: Semantics(
                  identifier: 'tim.groupInfo.notice.operator.${message?.msgID}',
                  button: onTap != null,
                  child: InkWell(
                    onTap:
                        onTap == null ? null : () => onTap(context, actor.id),
                    child: Text(
                      actor.name,
                      style: style.copyWith(
                        color: context.appColors.chatMention,
                      ),
                    ),
                  ),
                ),
              ),
              TextSpan(text: systemContent.substring(actor.name.length)),
            ]),
            textAlign: TextAlign.center,
            style: style,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: showBackground
              ? BoxDecoration(
                  color: colorsTheme.strokeColorPrimary,
                  borderRadius: BorderRadius.circular(10),
                )
              : null,
          child: Text(
            systemContent,
            textAlign: TextAlign.center,
            style: style,
          ),
        ),
      ),
    );
  }

  /// 复用成员系统提示的排版，同时保留同一条 SDK 消息里的其他可见变更。
  Widget _buildOwnerTransferNotice(
      BuildContext context, List<GroupTipsInfo> tips) {
    final parts = <({String text, String? userId})>[];
    for (final tip in tips) {
      if (tip is ChangeGroupOwner) {
        if (parts.isNotEmpty) parts.add((text: ',', userId: null));
        parts.addAll(MessageUtil.groupOwnerTransferParts(
          tip,
          context,
          message: message,
        ));
        continue;
      }
      final text = MessageUtil.getSingleSystemInfoDisplayString(tip, context);
      if (text.isEmpty) continue;
      // 群名变更仍可从正文开头的操作人进入名片。
      final actor = parts.isEmpty ? _groupInfoOperator(context, tip) : null;
      if (parts.isNotEmpty) parts.add((text: ',', userId: null));
      if (actor != null && text.startsWith(actor.name)) {
        parts.add((text: actor.name, userId: actor.id));
        parts.add((text: text.substring(actor.name.length), userId: null));
      } else {
        parts.add((text: text, userId: null));
      }
    }
    return ConversationPeopleNotice(
      parts: parts,
      semanticsPrefix: 'tim.groupOwnerTransfer.${message?.msgID}',
      onPersonTap: onOperatorTap,
    );
  }

  /// 只有首条可见事件的名称位于文案开头，可作为名片入口。
  ({String id, String name})? _groupInfoOperator(
      BuildContext context, GroupTipsInfo? tip) {
    if (tip is! ChangeGroupName || tip.opUser.userID.isEmpty) return null;
    final operator = tip.opUser;
    return (
      id: operator.userID,
      name: UIKitUtil.memberDisplayName(operator, context: context),
    );
  }
}

/// 居中排列带个人名片入口的系统通知，姓名可与正文在同一段落换行。
final class ConversationPeopleNotice extends StatefulWidget {
  const ConversationPeopleNotice({
    required this.parts,
    required this.semanticsPrefix,
    required this.onPersonTap,
    this.trailing,
    super.key,
  });

  /// 按正文顺序排列的文本片段，仅带有效用户 ID 的姓名可以打开名片。
  final List<({String text, String? userId})> parts;

  /// 通知类型与事件标识组成的前缀，用于区分同一会话内的名片入口。
  final String semanticsPrefix;

  /// 宿主按用户 ID 打开个人名片，未接入时仅展示通知。
  final void Function(BuildContext, String)? onPersonTap;

  /// 可跟随通知正文换行的操作，由调用方决定是否显示。
  final Widget? trailing;

  @override
  State<ConversationPeopleNotice> createState() =>
      _ConversationPeopleNoticeState();
}

/// 管理同一条通知各姓名的手势，列表回收行时同时释放。
final class _ConversationPeopleNoticeState
    extends State<ConversationPeopleNotice> {
  /// 按事件中的成员身份复用手势，消息列表重建不会中断正在按下的链接。
  final _nameTaps = <String, TapGestureRecognizer>{};

  @override
  void dispose() {
    for (final recognizer in _nameTaps.values) {
      recognizer.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final linkStyle = TextStyle(color: colors.chatMention);
    // 合并的提示可能重复提及同一人，保留所有点击区域并只标记一个自动化入口。
    final identifiedUsers = <String>{};
    return Center(
      // 复用消息列表的留白，姓名与正文在同一段落中连续换行。
      child: Text.rich(
        TextSpan(
          children: [
            for (final (text: text, userId: id) in widget.parts)
              if (id == null)
                TextSpan(text: text)
              else
                TextSpan(
                  text: text,
                  style: linkStyle,
                  semanticsIdentifier: identifiedUsers.add(id)
                      ? '${widget.semanticsPrefix}.$id'
                      : null,
                  recognizer: widget.onPersonTap == null
                      ? null
                      : _nameTaps.putIfAbsent(
                          id,
                          () => TapGestureRecognizer()
                            ..onTap =
                                () => widget.onPersonTap?.call(context, id),
                        ),
                ),
            if (widget.trailing case final action?)
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: action,
              ),
          ],
        ),
        textAlign: TextAlign.center,
        style: chatSystemMessageTextStyle(context).copyWith(height: 16 / 12),
      ),
    );
  }
}
