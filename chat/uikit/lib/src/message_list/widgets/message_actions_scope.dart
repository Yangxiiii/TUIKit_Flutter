import 'dart:async';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:app_core/app_core.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import '../../emoji_picker/emoji_picker_model.dart';
import '../message_edit_config.dart';
import 'message_tooltip.dart';

/// 接收消息、气泡避让锚点及允许的动作，面板关闭时结束。
typedef ShowMessageActions = FutureOr<void> Function(MessageInfo, GlobalKey,
    BuildContext?, List<MessageMenuItem>, void Function(EmojiPickerModelItem)?);

/// 展示图文选区菜单，仅列表滚动收起面板时保留选区。
typedef ShowMessageSelectionActions = FutureOr<void> Function(
    MessageInfo message,
    GlobalKey anchor,
    BuildContext? bubbleContent,
    List<MessageMenuItem> items,
    void Function(EmojiPickerModelItem)? reaction,
    VoidCallback clearSelection,
    VoidCallback keepSelection);

/// 向气泡提供聊天页的普通操作面板、正文选区面板及消息变更回调。
class MessageActionsScope extends InheritedWidget {
  const MessageActionsScope({
    super.key,
    required this.config,
    required this.showActions,
    required this.onMessagesChanged,
    this.showSelectionActions,
    this.onMessagesDeleted,
    this.enableSuccessfulDelete = false,
    this.actionGuard,
    this.selectionScrolling,
    this.selectionViewport,
    required super.child,
  });

  /// 当前宿主允许的编辑能力及SDK派生标识。
  final ChatMessageEditConfig? config;

  /// 展示底部面板并在关闭后结束。气泡布局上下文供面板避让使用。
  final ShowMessageActions showActions;

  /// 手指仍按在正文时展示面板，已开始的拖选手势需要继续接收事件。
  final ShowMessageSelectionActions? showSelectionActions;

  /// 消息列表开始滚动至惯性停下期间隐藏选区浮层。
  final ValueListenable<bool>? selectionScrolling;

  /// 消息列表实际可见边界，用于检查滚动后的选区端点。
  final GlobalKey? selectionViewport;

  /// SDK列表完成更新后检查当前编辑目标并批量派生附加数据。
  final ValueChanged<List<MessageInfo>> onMessagesChanged;

  /// 单条删除经SDK确认后才通知宿主清理相关置顶，不把分页当删除。
  final ValueChanged<List<String>>? onMessagesDeleted;

  /// 仅补齐成功消息删除入口，其他状态沿用原配置。
  final bool enableSuccessfulDelete;

  /// 完整确认与执行流程共用宿主守卫，防止重复弹窗和重复提交。
  final ActionGuard? actionGuard;

  /// 气泡订阅宿主面板编排；编辑配置为空时仍可提供置顶与删除联动。
  static MessageActionsScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MessageActionsScope>();

  @override
  bool updateShouldNotify(MessageActionsScope oldWidget) =>
      oldWidget.config != config ||
      oldWidget.selectionScrolling != selectionScrolling ||
      oldWidget.selectionViewport != selectionViewport ||
      oldWidget.enableSuccessfulDelete != enableSuccessfulDelete ||
      oldWidget.actionGuard != actionGuard;
}
