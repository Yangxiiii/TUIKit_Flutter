import 'dart:math' as math;

import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/svg.dart';
import 'package:tencent_chat_uikit/src/emoji_picker/emoji_picker_model.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/reaction_emoji_picker.dart';

/// 统一承载消息操作及稳定动作标识，既有浮动菜单和底部面板共享同一业务回调。
class MessageMenuItem {
  /// 用于底部面板分组和自动化定位，未知扩展操作可留空。
  final String? id;
  /// 操作在菜单中显示的文案。
  final String title;
  /// 字体图标或既有资源加载失败时使用的图标。
  final IconData? icon;
  /// 既有第三方菜单资源路径，底部新面板使用AppIcons。
  final String? assetName;
  /// 资源所属包，避免相对宿主查找第三方资源。
  final String? package;
  /// 面板关闭后执行的业务回调；为空时保留入口并禁用点击。
  final VoidCallback? onTap;
  /// 是否使用危险操作样式，不改变对应操作的权限。
  final bool isDestructive;

  const MessageMenuItem({
    required this.title,
    this.id,
    this.icon,
    this.assetName,
    this.package,
    required this.onTap,
    this.isDestructive = false,
  });
}

abstract class MessageMenuCallbacks {
  void onCopyMessage(MessageInfo message);

  void onDeleteMessage(MessageInfo message);

  void onRecallMessage(MessageInfo message);

  void onForwardMessage(MessageInfo message);

  void onQuoteMessage(MessageInfo message);

  void onMultiSelectMessage(MessageInfo message);

  void onResendMessage(MessageInfo message);
}

/// 在消息附近展示浮动操作及回应入口，由气泡管理打开和关闭。
class MessageTooltip extends StatefulWidget {
  final List<MessageMenuItem> menuItems;
  final MessageInfo message;
  final VoidCallback onCloseTooltip;
  final bool isSelf;
  final bool showReactionPicker;
  final void Function(EmojiPickerModelItem emoji)? onReactionSelected;

  const MessageTooltip({
    super.key,
    required this.menuItems,
    required this.message,
    required this.onCloseTooltip,
    required this.isSelf,
    this.showReactionPicker = false,
    this.onReactionSelected,
  });

  @override
  State<StatefulWidget> createState() => MessageTooltipState();
}

/// 渲染浮动菜单，将可用动作交给气泡提供的回调。
class MessageTooltipState extends State<MessageTooltip> {
  @override
  Widget build(BuildContext context) {
    final colorTheme = SemanticColorScheme.of(context);

    return Container(
      decoration: BoxDecoration(
        color: colorTheme.bgColorOperate,
        borderRadius: BorderRadius.all(Radius.circular(10)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(MediaQuery.of(context).size.width * 0.75, 350),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Reaction emoji picker
            //
            // 表情反应选择器
            if (widget.showReactionPicker && widget.onReactionSelected != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ReactionEmojiPicker(
                  onEmojiClick: (emoji) {
                    widget.onCloseTooltip();
                    widget.onReactionSelected!(emoji);
                  },
                  onExpandClick: () async {
                    widget.onCloseTooltip();
                    final selectedEmoji =
                        await ReactionEmojiPickerSheet.show(context);
                    if (selectedEmoji != null &&
                        widget.onReactionSelected != null) {
                      widget.onReactionSelected!(selectedEmoji);
                    }
                  },
                ),
              ),
            // Menu items
            //
            // 菜单项
            Wrap(
              alignment: WrapAlignment.start,
              spacing: 4,
              runSpacing: 4,
              children: widget.menuItems
                  .map((item) => _buildMenuItem(item, colorTheme))
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }

  /// 有入口但当前不可用时，文案和图标使用同一禁用色，点击不关闭菜单。
  Widget _buildMenuItem(MessageMenuItem item, SemanticColorScheme colorTheme) {
    final action = item.onTap;
    final Color foreground;
    if (action == null) {
      foreground = colorTheme.textColorDisable;
    } else {
      foreground = item.isDestructive
          ? colorTheme.textColorError
          : colorTheme.textColorPrimary;
    }
    return Material(
      color: colorTheme.bgColorOperate,
      child: Semantics(
        identifier: item.id == null ? null : 'tim.message.action.${item.id}',
        button: true,
        enabled: action != null,
        child: InkWell(
          onTap: action == null
              ? null
              : () {
                  widget.onCloseTooltip();
                  action();
                },
          child: Container(
            padding: const EdgeInsets.all(6),
            constraints: const BoxConstraints(
              minWidth: 44,
              maxWidth: 72,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildMenuIcon(item, foreground),
                const SizedBox(height: 4),
                Text(
                  item.title,
                  style: FontScheme.caption3Regular.copyWith(
                    decoration: TextDecoration.none,
                    color: foreground,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                )
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 资源图标和回退图标共享文案的主题色，保留禁用和危险操作的状态差异。
  Widget _buildMenuIcon(MessageMenuItem item, Color color) {
    if (item.assetName != null && item.assetName!.isNotEmpty) {
      final isSvg = item.assetName!.toLowerCase().endsWith('.svg');

      if (isSvg) {
        return SvgPicture.asset(
          item.assetName!,
          package: item.package,
          width: 18,
          height: 18,
          colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
          placeholderBuilder: (context) => Icon(
            item.icon,
            size: 18,
            color: color,
          ),
        );
      } else {
        return Image.asset(
          item.assetName!,
          package: item.package,
          width: 18,
          height: 18,
          color: color,
          errorBuilder: (context, error, stackTrace) {
            return Icon(
              item.icon,
              size: 18,
              color: color,
            );
          },
        );
      }
    }

    return Icon(
      item.icon,
      size: 18,
      color: color,
    );
  }
}
