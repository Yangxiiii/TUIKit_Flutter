import 'dart:async';
import 'dart:ui' show FlutterView;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show computeHitSlop, kLongPressTimeout, kPrimaryButton;
import '../message_input/widget/message_edit_limit_dialog.dart';
import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/impl/message/message_input_store_impl.dart'
    show MessageSendNotifyKey;
import 'package:atomic_x_core/impl/message/message_list_store_impl.dart'
    show MessageSendEventData;
import '../message_input/offline_failed_message.dart';
import '../message_input/widget/message_edit_composer.dart';
import '../message_list/widgets/message_action_sheet.dart';
import '../message_list/widgets/message_actions_scope.dart';
import '../message_list/widgets/message_overlay_avoider.dart';
import '../message_list/widgets/message_location_widgets.dart';
import '../message_list/widgets/message_tooltip.dart';
import '../message_list/widgets/message_recall_scope.dart';
import 'package:flutter/material.dart' hide IconButton;
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tencent_chat_uikit/tencent_chat_uikit.dart' hide FilledButton;
import 'package:tencent_chat_uikit/src/common/utils/uikit_util.dart';
import 'package:tuikit_atomic_x/base_component/utils/tui_event_bus.dart';
import 'package:tencent_chat_uikit/src/contact_list/pages/add_friend.dart';
import 'package:tencent_chat_uikit/src/message_list/listen/listen_playback_bar.dart';

import 'widgets/chat_organization_menu.dart';

export 'chat_setting_page.dart' show ChatSettingPage;

/// 使用应用页面基类承载聊天详情，消息窗口和输入状态由本页持有。
class ChatPage extends AppBaseStatefulPage {
  /// 当前单聊或群聊的标题、类型与会话标识。
  final ConversationInfo conversation;

  /// 宿主提供的联系人或群名称；为空时保留 SDK 会话标题。
  final String? displayName;

  /// 输入占位优先展示联系人的昵称，缺失时使用聊天名称。
  final String? recipientName;

  /// 单聊的主职组织名称或群聊的群描述；为空时省略副标题。
  final String? subtitle;

  /// 单聊的可见组织列表，两条及以上时才开放副标题的展开入口。
  final List<String> organizationOptions;

  /// 群内全部成员的总数；群资料尚未取得时为空，标题只显示群名。
  final int? groupMemberCount;

  /// 当前账号已星标该单聊联系人；关系未知时不显示标题星标。
  final bool isStarredContact;

  /// 有实时会话快照时由宿主更新免打扰标记。
  final bool? isNotificationMuted;

  /// 宿主提供的普通会话总未读数，仅显示封顶，不改变未读状态。
  final ValueListenable<int>? totalUnreadCount;

  /// 普通进入先读取本机最新消息，不改变云端分页。
  final Future<List<MessageInfo>> Function()? localMessagesLoader;

  /// 宿主在首屏布局后滑入时，列表将本机首屏与云端刷新分开。
  final bool prepareEntryViewport;

  /// 离线窗口最后可见的消息与位置，恢复时围绕该位置请求云端历史。
  final MessageViewportSnapshot? offlineViewport;

  /// 离线时使用同一套聊天布局，消息由宿主本机缓存提供。
  final List<MessageInfo>? offlineMessages;

  /// 返回当前可见位置，联网后继续围绕此位置补拉。
  final ValueChanged<MessageViewportSnapshot?>? onOfflineViewportChanged;

  /// 本机消息加载或重试提示，显示在输入栏上方。
  final Widget? offlineFooter;

  /// 已登录时保留原聊天窗口和输入状态，连接恢复后补拉当前附近的消息。
  final bool connectionUnavailable;

  /// 宿主账号启用离线输入及本机失败气泡；只读历史不传入此值。
  final String? offlineComposerAccountId;

  /// 当前账号在群内被禁言时，关闭底部输入操作并保留草稿。
  final bool sendMuted;

  /// 通知会话关闭输入组件及发送手势，普通聊天默认保留输入与草稿生命周期。
  final bool showMessageInput;

  /// 宿主提供 SDK 历史加载完毕后的归档消息入口。
  final ChatMessageHistoryConfig? messageHistoryConfig;

  /// 单聊按发送人与相邻时间派生头像分组，默认保持原布局。
  final bool aggregateMessages;

  /// 仅为成功消息开放删除确认，不开启发送中或失败消息菜单。
  final bool enableSuccessfulDelete;

  /// 搜索或引用进入时的定位消息；为空时恢复最新消息窗口。
  final MessageInfo? message;

  /// 消息首次加载成功后交给业务清未读；同步提及时等屏外提及处理完毕。
  final VoidCallback? onInitialMessagesLoaded;

  /// 宿主会话列表的实时快照，用当前群已读序号更新已打开的提及提示。
  final ValueListenable<List<ConversationInfo>>? groupMentionConversations;

  /// 首次窗口请求结束后通知宿主；空会话也触发，只用于记录打开等辅助动作。
  final VoidCallback? onInitialLoadFinished;

  /// 向宿主报告当前已展示的消息，用于会话窗口的本机保存。
  final ValueChanged<List<MessageInfo>>? onMessageWindowChanged;

  /// 普通气泡满足可见比例时通知宿主，离线历史也可通过此入口登记阅读。
  final ValueChanged<MessageInfo>? onMessageVisible;

  /// 当前宿主允许的输入能力与操作守卫。
  final ChatMessageInputConfig messageInputConfig;

  /// 宿主指定的头像、气泡与消息操作展示配置。
  final ChatMessageListConfig messageListConfig;

  /// 宿主提供的文本编辑及云端元数据能力；为空时保持原聊天行为。
  final ChatMessageEditConfig? messageEditConfig;

  /// 宿主提供的撤回与原设备重新编辑能力；为空时沿用 UIKit 原行为。
  final ChatMessageRecallConfig? messageRecallConfig;

  /// 单聊回复沿用原引用输入、定位和消息窗口。
  final ChatMessageReplyConfig? messageReplyConfig;

  /// 宿主提供单聊和群聊的置顶横幅、操作及状态变化。
  final ChatMessageStickyConfig? messageStickyConfig;

  /// 固定在消息视口顶部的宿主提示，有置顶消息时排在置顶横幅上方。
  final Widget? topStatusBanner;

  /// 宿主提供右下角的业务入口，返回空时不占空间，点击可请求原窗口定位。
  final Widget? Function(BuildContext, ValueChanged<MessageInfo>)?
      floatingMessageActionBuilder;

  /// 是否显示现有会话设置入口，不改变设置页面权限。
  final bool isShowAppBarActions;

  /// 宿主自定义设置入口；返回命中消息时在原聊天窗口定位，未传时沿用UIKit设置。
  final Future<MessageInfo?> Function()? onOpenSettings;

  /// 建群确认前的消息草稿，传入后直接显示共享列表的多选模式。
  final List<MessageInfo>? historySelection;

  const ChatPage({
    this.historySelection,
    super.key,
    required this.conversation,
    this.displayName,
    this.recipientName,
    this.subtitle,
    this.organizationOptions = const [],
    this.groupMemberCount,
    this.isStarredContact = false,
    this.isNotificationMuted,
    this.totalUnreadCount,
    this.localMessagesLoader,
    this.prepareEntryViewport = false,
    this.offlineViewport,
    this.offlineMessages,
    this.onOfflineViewportChanged,
    this.offlineFooter,
    this.connectionUnavailable = false,
    this.offlineComposerAccountId,
    this.sendMuted = false,
    this.showMessageInput = true,
    this.messageHistoryConfig,
    this.aggregateMessages = false,
    this.enableSuccessfulDelete = false,
    this.message,
    this.onInitialMessagesLoaded,
    this.groupMentionConversations,
    this.onInitialLoadFinished,
    this.onMessageWindowChanged,
    this.onMessageVisible,
    this.messageInputConfig = const ChatMessageInputConfig(
      isShowAudioCall: true,
      isShowVideoCall: true,
    ),
    this.messageListConfig = const ChatMessageListConfig(),
    this.messageEditConfig,
    this.messageRecallConfig,
    this.messageReplyConfig,
    this.messageStickyConfig,
    this.topStatusBanner,
    this.floatingMessageActionBuilder,
    this.isShowAppBarActions = true,
    this.onOpenSettings,
  });

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

/// 协调会话页的消息展示、输入交互和键盘收起期间的帧请求。
class _ChatPageState extends AppBaseStatefulPageState<ChatPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// 发送和点击重发都使用同一失败事件，当前会话只弹出一次超时提示。
  late final StreamSubscription<MessageSendEventData> _sendTimeouts;

  /// 覆盖实测约 400 毫秒的收起过程，遮挡未归零时也能及时释放帧请求。
  static const _keyboardDismissFrameLimit = Duration(milliseconds: 600);

  /// 仅为 iOS 创建，由页面的 TickerMode 和生命周期约束。
  Ticker? _keyboardDismissTicker;

  /// 仅跟踪当前路由所属窗口，页面被覆盖时不响应其他路由的键盘。
  FlutterView? _keyboardView;

  /// 上一次系统回报的底部遮挡，单位为物理像素，仅用于判断变化方向。
  double _lastKeyboardInset = 0;

  /// 普通输入唤起键盘或展开富文本编辑器时递增，让列表对每次操作只响应一次。
  int _scrollToLatestRevision = 0;

  /// 页面操作信号覆盖导航栏、消息区和输入栏，列表只在定位后使用它。
  final _pageInteractions = ValueNotifier(0);

  /// 每次连续下降最多启动一次，超时后等到归零或重新升起才允许补帧。
  bool _keyboardDismissStarted = false;

  /// 快选分隔线的实测锚点，点击时使用当前位置，不缓存滚动前的边界。
  final GlobalKey _selectBelowLineKey = GlobalKey();

  /// 临时面板绘制偏移，不改动SDK消息窗口或普通输入草稿。
  final MessageOverlayController _overlay = MessageOverlayController();

  /// 当前编辑目标与开始时原文；实际输入只保存在编辑组件内。
  MessageInfo? _editingMessage;

  /// 编辑开始时同一版本的正文与提及扩展，后续消息回调不能覆盖输入。
  ({String text, String? richData, String? cloudCustomData})? _editingDraft;

  /// 仅记录本窗口的搜索或置顶定位意图，不复制对应业务状态。
  MessageInfo? _locateMessage;

  /// 原列表持有的目标气泡锚点，用于键盘或面板尺寸变化后的实测避让。
  GlobalKey? _editingBubble;

  /// SDK 冷启动从本机窗口切换时，保留此次页面内已勾选的消息。
  List<MessageInfo>? _selectionAtWindowChange;

  /// 取消或重新打开编辑时递增，旧保存结果不能关闭新的编辑会话。
  int _editRevision = 0;

  /// 消息操作面板可能在同页浮层或独立路由，权限失效时关闭对应实例。
  ({VoidCallback close, bool inPage})? _messageActions;

  /// 仅列表滚动收起菜单时保留清理句柄，下一次其他聊天操作会释放选区。
  VoidCallback? _retainedMessageSelection;

  /// 整段消息列表滚动期间屏蔽根浮层，包含松手后的惯性阶段。
  final _selectionScrolling = ValueNotifier(false);

  /// 以消息列表的显示区域区分聊天背景拖动和其他区域的手势。
  final _selectionViewport = GlobalKey();

  /// 跟踪选区保留后的单次触摸，在确认是点击后清理，不拦截子控件手势。
  ({
    int id,
    Offset origin,
    Duration time,
    double slop,
    VoidCallback clear
  })? _selectionTap;

  /// 操作面板独立构建，通过此状态同步打开后发生的置顶权限变更。
  late final _stickyActionVisibility = ValueNotifier(_canModifySticky);

  /// 群聊只有宿主确认权限后才展示置顶，单聊沿用现有动作配置。
  bool get _canModifySticky =>
      !widget.messageListConfig.previewOnly &&
      (widget.messageStickyConfig?.canModify ??
          (widget.conversation.type != ConversationType.group));

  @override
  void didUpdateWidget(covariant ChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_stickyActionVisibility.value != _canModifySticky) {
      // 菜单独立于当前聊天页的构建子树，等本帧结束再通知它重绘。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _stickyActionVisibility.value = _canModifySticky;
      });
    }
    if (widget.historySelection != null &&
        (oldWidget.offlineMessages != null) !=
            (widget.offlineMessages != null)) {
      _selectionAtWindowChange = _multiSelectState?.selectedMessages?.call() ??
          _selectionAtWindowChange;
      _multiSelectState = null;
    }
    // 切入离线或通知场景后，旧列表的多选和编辑回调已失效。
    if ((oldWidget.offlineMessages == null && widget.offlineMessages != null) ||
        (oldWidget.showMessageInput && !widget.showMessageInput)) {
      if (!widget.showMessageInput) _multiSelectState?.onCancel();
      _multiSelectState = null;
      _editingMessage = null;
      _editingBubble = null;
      _editingDraft = null;
      _locateMessage = null;
      _editRevision++;
      _overlay.clear();
    }
    if (_messageActions case final actions?
        when !oldWidget.messageListConfig.previewOnly &&
            widget.messageListConfig.previewOnly) {
      // 菜单独立于聊天构建树，等本帧结束再移除具体浮层或路由。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _messageActions == actions) actions.close();
      });
    }
    if (_retainedMessageSelection case final selection?
        when (widget.messageListConfig.previewOnly &&
                !oldWidget.messageListConfig.previewOnly) ||
            widget.conversation.conversationID !=
                oldWidget.conversation.conversationID) {
      // 等消息树更新后再清理保留的浮层，避免在重建期间修改气泡状态。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _retainedMessageSelection == selection) {
          _clearRetainedMessageSelection();
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sendTimeouts.cancel());
    _pageInteractions.dispose();
    _selectionScrolling.dispose();
    _keyboardDismissTicker?.dispose();
    _editRevision++;
    // 路由菜单由 Navigator 回收，同页选区浮层仍须在页面销毁时主动清理。
    if (_messageActions case (close: final close, inPage: true)) {
      close();
    }
    _stickyActionVisibility.dispose();
    _overlay.dispose();
    super.dispose();
  }

  /// 关闭滑动留存的选区，清理前先释放页面持有的句柄。
  void _clearRetainedMessageSelection() {
    final selection = _retainedMessageSelection;
    _retainedMessageSelection = null;
    _selectionTap = null;
    selection?.call();
  }

  /// 手势起点必须在消息列表视口中，面板和输入栏的拖动不保留选区。
  bool _messageListContains(Offset point) {
    final box = _selectionViewport.currentContext?.findRenderObject();
    return box is RenderBox &&
        box.attached &&
        box.hasSize &&
        (Offset.zero & box.size).contains(box.globalToLocal(point));
  }

  /// 直接观察指针，输入框、导航栏和消息里的按钮仍由它们自己的点击处理。
  void _trackSelectionTap(PointerDownEvent event) {
    final clear = _retainedMessageSelection;
    if (clear == null ||
        _selectionTap != null ||
        (event.buttons & kPrimaryButton) == 0) {
      return;
    }
    _selectionTap = (
      id: event.pointer,
      origin: event.position,
      time: event.timeStamp,
      slop: computeHitSlop(
          event.kind, MediaQuery.maybeGestureSettingsOf(context)),
      clear: clear,
    );
  }

  /// 越过拖动阈值即放弃点击，回到起点的滑动也不会误清选区。
  void _moveSelectionTap(PointerMoveEvent event) {
    if (_selectionTap case final tap?
        when tap.id == event.pointer &&
            (event.position - tap.origin).distance > tap.slop) {
      _selectionTap = null;
    }
  }

  /// 只清理触摸开始时的选区，长按新气泡建立的选区由新菜单持有。
  void _finishSelectionTap(PointerUpEvent event) {
    final tap = _selectionTap;
    if (tap == null || tap.id != event.pointer) return;
    _selectionTap = null;
    if (tap.clear == _retainedMessageSelection &&
        event.timeStamp - tap.time < kLongPressTimeout &&
        (event.position - tap.origin).distance <= tap.slop) {
      _clearRetainedMessageSelection();
    }
  }

  /// 仅观察消息列表本身的滚动，内嵌媒体等子控件的通知不会恢复外层手柄。
  bool _trackSelectionScroll(ScrollNotification notification) {
    if (notification.depth == 0) {
      if (notification is ScrollStartNotification) {
        _selectionScrolling.value = true;
        _selectionTap = null;
      } else if (notification is ScrollEndNotification) {
        _selectionScrolling.value = false;
      }
    }
    return false;
  }

  /// 编排操作面板和气泡避让，滑动只关闭面板，正文选区继续由气泡持有。
  Future<void> _showActions(
    MessageInfo message,
    GlobalKey bubble,
    BuildContext? bubbleContent,
    List<MessageMenuItem> original,
    void Function(EmojiPickerModelItem)? reaction, {
    VoidCallback? clearTextSelection,
    VoidCallback? keepTextSelection,
  }) {
    Future<void> open() async {
      if (!mounted || widget.messageListConfig.previewOnly) return;
      // 切换目标时清理上条选区，同一气泡重新长按时选区已由气泡刷新。
      if (_retainedMessageSelection == clearTextSelection) {
        _retainedMessageSelection = null;
        _selectionTap = null;
      } else {
        _clearRetainedMessageSelection();
      }
      // 长按始终进入操作面板，先退出旧多选；只有面板中的明确点击才能重新进入多选。
      _multiSelectState?.onCancel();
      // 先收起普通输入面板，消息操作与普通草稿互不替换。
      _messageInputKey.currentState?.collapseAllPanels();
      FocusScope.of(context).unfocus();
      final items = [...original];
      if (widget.messageStickyConfig case final sticky?) {
        // 取消动作按所点消息匹配，兼容旧版本留下的置顶记录。
        final unpin = sticky.pinnedMessageIds.contains(message.msgID)
            ? sticky.unpinMessage
            : null;
        if (unpin != null || StickyMessageEvent.canPin(message)) {
          items.add(MessageMenuItem(
              id: 'top',
              title: unpin == null ? '置顶消息' : '取消置顶消息',
              icon: unpin == null ? AppIcons.topMessage : AppIcons.cancelTop,
              onTap: () => unawaited(
                  _changeStickyMessage(() => (unpin ?? sticky.pin)(message)))));
        }
      }
      if (widget.messageEditConfig?.canEdit(message) ?? false) {
        items.add(MessageMenuItem(
            id: 'edit',
            title: '编辑消息',
            icon: AppIcons.editMessage,
            onTap: () => unawaited(_beginEditing(message, bubble))));
      }
      // 只按菜单初始高度避让，拉高面板时聊天气泡保持原位。
      await MessageActionSheet.show(
        context,
        items: items,
        keepSelectionGesture: clearTextSelection != null,
        onSelectionExit: clearTextSelection,
        onSheetOpened: (close) => _messageActions = (
          close: close,
          inPage: clearTextSelection != null,
        ),
        onDismissByDrag: (origin) {
          _overlay.clear();
          if (origin != null &&
              _messageListContains(origin) &&
              clearTextSelection != null &&
              keepTextSelection != null) {
            _retainedMessageSelection = clearTextSelection;
            keepTextSelection();
          }
        },
        stickyActionVisibility: _stickyActionVisibility,
        recallExpiresAt:
            widget.messageRecallConfig == null || message.timestamp == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(
                    (message.timestamp! + 120) * 1000),
        editExpiresAt: message.timestamp == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(
                (message.timestamp! + 300) * 1000),
        onBounds: (bounds) {
          if (mounted) {
            _overlay.avoid(bubble, bounds.top, bubbleContent: bubbleContent);
          }
        },
        onReaction: reaction == null
            ? null
            : (emoji) {
                if (mounted && !widget.messageListConfig.previewOnly) {
                  reaction(emoji);
                }
              },
      );
      _messageActions = null;
      if (mounted && _editingMessage == null) {
        // 进入编辑后由新编辑区继续报告边界，普通关闭才在这里复原位移。
        _overlay.clear();
      }
    }

    final guard = widget.messageInputConfig.actionGuard;
    return guard == null
        ? open()
        : guard.singleFlight<void>('tim.message.actions', open);
  }

  /// 防重保护完整反馈过程，重复调用方不能各自展示相同提示。
  Future<void> _changeStickyMessage(Future<String?> Function() action) async {
    Future<void> submit() async {
      final error = await action();
      if (mounted && error != null) AppToast.show(error);
    }

    final guard = widget.messageInputConfig.actionGuard;
    if (guard == null) {
      await submit();
    } else {
      await guard.singleFlight<void>(
          'tim.sticky.ui.${widget.conversation.conversationID}', submit);
    }
  }

  /// SDK校验完成后进入编辑；普通输入保持隐藏挂载，原草稿不会被原文替换。
  Future<void> _beginEditing(MessageInfo message, GlobalKey bubble) async {
    final config = widget.messageEditConfig;
    if (config == null) {
      return;
    }
    final revision = ++_editRevision;
    // 异步资格校验通过后才切换本地视图，不能用气泡旧快照直接开始编辑。
    final result = await config.prepare(message.msgID);
    if (!mounted || revision != _editRevision) {
      return;
    }
    if (result.error != null) {
      _showEditError(result.error!);
      return;
    }
    // 以最新查询决定草稿类型，未知自定义消息不能回退成可写的普通文本。
    if (result.richData != null
        ? config.saveRich == null ||
            RichContentMessage.tryParse(result.richData) == null
        : result.text == null) {
      return;
    }
    setState(() {
      _editingMessage = message;
      _editingDraft = (
        text: result.text ?? '',
        richData: result.richData,
        cloudCustomData: result.cloudCustomData
      );
      _editingBubble = bubble;
    });
  }

  /// 取消只释放本次编辑视图；迟到的SDK结果通过版本号丢弃界面副作用。
  void _cancelEditing() {
    _editRevision++;
    FocusScope.of(context).unfocus();
    _overlay.clear();
    setState(() {
      _editingMessage = null;
      _editingBubble = null;
      _editingDraft = null;
    });
  }

  /// 保存结果仅影响发起该请求的编辑会话，失败保留当前输入及普通草稿。
  Future<String?> _saveEdit(
      String text, List<Map<String, Object>> mentions) async {
    final message = _editingMessage;
    final config = widget.messageEditConfig;
    if (message == null || config == null) {
      return '消息不存在';
    }
    final revision = _editRevision;
    final original = _editingDraft?.richData;
    final error = original == null
        ? await config.save(message.msgID, text, mentions)
        : await config.saveRich!(message.msgID, text, mentions, original);
    if (!mounted || revision != _editRevision) {
      return error;
    }
    if (error == null) {
      _cancelEditing();
    } else {
      _showEditError(error);
    }
    return error;
  }

  /// 次数上限使用设计中的单按钮提示，其余错误复用现有Toast。
  void _showEditError(String message) {
    if (message != '单条消息最多编辑20次') {
      Toast.error(context, message);
      return;
    }
    final colors = context.appColors;
    unawaited(showDialog<void>(
      context: context,
      barrierColor: colors.scrim.withValues(alpha: 0.7),
      builder: (_) => const MessageEditLimitDialog(),
    ));
  }

  /// 确认后才执行受保护的SDK动作，提示和关闭只属于当前聊天页。
  void _recallMessage(MessageInfo message) {
    final config = widget.messageRecallConfig;
    if (config == null) return;
    Future<void> run() async {
      final colors = context.appColors;
      // 确认框只返回用户选择，取消及关闭过程中不得提前撤回原消息。
      final confirmed = await AppDialog.showAlert(
        content: '撤回该消息？',
        cancelText: '取消',
        confirmText: '撤回',
        semanticsIdentifier: 'tim.message.recallDialog',
        confirmBackgroundColor: colors.danger,
        maskColor: colors.scrim.withValues(alpha: .7),
      );
      if (!mounted || confirmed != true) return;
      // 复用公开AtomicX动作的成功通知，确保本机也刷新原消息，而非依赖接收端回调。
      final error = await config.recall(message.msgID, () async {
        final result = await MessageActionStore.create(message).revoke();
        return result.errorCode;
      });
      if (mounted && error != null) {
        AppToast.show(error, duration: const Duration(seconds: 3));
      }
    }

    final guard = widget.messageInputConfig.actionGuard;
    unawaited(
      guard == null
          ? run()
          : guard.singleFlight<void>(
              'tim.message.recallDialog.${widget.conversation.conversationID}',
              run,
            ),
    );
  }

  /// 点击时重查原设备的回填资格，再交由普通输入组件恢复完整草稿。
  void _reeditMessage(String messageId) {
    final guard = widget.messageInputConfig.actionGuard;
    if (guard != null) {
      guard.throttle(
        'tim.message.reedit.${widget.conversation.conversationID}.$messageId',
        () => _restoreRecalledMessage(messageId),
      );
      return;
    }
    _restoreRecalledMessage(messageId);
  }

  /// 保留普通草稿并追加撤回原文，只有通过宿主复核后才移动输入焦点。
  void _restoreRecalledMessage(String messageId) {
    final result = widget.messageRecallConfig?.prepareReedit(messageId);
    if (result == null) return;
    if (result.error != null) {
      AppToast.show(result.error!, duration: const Duration(seconds: 3));
      return;
    }
    if (result.draft != null) {
      _messageInputKey.currentState?.restoreRecalledDraft(result.draft!);
    }
  }

  /// 只派生当前SDK窗口的标识；目标被撤回或删除时立即结束其可保存状态。
  void _onEditWindowChanged(List<MessageInfo> messages) {
    // 普通引用随撤回失效；业务回复保留到提交时，以便提示具体失败原因。
    if (widget.messageReplyConfig == null) {
      _messageInputKey.currentState?.invalidateRecalledQuote(messages);
    }
    widget.messageEditConfig
        ?.onMessageWindowChanged(messages.map((m) => m.msgID).toList());
    final target = _editingMessage;
    if (target == null) {
      return;
    }
    final matching = messages.where((m) => m.msgID == target.msgID);
    if (matching.isEmpty ||
        matching.first.status == MessageStatus.revoked ||
        matching.first.status == MessageStatus.deleted) {
      _cancelEditing();
      _showEditError('消息不存在');
    }
  }

  // 多选模式状态
  MultiSelectState? _multiSelectState;

  // 用于 @ 提及功能的消息输入键
  final GlobalKey<MessageInputState> _messageInputKey = GlobalKey();

  /// 只保存本页尚未交给 SDK 的失败行，冷启动切到在线列表时仍显示原消息。
  List<OfflineFailedMessage> _offlineFailures = const [];

  /// 本机接受提交后立刻展示失败行，重连流程不会调用它的重发入口。
  void _addOfflineFailure(OfflineFailedMessage message) {
    if (!mounted) return;
    setState(() {
      _offlineFailures = [..._offlineFailures, message];
      _scrollToLatestRevision++;
    });
  }

  /// SDK 已接管时用正式消息替换本机失败行。
  void _removeOfflineFailure(String id) {
    if (!mounted) return;
    setState(() {
      _offlineFailures =
          _offlineFailures.where((message) => message.msgID != id).toList();
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sendTimeouts = notificationCenter.addListener<MessageSendEventData>(
      MessageSendNotifyKey.messageSendFailed,
      (event) {
        if (!mounted ||
            !ChatSendTimeout.contains(event.code) ||
            event.conversationID != widget.conversation.conversationID ||
            ModalRoute.isCurrentOf(context) == false) {
          return;
        }
        AppToast.show(
          ChatSendTimeout.description(context, event.code),
          semanticsIdentifier: 'tim.message.sendTimeout',
          context: context,
        );
      },
    );
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      // 键盘高度和页面位置仍来自系统；Ticker 只让下一个 VSync 有待处理的帧请求。
      _keyboardDismissTicker = createTicker((elapsed) {
        if (elapsed >= _keyboardDismissFrameLimit) {
          _keyboardDismissTicker!.stop();
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final view =
        ModalRoute.isCurrentOf(context) == false ? null : View.of(context);
    if (identical(view, _keyboardView)) return;
    // 切换路由或窗口后重新记录起点，旧窗口的遮挡不能触发新窗口补帧。
    _keyboardDismissTicker?.stop();
    _keyboardView = view;
    _lastKeyboardInset = view?.viewInsets.bottom ?? 0;
    _keyboardDismissStarted = false;
  }

  /// 系统键盘打开时通知普通消息列表，收起阶段仍交给 iOS 补帧逻辑。
  @override
  void didChangeMetrics() {
    final view = _keyboardView;
    if (view == null) return;
    final inset = view.viewInsets.bottom;
    final previousInset = _lastKeyboardInset;
    if (inset == previousInset) return;
    _lastKeyboardInset = inset;
    // 编辑原消息的键盘属于操作浮层，继续由原气泡的遮挡检测决定位置。
    if (previousInset == 0 &&
        inset > 0 &&
        _editingMessage == null &&
        _messageInputKey.currentState?.hasSystemInputFocus == true) {
      _scrollToLatestForInput();
    }

    final ticker = _keyboardDismissTicker;
    if (ticker == null) return;
    if (inset == 0 || inset > previousInset) {
      // 键盘收完或反向弹出时立即停下，后续收起允许重新启动。
      ticker.stop();
      _keyboardDismissStarted = false;
    } else if (!_keyboardDismissStarted) {
      _keyboardDismissStarted = true;
      ticker.start();
    }
  }

  /// 通知消息列表在输入区完成布局后回到会话最新端。
  void _scrollToLatestForInput() {
    setState(() => _scrollToLatestRevision++);
  }

  void _onDestroyCallback() {
    if (mounted) {
      context.popChatUIKitPage();
    }
  }

  void _onChatSettingsTap() async {
    final open = widget.onOpenSettings;
    if (open != null) {
      Future<void> action() async {
        final target = await open();
        if (mounted && target != null) setState(() => _locateMessage = target);
      }

      // 守卫包含设置、搜索及返回定位，多个等待方不能重复应用同一导航结果。
      final guard = widget.messageInputConfig.actionGuard;
      if (guard != null) {
        await guard.singleFlight<void>('chat.settings.open', action);
      } else {
        await action();
      }
      return;
    }
    String userID = ChatUtil.getUserID(widget.conversation.conversationID);
    ContactInfo? contactInfo;
    if (userID.isNotEmpty) {
      final contactStore = ContactStore.shared;
      final result = await contactStore.getContactInfo(userIDList: [userID]);
      if (result.isSuccess && result.contactInfoList.isNotEmpty) {
        contactInfo = result.contactInfoList.first;
      }
    }

    if (!mounted) {
      return;
    }

    if (contactInfo != null && contactInfo.isFriend == false) {
      context.pushChatUIKitPage(
        AddFriend(contactInfo: contactInfo),
      );
    } else {
      context.pushChatUIKitPage<void>(
        ChatSettingPage(
          conversation: widget.conversation,
          conversationOfChatPage: widget.conversation,
          onDestroyCallback: _onDestroyCallback,
        ),
      );
    }
  }

  void _onUserClick(String userID) async {
    final contactStore = ContactStore.shared;
    final result = await contactStore.getContactInfo(userIDList: [userID]);
    ContactInfo? contactInfo =
        result.isSuccess && result.contactInfoList.isNotEmpty
            ? result.contactInfoList.first
            : null;
    if (contactInfo != null && contactInfo.isFriend == false && mounted) {
      context.pushChatUIKitPage(
        AddFriend(contactInfo: contactInfo),
      );
      return;
    }

    ConversationListStore conversationListStore =
        ConversationListStore.create();
    String conversationID = '$c2cConversationIDPrefix$userID';
    final convResult = await conversationListStore.getConversationInfo(
        conversationID: conversationID);
    ConversationInfo conversation = convResult.conversationInfo ??
        ConversationInfo(
          conversationID: conversationID,
          title: userID,
          type: ConversationType.c2c,
        );

    if (mounted) {
      context.pushChatUIKitPage<void>(
        ChatSettingPage(
          conversation: conversation,
          conversationOfChatPage: widget.conversation,
          onDestroyCallback: _onDestroyCallback,
        ),
      );
    }
  }

  void _onCallMessageClick(String userID, bool isVideoCall) {
    PublishParams params = PublishParams();
    params.isSticky = false;
    params.data = {
      "participantIds": [userID],
      "mediaType": isVideoCall ? CallMediaType.video : CallMediaType.audio,
      "chatGroupId": null,
      "timeout": 45,
    };
    TUIEventBus.shared.publish("call.startCall", null, params);
    UIKitUtil.reportChatInvokeCall();
  }

  @override
  double get navigationBarHeight => 48;

  @override
  bool get showAppBarBottomDivider => widget.historySelection == null;

  @override
  bool get safeAreaTop => false;

  @override
  bool get safeAreaBottom =>
      widget.historySelection != null || !widget.showMessageInput;

  @override
  bool get dismissKeyboardOnTap => false;

  @override
  bool get resizeToAvoidBottomInset => _editingMessage == null;

  @override
  Color backgroundColorOf(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? context.appColors.pageBackground
          : context.appColors.surface;

  @override
  Color navigationBarBackgroundColorOf(BuildContext context) =>
      backgroundColorOf(context);

  @override
  Widget titleWidgetOf(BuildContext context, Locale locale) {
    // 建群选历史时只显示已选数量，不带原会话的标题标识。
    if (widget.historySelection case final draft?) {
      final count = _multiSelectState?.selectedCount ??
          (_selectionAtWindowChange ?? draft).length;
      return ExtendedText('已选择$count条聊天记录',
          style: FontScheme.caption1Medium,
          maxLines: 1,
          ellipsis: chatDisplayEllipsis,
          overflow: TextOverflow.ellipsis);
    }
    final name = ExtendedText(
      formatChatDisplayLabel(widget.displayName ??
          widget.conversation.title ??
          AppLocalization.text(context, LocaleKeys.chat_title, '聊天')),
      style: FontScheme.caption1Medium,
      overflow: TextOverflow.ellipsis,
      ellipsis: chatDisplayEllipsis,
      maxLines: 1,
    );
    // 名称优先省略，单聊星标紧跟姓名，群人数和免打扰图标保留完整宽度。
    final memberCount = widget.groupMemberCount;
    final colors = context.appColors;
    final showStar = widget.isStarredContact &&
        widget.conversation.type == ConversationType.c2c;
    final isMuted = widget.isNotificationMuted ??
        (widget.conversation.receiveOption != ReceiveMessageOption.receive);
    final Widget title = memberCount == null && !showStar && !isMuted
        ? name
        : Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: name),
            if (showStar) ...[
              const SizedBox(width: 4),
              Icon(AppIcons.starFull,
                  size: 18,
                  color: colors.contactStarBadge,
                  semanticLabel: '星标联系人'),
            ],
            if (memberCount != null)
              Text('($memberCount)', style: FontScheme.caption1Medium),
            if (isMuted) ...[
              const SizedBox(width: 4),
              // 复用会话行使用的带斜杠铃铛字形。
              Icon(AppIcons.allowNotifications,
                  size: 14,
                  color: colors.sheetCaption,
                  semanticLabel: AppLocalization.of(context).doNotDisturb),
            ],
          ]);
    // 组织信息和群介绍共用副标题样式，内容为空时不占用第二行。
    final subtitle = widget.subtitle?.trim();
    if (subtitle == null || subtitle.isEmpty) return title;
    final description = ExtendedText(formatChatDisplayLabel(subtitle),
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        ellipsis: chatDisplayEllipsis,
        style: TextStyle(
            fontSize: 10,
            height: 14 / 10,
            fontWeight: FontWeight.w400,
            color: colors.chatHeaderSubtitle));
    // 仅多条组织提供展开入口。
    final hasOrganizationMenu = widget.organizationOptions.length >= 2;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      title,
      if (!hasOrganizationMenu)
        description
      else
        ChatOrganizationMenu(
          subtitle: description,
          organizations: widget.organizationOptions,
        ),
    ]);
  }

  /// 单聊使用内置的通话选择，群聊仅在宿主接管选人时共用顶栏入口。
  bool get _callInNavigationBar =>
      (widget.conversation.type == ConversationType.c2c ||
          (widget.conversation.type == ConversationType.group &&
              widget.messageInputConfig.callLauncher != null)) &&
      widget.messageInputConfig.isShowVideoCall &&
      widget.isShowAppBarActions &&
      widget.showMessageInput &&
      widget.historySelection == null &&
      (widget.offlineMessages == null ||
          widget.offlineComposerAccountId != null);

  @override
  double get leadingWidth => widget.historySelection != null
      ? 64
      : widget.totalUnreadCount == null
          ? 56
          : 84;

  @override
  Widget leadingOf(BuildContext context, Locale locale) {
    if (widget.historySelection != null) {
      return Semantics(
        identifier: 'tim.groupHistory.cancel',
        child: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
              foregroundColor: context.appColors.textPrimary),
          child: const Text('取消'),
        ),
      );
    }
    final back = Semantics(
      identifier: 'tim.chat.back',
      // 首次返回遵守PopScope，只退出编辑或多选，再次返回才离开会话。
      child: BackButton(
          style: const ButtonStyle(
            padding: WidgetStatePropertyAll(EdgeInsets.zero),
            minimumSize: WidgetStatePropertyAll(Size(32, 48)),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () => Navigator.of(context).maybePop()),
    );
    final unread = widget.totalUnreadCount;
    if (unread == null) return back;
    // 返回入口保留完整点击高度，数量只作为实时信息，不截断原始未读值。
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Row(children: [
        SizedBox(width: 32, child: back),
        Flexible(
            child: ValueListenableBuilder<int>(
          valueListenable: unread,
          builder: (context, count, _) => count <= 0
              ? const SizedBox.shrink()
              : Semantics(
                  identifier: 'tim.chat.unread',
                  label: '$count',
                  liveRegion: true,
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _buildTotalUnreadBadge(context, count))),
        )),
      ]),
    );
  }

  /// 与消息列表按实际文字宽高计算圆形或胶囊，圆角随字体缩放保持为高度的一半。
  Widget _buildTotalUnreadBadge(BuildContext context, int count) {
    final label = count > 99 ? '99+' : '$count';
    final style = DefaultTextStyle.of(context).style.copyWith(
          color: context.appColors.textPrimary,
          fontSize: 12,
          height: 1.5,
        );
    final metrics = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    // 短数字不加横向留白，避免把本应为圆形的角标撑宽；长文本两侧各留4px。
    final height = metrics.height;
    final width = metrics.width <= height ? height : metrics.width + 8;
    metrics.dispose();
    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: context.appColors.chatHeaderBadgeBackground,
        borderRadius: BorderRadius.circular(height / 2),
      ),
      child: Text(label, style: style, maxLines: 1, softWrap: false),
    );
  }

  @override
  List<Widget>? actionsOf(BuildContext context, Locale locale) {
    if (widget.historySelection != null) {
      // 已确认过的草稿可以清空，首次进入时仍需选择至少一条消息。
      final selection = _multiSelectState;
      final canConfirm = (selection?.selectedCount ?? 0) > 0 ||
          widget.historySelection!.isNotEmpty;
      return [
        Padding(
          padding: const EdgeInsets.only(right: 16),
          child: Semantics(
            identifier: 'tim.groupHistory.done',
            child: FilledButton(
              onPressed: selection != null && canConfirm
                  ? () => Navigator.of(context)
                      .pop(selection.selectedMessages?.call())
                  : null,
              style: FilledButton.styleFrom(
                minimumSize: const Size(56, 36),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
                textStyle: const TextStyle(fontSize: 14),
              ),
              child: const Text('完成'),
            ),
          ),
        ),
      ];
    }
    final showSettings = widget.isShowAppBarActions &&
        (widget.offlineMessages == null || widget.onOpenSettings != null);
    // 多选和编辑期间普通输入区不可操作，导航栏也不能绕过该限制发起通话。
    if (_callInNavigationBar &&
        _multiSelectState?.isActive != true &&
        _editingMessage == null) {
      return [
        Padding(
          padding: const EdgeInsets.only(right: 5),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            _navigationAction(
              context,
              'tim.chat.call',
              '语音或视频通话',
              AppIcons.startVideoConference,
              widget.sendMuted ||
                      (widget.connectionUnavailable &&
                          widget.offlineComposerAccountId == null)
                  ? null
                  : () => unawaited(_messageInputKey.currentState
                      ?.openCallFromNavigationBar()),
            ),
            if (showSettings)
              _navigationAction(context, 'tim.chat.settings', '设置',
                  AppIcons.more, _onChatSettingsTap),
          ]),
        ),
      ];
    }
    // 两侧保留等宽区域，长标题优先省略，隐藏设置入口时也按整个顶栏居中。
    return [
      SizedBox(
        width: leadingWidth,
        child: showSettings
            ? Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Semantics(
                  identifier: 'tim.chat.settings',
                  label: '设置',
                  button: true,
                  child: IconButton.buttonContent(
                    content: IconOnlyContent(
                      Icon(AppIcons.more, color: context.appColors.textPrimary),
                    ),
                    type: ButtonType.noBorder,
                    size: ButtonSize.l,
                    onClick: _onChatSettingsTap,
                  ),
                ),
              )
            : null,
      ),
    ];
  }

  /// 通话与设置共用导航栏整行高度，图标间距固定，过长的联系人姓名或群名在标题区省略。
  Widget _navigationAction(BuildContext context, String id, String label,
          IconData icon, VoidCallback? onTap) =>
      Semantics(
        identifier: id,
        label: label,
        button: true,
        enabled: onTap != null,
        child: InkResponse(
          onTap: onTap,
          child: SizedBox(
            width: 38,
            height: 48,
            child: Icon(icon,
                size: 24,
                color: onTap == null
                    ? context.appColors.textTertiary
                    : context.appColors.textPrimary),
          ),
        ),
      );

  /// 群回复沿用头像长按的展示身份和在群校验，避免把通话上报者当成发起人。
  ({String userID, String displayName})? _replySender(MessageInfo message) {
    if (widget.conversation.type != ConversationType.group ||
        widget.offlineMessages != null ||
        widget.historySelection != null ||
        _editingMessage != null) {
      return null;
    }
    final sender = MessageUtil.avatarSender(message, context);
    final id = sender.userId;
    final config = widget.messageListConfig;
    // 历史消息中的署名不能证明成员仍在本群，资格未确认时仅保留引用。
    if (sender.isSelf ||
        id.trim().isEmpty ||
        !(config.canMentionGroupAvatar?.call(context, id) ??
            config.avatarMentionMemberIds.contains(id))) {
      return null;
    }
    final name = config.groupSenderNameBuilder?.call(context, message) ??
        config.groupSenderName?.call(message) ??
        chatSenderDisplayName(context, message);
    return (userID: id, displayName: name);
  }

  /// 普通聊天保持输入挂载以保留草稿，通知窗口仅复用消息列表与设置导航。
  Widget _buildConversation(
    BuildContext pageContext, {
    Widget? stickyBanner,
    Widget? selectBelow,
  }) =>
      GestureDetector(
        onTap: () {
          FocusScope.of(context).unfocus();
          _messageInputKey.currentState?.collapseAllPanels();
        },
        behavior: HitTestBehavior.translucent,
        child: Column(
          children: [
            NotificationListener<ScrollNotification>(
              key: _selectionViewport,
              onNotification: _trackSelectionScroll,
              child: MessageList(
                // 单聊、群聊共用列表内的横幅布局，以实际显示高度决定历史端滚动范围。
                groupStatusBanner: widget.topStatusBanner,
                groupStickyBanner: stickyBanner,
                groupSelectBelow: selectBelow,
                floatingMessageAction: widget.floatingMessageActionBuilder
                    ?.call(context, (target) {
                  if (mounted) setState(() => _locateMessage = target);
                }),
                backgroundColor: backgroundColorOf(pageContext),
                initialSelection:
                    _selectionAtWindowChange ?? widget.historySelection,
                localMessagesLoader: widget.localMessagesLoader,
                prepareEntryViewport: widget.prepareEntryViewport,
                startAtLatest: true,
                scrollToLatestRevision: _scrollToLatestRevision,
                offlineViewport: widget.offlineViewport,
                offlineMessages: widget.offlineMessages,
                offlineFailures: widget.offlineComposerAccountId != null &&
                        widget.showMessageInput &&
                        widget.historySelection == null
                    ? _offlineFailures
                    : const [],
                connectionUnavailable: widget.connectionUnavailable,
                onOfflineViewportChanged: widget.onOfflineViewportChanged,
                historyConfig: widget.messageHistoryConfig,
                aggregateMessages: widget.aggregateMessages,
                // 多选切换保持同一列表State，避免重新加载时丢失选择与阅读位置。
                key: ValueKey((
                  widget.conversation.conversationID,
                  widget.offlineMessages != null
                )),
                overlayController: _overlay,
                conversationID: widget.conversation.conversationID,
                config: widget.messageListConfig,
                replyConfig: widget.messageReplyConfig,
                locateMessage: _locateMessage ?? widget.message,
                pageInteractions: _pageInteractions,
                onMessagesChanged: (messages) {
                  widget.messageStickyConfig?.onMessagesChanged(messages);
                  widget.onMessageWindowChanged?.call(messages);
                },
                onMessagesDeleted:
                    widget.messageStickyConfig?.onMessagesDeleted,
                onMessageVisible: widget.onMessageVisible,
                onInitialMessagesLoaded: widget.onInitialMessagesLoaded,
                groupMentionConversations: widget.groupMentionConversations,
                onInitialLoadFinished: () {
                  widget.onInitialLoadFinished?.call();
                  widget.messageStickyConfig?.onInitialLoadFinished?.call();
                },
                onUserClick:
                    widget.offlineMessages == null && widget.showMessageInput
                        ? _onUserClick
                        : null,
                // 头像长按只在正常输入窗口插入提及，避免干扰编辑、选消息或通知浏览。
                onUserLongPress: widget.offlineMessages != null ||
                        !widget.showMessageInput ||
                        _editingMessage != null ||
                        widget.historySelection != null
                    ? null
                    : (String userID, String displayName) {
                        _messageInputKey.currentState?.insertMention(
                          userID: userID,
                          displayName: displayName,
                        );
                      },
                // 选历史消息时只操作消息，单聊启用通话时才允许从气泡回拨。
                onCallMessageClick: widget.offlineMessages == null &&
                        widget.historySelection == null &&
                        widget.conversation.type == ConversationType.c2c &&
                        widget.showMessageInput &&
                        (widget.messageInputConfig.isShowAudioCall ||
                            widget.messageInputConfig.isShowVideoCall)
                    ? _onCallMessageClick
                    : null,
                onQuoteMessage: (MessageInfo message) {
                  _messageInputKey.currentState?.setQuotedMessage(message,
                      sender: _replySender(message));
                },
                onMultiSelectStateChanged: (state) {
                  if (state?.isActive == true &&
                      _multiSelectState?.isActive != true) {
                    _messageInputKey.currentState?.collapseAllPanels();
                    FocusScope.of(context).unfocus();
                  }
                  setState(() {
                    _multiSelectState = state;
                  });
                },
                groupAtInfoList: widget.conversation.groupAtInfoList,
                initialUnreadCount: widget.conversation.unreadCount,
                // 入场时保留 SDK 会话的已读位置，页面随后上报的已读不会覆盖本批边界。
                initialGroupReadSequence: widget
                    .conversation
                    // ignore: invalid_use_of_internal_member
                    .rawConversation
                    ?.groupReadSequence,
              ),
            ),
            if (widget.historySelection == null &&
                _multiSelectState?.isActive == true)
              MultiSelectBottomBar(
                selectedCount: _multiSelectState!.selectedCount,
                onCancel: _multiSelectState!.onCancel,
                onForward: () => _multiSelectState!.onForward(context),
                onMergedForward: () =>
                    _multiSelectState!.onMergedForward?.call(context),
                onSeparateForward: () =>
                    _multiSelectState!.onSeparateForward?.call(context),
              ),
            if (widget.offlineMessages != null && widget.offlineFooter != null)
              SizedBox(
                width: double.infinity,
                child: widget.offlineFooter,
              ),
            // 通知窗口不挂载输入组件，避免只隐藏外观却继续初始化发送能力。
            if (widget.historySelection == null && widget.showMessageInput)
              Visibility(
                key: const ValueKey('normal-chat-input'),
                visible: _multiSelectState?.isActive != true &&
                    _editingMessage == null,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: _multiSelectState?.isActive != true,
                child: MessageInput(
                  conversationDisplayName:
                      widget.recipientName ?? widget.displayName,
                  // 普通会话从离线切到在线时保留原输入和本机失败任务。
                  key: widget.offlineMessages == null ||
                          widget.offlineComposerAccountId != null
                      ? _messageInputKey
                      : null,
                  readOnly: widget.offlineMessages != null &&
                      widget.offlineComposerAccountId == null,
                  sdkAvailable: widget.offlineMessages == null,
                  offlineAccountId: widget.offlineComposerAccountId,
                  onOfflineFailure: _addOfflineFailure,
                  onOfflineFailureHandedOff: _removeOfflineFailure,
                  connectionUnavailable: widget.connectionUnavailable,
                  sendMuted: widget.sendMuted,
                  callInNavigationBar: _callInNavigationBar,
                  conversationID: widget.conversation.conversationID,
                  config: widget.messageInputConfig,
                  fileIconBuilder: widget.messageListConfig.fileIconBuilder,
                  replyConfig: widget.messageReplyConfig,
                  onLocalMessageSent:
                      widget.messageRecallConfig?.onLocalMessageSent,
                  onRichContentEditorOpened: _scrollToLatestForInput,
                  onPlatformInput: _notifyPageInteraction,
                ),
              ),
          ],
        ),
      );

  /// 将分隔线的屏幕纵坐标交给原消息列表，选择状态仍由列表唯一持有。
  void _selectMessagesBelowLine() {
    final line = _selectBelowLineKey.currentContext?.findRenderObject();
    if (line is! RenderBox || !line.hasSize) return;
    final boundary = line.localToGlobal(Offset(0, line.size.height / 2)).dy;
    _multiSelectState?.onSelectBelow?.call(boundary);
  }

  /// 快选入口浮在导航下方，外层不绘制背景，消息可从按钮后方滚过。
  Widget _buildSelectBelow() => SizedBox(
      height: 60,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(children: [
          Expanded(
              child: Divider(
                  key: _selectBelowLineKey,
                  height: 1,
                  color: context.appColors.outline)),
          Semantics(
              identifier: 'tim.forward.select_below',
              button: true,
              child: InkWell(
                onTap: _selectMessagesBelowLine,
                child: Container(
                    height: 28,
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    decoration: BoxDecoration(
                        color: context.appColors.surface,
                        border: Border.all(
                            color: context.appColors.outline, width: .5),
                        borderRadius: BorderRadius.circular(16)),
                    child: Center(
                        child: Text('选择以下消息',
                            style: TextStyle(
                                fontSize: 14,
                                height: 1.5,
                                color: context.appColors.textPrimary)))),
              )),
          Expanded(child: Divider(height: 1, color: context.appColors.outline)),
        ]),
      ));

  @override
  Widget build(BuildContext context) => MessageLocationInteraction(
        onInteraction: _notifyPageInteraction,
        child: Listener(
          onPointerDown: _trackSelectionTap,
          onPointerMove: _moveSelectionTap,
          onPointerUp: _finishSelectionTap,
          onPointerCancel: (event) {
            if (_selectionTap?.id == event.pointer) _selectionTap = null;
          },
          child: super.build(context),
        ),
      );

  /// Flutter 页面手势和系统键盘输入通过同一个信号交给消息窗口。
  void _notifyPageInteraction() => _pageInteractions.value++;

  @override
  Widget buildBody(BuildContext context, WidgetRef ref, Locale locale) {
    final selectBelow =
        _multiSelectState?.isActive == true ? _buildSelectBelow() : null;
    final banner = widget.messageStickyConfig?.bannerBuilder(
      context,
      (target) {
        if (!mounted || widget.messageListConfig.previewOnly) return;
        setState(() => _locateMessage = target);
      },
    );
    // 封禁后仍展示已置顶的消息，整条横幅禁止定位和移除。
    final stickyBanner = banner == null
        ? null
        : ExcludeFocus(
            excluding: widget.messageListConfig.previewOnly,
            child: AbsorbPointer(
              absorbing: widget.messageListConfig.previewOnly,
              child: banner,
            ),
          );
    final page = Stack(
      children: [
        _buildConversation(
          context,
          stickyBanner: stickyBanner,
          selectBelow: selectBelow,
        ),
        // 聆听浮层保持原有全屏收起手势；编辑区随后绘制，优先接收编辑交互。
        const Positioned.fill(child: ListenPlaybackBar()),
        // 编辑区独立浮在键盘上方，列表原始布局尺寸不因打开编辑而变化。
        if (_editingDraft case final draft?)
          Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.viewInsetsOf(context).bottom,
              child: MessageEditComposer(
                key: ValueKey((_editingMessage!.msgID, _editRevision)),
                text: draft.text,
                richData: draft.richData,
                conversationID: widget.conversation.conversationID,
                config: widget.messageInputConfig,
                fileIconBuilder: widget.messageListConfig.fileIconBuilder,
                cloudCustomData: draft.cloudCustomData,
                onCancel: _cancelEditing,
                onSave: _saveEdit,
                onBounds: (bounds) {
                  final bubble = _editingBubble;
                  if (mounted && bubble != null) {
                    _overlay.avoid(bubble, bounds.top);
                  }
                },
              )),
      ],
    );
    final guardedPage = PopScope(
      canPop: widget.historySelection != null ||
          (_editingMessage == null && _multiSelectState?.isActive != true),
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          // 系统侧滑也走这里，退出时只释放当前聊天输入区的焦点。
          _messageInputKey.currentState?.collapseAllPanels();
        } else if (_editingMessage != null) {
          _cancelEditing();
        } else if (_multiSelectState?.isActive == true) {
          _multiSelectState?.onCancel();
        }
      },
      child: page,
    );
    final config = widget.messageEditConfig;
    // 复制也接入同页操作面板，让离线气泡沿用列表滚动和选区收起规则。
    final editPage = config == null &&
            widget.messageStickyConfig == null &&
            !widget.enableSuccessfulDelete &&
            !widget.messageListConfig.isSupportCopy &&
            widget.messageListConfig.forwardHandler == null
        ? guardedPage
        : MessageActionsScope(
            enableSuccessfulDelete: widget.enableSuccessfulDelete,
            actionGuard: widget.messageInputConfig.actionGuard,
            config: config,
            selectionScrolling: _selectionScrolling,
            selectionViewport: _selectionViewport,
            showActions: _showActions,
            showSelectionActions: (message, anchor, row, items, reaction,
                    clearSelection, keepSelection) =>
                _showActions(message, anchor, row, items, reaction,
                    clearTextSelection: clearSelection,
                    keepTextSelection: keepSelection),
            onMessagesChanged: _onEditWindowChanged,
            onMessagesDeleted: widget.messageStickyConfig?.onMessagesDeleted,
            child: guardedPage);
    final recallConfig = widget.messageRecallConfig;
    return recallConfig == null
        ? editPage
        : MessageRecallScope(
            config: recallConfig,
            onRecall: _recallMessage,
            onReedit: _reeditMessage,
            child: editPage,
          );
  }
}
