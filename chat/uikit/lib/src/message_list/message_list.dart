import 'package:app_ui/app_ui.dart';
import 'dart:async';

import '../message_input/offline_failed_message.dart';
import '../message_input/pending_rich_content_message.dart';
import '../navigation/chat_entry_trace.dart';
import 'utils/calling_message_data_provider.dart';
import 'utils/chat_message_visibility.dart';
import 'utils/conversation_notice.dart';
import 'utils/window_shake_groups.dart';
import 'widgets/window_shake_counter.dart';
import 'utils/group_call_attributes_observer.dart';
import 'utils/group_call_record_message.dart';
import 'utils/group_message_window_repeat_filter.dart';
import 'utils/sticky_message_event.dart';
import 'utils/local_message_window.dart';
import 'utils/upload_message_order.dart';
import 'package:tencent_cloud_chat_sdk/tencent_im_sdk_plugin.dart';
import 'package:tencent_cloud_chat_sdk/enum/V2TimAdvancedMsgListener.dart';
import 'package:tencent_cloud_chat_sdk/manager/v2_tim_message_manager.dart';
import 'utils/message_selection_policy.dart';
import 'utils/message_location_highlight.dart';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/cupertino.dart';

import 'package:flutter/material.dart' hide AlertDialog;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, listEquals, mergeSort, setEquals;
import 'widgets/message_actions_scope.dart';
import 'widgets/join_in_group_call_widget.dart';
import 'widgets/message_overlay_avoider.dart';
import 'message_history_config.dart';
import 'message_reply_config.dart';
import 'widgets/message_reply_count.dart';
import 'widgets/message_location_widgets.dart';
import 'widgets/message_types/text_message_widget.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/at_mention_utils.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/asr_display_manager.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/call_ui_extension.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_viewport_anchor.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/message_utils.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/translation_display_manager.dart';
import 'package:tencent_chat_uikit/src/message_list/utils/translation_text_parser.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/asr_popup_menu.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_item.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/message_tongue_widget.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/forward/forward_service.dart';
import 'package:tencent_chat_uikit/src/third_party/scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:tencent_chat_uikit/src/third_party/visibility_detector/visibility_detector.dart';

export 'message_history_config.dart';
export 'message_list_config.dart';
export 'widgets/message_bubble.dart';
export 'widgets/message_item.dart';
export 'widgets/message_types/custom_message_widget.dart';
export 'widgets/message_types/system_message_widget.dart';
export 'widgets/multi_select_bottom_bar.dart';
export 'widgets/message_checkbox.dart';
export 'widgets/message_reaction_bar.dart';
export 'widgets/reaction_emoji_picker.dart';
export 'widgets/reaction_detail_sheet.dart';
export 'utils/recent_emoji_manager.dart';
export 'widgets/message_tongue_widget.dart';

typedef OnUserClick = void Function(String userID);

/// 通知宿主当前聊天首屏已经完成布局，可以开始路由位移。
final class ChatInitialViewportReadyNotification extends Notification {
  const ChatInitialViewportReadyNotification();
}

/// Callback when user long presses on avatar (for @ mention feature)
/// [userID] is the user ID of the message sender
/// [displayName] is the display name of the message sender
///
/// 当用户长按头像时的回调（用于@提及功能）[userID] 是消息发送者的用户ID [displayName] 是消息发送者的显示名称
typedef OnUserLongPress = void Function(String userID, String displayName);

/// Callback when call message is clicked in C2C conversation
/// [userID] is the user ID of the other party
/// [isVideoCall] is true for video call, false for voice call
///
/// 当在C2C会话中点击通话消息时的回调 [userID] 是对方的用户ID [isVideoCall] 视频通话为true，语音通话为false
typedef OnCallMessageClick = void Function(String userID, bool isVideoCall);

/// Multi-select mode state callback
///
/// 多选模式状态回调
typedef OnMultiSelectModeChanged = void Function(
    bool isMultiSelectMode, int selectedCount);

/// 向聊天页发布当前多选集合的操作入口，所有动作仍使用列表内唯一选择状态。
class MultiSelectState {
  /// 是否显示多选工具栏，退出时宿主收到null状态。
  final bool isActive;

  /// 当前有效选择数量，最多100项。
  final int selectedCount;

  /// 退出多选并清空选择。
  final VoidCallback onCancel;

  /// 使用当前选中内容发起删除确认。
  final VoidCallback onDelete;

  /// 兼容未拆分类型的旧转发入口。
  final Future<void> Function(BuildContext context) onForward;

  /// 合并转发入口，选择方式已明确，不再弹出类型选择器。
  final Future<void> Function(BuildContext context)? onMergedForward;

  /// 逐条转发入口，与合并共用100条消息上限。
  final Future<void> Function(BuildContext context)? onSeparateForward;

  /// 以传入的屏幕纵坐标为分隔线，补选起点位于线下的消息及其后续记录。
  final ValueChanged<double>? onSelectBelow;

  /// 返回按聊天顺序排列的当前有效选择，供确认时读取。
  final List<MessageInfo> Function()? selectedMessages;

  const MultiSelectState({
    required this.isActive,
    required this.selectedCount,
    required this.onCancel,
    required this.onDelete,
    required this.onForward,
    this.onMergedForward,
    this.onSeparateForward,
    this.onSelectBelow,
    this.selectedMessages,
  });
}

/// Multi-select mode action callbacks
///
/// 多选模式操作回调
class MultiSelectCallbacks {
  final VoidCallback onCancel;
  final VoidCallback onDelete;
  final VoidCallback onForward;

  const MultiSelectCallbacks({
    required this.onCancel,
    required this.onDelete,
    required this.onForward,
  });
}

class MessageCustomAction {
  final String title;
  final String assetName;
  final String? package;
  final IconData? systemIconFallback;
  final void Function(MessageInfo) action;

  const MessageCustomAction({
    required this.title,
    this.assetName = '',
    this.package,
    this.systemIconFallback,
    required this.action,
  });
}

/// 展示 SDK 与宿主归档的会话消息，并协调分页、列表内跳转和多选。
class MessageList extends StatefulWidget {
  /// 预览打开时捕获原列表，关闭后可复用消息定位和高亮。
  static ValueChanged<MessageInfo>? mediaLocatorOf(BuildContext context) {
    final list = context.findAncestorStateOfType<_MessageListState>();
    if (list == null) return null;
    return (target) {
      if (list.mounted) unawaited(list._updateStickyWindow(target));
    };
  }

  /// 普通聊天页传入自己的底色，例如深色主题的一级背景；嵌入列表默认沿用 UIKit 承载面。
  final Color? backgroundColor;

  /// 单聊和群聊共用的网络提示，始终排在通话和置顶之前。
  final Widget? groupStatusBanner;

  /// 宿主提供的会话置顶摘要，查询期间、入场动画中或取消置顶后可能为零高度。
  final Widget? groupStickyBanner;

  /// 多选的快选线，始终排在可见横幅之后。
  final Widget? groupSelectBelow;

  /// 最新窗口先显示本机记录；显式定位和进程内浏览快照仍优先。
  final Future<List<MessageInfo>> Function()? localMessagesLoader;

  /// 宿主等待本机首屏布局后滑入；有本机内容时等转场结束再请求云端。
  final bool prepareEntryViewport;

  /// 普通进入时显示最新消息，显式定位和当前页面的离线重连可指定位置。
  final bool startAtLatest;

  /// 宿主在普通输入唤起键盘或展开富文本编辑器时递增，列表布局后回到最新消息。
  final int scrollToLatestRevision;

  /// 宿主离线窗口的浏览位置，优先于本列表离开时保存的位置。
  final MessageViewportSnapshot? offlineViewport;

  /// 非空时直接渲染宿主缓存，列表无需创建 SDK 会话。
  final List<MessageInfo>? offlineMessages;

  /// 当前输入栏的本机失败行，重连不将它们写入聊天历史或提交 SDK。
  final List<OfflineFailedMessage> offlineFailures;

  /// 已挂载的列表在断网时继续显示当前消息，恢复后按可见位置补拉。
  final bool connectionUnavailable;

  /// 离线滚动后上报阅读位置，供重连请求前后两页。
  final ValueChanged<MessageViewportSnapshot?>? onOfflineViewportChanged;

  /// 当前会话的归档历史入口；未配置时只展示 SDK 的消息窗口。
  final ChatMessageHistoryConfig? historyConfig;

  /// 是否按同人、同日、相邻60秒内聚合头像，默认关闭。
  final bool aggregateMessages;
  final String conversationID;
  final MessageListConfigProtocol config;

  /// 非空时由宿主解析 Web 回复并打开详情，未配置的会话保持原引用行为。
  final ChatMessageReplyConfig? replyConfig;

  final MessageInfo? locateMessage;

  /// 宿主提供整页用户输入信号时包含消息列表；缺省只监听列表内操作。
  final Listenable? pageInteractions;

  /// 首屏消息视口就绪后挂载的宿主提醒，与原有导航按钮共享列表右下角。
  final Widget? floatingMessageAction;

  final OnUserClick? onUserClick;

  /// 首次 SDK 窗口非空且加载成功后通知业务；同步提及期间延后清整组未读。
  final VoidCallback? onInitialMessagesLoaded;

  /// 首屏请求完成且加载状态已发布后通知辅助能力，空结果或失败也触发，不能用于清未读。
  final VoidCallback? onInitialLoadFinished;

  /// Callback when user long presses on avatar (for @ mention feature in group chat)
  ///
  /// 当用户长按头像时的回调（用于群聊中的@提及功能）
  final OnUserLongPress? onUserLongPress;

  /// Callback when call message is clicked in C2C conversation
  ///
  /// 当在C2C会话中点击通话消息时的回调
  final OnCallMessageClick? onCallMessageClick;

  /// Callback when user taps "Quote" in the long-press menu
  ///
  /// 当用户在长按菜单中点击“引用”时的回调
  final void Function(MessageInfo message)? onQuoteMessage;
  final List<MessageCustomAction> customActions;

  /// 当前窗口更新后由宿主核查置顶原文；分页不代表删除。
  final ValueChanged<List<MessageInfo>>? onMessagesChanged;

  /// SDK批量删除成功后向宿主发布明确的删除事实。
  final ValueChanged<List<String>>? onMessagesDeleted;

  /// 首屏就绪后向宿主上报可见面积超过一半的他人气泡，重复入屏由宿主按消息去重。
  final ValueChanged<MessageInfo>? onMessageVisible;

  /// Multi-select mode change callback
  ///
  /// 多选模式变化回调
  final OnMultiSelectModeChanged? onMultiSelectModeChanged;

  /// Multi-select state change callback (includes action methods)
  ///
  /// 多选状态变化回调（包括操作方法）
  final void Function(MultiSelectState? state)? onMultiSelectStateChanged;

  /// 进入聊天时从会话获取的群提及，用于初始化跳转提示。
  final List<GroupAtInfo>? groupAtInfoList;

  /// 当前登录账号的会话快照；空值沿用独立列表的本地提及处理。
  final ValueListenable<List<ConversationInfo>>? groupMentionConversations;

  /// 会话进场时冻结的未读总数，不受本页随后上报已读影响。
  final int initialUnreadCount;

  /// 打开群聊时 SDK 会话的已读序号，缺失或为零时按可见普通未读条数定位。
  final int? initialGroupReadSequence;

  /// 浮层仅改变列表绘制位置，逻辑分页和离开会话时的锚点保持原值。
  final MessageOverlayController? overlayController;

  /// 传入草稿时直接进入多选，空列表表示首次选择。
  final List<MessageInfo>? initialSelection;

  const MessageList({
    this.backgroundColor,
    this.groupStatusBanner,
    this.groupStickyBanner,
    this.groupSelectBelow,
    this.initialSelection,
    this.localMessagesLoader,
    this.prepareEntryViewport = false,
    this.startAtLatest = false,
    this.scrollToLatestRevision = 0,
    this.offlineViewport,
    this.offlineMessages,
    this.offlineFailures = const [],
    this.connectionUnavailable = false,
    this.onOfflineViewportChanged,
    this.historyConfig,
    this.aggregateMessages = false,
    this.overlayController,
    super.key,
    required this.conversationID,
    this.config = const ChatMessageListConfig(),
    this.locateMessage,
    this.pageInteractions,
    this.floatingMessageAction,
    this.onUserClick,
    this.onInitialMessagesLoaded,
    this.onInitialLoadFinished,
    this.onUserLongPress,
    this.onCallMessageClick,
    this.onQuoteMessage,
    this.replyConfig,
    this.customActions = const [],
    this.onMessagesChanged,
    this.onMessagesDeleted,
    this.onMessageVisible,
    this.onMultiSelectModeChanged,
    this.onMultiSelectStateChanged,
    this.groupAtInfoList,
    this.groupMentionConversations,
    this.initialUnreadCount = 0,
    this.initialGroupReadSequence,
  });

  /// 清除进程内的会话浏览快照和未读进度；用户登出时调用。
  static void clearViewportSnapshots() {
    _MessageListState._viewportSnapshots.clear();
    _MessageListState._entryUnreadProgressCache.clear();
  }

  /// 清除指定会话的浏览快照和未读进度；删除会话或清空历史时调用。
  static void removeViewportSnapshot(String conversationID) {
    final userID = LoginStore.shared.loginState.loginUserInfo?.userID ?? '';
    final key = _MessageListState._viewportKey(userID, conversationID);
    _MessageListState._viewportSnapshots.remove(key);
    _MessageListState._entryUnreadProgressCache.remove(key);
  }

  @override
  State<MessageList> createState() => _MessageListState();
}

/// 消息列表的导航状态。显式定位与自动追随互斥，避免同帧的消息更新覆盖跳转。
/// SDK 窗口定位完成后清空目标，重复的列表通知不能再次滚动到同一目标。
sealed class _NavigationState {
  const _NavigationState();
}

class _NavIdle extends _NavigationState {
  const _NavIdle();
}

/// 已载入目标从点击到布局完成期间持有导航权，无需清空本地窗口或查询 SDK。
/// 每次点击使用独立实例，旧回调不能接管新目标。
class _NavToLoadedMessage extends _NavigationState {}

/// 持有普通未读跳转，直到目标消息和分割线完成布局。
class _NavToUnread extends _NavigationState {
  _NavToUnread();
}

class _NavToAtMention extends _NavigationState {
  final int? targetSeq;
  const _NavToAtMention(this.targetSeq);
}

/// 在原生列表加载后消费一次定位请求，并保持定位后的滚动状态。
class _NavToQuotedMessage extends _NavigationState {
  final String? targetMsgID;

  /// Tongue type to commit when the inbound branch lands on the target.
  ///
  /// Forward navigation (tap on quote preview → go to the quoted target)
  /// passes [TongueType.backToQuote] so the user can round-trip back to
  /// the source. The reverse navigation (tap on backToQuote tongue → go
  /// back to the source) passes [TongueType.none] so the scroll listener
  /// can re-derive the "natural" tongue (backToLatest / atMention) after
  /// the round-trip completes — we do not want a second backToQuote
  /// tongue chaining off the back-navigation.
  ///
  /// 当入站分支到达目标时，要提交的小舌头类型。
  ///
  /// 前向导航（点击引用预览 → 跳转到被引用的目标）会传递 [TongueType.backToQuote]，这样用户可以往返回到源消息。反向导航（点击 backToQuote 小舌头 →
  /// 回到源消息）会传递 [TongueType.none]，这样滚动监听器在往返完成后可以重新推导出“自然”的小舌头（backToLatest /
  /// atMention）——我们不希望在反向导航上再生成第二个 backToQuote 链接。
  final TongueType tongueAfter;

  /// 搜索和前往引用目标时高亮落点；返回已浏览的引用来源时使用普通背景。
  /// 提示入口由 [tongueAfter] 独立决定。
  final bool highlightTarget;

  /// 归档搜索的原始定位键，消息 ID 不同时用它核对唯一候选。
  final MessageInfo? searchTarget;

  const _NavToQuotedMessage(
    this.targetMsgID,
    this.tongueAfter,
    this.highlightTarget, [
    this.searchTarget,
  ]);
}

class _NavReloadingLatest extends _NavigationState {
  const _NavReloadingLatest();
}

/// 用入场时的最新消息和未读总数识别同一批未读，记录已经显示过的有效气泡。
typedef _EntryUnreadProgress = ({
  String newestMessageId,
  int initialCount,
  Set<String> seenMessageIds,
});

/// 协调聊天消息窗口、首屏和分页，并按视口更新未读和提及提示。
class _MessageListState extends State<MessageList>
    with TickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  /// 每个锚点两侧各缓存 20 条，与 SDK 双向分页的单侧页大小保持一致。
  static const int _snapshotMessagesPerSide = 20;

  /// 以“登录用户 + 会话”隔离快照，避免切换账号后复用其他用户的消息窗口。
  static final Map<String, MessageViewportSnapshot> _viewportSnapshots = {};

  /// 同一账号重进仍可抵扣已看过的消息，退出登录或清空会话时释放。
  static final Map<String, _EntryUnreadProgress> _entryUnreadProgressCache = {};

  /// 普通群聊对照前一次 SDK 展示状态，局部事件和新配置使其失效。
  final _repeatFilter = GroupMessageWindowRepeatFilter();

  static String _viewportKey(String userID, String conversationID) =>
      '$userID\u0000$conversationID';

  /// 同步宿主配置、会话监听和消息定位，保留离线窗口的独立刷新流程。
  @override
  void didUpdateWidget(covariant MessageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 更换会话或本机状态来源时，不让上一窗口的预览参与新消息排序。
    if (oldWidget.config.callMessageDeviceState !=
            widget.config.callMessageDeviceState ||
        oldWidget.conversationID != widget.conversationID ||
        (oldWidget.offlineMessages == null) !=
            (widget.offlineMessages == null)) {
      oldWidget.config.callMessageDeviceState?.removeListener(_rememberCall);
      _callOrder = CallBubbleOrder();
      _listenForCall();
    }
    _groupCallAttributes?.bindDevice(widget.config.callMessageDeviceState);
    _repeatFilter.reset();
    // 宿主可按精确序号同步已读，打开的群聊同时跟随 SDK 会话快照。
    final mentionReads = widget.config.groupMentionReadSequences;
    if (!setEquals(oldWidget.config.groupMentionReadSequences, mentionReads) &&
        _remainingAtInfoList
            .any((item) => mentionReads.contains(item.msgSeq))) {
      _remainingAtInfoList
          .removeWhere((item) => mentionReads.contains(item.msgSeq));
      _activateAtMentionTongueIfNeeded();
    }
    if (!identical(oldWidget.config.retainedGroupMentions,
            widget.config.retainedGroupMentions) &&
        _mergeEntryMentions()) {
      _activateAtMentionTongueIfNeeded();
    }
    if (oldWidget.groupMentionConversations !=
        widget.groupMentionConversations) {
      _listenForGroupMentionReads(oldWidget.groupMentionConversations);
    }
    if (oldWidget.pageInteractions != widget.pageInteractions) {
      oldWidget.pageInteractions
          ?.removeListener(_locationHighlight.onUserInteraction);
      widget.pageInteractions
          ?.addListener(_locationHighlight.onUserInteraction);
    }
    if (widget.offlineMessages case final cached?) {
      // 冷启动缓存就绪后宿主才可识别普通聊天，沿用前台首帧检查。
      if (oldWidget.config.onClearOrdinaryUnread == null) {
        _scheduleOrdinaryEntryRead();
      }
      // 本地缓存更新时沿用当前列表，隐藏记录仍由宿主删除状态过滤。
      _messages = _visibleMessages(cached);
      if (widget.prepareEntryViewport && !oldWidget.prepareEntryViewport) {
        _notifyInitialViewportAfterLayout();
      }
      if (widget.initialSelection != null && _retainSelection(_messages)) {
        _notifySelectionAfterLayout();
      }
      if (widget.scrollToLatestRevision != oldWidget.scrollToLatestRevision) {
        _scrollToBottom(fromInput: true);
      }
      // 离线只定位已经缓存的目标，沿用同一套高亮和视口规则。
      final target = widget.locateMessage;
      if (target != null && !identical(target, oldWidget.locateMessage)) {
        final index = _findLocatedMessageIndex(target);
        if (index >= 0) _scrollToMessageAndHighlight(_messages[index].msgID);
      }
      return;
    }
    if (oldWidget.connectionUnavailable && !widget.connectionUnavailable) {
      _reconnectRefreshPending = true;
      _scheduleOrdinaryEntryRead();
      unawaited(_groupCallAttributes?.refresh());
    }
    if (!identical(oldWidget.offlineFailures, widget.offlineFailures)) {
      _messages = _visibleMessages(_messages);
    }
    if (!setEquals(oldWidget.config.fileTransfers.keys.toSet(),
        widget.config.fileTransfers.keys.toSet())) {
      // 页面可能在占位通知之后打开，直接以会话任务补回遗漏的行。
      _messages = _visibleMessages(_messages.where((message) =>
          !oldWidget.config.fileTransfers.containsKey(message.msgID) ||
          widget.config.fileTransfers.containsKey(message.msgID)));
    }
    if (widget.scrollToLatestRevision != oldWidget.scrollToLatestRevision) {
      _scrollToBottom(fromInput: true);
    }
    if (!setEquals(
        widget.config.hiddenMessageIDs, oldWidget.config.hiddenMessageIDs)) {
      // 本地删除事实优先于SDK内存窗口，清理快照后返回页面也不会恢复旧行。
      _localWindow.delete(widget.config.hiddenMessageIDs);
      _messages = _visibleMessages(_messages);
      _refreshEntryUnread();
      _retainSelection(_messages);
      if (widget.initialSelection == null) {
        _viewportSnapshots.remove(_viewportAnchorKey);
      }
      _notifySelectionAfterLayout();
    }
    if (!identical(widget.locateMessage, oldWidget.locateMessage)) {
      unawaited(_updateStickyWindow(widget.locateMessage));
    }
  }

  /// 先应用删除和撤回，再按上传占位顺序展示并合并重复通知。
  List<MessageInfo> _visibleMessages(Iterable<MessageInfo> messages) {
    final visible = <MessageInfo>[];
    final seen = <String>{};
    for (final message in messages) {
      // 临时行只从本机任务补回，丢弃 SDK 或旧窗口中已交接、已过期的副本。
      if (!canRestoreChatMessage(message) ||
          !ChatMessageVisibility.acceptsSource(message,
              hiddenMessageIds: widget.config.hiddenMessageIDs,
              hideDeleted: widget.offlineMessages != null)) {
        continue;
      }
      // 未确认投递的抖动不占行，也不能抢占成功回流的消息 ID。
      if (ChatMessageVisibility.isUndeliveredShake(message)) {
        continue;
      }
      // 群服务代发回查和实时 SDK 推送可能以任意顺序提交同一个真实消息 ID。
      // 抖动重放可能落在普通消息之后，交由通知层按正序保留原位的第一份。
      if (message.msgID.isEmpty ||
          seen.add(message.msgID) ||
          ConversationNotice.fromMessage(message)?.isWindowShake == true) {
        visible.add(message);
      }
    }
    // 任务从新到旧返回。同秒按提交顺序插入，已展示过的行由上传排序恢复相邻位置。
    for (final pending in _pendingRichMessages.reversed) {
      if (widget.config.hiddenMessageIDs.contains(pending.msgID) ||
          !seen.add(pending.msgID)) {
        continue;
      }
      final index = visible.indexWhere(
          (message) => (message.timestamp ?? 0) <= (pending.timestamp ?? 0));
      visible.insert(index < 0 ? visible.length : index, pending);
    }
    if (widget.offlineMessages == null && _navigationState is _NavIdle) {
      for (final transfer in widget.config.fileTransfers.values) {
        final placeholder = transfer.placeholder;
        if (placeholder == null || !seen.add(placeholder.msgID)) continue;
        final index = visible.indexWhere((message) =>
            (message.timestamp ?? 0) < (placeholder.timestamp ?? 0));
        visible.insert(index < 0 ? visible.length : index, placeholder);
      }
    }
    if (_navigationState is _NavIdle) {
      for (final failure in widget.offlineFailures) {
        if (!seen.add(failure.msgID)) continue;
        final index = visible.indexWhere(
            (message) => (message.timestamp ?? 0) <= (failure.timestamp ?? 0));
        visible.insert(index < 0 ? visible.length : index, failure);
      }
    }
    _localWindow.reconcileRevocations(visible);
    // 保存上传占位已归位、通话发起行尚未隐藏的顺序，供当前窗口恢复同场气泡。
    late final List<MessageInfo> source;
    final viewer = _viewerId;
    final rows = ChatMessageVisibility.visibleMessages(visible,
        orderUploads: (items) => source = _uploadMessageOrder.apply(items),
        viewerId: viewer);
    if (widget.offlineMessages != null ||
        widget.config.callMessageDeviceState == null) {
      return rows;
    }
    return _callOrder.apply(
        source, rows, viewer, _uploadMessageOrder.displayTimestamp);
  }

  /// 只给本账号当前聊天补回未交接的任务，独立选择页和历史定位不混入最新气泡。
  bool get _showsRichTasks =>
      widget.offlineMessages == null &&
      widget.initialSelection == null &&
      (!_isInitialLoad || widget.locateMessage == null) &&
      (_navigationState is _NavIdle ||
          _navigationState is _NavToLoadedMessage ||
          _navigationState is _NavReloadingLatest);

  /// 未交接的任务按提交时间从新到旧返回，账号切换后旧会话不再接收更新。
  List<MessageInfo> get _pendingRichMessages => _showsRichTasks
      ? RichContentOutbox.messages(
          accountId: _viewerId, conversationID: widget.conversationID)
      : const [];

  /// SDK 刷新会清空临时行，失败更新也可能不再触发 SDK 列表通知。
  /// 交接与本轮 SDK 事件共用同一个窗口更新入口，只有首次插入才跟随滚动。
  void _onRichContentChanged() {
    scheduleMicrotask(() {
      if (!mounted || !_showsRichTasks) return;
      if (_pendingRichMessages.isEmpty &&
          !_messages.any((message) =>
              message.messagePayload is PendingRichContentMessage)) {
        return;
      }
      _onMessageListStateChanged();
    });
  }

  /// 振铃和接通可能在两次 IM 回包之间完成，按会话监听本机预览。
  void _listenForCall() {
    if (widget.offlineMessages != null ||
        !widget.conversationID.startsWith('c2c_')) {
      return;
    }
    widget.config.callMessageDeviceState?.addListener(_rememberCall);
    _rememberCall();
  }

  /// 结束回调会清空预览，保留此前已确认的场次时间以便迟到的正式消息接管。
  void _rememberCall() {
    final call = widget.config.callMessageDeviceState?.value
        .directPreviewFor(widget.conversationID.substring(4))
        ?.call;
    if (call != null) _callOrder.remember(call);
  }

  /// 时间条、连续头像及下一次振铃都按同一展示顺序计算。
  int? _displayTimestamp(MessageInfo message) =>
      _callOrder.displayTime(message) ??
      _uploadMessageOrder.displayTimestamp(message);

  /// 缓存首帧可能早于 IM 资料，气泡归属与未读判断优先使用同一宿主账号。
  String get _viewerId =>
      context.getInheritedWidgetOfExactType<AppUserAvatarScope>()?.accountId ??
      LoginStore.shared.loginState.loginUserInfo?.userID ??
      '';

  /// SDK异常不能成为未处理Future；定位或刷新失败保留列表并给出可重试反馈。
  Future<void> _updateStickyWindow(MessageInfo? target) async {
    try {
      if (target == null) {
        if (!await _loadLatestMessages() && mounted) {
          Toast.error(context, '消息刷新失败，请稍后重试');
        }
      } else {
        final index = _findLocatedMessageIndex(target);
        if (index >= 0) {
          _scrollToMessageAndHighlight(_messages[index].msgID);
          return;
        }
        // 本机预览只能定位到已缓存窗口中的图片，不建立实时历史请求。
        if (widget.offlineMessages != null) return;
        await _loadAndNavigateToMessage(
          cursorMessage: target,
          targetMsgID: target.msgID,
          tongueAfter: TongueType.backToLatest,
          highlightTarget: true,
          debugLabel: 'sticky',
          searchTarget: target,
        );
      }
    } on Object {
      if (mounted) {
        setState(() {
          isLoading = false;
          _navigationState = const _NavIdle();
        });
        Toast.error(context, target == null ? '消息加载失败，请稍后重试' : '跳转失败，请稍后重试');
      }
    }
  }

  late MessageListStore _messageListStore;

  /// 当前会话在进程内快照表中的稳定键。
  late final String _viewportAnchorKey;

  /// 进入页面前命中的快照；仅用于首屏同步渲染和随后的一次 SDK 刷新。
  MessageViewportSnapshot? _restoreViewportSnapshot;

  /// SDK 刷新快照期间需要保持不动的锚点，刷新完成后立即清空。
  MessageViewportAnchor? _refreshViewportAnchor;

  /// 有首屏、分页或定位请求在途时，延后重连刷新，避免两个请求替换同一窗口。
  bool _reconnectRefreshPending = false;

  /// 重连补拉期间保留原列表，等回包后用同一锚点应用结果。
  bool _refreshingAfterReconnect = false;

  /// 每次进入只记下第一个实际进入消息视口的布局结果。
  bool _tracedFirstMessage = false;

  bool get _isGroupConversation =>
      widget.conversationID.startsWith(groupConversationIDPrefix);

  /// 群聊保留现有首屏策略，单聊由宿主的首屏转场显式开启。
  bool get _usesEntryViewport =>
      _isGroupConversation || widget.prepareEntryViewport;

  /// 聊天采样复用当前列表生命周期，正常运行不执行采样分支。
  bool get _traceEntry => ChatEntryTrace.enabled && _usesEntryViewport;

  /// 普通在线聊天先显示可见消息，首屏就绪后再预建 Flutter 默认屏外范围。
  bool get _useCompactEntryCache =>
      widget.startAtLatest &&
      widget.localMessagesLoader != null &&
      widget.offlineMessages == null &&
      widget.locateMessage == null &&
      widget.initialSelection == null &&
      _usesEntryViewport;

  /// iOS 进场后首屏仍只布局可见区，初始消息加载结束后恢复滚动缓冲。
  double? get _entryCacheExtent {
    if (!_useCompactEntryCache) return null;
    final initialIosLayout =
        _isInitialLoad && Theme.of(context).platform == TargetPlatform.iOS;
    return _entryAnimation != null || initialIosLayout
        ? 0
        : RenderAbstractViewport.defaultCacheExtent;
  }

  /// 只在首轮进场监听当前路由，用于限制屏外布局并安排首屏后的 SDK 刷新。
  Animation<double>? _entryAnimation;

  /// 已显示本机消息时等入场结束；路由退回或列表销毁时取消此次刷新。
  Completer<bool>? _entryFinished;

  /// 一帧内的窗口通知共用一次回调，结束时读取最终消息窗口。
  bool _windowNotificationScheduled = false;

  /// 滚动过程中最近一次有效锚点，退出页面采样失败时作为兜底。
  MessageViewportAnchor? _currentViewportAnchor;

  /// 累加阅读历史时插入最新端的消息数，让同一帧内的多次更新一起补偿。
  int _leadingItemsInserted = 0;

  /// 新窗口尚未发布可见位置时，退出快照仍使用上一次有效采样。
  bool _awaitingInsertionLayout = false;

  /// 列表首次创建时使用的消息索引和视口对齐比例。
  int _initialScrollIndex = 0;
  double _initialScrollAlignment = 0;

  /// 为 false 时暂不创建列表，避免初始索引尚未确定就先渲染 index 0。
  bool _isInitialViewportReady = false;

  /// 群聊在线时查询通话快照并监听属性变更，离开页面即释放。
  GroupCallAttributesObserver? _groupCallAttributes;

  late AppLocalizedText _atomicLocale;
  final ItemScrollController _itemScrollController = ItemScrollController();
  final ItemPositionsListener _itemPositionsListener =
      ItemPositionsListener.create();
  List<MessageInfo> _messages = [];

  /// 仅缓存当前窗口的行索引，分隔线或消息列表变化时失效。
  ({
    List<MessageInfo> source,
    int divider,
    WindowShakeGroups groups
  })? _shakeCache;

  /// 实时新增的末条仅在首次布局允许播放次数动画，滚回旧行不重播。
  String? _liveShakeId;

  /// 聊天布局和搜索共用分组，不改变宿主保存的消息窗口及分页索引。
  WindowShakeGroups? _shakeGroups(int divider) {
    if (!widget.conversationID.startsWith('c2c_')) return null;
    final cached = _shakeCache;
    if (cached != null &&
        identical(cached.source, _messages) &&
        cached.divider == divider) {
      return cached.groups;
    }

    // SDK 和本机窗口未衔接时保留分界。已按最早时间续查的归档可以连续计数。
    final groups = WindowShakeGroups.build(_messages,
        unreadDivider: divider,
        hasHistoryGap: _archiveLoaded ? null : _localWindow.hasHistoryGap);
    _shakeCache = (source: _messages, divider: divider, groups: groups);
    return groups;
  }

  /// 补齐 SDK 尚未接管的本机和归档记录，不取代原 SDK 消息源。
  final LocalMessageWindow _localWindow = LocalMessageWindow();

  /// SDK 窗口成功加载后，才允许根据它的历史结束标记请求归档。
  bool _hasLoadedSdkWindow = false;

  /// SDK 更换定位窗口时递增，丢弃上一窗口在途的归档请求。
  int _historyWindowRevision = 0;

  /// 同一窗口只允许一个归档请求在途，失败时保留已有消息及游标。
  AsyncValue<void> _archiveStatus = const AsyncData(null);

  /// 当前窗口已有归档响应，用于区分首次查询和后续分页。
  bool _archiveLoaded = false;

  /// 服务端返回的下一页位置；成功加载后为空表示历史已取齐。
  String? _archiveCursor;

  /// 当前窗口的上传占位顺序独立于 SDK 的发送完成顺序。
  final UploadMessageOrder _uploadMessageOrder = UploadMessageOrder();

  /// 随当前会话释放，避免跨账号或会话复用通话位置。
  CallBubbleOrder _callOrder = CallBubbleOrder();

  /// 与首次读取使用同一 SDK 管理器，销毁时从原实例注销。
  V2TIMMessageManager? _localMessageManager;

  /// 本机候选尚未交接时监听撤回与正文修改，随当前列表销毁注销。
  V2TimAdvancedMsgListener? _localMessageListener;
  StreamSubscription<MessageEvent>? _messageEventSubscription;
  bool isLoading = false;
  bool _isLoadingNewer = false;

  /// Single source of truth for "what kind of navigation is in flight".
  /// See [_NavigationState] for why this replaces the previous bag of
  /// `_isNavigatingTo* / _isReloadingLatest` booleans.
  ///
  /// 关于“正在进行哪种类型的导航”的单一真实来源。请参见 [_NavigationState]，了解为什么这取代了之前的一堆 `_isNavigatingTo* / _isReloadingLatest`
  /// 布尔值。
  _NavigationState _navigationState = const _NavIdle();

  bool _isInitialLoad = true;
  bool _isInitialRenderComplete = false;
  bool _initialLoadStarted = false;

  /// 定位状态由窗口持有，气泡被滚出视口也不影响已开始的计时。
  late final _locationHighlight = MessageLocationHighlight(() {
    if (mounted) setState(() {});
  });

  /// The source message of an in-progress quote round-trip — i.e. the
  /// message whose quote preview the user just tapped. Stored as the
  /// full [MessageInfo] (not just `msgID`) because when the
  /// quote-target navigation triggered a Store reload and the source
  /// was wholesale-replaced out of the loaded list, we need its
  /// `sequence` / `timestamp` to reload the page around it on the
  /// reverse leg (`_onBackToQuoteTongueTap`). Cleared after the
  /// round-trip completes.
  ///
  /// 正在进行的引用往返的源消息——也就是用户刚点击其引用预览的那条消息。以完整的 [MessageInfo] 存储（而不仅仅是 `msgID`），因为当引用目标导航触发 Store
  /// 重新加载且源消息从加载列表中被整体替换时，我们需要其 `sequence` / `timestamp` 来在回程（`_onBackToQuoteTongueTap`）时重新加载页面。往返完成后清空。
  MessageInfo? _quoteReturnSource;

  /// 当前群的有效通话属性，是否占用顶部空间还需结合本人的邀请与登录状态。
  ({String groupId, GroupCallBannerData data})? _callStatus;

  /// 按实际布局区分可见横幅和零高度占位，排除快选线与未读按钮。
  final _statusKey = GlobalKey();

  /// 仅在本机有权看到群通话时挂载。
  final _callKey = GlobalKey();

  /// 置顶在路由动画完成前可能只有零高度占位。
  final _stickyKey = GlobalKey();

  /// 三条横幅可分别显隐，帧末一次采集当前窗口的逻辑像素高度。
  var _banners = (status: 0.0, call: 0.0, sticky: 0.0);

  /// 多条横幅同帧变化时只读取一次最终布局。
  bool _bannerMeasurementPending = false;

  static const int _messageAggregationTime = 300;

  final Set<String> _pendingReceiptMessageIDs = {};
  final Set<String> _sentReceiptMessageIDs = {};
  Timer? _receiptTimer;
  static const Duration _receiptDebounceInterval = Duration(milliseconds: 800);
  // Threshold: auto-load older messages when within this many items of the oldest message
  //
  // 阈值：当接近最旧消息的这么多项目时自动加载旧消息
  static const int _loadOlderMessagesThreshold = 5;

  /// 显式点击多选操作后进入的列表模式；进入模式不等于勾选消息。
  bool _isMultiSelectMode = false;

  /// 本次由用户逐条勾选的消息标识，每次进入或退出多选都清空。
  final Set<String> _selectedMessageIDs = {};

  /// 草稿中已确认的消息可能在当前窗口之外，翻到原文前保留上次选择。
  final _selectionDraft = <String, MessageInfo>{};

  // Tongue (小舌头) state
  TongueType _tongueType = TongueType.none;
  int _newMessageCount = 0;
  final List<MessageInfo> _pendingNewMessages = [];
  String? _atMentionText;
  int? _atMessageSeq;
  static const int _tongueScrollThreshold = 15;

  // Unread messages tongue (右上角未读消息小舌头) state
  TongueType _unreadTongueType = TongueType.none;

  /// 进场快照的未读总数，用于界定本轮应计数的普通消息。
  int _initialUnreadCount = 0;

  /// 入场普通未读批次的可见进度，缺少稳定消息 ID 时暂不结算。
  _EntryUnreadProgress? _entryUnreadProgress;

  /// 当前已载入的入场普通来信，按新到旧排列。系统提示和合并掉的行不占位置。
  Set<String> _entryUnreadIds = {};

  /// 未取齐入场区间时保留会话快照上限，确认边界后按实际气泡数收窄。
  int _entryUnreadTotal = 0;

  /// 右上仍待查看的条数，点击定位时将落点之后的待看消息移交右下。
  int _unreadTongueCount = 0;

  /// 首次进场冻结的群已读序号；之后的已读回调只结算计数。
  int? _entryGroupReadSequence;

  /// 恢复历史窗口时沿用退出前已定位的首条未读序号。
  int? _restoredUnreadSequence;

  /// 双向加载确认的首条可见未读 ID，后续换窗不能把分割线挪到其他消息上。
  String? _loadedUnreadMessageId;

  /// 右上提醒出现后保留本次会话的未读分界，计数归零时分割线仍可见。
  bool _showEntryUnreadDivider = false;

  /// 用于定位分割线本身，避免首条新消息过长时分割线被裁在视口外。
  final _unreadDividerKey = GlobalKey();

  int? _viewedUnreadMinSequence;
  int? _viewedUnreadMaxSequence;

  /// 等首屏布局后再显示，避免未读全部可见时提示先闪现。
  bool _pendingUnreadCheck = false;

  /// 尚未在当前窗口浏览的提及，按群消息序号提供定位。
  List<GroupAtInfo> _remainingAtInfoList = [];

  /// 当前窗口确认过的最大群已读序号，迟到的回调或消息不能恢复旧提及。
  int _groupMentionReadSequence = 0;

  /// 有屏外提及时暂缓整组清未读，优先保留首次加载的宿主回调。
  VoidCallback? _deferredUnreadClear;

  /// 仅在当前打开期间记录提交结果，首次失败可在同页重连后补交。
  bool _ordinaryEntryRead = false;

  /// 首次上报未返回时不重复提交，后续实时消息沿用宿主的普通未读入口。
  bool _ordinaryEntryReadPending = false;

  /// 后台收到同步已读时，等回前台再补交暂缓的清未读操作。
  AppLifecycleListener? _mentionLifecycle;

  // ASR display manager for voice-to-text feature
  //
  // ASR显示管理器，用于语音转文字功能
  late AsrDisplayManager _asrDisplayManager;

  // Translation display manager for text translation feature
  //
  // 翻译显示管理器，用于文本翻译功能
  late TranslationDisplayManager _translationDisplayManager;

  // Listener references for proper removal
  //
  // 监听器引用以便正确移除
  late final VoidCallback _messageListStateChangedListener;
  late final VoidCallback _scrollListenerCallback;

  // AutomaticKeepAliveClientMixin requires this method to be implemented
  // Returning true indicates that the state is maintained even if the Widget is not in the view.
  //
  // AutomaticKeepAliveClientMixin 需要实现此方法，返回 true 表示即使 Widget 不在视图中状态也会被保持
  @override
  bool get wantKeepAlive => true;

  /// Whether in multi-select mode
  ///
  /// 是否处于多选模式
  bool get isMultiSelectMode => _isMultiSelectMode;

  /// 当前窗口正文覆盖草稿缓存，跨窗口的同秒消息继续使用会话序号排序。
  List<MessageInfo> _selectedInChatOrder() {
    if (_selectionDraft.isEmpty) {
      return _messages.reversed
          .where((message) => _selectedMessageIDs.contains(message.msgID))
          .toList();
    }
    final available = {
      ..._selectionDraft,
      for (final message in _messages.reversed) message.msgID: message,
    };
    final selected = available.values
        .where((message) => _selectedMessageIDs.contains(message.msgID))
        .toList();
    mergeSort(selected, compare: (a, b) {
      final time = (a.timestamp ?? 0).compareTo(b.timestamp ?? 0);
      return time != 0 ? time : (a.sequence ?? 0).compareTo(b.sequence ?? 0);
    });
    return selected;
  }

  /// 草稿回显等构建期间的状态变化在布局后发布，避免同步刷新父导航栏。
  void _notifySelectionAfterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _notifyMultiSelectModeChanged();
    });
  }

  /// 当前原文以及明确的撤回和删除事件优先于草稿缓存。
  bool _retainSelection(List<MessageInfo> visibleWindow) {
    final hidden = widget.config.hiddenMessageIDs;
    _selectionDraft.removeWhere((id, _) => hidden.contains(id));
    for (final message in visibleWindow) {
      if (_selectionDraft.containsKey(message.msgID)) {
        if (canSelectChatMessage(message)) {
          _selectionDraft[message.msgID] = message;
        } else {
          _selectionDraft.remove(message.msgID);
        }
      }
    }
    final retained = retainSelectableChatMessages(
        _selectedMessageIDs, [...visibleWindow, ..._selectionDraft.values]);
    if (retained.length == _selectedMessageIDs.length) return false;
    _selectedMessageIDs
      ..clear()
      ..addAll(retained);
    return true;
  }

  /// Number of selected messages
  ///
  /// 选中消息数量
  int get selectedCount => _selectedMessageIDs.length;

  @override
  void initState() {
    super.initState();
    _listenForCall();
    widget.pageInteractions?.addListener(_locationHighlight.onUserInteraction);
    _asrDisplayManager = AsrDisplayManager();
    _translationDisplayManager = TranslationDisplayManager();
    _scrollListenerCallback = _scrollListener;
    if (widget.initialSelection case final draft?) {
      _isMultiSelectMode = true;
      final restored = selectChatMessagesBelow(
          const {},
          draft.where((message) =>
              !widget.config.hiddenMessageIDs.contains(message.msgID)));
      _selectedMessageIDs.addAll(restored.ids);
      _selectionDraft.addEntries(draft
          .where((message) => restored.ids.contains(message.msgID))
          .map((message) => MapEntry(message.msgID, message)));
      _notifySelectionAfterLayout();
    }
    if (widget.offlineMessages case final cached?) {
      // 复用在线列表的渲染和滚动，冷启动时无需触碰尚未登录的 SDK。
      widget.onOfflineViewportChanged?.call(null);
      _messages = _visibleMessages(cached);
      final target = widget.locateMessage;
      // 离线打开抖动搜索结果时，首帧也定位到缓存中的可见组首。
      if (target != null &&
          ConversationNotice.fromMessage(target)?.isWindowShake == true &&
          _setInitialViewport(target, alignment: 0)) {
        _scrollToMessageAndHighlight(_messages[_initialScrollIndex].msgID);
      }
      if (_isMultiSelectMode) _retainSelection(_messages);
      _isInitialViewportReady = true;
      _notifyInitialViewportAfterLayout();
      _itemPositionsListener.itemPositions.addListener(_scrollListenerCallback);
      return;
    }

    final currentUserID =
        LoginStore.shared.loginState.loginUserInfo?.userID ?? '';
    _viewportAnchorKey = _viewportKey(currentUserID, widget.conversationID);

    // 普通聊天从最新消息进入；同一页面的离线重连仍可接续当前浏览位置。
    if (widget.locateMessage == null) {
      final snapshot = widget.offlineViewport ??
          (widget.startAtLatest
              ? null
              : _viewportSnapshots[_viewportAnchorKey]);
      if (snapshot != null) {
        // initState 内同步注入消息窗口，让缓存会话在页面转场的第一帧就有内容。
        _restoreViewportSnapshot = snapshot;
        _messages = _visibleMessages(snapshot.messages);
        _isInitialViewportReady = _setInitialViewport(
          snapshot.anchor.message,
          alignment: snapshot.anchor.alignment,
        );
      }
    }

    // Initialize listener references
    //
    // 初始化监听器引用
    _messageListStateChangedListener =
        () => _onMessageListStateChanged(fromSdk: true);

    _messageListStore =
        MessageListStore.create(conversationID: widget.conversationID);
    RichContentOutbox.changes.addListener(_onRichContentChanged);
    // 重新进入时即使首轮 SDK 查询失败，也能继续看到上传或重试入口。
    if (_messages.isEmpty && _pendingRichMessages.isNotEmpty) {
      _messages = _visibleMessages(const []);
    }
    _messageListStore.state.messageList
        .addListener(_messageListStateChangedListener);
    _messageEventSubscription =
        _messageListStore.messageEventStream.listen(_onMessageEvent);
    if (widget.localMessagesLoader != null || widget.historyConfig != null) {
      _localMessageManager =
          TencentImSDKPlugin.v2TIMManager.getMessageManager();
      _localMessageListener = V2TimAdvancedMsgListener(
        onRecvMessageRevoked: (id) {
          _selectionDraft.remove(id);
          _removeRevokedMention(id);
          _localWindow.revoke(id);
          if (mounted) _onMessageListStateChanged();
        },
        onRecvMessageRevokedWithInfo: (id, user, reason) {
          _selectionDraft.remove(id);
          _removeRevokedMention(id);
          // 本机首屏和归档消息可能还未被 SDK 接管，群聊需同时保留实际撤回人。
          final userId = user.userID;
          _localWindow.revoke(
            id,
            revoker: _isGroupConversation && userId != null && userId.isNotEmpty
                ? UserProfile(userID: userId, nickname: user.nickName)
                : null,
            reason: reason,
          );
          if (mounted) _onMessageListStateChanged();
        },
        onRecvMessageModified: (raw) {
          if (_messages.any((m) => m.msgID == raw.msgID)) {
            _localWindow.update(ChatUtil.convertToUIMessage(raw));
            if (mounted) _onMessageListStateChanged();
          }
        },
      );
      _localMessageManager!
          .addAdvancedMsgListener(listener: _localMessageListener!);
    }
    _itemPositionsListener.itemPositions.addListener(_scrollListenerCallback);
    _notifyEditWindow();

    if (widget.conversationID.startsWith(groupConversationIDPrefix)) {
      // 进群即查询已有场次，横幅不依赖本端收到通话邀请或加载群列表。
      final groupId =
          widget.conversationID.substring(groupConversationIDPrefix.length);
      if (groupId.isNotEmpty) {
        final observer = GroupCallAttributesObserver(
            groupId, (data) => _updateCallStatusWidget(groupId, data));
        _groupCallAttributes = observer;
        observer.bindDevice(widget.config.callMessageDeviceState);
      }
    }

    _initAtMentionTongue();
    _initUnreadTongue();
    _listenForGroupMentionReads(null);
  }

  /// 时间分组直接显示次要文字，避免把分隔时间渲染为灰底标签。
  Widget _buildTimeDivider(String timeString, SemanticColorScheme colorsTheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Center(
        child: Text(
          timeString,
          style: FontScheme.caption2Regular.copyWith(
            color: colorsTheme.textColorSecondary,
            height: 1.5,
          ),
        ),
      ),
    );
  }

  /// 在旧消息和首条新消息之间居中展示入场未读边界。
  Widget _buildUnreadDivider(BuildContext context) {
    final color = context.appColors.primary;
    final lineColor = color.withValues(alpha: 0.55);
    final transparentColor = color.withValues(alpha: 0);

    Widget line(List<Color> colors) => Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: LinearGradient(colors: colors)),
            child: const SizedBox(height: 1),
          ),
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final gap = (constraints.maxWidth / 4).clamp(0.0, 10.0);
              return Row(
                key:
                    _navigationState is _NavToUnread ? _unreadDividerKey : null,
                spacing: gap,
                children: [
                  line([transparentColor, lineColor]),
                  // 文字先按实际宽度布局，剩余空间由两侧线段等分。
                  ConstrainedBox(
                    constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth - gap * 4),
                    child: Text(
                      _atomicLocale.newMessageDivider,
                      textAlign: TextAlign.center,
                      style: FontScheme.caption3Regular.copyWith(color: color),
                    ),
                  ),
                  line([lineColor, transparentColor]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget.config.callMessageDeviceState?.removeListener(_rememberCall);
    widget.groupMentionConversations?.removeListener(_syncGroupMentionRead);
    _mentionLifecycle?.dispose();
    _entryAnimation?.removeStatusListener(_onEntryStatus);
    _entryFinished?.complete(false);
    widget.pageInteractions
        ?.removeListener(_locationHighlight.onUserInteraction);
    _locationHighlight.clear();
    _itemPositionsListener.itemPositions
        .removeListener(_scrollListenerCallback);
    _asrDisplayManager.dispose();
    _translationDisplayManager.dispose();
    RichContentOutbox.changes.removeListener(_onRichContentChanged);
    unawaited(_groupCallAttributes?.dispose());
    if (widget.offlineMessages != null) {
      super.dispose();
      return;
    }
    // 仅使用历史快照恢复的普通列表记录退出位置，草稿选择不参与保存。
    if (!widget.startAtLatest && widget.initialSelection == null) {
      // 插入尚未布局时，不能拿上一帧的可见索引去读取新的消息窗口。
      final viewportAnchor = (_awaitingInsertionLayout
              ? null
              : selectMessageViewportAnchor(
                  messages: _messages,
                  positions: _itemPositionsListener.itemPositions.value,
                )) ??
          _currentViewportAnchor;
      // 归档记录无法作为 SDK 的恢复锚点，混合窗口不进入退出快照。
      if (_archiveLoaded) {
        _viewportSnapshots.remove(_viewportAnchorKey);
      } else if (viewportAnchor != null && _messages.isNotEmpty) {
        final unreadIndex = _findUnreadDividerIndex();
        final snapshot = createMessageViewportSnapshot(
          messages: _messages,
          anchor: viewportAnchor,
          messagesPerSide: _snapshotMessagesPerSide,
          unreadAboveCount: _unreadTongueCount,
          unreadBelowCount: _newMessageCount,
          oldestUnreadSequence: unreadIndex >= 0
              ? _messages[unreadIndex].sequence
              : _restoredUnreadSequence,
          viewedUnreadMinSequence: _viewedUnreadMinSequence,
          viewedUnreadMaxSequence: _viewedUnreadMaxSequence,
        );
        if (snapshot != null) {
          _viewportSnapshots[_viewportAnchorKey] = snapshot;
        }
      }
    }
    _messageListStore.state.messageList
        .removeListener(_messageListStateChangedListener);
    _messageEventSubscription?.cancel();
    final localListener = _localMessageListener;
    if (localListener != null) {
      _localMessageManager?.removeAdvancedMsgListener(listener: localListener);
    }
    _receiptTimer?.cancel();
    super.dispose();
  }

  /// 上一帧过半可见的群消息，仅用于避免连续滚动时每帧重复通知宿主。
  Set<String> _visibleGroupMessageIds = const {};

  /// 在列表布局完成时补报两次定时采样之间滑过的来信，在线与离线窗口共用。
  void _reportVisibleGroupMessages(Iterable<ItemPosition> positions) {
    final onVisible = widget.onMessageVisible;
    if (onVisible == null ||
        !_isGroupConversation ||
        !_isInitialViewportReady ||
        widget.initialSelection != null ||
        _navigationState is! _NavIdle ||
        ModalRoute.isCurrentOf(context) == false ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      _visibleGroupMessageIds = const {};
      return;
    }

    // 位置以视口高度为单位。只裁切可见部分，超长消息仍按完整行高判断。
    final visible = <String>{};
    for (final position in positions) {
      if (position.index < 0 || position.index >= _messages.length) continue;
      final start = position.itemLeadingEdge;
      final end = position.itemTrailingEdge;
      final height = end - start;
      final clipped = end.clamp(0.0, 1.0) - start.clamp(0.0, 1.0);
      if (height <= 0 || clipped <= height / 2) continue;
      final message = _messages[position.index];
      // 只对刚过半的消息解析系统通知，避免每帧重复解析相同的自定义消息。
      if (message.status == MessageStatus.sendSuccess &&
          visible.add(message.msgID) &&
          !_visibleGroupMessageIds.contains(message.msgID) &&
          _isIncomingBubble(message)) {
        onVisible(message);
      }
    }
    _visibleGroupMessageIds = visible;
  }

  void _scrollListener() {
    _awaitingInsertionLayout = false;
    final positions = _itemPositionsListener.itemPositions.value;
    _reportVisibleGroupMessages(positions);
    if (widget.offlineMessages != null) {
      final anchor = selectMessageViewportAnchor(
        messages: _messages,
        positions: positions,
      );
      // 数据源切换可能暂时没有布局，保留最后一次可见位置供重连使用。
      if (anchor != null) {
        widget.onOfflineViewportChanged?.call(createMessageViewportSnapshot(
          messages: _messages,
          anchor: anchor,
          messagesPerSide: _snapshotMessagesPerSide,
        ));
      }
      return;
    }
    if (positions.isEmpty) return;

    int minIndex = positions.first.index;
    for (final pos in positions) {
      final idx = pos.index;
      if (idx < minIndex) minIndex = idx;
    }

    // Don't kick off auto-loads while any user-initiated navigation is in
    // flight. Each of those nav states drives its own scroll/jumpTo and
    // would race with the scroll-listener-driven _loadNewer/_loadPrevious.
    //
    // 当有用户发起的导航正在进行时，不要启动自动加载。这些导航状态中的每一个都会驱动自己的滚动/jumpTo，并且会与由滚动监听器触发的 _loadNewer/_loadPrevious 发生竞争。
    final isNavIdle = _navigationState is _NavIdle;
    if (_isInitialViewportReady && isNavIdle) {
      final viewportAnchor = selectMessageViewportAnchor(
        messages: _messages,
        positions: positions,
      );
      if (viewportAnchor != null) {
        if (_traceEntry && !_tracedFirstMessage) {
          _tracedFirstMessage = true;
          ChatEntryTrace.mark(_isGroupConversation
              ? 'group.first_message_layout'
              : 'direct.first_message_layout');
        }
        _consumeVisibleUnread(positions);
        _consumeVisibleMentions(positions);
        _currentViewportAnchor = viewportAnchor;
      }
    }

    // 历史分页可以在接近当前窗口底部时提前触发，实时新消息跟随则要求实际贴底。
    if (widget.connectionUnavailable || _refreshingAfterReconnect) return;
    // SDK 两个方向共用分页选项，串行请求以免在途查询被改写。
    if (!isLoading &&
        !_isLoadingNewer &&
        isNavIdle &&
        _messageListStore.state.hasNewerMessages.value) {
      // 定位后的首轮布局不提前切换窗口，用户开始操作后恢复正常分页。
      if (!_locationHighlight.awaitingInteraction && minIndex <= 1) {
        _loadNewerMessages();
      }
    }

    _maybeLoadOlderMessages(positions);

    // Tongue visibility logic
    //
    // 小舌头可见性逻辑
    if (!widget.config.isSupportTongue || !_isInitialRenderComplete) return;
    _updateTongueState(minIndex, _isUserAtBottom());
  }

  void _updateTongueState(int minIndex, bool isAtBottom) {
    // Any user-initiated navigation owns the tongue state for the duration
    // of its 2-frame settle window — the corresponding branch in
    // `_onMessageListStateChanged` set tongue/highlight/scroll atomically
    // and any scroll-driven re-derivation here would race with that.
    // Reload-latest needs the tongue's loading spinner kept on too, until
    // the Completer-driven cleanup hides it.
    //
    // 任何用户发起的导航在其 2 帧的稳定窗口期间控制小舌头状态 —— `_onMessageListStateChanged`
    // 中对应的分支会原子地设置小舌头/高亮/滚动，任何由滚动触发的重新推导都会和它竞争。刷新最新需要小舌头的加载旋转保持显示，直到由 Completer 控制的清理隐藏它。
    if (_navigationState is! _NavIdle) return;

    if (isAtBottom) {
      final hasNewerMessages = _messageListStore.state.hasNewerMessages.value;
      final isAtLatest = isAtConversationLatest(
        isAtLoadedWindowBottom: isAtBottom,
        hasNewerMessages: hasNewerMessages,
      );
      // 贴底时继续显示待处理的提及，滚动回调无需为它重复构建列表。
      if (_remainingAtInfoList.isEmpty &&
          (_tongueType != TongueType.none || _newMessageCount > 0)) {
        setState(() {
          // 历史分页窗口的底部可能还有更新消息，保留未读数量供用户跳转。
          if (!isAtLatest) {
            _tongueType = _newMessageCount > 0
                ? TongueType.newMessages
                : TongueType.backToLatest;
          } else {
            _newMessageCount = 0;
            _pendingNewMessages.clear();
            _tongueType = TongueType.none;
          }
        });
      }
      return;
    }

    final isScrolledPastThreshold = minIndex > _tongueScrollThreshold;

    if (isScrolledPastThreshold) {
      // Don't override backToQuote tongue — it stays until user taps it or scrolls to bottom
      //
      // 不要覆盖 backToQuote 小舌头 —— 它会保持显示，直到用户点击它或滚动到底部。
      if (_tongueType != TongueType.backToQuote) {
        final newType = _computeTongueType();
        if (newType != _tongueType) {
          setState(() {
            _tongueType = newType;
          });
        }
      }
    } else {
      // 未超过滚动阈值时仍保留有效的返回入口和待处理提及。
      if (_tongueType != TongueType.none &&
          _tongueType != TongueType.newMessages &&
          _tongueType != TongueType.backToLatest &&
          _tongueType != TongueType.backToQuote &&
          _remainingAtInfoList.isEmpty) {
        setState(() {
          _tongueType = TongueType.none;
        });
      }
    }
  }

  /// 右下优先展示待处理的提及，右上普通未读使用独立状态。
  TongueType _computeTongueType() {
    if (_remainingAtInfoList.isNotEmpty) return TongueType.atMention;
    if (_newMessageCount > 0) return TongueType.newMessages;
    return TongueType.backToLatest;
  }

  /// 根据显式定位、进程内快照或最新消息的优先级完成首次加载。
  /// 在线聊天优先给本机首屏留出时间，达到上限就让 SDK 最新页并行加载。
  static const _localEntryWait = Duration(milliseconds: 300);

  /// 路由已退出时即使退场动画保留了 Widget，也不能继续加载或清未读。
  bool get _canApplyInitialLoad =>
      mounted && ModalRoute.isActiveOf(context) != false;

  /// 优先提交本机窗口。等待期间已定位或已有可见窗口时，放弃迟到的补位。
  Future<bool> _loadInitialLocalMessages(
    Future<List<MessageInfo>> Function() loader,
  ) async {
    try {
      final local = await loader();
      if (!_canApplyInitialLoad ||
          widget.locateMessage != null ||
          _navigationState is! _NavIdle ||
          (_isInitialViewportReady && _messages.isNotEmpty)) {
        return false;
      }
      ChatEntryTrace.mark('list.local_merge.start');
      _localWindow.seed(local,
          isDirectEntry: widget.conversationID.startsWith('c2c_'));
      setState(() {
        _messages = _visibleMessages(_localWindow
            .merge(_messageListStore.state.messageList.value.reversed));
        _isInitialViewportReady = true;
      });
      ChatEntryTrace.mark('list.local_merge.end');
      // 云端刷新可能失败，已显示的本机首屏也要交给宿主保存。
      _notifyEditWindow();
      final hasLocalViewport = local.isNotEmpty && _messages.isNotEmpty;
      // 本机先提交一帧，清未读仍等 SDK 返回非空窗口。
      await WidgetsBinding.instance.endOfFrame;
      if (mounted &&
          ModalRoute.isActiveOf(context) != false &&
          _messages.isNotEmpty &&
          _useCompactEntryCache) {
        const ChatInitialViewportReadyNotification().dispatch(context);
      }
      return hasLocalViewport;
    } on Object catch (error) {
      debugPrint('messageList, local bootstrap failed: $error');
      return false;
    }
  }

  /// 根据指定消息、恢复锚点或最新页加载首屏，成功显示 SDK 窗口后再结算未读。
  Future<void> _loadInitialMessages() async {
    if (isLoading) return;

    if (ChatEntryTrace.enabled) {
      ChatEntryTrace.mark('list.initial');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ChatEntryTrace.mark('list.first_frame');
      });
    }
    setState(() {
      isLoading = true;
    });

    var loadSucceeded = false;
    try {
      final requestedMessage = widget.locateMessage;
      final restoredSnapshot = _restoreViewportSnapshot;
      if (requestedMessage != null) {
        // 搜索、@ 和引用跳转必须围绕业务指定的消息加载，不能被浏览快照覆盖。
        debugPrint('messageList, _loadInitialMessages->_loadMessagesAround');
        loadSucceeded = await _loadMessagesAround(requestedMessage);
        _setInitialViewport(requestedMessage, alignment: 0);
      } else if (restoredSnapshot != null) {
        // 页面已同步显示快照，这里只负责用 SDK 数据静默更新其消息窗口。
        debugPrint('messageList, _loadInitialMessages->restoreViewport');
        final restoredAnchor = restoredSnapshot.anchor;
        var refreshSucceeded = true;
        _refreshViewportAnchor = restoredAnchor;
        try {
          refreshSucceeded = await _loadMessagesAround(restoredAnchor.message);
        } catch (error) {
          // 已有内存快照时刷新失败不阻塞页面，继续展示离开前的消息窗口。
          refreshSucceeded = false;
          debugPrint('messageList, restore viewport refresh failed: $error');
        } finally {
          _refreshViewportAnchor = null;
        }
        loadSucceeded = refreshSucceeded;
        if (refreshSucceeded &&
            !_setInitialViewport(
              restoredAnchor.message,
              alignment: restoredAnchor.alignment,
            )) {
          // SDK 已无法返回原锚点时丢弃失效快照，并降级展示最新消息。
          if (!widget.startAtLatest && widget.initialSelection == null) {
            _viewportSnapshots.remove(_viewportAnchorKey);
          }
          loadSucceeded = await _loadLatestMessages();
        }
      } else {
        // 本机优先。在线时让迟到的本机结果和 SDK 回包竞争填补空白窗口，离线时继续等本机。
        final loader = widget.localMessagesLoader;
        var deferEntryRefresh = false;
        if (loader != null) {
          final localLoad = _loadInitialLocalMessages(loader);
          final hasLocalViewport = widget.connectionUnavailable
              ? await localLoad
              : await localLoad.timeout(_localEntryWait, onTimeout: () {
                  if (_canApplyInitialLoad) {
                    ChatEntryTrace.mark('list.local_wait.expired');
                  }
                  return false;
                });
          // 已有本机正文时让出转场。空窗口或本机超时时立即发起 SDK 刷新。
          deferEntryRefresh = hasLocalViewport &&
              _useCompactEntryCache &&
              !widget.connectionUnavailable;
        }
        if (!_canApplyInitialLoad) return;
        if (deferEntryRefresh && !await _waitForEntry()) return;
        if (!_canApplyInitialLoad) return;
        // 等待期间若用户已指定定位，后续窗口由定位请求负责，不能再切回最新。
        if (!deferEntryRefresh || widget.locateMessage == null) {
          debugPrint('messageList, _loadInitialMessages->_loadLatestMessages');
          ChatEntryTrace.mark('list.refresh.start');
          loadSucceeded = await _loadLatestMessages();
          ChatEntryTrace.mark('list.refresh.end');
        }
      }
    } on Object catch (error) {
      // 原生加载异常与失败返回都不清未读，页面继续保留已有消息窗口。
      loadSucceeded = false;
      debugPrint('messageList, initial load failed: $error');
    }

    if (!_canApplyInitialLoad) return;
    // 临时任务不是 SDK 回包，不能仅凭同一条占位解锁本机历史的已读回执。
    final sdkMessages =
        _visibleMessages(_messageListStore.state.messageList.value.reversed)
            .where(canRestoreChatMessage);
    final displayed = _messages.where(canRestoreChatMessage);
    // 本机候选不能凭空解锁回执；SDK 空窗口沿用原有“无消息可读”的边界。
    final bool initialRenderComplete;
    if (widget.localMessagesLoader == null) {
      initialRenderComplete = displayed.length == sdkMessages.length;
    } else if (sdkMessages.isEmpty) {
      initialRenderComplete = displayed.isEmpty;
    } else {
      final displayedIds = displayed.map((message) => message.msgID).toSet();
      initialRenderComplete =
          sdkMessages.every((message) => displayedIds.contains(message.msgID));
    }
    setState(() {
      isLoading = false;
      _isInitialLoad = false;
      _isInitialRenderComplete = initialRenderComplete;
      _isInitialViewportReady = true;
    });
    _notifyInitialViewportAfterLayout();

    // 首屏窗口就绪后再交给UIKit定位高亮，避免提前通知时列表尚未挂载。
    final target = widget.locateMessage;
    if (loadSucceeded && target != null) {
      final index = _findLocatedMessageIndex(target);
      if (index != -1) _scrollToMessageAndHighlight(_messages[index].msgID);
    }
    if (loadSucceeded &&
        target == null &&
        _remainingAtInfoList.isNotEmpty &&
        widget.config.isSupportTongue) {
      // 等列表完成布局再处理提及，普通聊天将跳转交给提醒入口。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_itemScrollController.isAttached ||
            _remainingAtInfoList.isEmpty) {
          return;
        }
        if (widget.startAtLatest) {
          // 普通未读独立结算，提及只在其对应气泡可见后逐条移除。
          _activateAtMentionTongueIfNeeded();
        } else {
          unawaited(_onAtMentionTongueTap());
        }
      });
    }
    if (loadSucceeded) _scheduleOlderMessageCheck();

    // 先提交首屏显示，再启动置顶等辅助查询；清未读仍只接受后面的非空成功信号。
    widget.onInitialLoadFinished?.call();

    // 只有真实非空消息窗口加载成功才能清未读。有屏外提及时保留云端已读上报空间。
    if (loadSucceeded &&
        _messageListStore.state.messageList.value.isNotEmpty &&
        widget.config.onClearOrdinaryUnread == null) {
      final onLoaded = widget.onInitialMessagesLoaded;
      if (widget.groupMentionConversations != null &&
          _remainingAtInfoList.isNotEmpty) {
        _deferredUnreadClear = onLoaded ?? _deferredUnreadClear;
      } else {
        onLoaded?.call();
      }
    }

    if (_pendingUnreadCheck && initialRenderComplete) {
      _scheduleUnreadTongueVisibilityCheck();
    }
  }

  /// 无本机正文时由 SDK 或离线窗口提交的首屏解除宿主的进场等待。
  void _notifyInitialViewportAfterLayout() {
    if (!widget.startAtLatest ||
        widget.locateMessage != null ||
        widget.initialSelection != null ||
        !_usesEntryViewport) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        const ChatInitialViewportReadyNotification().dispatch(context);
      }
    });
  }

  /// 将稳定消息标识转换为本次消息窗口内的初始列表索引。
  bool _setInitialViewport(MessageInfo message, {required double alignment}) {
    final index = _findLocatedMessageIndex(message);
    if (index == -1) return false;
    _initialScrollIndex = index;
    _initialScrollAlignment = alignment;
    return true;
  }

  /// 优先使用原消息ID；HTTP定位键不同时只接受时间、正数序列号和发送者的唯一匹配。
  int _findLocatedMessageIndex(MessageInfo target) {
    if (target.msgID.isEmpty) return -1;
    final exact = _messages.indexWhere((item) => item.msgID == target.msgID);
    if (exact != -1) {
      return _shakeGroups(_findUnreadDividerIndex())?.anchor(exact) ?? exact;
    }
    if ((target.sequence ?? 0) <= 0 ||
        target.timestamp == null ||
        target.from.userID.isEmpty) {
      return -1;
    }

    // 不能仅凭秒级时间或正文猜测；重复候选同样拒绝，避免高亮到另一条消息。
    var found = -1;
    for (var index = 0; index < _messages.length; index++) {
      final item = _messages[index];
      if (item.sequence == target.sequence &&
          item.timestamp == target.timestamp &&
          item.from.userID == target.from.userID &&
          item.conversationType == target.conversationType) {
        if (found != -1) return -1;
        found = index;
      }
    }
    return _shakeGroups(_findUnreadDividerIndex())?.anchor(found) ?? found;
  }

  /// SDK 窗口接管本地同 ID 消息，并复用已有导航和锚点补偿处理新增项。
  void _onMessageListStateChanged({bool fromSdk = false}) {
    _notifyEditWindow();
    final state = _messageListStore.state;
    // 本机接管和定位必须完整刷新，只有最新端的稳定 SDK 窗口可复用布局。
    if (fromSdk &&
        widget.conversationID.startsWith(groupConversationIDPrefix) &&
        widget.localMessagesLoader != null &&
        widget.startAtLatest &&
        widget.locateMessage == null &&
        _isInitialViewportReady &&
        _navigationState is _NavIdle &&
        _refreshViewportAnchor == null &&
        !_localWindow.hasPendingMessages &&
        !_isMultiSelectMode &&
        !_isLoadingNewer &&
        widget.config.fileTransfers.isEmpty) {
      if (_repeatFilter.isRepeat(state.messageList.value)) return;
    } else {
      _repeatFilter.reset();
    }
    final locatingLoaded = _navigationState is _NavToLoadedMessage;
    if (_navigationState is! _NavIdle && !locatingLoaded && !_archiveLoaded) {
      _localWindow.clear();
    }
    RichContentOutbox.reconcile(
      accountId: _viewerId,
      conversationID: widget.conversationID,
      messages: state.messageList.value,
    );
    final visibleWindow = _visibleMessages(
      widget.localMessagesLoader == null && !_archiveLoaded
          ? state.messageList.value.reversed
          : _localWindow.merge(state.messageList.value.reversed),
    );
    // 先清理失效选择，再发布新窗口；撤回和删除不能留下仍可提交的旧计数。
    if (_isMultiSelectMode && _retainSelection(visibleWindow)) {
      _notifyMultiSelectModeChanged();
    }

    debugPrint('messageList, _onMessageListStateChanged, '
        'msgCount: ${state.messageList.value.length}, '
        'navState: ${_navigationState.runtimeType}');

    // 快照已在首帧展示；SDK 回包后仍围绕原锚点替换窗口，避免刷新把用户拉回最新消息。
    final refreshAnchor = _refreshViewportAnchor;
    if (refreshAnchor != null) {
      final refreshedMessages =
          _visibleMessages(state.messageList.value.reversed);
      final previousTargetIndex = _messages.indexWhere(
        (message) => message.msgID == refreshAnchor.message.msgID,
      );
      final targetIndex = refreshedMessages.indexWhere(
        (message) => message.msgID == refreshAnchor.message.msgID,
      );
      // 重连时如果 SDK 找不到旧锚点，继续显示原窗口，避免跳到其他位置。
      if (_refreshingAfterReconnect && targetIndex == -1) return;
      if (targetIndex != -1) {
        _initialScrollIndex = targetIndex;
        _initialScrollAlignment = refreshAnchor.alignment;
      }
      setState(() {
        _messages = refreshedMessages;
      });
      // 索引未变化时保持当前视口；变化时同步补偿，避免先渲染错误位置再于下一帧跳回。
      if (targetIndex != -1 &&
          targetIndex != previousTargetIndex &&
          _itemScrollController.isAttached) {
        _itemScrollController.jumpTo(
          index: targetIndex,
          alignment: refreshAnchor.alignment,
        );
      }
      return;
    }

    // Each navigation kind owns an "atomic-frame" branch: messages +
    // scroll + highlight + tongue are applied in one setState while we
    // still hold the notifyListeners stack, so a stray _scrollListener /
    // _updateTongueState invocation can never observe a half-applied
    // intermediate state (e.g. list already swapped, but jumpTo hasn't
    // run yet, so positions still report index 0 / isAtBottom=true).
    //
    // `_NavToAtMention` and `_NavToQuotedMessage` carry a nullable
    // target; null means "this nav has already been processed once" —
    // the 2-frame settle window may see additional notifyListeners
    // (e.g. reaction/extension fetch) and we don't want to re-fire the
    // jump and yank the user away from where they just landed.
    //
    // 每种导航类型都有一个“原子帧”分支：messages + scroll + highlight + tongue 会在一次 setState 中应用，同时我们仍然持有 notifyListeners
    // 栈，所以偶然的 _scrollListener / _updateTongueState 调用永远不会观察到半应用的中间状态（例如 list 已经换了，但 jumpTo 还没运行，所以
    // positions 仍然报告 index 0 / isAtBottom=true）。
    //
    // `_NavToAtMention` 和 `_NavToQuotedMessage` 带有可空的 target；null 意味着“这个导航已经处理过一次”——两帧的稳定窗口可能会看到额外的
    // notifyListeners（例如 reaction/extension fetch），而我们不想重新触发 jump，把用户从刚落下的地方拉走。
    final navState = _navigationState;
    switch (navState) {
      case _NavToAtMention(targetSeq: final targetSeq?):
        debugPrint('messageList, _onMessageListStateChanged [AT_MENTION], '
            'targetSeq: $targetSeq, '
            'messageCount: ${state.messageList.value.length}');
        setState(() {
          _messages = _visibleMessages(state.messageList.value.reversed);
          isLoading = false;
        });
        final idx =
            _messages.indexWhere((message) => message.sequence == targetSeq);
        // 仅定位到原文，并保留浮层与消息之间的间距。
        if (idx != -1 && _itemScrollController.isAttached) {
          _itemScrollController.jumpTo(index: idx, alignment: 0.3);
          setState(() {
            _locationHighlight.show(_messages[idx].msgID);
          });
        }
        // Mark this nav "processed" without leaving the 2-frame settle
        // window — a subsequent notifyListeners in this window will fall
        // through this switch to the default branch instead of
        // re-jumping back to the @ message.
        //
        // 在不离开 2 框架结算窗口的情况下，将此导航标记为“已处理”——在此窗口中的后续 notifyListeners 调用将会穿过此 switch 到默认分支，而不会重新跳回 @ 消息。
        _navigationState = const _NavToAtMention(null);
        _activateAtMentionTongueIfNeeded();
        return;

      case _NavToQuotedMessage(
          targetMsgID: final targetMsgID?,
          tongueAfter: final tongueAfter,
          highlightTarget: final highlightTarget,
          searchTarget: final searchTarget,
        ):
        debugPrint('messageList, _onMessageListStateChanged [QUOTE], '
            'targetMsgID: $targetMsgID, '
            'tongueAfter: $tongueAfter, '
            'highlight: $highlightTarget, '
            'messageCount: ${state.messageList.value.length}');
        late final int targetIndex;
        setState(() {
          _messages = _visibleMessages(state.messageList.value.reversed);
          isLoading = false;
          // 搜索归档消息的 SDK ID 可能不同，仍要求会话、时间、序列和发送人唯一匹配。
          targetIndex = searchTarget == null
              ? _messages.indexWhere((msg) => msg.msgID == targetMsgID)
              : _findLocatedMessageIndex(searchTarget);
          if (highlightTarget && targetIndex >= 0) {
            _locationHighlight.show(_messages[targetIndex].msgID);
          }
          _tongueType = tongueAfter;
          // 标记为已消费，后续窗口通知不能再次跳转。
          _navigationState =
              _NavToQuotedMessage(null, tongueAfter, highlightTarget);
        });
        if (targetIndex != -1 && _itemScrollController.isAttached) {
          _itemScrollController.jumpTo(index: targetIndex, alignment: 0.3);
        }
        return;

      case _NavIdle():
      case _NavToLoadedMessage():
      case _NavToUnread():
      case _NavToAtMention():
      case _NavToQuotedMessage():
      case _NavReloadingLatest():
        break;
    }

    // 本地补齐与SDK合并后再过滤，迟到窗口不能复活已删除消息。
    final nextMessages = visibleWindow;
    final oldFirst = _messages.firstOrNull?.msgID;
    // 用原首条消息的新索引计算最新端插入数，旧页追加不能算进补偿。
    final insertedAtHead = oldFirst == null ||
            oldFirst.isEmpty ||
            nextMessages.firstOrNull?.msgID == oldFirst
        ? 0
        : nextMessages.indexWhere((message) => message.msgID == oldFirst);

    // 首屏同步和其他设备发出的己方消息不能抢走用户仍在查看的定位目标。
    final isSyncedSelfHistory =
        (widget.localMessagesLoader != null || widget.locateMessage != null) &&
            _isInitialLoad &&
            nextMessages.firstOrNull?.status == MessageStatus.sendSuccess;
    final followSelfSend = insertedAtHead > 0 &&
        !_callOrder.isUpdate(nextMessages.first) &&
        !isSyncedSelfHistory &&
        !_isLoadingNewer &&
        _navigationState is _NavIdle &&
        !_locationHighlight.awaitingInteraction &&
        nextMessages.first.isSentBySelf;
    final preserveViewport = insertedAtHead > 0 &&
        !followSelfSend &&
        (locatingLoaded ||
            _locationHighlight.awaitingInteraction ||
            (!_isLoadingNewer &&
                _navigationState is _NavIdle &&
                !_isUserAtBottom()));

    setState(() {
      // 只响应最新端的真实追加，翻页、定位、离线回放和重复回调不启动次数动画。
      if (fromSdk &&
          insertedAtHead > 0 &&
          !isLoading &&
          !_isInitialLoad &&
          !_isLoadingNewer &&
          _navigationState is _NavIdle &&
          !state.hasNewerMessages.value &&
          ConversationNotice.fromMessage(nextMessages.first)?.isWindowShake ==
              true &&
          !_messages.any((m) => m.msgID == nextMessages.first.msgID)) {
        _liveShakeId = nextMessages.first.msgID;
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _liveShakeId = null);
      }
      _messages = nextMessages;
      if (_navigationState is _NavIdle || _navigationState is _NavToUnread) {
        _refreshEntryUnread();
      }
      if (preserveViewport) {
        // 消息与索引偏移一起进入布局，保留当前滚动位置和已挂载的气泡。
        _leadingItemsInserted += insertedAtHead;
        _awaitingInsertionLayout = true;
      }
    });

    if (followSelfSend) {
      if (state.hasNewerMessages.value) {
        _reloadLatestMessages();
      } else {
        _scrollToBottom();
      }
    }
  }

  void _onMessageEvent(MessageEvent event) {
    switch (event) {
      case OnReceiveNewMessage(:final message):
        // 聊天窗口隐藏的提示及静默失效包不触发滚动或新消息提示。
        final sticky = StickyMessageEvent.fromMessage(message);
        if (ConversationNotice.hidesMessage(message, inChatWindow: true) ||
            sticky?.isControl == true) {
          return;
        }
        // 只有当前账号能看到的通话气泡才有资格触发聊天窗口的已读处理。
        final isCall = CallingMessageDataProvider.isCallMessage(message);
        if (isCall &&
            CallingMessageDataProvider(message, context).excludeFromHistory) {
          return;
        }
        debugPrint('messageList, onReceiveNewMessage: ${message.msgID}');
        final notice = ConversationNotice.fromMessage(message);
        // 重复通知沿用原行，不触发滚动或新消息反馈。
        if (notice != null &&
            (notice.usesOriginalMessage ||
                (notice.eventId.isNotEmpty &&
                    _messages.any((item) =>
                        item.msgID != message.msgID &&
                        ConversationNotice.fromMessage(item)?.eventId ==
                            notice.eventId)))) {
          return;
        }
        // 单聊抖动和群系统消息保留历史，不增加新消息条数或清空普通未读。
        final silentNotice = notice?.isWindowShake == true ||
            (_isGroupConversation &&
                _isRealtimeNotice(message, notice, sticky));
        // 用户尚未操作时保留定位目标，新增消息交给提醒入口。
        final isAtBottom = _navigationState is! _NavToLoadedMessage &&
            !_locationHighlight.awaitingInteraction &&
            _isUserAtBottom();
        if (!silentNotice &&
            widget.config.isSupportTongue &&
            (!isAtBottom || widget.groupMentionConversations != null)) {
          _queueIncomingMention(message);
        }
        // 先登记提及再判断能否清未读，避免本机的整组上报覆盖刚到的提及。
        if (!silentNotice && notice == null && sticky == null) {
          _clearUnreadCount();
        }
        // 最新窗口先更新列表再派发收信事件，同场替换和迟到的隐藏副本不触发新消息提示。
        // 浏览未加载最新页的历史时，SDK 只发事件，不能据此判定消息已被合并。
        if (isCall &&
            (_callOrder.isUpdate(message) ||
                (!_messageListStore.state.hasNewerMessages.value &&
                    !_messages.any((row) => row.msgID == message.msgID)))) {
          return;
        }
        if (!isLoading && isAtBottom) {
          _scrollToBottom();
        } else if (!isAtBottom &&
            !silentNotice &&
            widget.config.isSupportTongue) {
          setState(() {
            if (!_pendingNewMessages
                .any((pending) => pending.msgID == message.msgID)) {
              _pendingNewMessages.add(message);
              _newMessageCount++;
            }
            _tongueType = _computeTongueType();
          });
        }
        // Fetch reactions for new message
        //
        // 获取新消息的反应
        if (widget.config.isSupportReaction) {
          _fetchMessageReactions([message]);
        }
    }
  }

  Future<void> _fetchMessageReactions(List<MessageInfo> messages) async {
    // Reactions are now auto-fetched by MessageListStore's internal listener
    // when new messages are added to the message list.
    //
    // 当新消息添加到消息列表时，MessageListStore的内部监听器现在会自动获取反应。
  }

  /// 实时收消息只在视口贴住底部时跟随，部分露出的最新消息仍属于历史阅读。
  bool _isUserAtBottom() => _itemScrollController.isAtLeadingEdge;

  /// 返回SDK真实加载结果，业务仅在成功后清除会话未读。
  Future<bool> _loadLatestMessages() async {
    final option = MessageLoadOption()
      ..direction = MessageLoadDirection.older
      ..pageCount = 20;

    final result = await _loadSdkWindow(option);
    // No local mirroring of has-more flags — Store resets both to false on
    // loadMessages entry and only flips hasOlderMessages back to true if
    // more older pages exist. Read sites check
    // `_messageListStore.state.hasOlderMessages.value` directly.
    //
    // 没有本地的has-more标记镜像——Store在loadMessages入口时将两者重置为false，并且只有在存在更多旧页时才将hasOlderMessages翻回true。阅读网站直接检查`_messageListStore.state.hasOlderMessages.value`。
    return result.isSuccess;
  }

  /// 围绕定位消息读取窗口，保留SDK失败结果供首次加载判断。
  Future<bool> _loadMessagesAround(MessageInfo message) async {
    debugPrint('messageList, _loadMessagesAround');
    final option = MessageLoadOption()
      ..cursor = message
      ..direction = MessageLoadDirection.both
      ..pageCount = 20;
    final result = await _loadSdkWindow(option);
    return result.isSuccess;
  }

  /// SDK 替换整个窗口时清除归档候选及游标，后续须从新的最早位置开始。
  Future<CompletionHandler> _loadSdkWindow(MessageLoadOption option) async {
    // 换窗立即取消旧归档状态，旧窗口的在途响应也不能补回历史端。
    if (widget.historyConfig != null) {
      _historyWindowRevision++;
      if (_archiveLoaded) _localWindow.clear();
      _hasLoadedSdkWindow = false;
      _archiveLoaded = false;
      _archiveStatus = const AsyncData(null);
      _archiveCursor = null;
    }
    final revision = _historyWindowRevision;
    final result = await _messageListStore.loadMessages(option: option);
    if (mounted &&
        result.isSuccess &&
        widget.config.isSupportReaction &&
        option.direction == MessageLoadDirection.both) {
      unawaited(_loadLargeWindowReactions());
    }
    if (mounted &&
        widget.historyConfig != null &&
        revision == _historyWindowRevision &&
        result.isSuccess) {
      setState(() => _hasLoadedSdkWindow = true);
    }
    return result;
  }

  /// 双向窗口保留完整历史范围，超过 SDK 20 条上限时单独分批补齐表情。
  Future<void> _loadLargeWindowReactions() async {
    const batchSize = 20;
    final store = _messageListStore;
    final window = [
      for (final message in store.state.messageList.value)
        if (message.rawMessage != null) message,
    ];
    if (window.length <= batchSize) return;

    final manager = TencentImSDKPlugin.v2TIMManager.getMessageManager();
    for (var offset = 0; offset < window.length; offset += batchSize) {
      if (!mounted || store != _messageListStore) return;
      final current = store.state.messageList.value.toSet();
      // 已切出窗口的消息不用继续查询；保留发起请求时的状态以识别实时推送。
      final batch = {
        for (final message in window.skip(offset).take(batchSize))
          if (current.contains(message) &&
              message.msgID.isNotEmpty &&
              message.status == MessageStatus.sendSuccess &&
              !widget.config.hiddenMessageIDs.contains(message.msgID))
            message.msgID: message,
      };
      if (batch.isEmpty) continue;
      final previous =
          batch.map((id, message) => MapEntry(id, message.reactionList));
      try {
        final response = await manager.getMessageReactions(
          messageList: [
            for (final message in batch.values) message.rawMessage!
          ],
          maxUserCountPerReaction: 10,
        );
        if (!mounted || store != _messageListStore) return;
        final replies = response.data;
        if (response.code != 0 || replies == null) continue;

        // 旧窗口的回包和在途请求前的状态均不能覆盖实时更新。
        final latest = store.state.messageList.value.toSet();
        var changed = false;
        for (final reply in replies) {
          final message = batch[reply.messageID];
          if (reply.resultCode != 0 ||
              message == null ||
              !latest.contains(message) ||
              message.status != MessageStatus.sendSuccess ||
              !identical(message.reactionList, previous[reply.messageID])) {
            continue;
          }
          message.reactionList =
              ChatUtil.convertToMessageReactions(reply.reactionList);
          changed = true;
        }
        if (changed) _onMessageListStateChanged();
      } on Object catch (error) {
        // 单个批次失败不阻断其他批次或已经显示的聊天正文。
        debugPrint('聊天表情回复补查失败：${error.runtimeType}');
      }
    }
  }

  /// SDK 成功建立窗口并取齐旧页后，才允许从当前窗口的边界续查归档。
  bool get _canLoadArchive =>
      widget.historyConfig != null &&
      _hasLoadedSdkWindow &&
      !isLoading &&
      _navigationState is _NavIdle &&
      !_messageListStore.state.hasOlderMessages.value &&
      (!_archiveLoaded || _archiveCursor != null);

  /// 归档加载中或失败时展示状态；确认结束后将提示固定在最早消息上方。
  bool get _showOlderHistoryEntry =>
      (_archiveLoaded && _archiveCursor == null && _messages.isNotEmpty) ||
      (_canLoadArchive &&
          (_archiveStatus.isLoading || _archiveStatus.hasError));

  /// SDK 与归档共用反向列表的旧端阈值；SDK 空窗口也允许开始归档查询。
  void _maybeLoadOlderMessages(Iterable<ItemPosition> positions) {
    if (_isInitialLoad ||
        !_isInitialViewportReady ||
        widget.offlineMessages != null ||
        widget.connectionUnavailable ||
        _refreshingAfterReconnect ||
        isLoading ||
        _isLoadingNewer ||
        _navigationState is! _NavIdle) {
      return;
    }
    final nearOldest = _messages.isEmpty ||
        positions.any((position) =>
            position.index >= _messages.length - _loadOlderMessagesThreshold);
    if (!nearOldest) return;
    if (_messageListStore.state.hasOlderMessages.value) {
      unawaited(_loadPreviousMessages());
    } else if (_canLoadArchive && !_archiveStatus.hasError) {
      unawaited(_loadArchivedMessages());
    }
  }

  /// 空页或全部去重后可见索引可能不变，布局后仍需检查下一页。
  void _scheduleOlderMessageCheck() {
    if (widget.historyConfig == null) return;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted) return;
      _maybeLoadOlderMessages(_itemPositionsListener.itemPositions.value);
    });
    binding.ensureVisualUpdate();
  }

  /// 向历史端追加归档消息，保留已有消息的索引和当前阅读位置。
  Future<void> _loadArchivedMessages() async {
    if (widget.connectionUnavailable || _refreshingAfterReconnect) return;
    final config = widget.historyConfig;
    if (config == null || !_canLoadArchive || _archiveStatus.isLoading) {
      return;
    }
    final revision = _historyWindowRevision;
    final cursor = _archiveCursor;
    int? beforeTimestamp;
    if (!_archiveLoaded) {
      // 即使最早一条被本地隐藏，仍以 SDK 实际加载过的最早时间作为续页边界。
      for (final message in [
        ..._messageListStore.state.messageList.value,
        ..._messages,
      ]) {
        final time = message.timestamp;
        if (time != null &&
            time > 0 &&
            (beforeTimestamp == null || time < beforeTimestamp)) {
          beforeTimestamp = time;
        }
      }
    }
    setState(() => _archiveStatus = const AsyncLoading());
    try {
      final page = await config.load(
        beforeTimestamp: beforeTimestamp,
        cursor: cursor,
      );
      if (!mounted || revision != _historyWindowRevision) return;
      setState(() {
        _archiveLoaded = true;
        _archiveCursor = page.nextCursor;
        _archiveStatus = const AsyncData(null);
      });
      // 复用本机窗口的去重、撤回和删除处理，实时消息到来时仍保留归档页。
      _localWindow.seed(page.messages);
      _onMessageListStateChanged();
      _scheduleOlderMessageCheck();
    } on Object catch (error, stackTrace) {
      if (!mounted || revision != _historyWindowRevision) return;
      debugPrint('messageList, archive load failed: $error');
      setState(() => _archiveStatus = AsyncError(error, stackTrace));
    }
  }

  /// 用宿主样式展示加载、重试或结束；只有失败状态需要重试原游标。
  Widget _buildOlderHistoryEntry(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: widget.historyConfig!.buildEntry(
          context,
          status: _archiveStatus,
          onLoad: () => unawaited(_loadArchivedMessages()),
        ),
      );

  /// 只有 SDK 旧页成功返回才重新检查分页，避免把请求失败当成耗尽。
  Future<void> _loadPreviousMessages() async {
    if (isLoading || !_messageListStore.state.hasOlderMessages.value) return;

    debugPrint('messageList, _loadPreviousMessages');

    setState(() {
      isLoading = true;
    });

    final revision = _historyWindowRevision;
    final previousOldest =
        _messageListStore.state.messageList.value.firstOrNull?.msgID;
    final visibleCount = _messages.length;
    try {
      final result = await _messageListStore.loadOlderMessages();
      if (!mounted || revision != _historyWindowRevision || !result.isSuccess) {
        return;
      }
      // 单聊和群聊的本机窗口都可能覆盖多页。SDK 接管相同气泡时布局索引不变，
      // 只在旧端实际推进后复查滚动阈值，避免重复请求同一页。
      final oldest =
          _messageListStore.state.messageList.value.firstOrNull?.msgID;
      final needsCheck = widget.localMessagesLoader != null
          ? _messages.length <= visibleCount &&
              oldest != null &&
              oldest != previousOldest
          : _messages.isEmpty;
      if (needsCheck || !_messageListStore.state.hasOlderMessages.value) {
        _scheduleOlderMessageCheck();
      }
    } on Object catch (error) {
      debugPrint('messageList, SDK older load failed: $error');
    } finally {
      if (mounted) {
        setState(() => isLoading = false);
      }
    }
  }

  /// SDK 新页结束后恢复旧端分页检查，查询失败也要释放加载状态。
  Future<void> _loadNewerMessages() async {
    if (_isLoadingNewer || !_messageListStore.state.hasNewerMessages.value) {
      return;
    }

    setState(() {
      _isLoadingNewer = true;
    });

    final oldListLength = _messages.length;
    try {
      await _messageListStore.loadNewerMessages();
      final newListLength = _messages.length;
      if (mounted &&
          _navigationState is _NavIdle &&
          newListLength > oldListLength) {
        final newIndex = newListLength - oldListLength;
        _itemScrollController.jumpTo(index: newIndex);
      }
    } on Object catch (error) {
      debugPrint('messageList, SDK newer load failed: $error');
    } finally {
      if (mounted) {
        setState(() => _isLoadingNewer = false);
        _scheduleOlderMessageCheck();
      }
    }
  }

  /// 在布局后回到底部，输入区的回底请求也能从历史窗口返回会话最新端。
  void _scrollToBottom({bool fromInput = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _navigationState is! _NavIdle) return;
      if (fromInput) {
        // 输入区触发回底后若本帧弹出了操作菜单，保留原气泡供菜单测量遮挡。
        if (ModalRoute.of(context)?.isCurrent == false) return;
        if (widget.offlineMessages == null &&
            !widget.connectionUnavailable &&
            !isLoading &&
            !_isLoadingNewer &&
            _messageListStore.state.hasNewerMessages.value) {
          _onBackToLatestTongueTap();
          return;
        }
      }
      if (_itemScrollController.isAttached && _messages.isNotEmpty) {
        _itemScrollController.jumpTo(index: 0);
      }
    });
  }

  /// 布局后按消息 ID 定位并高亮，连续收发期间不让自动滚动替换目标。
  void _scrollToMessageAndHighlight(String messageID) {
    final navigation = _NavToLoadedMessage();
    _navigationState = navigation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_navigationState, navigation)) return;
      final targetIndex = _messages.indexWhere((m) => m.msgID == messageID);
      if (targetIndex < 0 || !_itemScrollController.isAttached) {
        _navigationState = const _NavIdle();
        return;
      }
      // 已完整显示的消息原地高亮，避免重设反向列表锚点导致整屏上移。
      final positions = _itemPositionsListener.itemPositions.value;
      final fullyVisible = positions.any((position) =>
          position.index == targetIndex &&
          position.itemLeadingEdge >= 0 &&
          position.itemTrailingEdge <= 1);
      if (!fullyVisible) {
        // 向最新端定位时贴近输入区，避免固定比例对齐在底部带出额外留白。
        final towardBottom = targetIndex == 0 ||
            (positions.isNotEmpty &&
                positions.every((position) => position.index >= targetIndex));
        _itemScrollController.jumpTo(
            index: targetIndex, alignment: towardBottom ? 0 : 0.3);
      }
      setState(() => _locationHighlight.show(messageID));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !identical(_navigationState, navigation)) return;
        _navigationState = const _NavIdle();
        _scrollListener();
      });
    });
  }

  /// 缓存首帧与 SDK 分页共用通知，同一帧只把最终窗口交给宿主一次。
  void _notifyEditWindow() {
    if (_windowNotificationScheduled) return;
    _windowNotificationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _windowNotificationScheduled = false;
      if (!mounted) return;
      MessageActionsScope.maybeOf(context)?.onMessagesChanged(_messages);
      // 临时上传和失败行没有 SDK 身份，不进入宿主的离线历史快照。
      widget.onMessagesChanged
          ?.call(_messages.where(canRestoreChatMessage).toList());
    });
  }

  String _getMessageKey(MessageInfo message) {
    return '${message.msgID}-${message.timestamp}';
  }

  /// 按时间组、连续头像组或宿主间距布局消息，隐藏消息不占布局。
  Widget _renderItem(
    BuildContext context,
    int index,
    ChatMessageReplyView? replies,
    List<MessageInfo>? mediaWindow, {
    required bool showUnreadDivider,
    required WindowShakeGroups? shakes,
    Widget? ringing,
    bool ringingBefore = false,
  }) {
    if (index >= _messages.length) return Container();
    final message = _messages[index];
    // 组内其余消息不占高度，保持原索引供上下翻页、撤回和已读锚点使用。
    if ((shakes != null && shakes.anchor(index) != index) ||
        StickyMessageEvent.fromMessage(message)?.isControl == true ||
        (!widget.config.isShowSystemMessage && _isSystemMessage(message))) {
      return ringing ?? const SizedBox.shrink();
    }
    final colors = SemanticColorScheme.of(context);
    final timeString = StickyMessageEvent.fromMessage(message) == null
        ? _getMessageTimeString(index)
        : null;
    final shouldShowTime =
        widget.config.isShowTimeMessage && timeString != null;
    // 反向列表中较大的索引更旧；跳过隐藏系统消息后再判断是否为首个可见项。
    var olderIndex = index + 1;
    while (olderIndex < _messages.length &&
        (StickyMessageEvent.fromMessage(_messages[olderIndex])?.isControl ==
                true ||
            (!widget.config.isShowSystemMessage &&
                _isSystemMessage(_messages[olderIndex])))) {
      olderIndex++;
    }
    final isContinuation = widget.aggregateMessages &&
        olderIndex < _messages.length &&
        !_isSystemMessage(message) &&
        !_isSystemMessage(_messages[olderIndex]) &&
        MessageUtil.isAvatarContinuation(
          _messages[olderIndex],
          message,
          context,
          olderDisplayTimestamp: _displayTimestamp(_messages[olderIndex]),
          currentDisplayTimestamp: _displayTimestamp(message),
        );
    final topSpacing = olderIndex == _messages.length
        ? 0.0
        : shouldShowTime || showUnreadDivider
            ? 24.0
            : isContinuation
                ? 8.0
                : widget.config.cellSpacing;

    final item = _buildMessageItem(
      message,
      isContinuation: isContinuation,
      replyQuote: replies?.quotes[message.msgID],
      replyIds: replies?.replies[message.msgID] ?? const [],
      mediaWindow: mediaWindow,
    );
    return Padding(
      padding: EdgeInsets.only(top: topSpacing),
      child: Column(
        children: [
          // 振铃插在相邻消息之间，真实消息的索引和定位组件保持原位。
          if (ringing != null && ringingBefore) ...[
            ringing,
            SizedBox(height: widget.config.cellSpacing),
          ],
          // 分割线随首条新消息滚动，位于该行原有的时间标签和气泡之前。
          if (showUnreadDivider) _buildUnreadDivider(context),
          if (shouldShowTime) _buildTimeDivider(timeString, colors),
          if (shakes?.counter(index) case final counter?)
            WindowShakeCounter(
              counter: counter,
              animate: _liveShakeId == counter.latestId,
              child: item,
            )
          else
            item,
          if (_isLoadingNewer && index == _messages.length - 1)
            const Padding(
              padding: EdgeInsets.all(16),
              child: CupertinoActivityIndicator(),
            ),
          if (ringing != null && !ringingBefore) ...[
            SizedBox(height: widget.config.cellSpacing),
            ringing,
          ],
        ],
      ),
    );
  }

  /// 每条气泡保留独立操作与可见性检测，聚合只隐藏头像，不合并消息身份。
  Widget _buildMessageItem(MessageInfo message,
      {bool isContinuation = false,
      MessageQuoteInfo? replyQuote,
      List<String> replyIds = const [],
      List<MessageInfo>? mediaWindow}) {
    bool isGroup = widget.conversationID.startsWith(groupConversationIDPrefix);

    final messageWidget = RepaintBoundary(
      child: ListenableBuilder(
        listenable:
            Listenable.merge([_asrDisplayManager, _translationDisplayManager]),
        builder: (context, child) {
          return MessageItem(
            key: ValueKey(_getMessageKey(message)),
            message: message,
            isContinuation: isContinuation,
            onDeleted: widget.localMessagesLoader == null
                ? null
                : () {
                    _localWindow.delete([message.msgID]);
                    if (mounted) _onMessageListStateChanged();
                  },
            conversationID: widget.conversationID,
            isGroup: isGroup,
            maxWidth: MediaQuery.sizeOf(context).width - 32,
            // 建群勾选沿用在线媒体加载，仅实际离线时使用本地文件。
            messageListStore:
                widget.offlineMessages == null ? _messageListStore : null,
            isHighlighted: _locationHighlight.shows(message.msgID),
            horizontalPadding: 16,
            onUserClick: widget.onUserClick,
            onUserLongPress: isGroup ? widget.onUserLongPress : null,
            onCallMessageClick: widget.onCallMessageClick,
            customActions: widget.customActions,
            loadOlderMedia: widget.offlineMessages == null
                ? widget.historyConfig?.load
                : null,
            // 离线和本机补齐消息从已展示窗口取得相邻媒体，缺少 SDK 原始消息时仍可翻页。
            mergedMediaMessages: (message.messageType == MessageType.image ||
                        message.messageType == MessageType.video ||
                        message.messageType == MessageType.custom) &&
                    (widget.offlineMessages != null ||
                        ((_archiveLoaded || message.rawMessage == null) &&
                            _localWindow.isPending(message.msgID)))
                ? mediaWindow
                : null,
            config: widget.config,
            isMultiSelectMode: _isMultiSelectMode,
            selectionOnly: widget.initialSelection != null,
            isSelected: isMessageSelected(message),
            onToggleSelection: () => toggleMessageSelection(message),
            onEnterMultiSelectMode: enterMultiSelectMode,
            asrDisplayManager: _asrDisplayManager,
            onAsrBubbleLongPress:
                widget.config.previewOnly ? null : _showAsrTextMenu,
            translationDisplayManager: _translationDisplayManager,
            onTranslationBubbleLongPress:
                widget.config.previewOnly ? null : _showTranslationTextMenu,
            onQuotePreviewTap: (message) =>
                _onQuotePreviewTap(message, replyQuote),
            onQuoteMessage: (target) {
              if (widget.replyConfig
                      ?.canStart(context, target, replyIds.length) !=
                  false) {
                widget.onQuoteMessage?.call(target);
              }
            },
            replyQuote: replyQuote,
            replyIndicator: replyIds.isEmpty || _isMultiSelectMode
                ? null
                : IgnorePointer(
                    // 保留回复数的原始留白，离线或只读窗口不能打开详情。
                    ignoring:
                        widget.config.previewOnly || widget.replyConfig == null,
                    child: MessageReplyCount(
                      count: replyIds.length,
                      identifier:
                          'tim.reply.count.${Uri.encodeComponent(message.msgID)}',
                      onTap: () => widget.replyConfig?.openDetails(
                        context,
                        message,
                        replyIds,
                        _messageListStore,
                      ),
                    ),
                  ),
          );
        },
      ),
    );

    // 静止或转场后由气泡回调补报，本机历史即使没有请求 SDK 回执也可上报。
    final onVisible = widget.onMessageVisible;
    final canReportVisibility = _isInitialViewportReady &&
        widget.initialSelection == null &&
        message.status == MessageStatus.sendSuccess &&
        _isIncomingBubble(message);
    final reportVisibility = onVisible != null && canReportVisibility;
    final trackReceipt = _shouldTrackVisibility(message);
    final sequence = message.sequence;
    final trackMention = canReportVisibility &&
        _isGroupConversation &&
        widget.config.isSupportTongue &&
        sequence != null &&
        _remainingAtInfoList.any((info) => info.msgSeq == sequence);

    // 列表的构建回调来自滚动容器外，只有已挂载的条目能取得自己的滚动视口。
    return Builder(builder: (itemContext) {
      // 列表的可见索引包含横幅背后的原文。等定位和横幅布局完成，只补滚当前高亮行。
      if (_locationHighlight.awaitingInteraction &&
          _locationHighlight.shows(message.msgID) &&
          _bannerBottom(_banners.call > 0) > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !itemContext.mounted ||
              !_locationHighlight.awaitingInteraction ||
              !_locationHighlight.shows(message.msgID)) {
            return;
          }
          _revealBelowBanners(itemContext);
        });
      }
      final position = trackReceipt
          ? Scrollable.maybeOf(itemContext, axis: Axis.vertical)?.position
          : null;
      return VisibilityDetector(
        key: Key('visibility_${message.msgID}'),
        onVisibilityChanged: trackReceipt || reportVisibility || trackMention
            ? (info) {
                if (!mounted || !itemContext.mounted) return;
                final visibleOverHalf = info.visibleFraction > 0.5;
                // 提及和宿主仍使用消息项过半；超长气泡回执额外按视口判断。
                if (trackMention && visibleOverHalf) {
                  _consumeVisibleMention(sequence);
                }
                if (trackReceipt &&
                    (visibleOverHalf ||
                        _longMessageFillsHalfViewport(info, position))) {
                  _handleMessageAppear(message);
                }
                if (reportVisibility && visibleOverHalf) onVisible(message);
              }
            : null,
        child: messageWidget,
      );
    });
  }

  /// 超出列表视口的消息按实际可见高度判断，恰好达到视口一半也能上报回执。
  bool _longMessageFillsHalfViewport(
      VisibilityInfo info, ScrollPosition? position) {
    if (position == null || !position.hasViewportDimension) return false;
    final viewportHeight = position.viewportDimension;
    return viewportHeight > 0 &&
        info.size.height > viewportHeight &&
        !info.visibleBounds.isEmpty &&
        info.visibleBounds.height >= viewportHeight / 2;
  }

  /// 系统提示及撤回占位没有可消费的消息气泡。
  bool _isIncomingBubble(MessageInfo message) =>
      !message.isSentBySelf &&
      message.messageType != MessageType.tips &&
      ConversationNotice.fromMessage(message) == null &&
      message.status != MessageStatus.revoked;

  /// 普通回执需等 SDK 首屏提交，并且由发送端请求。
  bool _shouldTrackVisibility(MessageInfo message) {
    // 草稿浏览不发送已读回执，普通聊天在首屏提交后才检测可见性。
    if (!_isInitialRenderComplete || widget.initialSelection != null) {
      return false;
    }

    if (!message.needReadReceipt || !_isIncomingBubble(message)) return false;

    final msgID = message.msgID;
    if (msgID == null) return false;

    if (_sentReceiptMessageIDs.contains(msgID)) return false;

    return true;
  }

  @override
  Widget build(BuildContext context) {
    // Super.build must be called; AutomaticKeepAliveClientMixin is required.
    //
    // 必须调用super.build；需要AutomaticKeepAliveClientMixin。
    super.build(context);
    if (_canRefreshAfterReconnect) {
      // 请求在布局结束后开始，既能读取当前锚点，也能等待上一轮分页结束。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_refreshAfterReconnect());
      });
    }
    final colorsTheme = SemanticColorScheme.of(context);
    // 每个窗口只合并一次回复索引，滚动复用同一份派生数据。
    // 封禁及离线时只传入展示所需的投影，避免因移除发送配置而退回原生引用样式。
    final project = widget.replyConfig?.project ??
        switch (widget.config) {
          ChatMessageListConfig(:final readOnlyReplies) => readOnlyReplies,
          _ => null,
        };
    final replies = project?.call(_messages, _localWindow.isRevoked);
    // 同一窗口只构造一次媒体快照，供离线、归档和本机首屏的气泡复用。
    final mediaWindow =
        widget.offlineMessages != null || _localWindow.hasPendingMessages
            ? _messages.reversed
                .where((item) =>
                    item.messageType == MessageType.image ||
                    item.messageType == MessageType.video ||
                    item.messageType == MessageType.custom)
                .toList(growable: false)
            : null;

    final groupId = widget.conversationID.startsWith(groupConversationIDPrefix)
        ? widget.conversationID.substring(groupConversationIDPrefix.length)
        : null;
    final status = _callStatus;
    final deviceState = widget.config.callMessageDeviceState;
    final directState = widget.offlineMessages == null &&
            widget.conversationID.startsWith('c2c_')
        ? deviceState
        : null;
    final groupData = status?.groupId == groupId ? status?.data : null;
    final groupBanner = groupId == null
        ? null
        : CallUIExtension.bannerForGroup(groupId, groupData, deviceState);
    final viewport = NotificationListener<ScrollStartNotification>(
      onNotification: (notice) {
        // 仅聊天记录的手动拖动收起键盘，定位和自动滚动不打断输入。
        if (notice.depth == 0 && notice.dragDetails != null) {
          FocusManager.instance.primaryFocus?.unfocus();
        }
        return false;
      },
      child: ListenableBuilder(
        listenable: Listenable.merge([
          groupBanner?.visibilityChanges,
          if (groupId != null && groupBanner == null) ...[
            deviceState,
            LoginStore.shared,
          ],
          directState,
        ]),
        builder: (context, _) {
          final banner = groupId == null
              ? null
              : CallUIExtension.bannerForGroup(groupId, groupData, deviceState,
                  previousParticipantId: _groupCallHistoryParticipant(
                      groupId, groupData, deviceState?.value));
          // 消息和未读入口仅为当前账号真正可见的横幅让出空间。
          final visibleBanner = banner?.visibleAccount == null ? null : banner;
          return Stack(
            fit: StackFit.expand,
            children: [
              _buildViewport(
                  colorsTheme,
                  replies,
                  mediaWindow,
                  _historyPadding(visibleBanner != null),
                  _buildDirectCallPreview(directState?.value
                      .directPreviewFor(widget.conversationID.substring(4))),
                  unreadDividerIndex: _findUnreadDividerIndex()),
              // 固定横幅不随编辑菜单避让而平移，也不改变消息列表的视口和分页锚点。
              if (_buildTopOverlay(visibleBanner) case final top?) top,
            ],
          );
        },
      ),
    );
    return Expanded(
      child: widget.pageInteractions == null
          ? MessageLocationInteraction(
              onInteraction: _locationHighlight.onUserInteraction,
              child: viewport,
            )
          : viewport,
    );
  }

  /// 正式消息未到达时，沿用原发起位置和当前多选列展示通话状态。
  ({Widget row, int index, bool before})? _buildDirectCallPreview(
      DirectCallPreview? preview) {
    final ringing = preview?.call;
    if (ringing == null ||
        widget.connectionUnavailable ||
        widget.conversationID != 'c2c_${ringing.peerId}') {
      return null;
    }
    final self = LoginStore.shared.loginState.loginUserInfo;
    final account =
        AppUserAvatarScope.maybeOf(context)?.accountId ?? self?.userID;
    if (account != ringing.accountId) return null;
    // 定位到未取齐新消息的历史窗口时，不能把当前振铃插进历史段。
    if (_messageListStore.state.hasNewerMessages.value) return null;

    // 已接听时只让同场正式记录接管，不能被另一场的发起信令挡住。
    final accepted = preview!.acceptedElsewhere || preview.connectedHere;
    final caller = ringing.isCaller ? ringing.accountId : ringing.peerId;
    final media =
        ringing.isVideo ? CallStreamMediaType.video : CallStreamMediaType.audio;
    for (final message in _messages) {
      if (message.messageType != MessageType.custom ||
          (!accepted && (message.timestamp ?? 0) < ringing.startedAtSeconds)) {
        continue;
      }
      final signal =
          CallingMessageDataProvider(message, context, viewerId: account);
      if (accepted) {
        if (signal.replacesAcceptedPreview(preview)) return null;
      } else if (!signal.excludeFromHistory &&
          signal.isCallingSignal &&
          !signal.isTemporaryMultiParty &&
          signal.participantType == CallParticipantType.c2c &&
          signal.protocolType == CallProtocolType.send &&
          signal.callerId == caller &&
          signal.streamMediaType == media) {
        return null;
      }
    }

    // 列表索引从新到旧，振铃放在同秒或更早的消息之后；整页都更新时放在页首。
    final previousIndex = _messages.indexWhere((message) =>
        (_displayTimestamp(message) ?? 0) <= ringing.startedAtSeconds);
    final isBeforeWindow = previousIndex < 0;

    // 头像身份取实际发起人。临时消息只交给渲染，避免写入缓存、未读或正式消息操作。
    final message = MessageInfo(
      from: MessageSenderInfo(
        userID: caller,
        avatarURL: self?.userID == caller ? self?.avatarURL : null,
        nickname: self?.userID == caller ? self?.nickname : null,
      ),
      isSentBySelf: ringing.isCaller,
    );
    final maxWidth = MediaQuery.sizeOf(context).width - 32;
    final redial = _isMultiSelectMode ? null : widget.onCallMessageClick;
    final row = MessageItem(
      message: message,
      conversationID: widget.conversationID,
      messageListStore: null,
      isHighlighted: false,
      horizontalPadding: 16,
      maxWidth: maxWidth,
      config: widget.config,
      isMultiSelectMode: _isMultiSelectMode,
      readOnlyBubble: Semantics(
        identifier: preview.connectedHere
            ? 'tim.message.call.accepted'
            : preview.acceptedElsewhere
                ? 'tim.message.call.other_device_accepted'
                : 'tim.message.call.ringing',
        child: TextMessageWidget(
          message: message,
          isSelf: ringing.isCaller,
          maxWidth: maxWidth,
          config: widget.config,
          onTap: redial == null
              ? null
              : () => redial(ringing.peerId, ringing.isVideo),
          contentBuilder: (style) => Row(
            mainAxisSize: MainAxisSize.min,
            textDirection: ringing.isCaller
                ? TextDirection.rtl
                : Directionality.of(context),
            children: [
              Icon(ringing.isVideo ? AppIcons.cameraOn : AppIcons.phone3,
                  size: 20, color: style.color),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  CallingMessageDataProvider.directPreviewLabel(
                      _atomicLocale, preview),
                  style: style,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return (
      row: row,
      index: isBeforeWindow ? _messages.length - 1 : previousIndex,
      before: isBeforeWindow,
    );
  }

  /// 消息视口铺满窗口，正文与悬浮入口分别管理自己的横向留白。
  Widget _buildViewport(
    SemanticColorScheme colorsTheme,
    ChatMessageReplyView? replies,
    List<MessageInfo>? mediaWindow,
    double historyPadding,
    ({Widget row, int index, bool before})? directRinging, {
    required int unreadDividerIndex,
  }) =>
      MessageOverlayAvoider(
        controller: widget.overlayController,
        child: Container(
          color: widget.backgroundColor ?? colorsTheme.bgColorOperate,
          child: Stack(
            children: [
              Positioned.fill(
                child: Align(
                  alignment: Alignment.topCenter,
                  // 缓存会话会在 initState 直接就绪；无缓存时等待首批消息和目标索引同时准备完成。
                  child: !_isInitialViewportReady ||
                          (_messages.isEmpty && directRinging != null)
                      ? directRinging == null
                          ? const SizedBox.shrink()
                          : Padding(
                              // 首屏加载或没有历史时仍使用正式列表的上下留白。
                              padding: EdgeInsets.only(
                                  top: historyPadding, bottom: 8),
                              child: directRinging.row,
                            )
                      : ScrollablePositionedList.builder(
                          // 上下留白随消息滚动，避免导航和输入区旁出现固定的空白边。
                          padding: EdgeInsets.only(
                            top: historyPadding,
                            bottom: 8,
                          ),
                          reverse: true,
                          // 避让时由平移外层裁剪，原先超出滚动视口的气泡部分才能完整绘制。
                          clipBehavior: widget.overlayController == null
                              ? Clip.hardEdge
                              : Clip.none,
                          // 短会话由外层顶部对齐；内容超出视口时仍保留反向分页与最新端锚点。
                          shrinkWrap: true,
                          // 内容未撑满时禁止回弹拖移，历史续查仍由可见索引触发。
                          physics: const ScrollPhysics(),
                          itemScrollController: _itemScrollController,
                          itemPositionsListener: _itemPositionsListener,
                          initialScrollIndex: _initialScrollIndex,
                          initialAlignment: _initialScrollAlignment,
                          cacheExtent: _entryCacheExtent,
                          // 反向列表的最后一项位于最上方，消息索引保持不变。
                          itemCount: _messages.length +
                              (_showOlderHistoryEntry ? 1 : 0),
                          leadingItemsInserted: _leadingItemsInserted,
                          itemBuilder: (context, index) {
                            if (index == _messages.length) {
                              return _buildOlderHistoryEntry(context);
                            }
                            return _renderItem(
                              context,
                              index,
                              replies,
                              mediaWindow,
                              showUnreadDivider: index == unreadDividerIndex,
                              shakes: _shakeGroups(unreadDividerIndex),
                              ringing: directRinging?.index == index
                                  ? directRinging?.row
                                  : null,
                              ringingBefore: directRinging?.before ?? false,
                            );
                          },
                          addRepaintBoundaries: true,
                          addAutomaticKeepAlives: true,
                          addSemanticIndexes: false,
                        ),
                ),
              ),
              if (_buildFloatingActions() case final actions?) actions,
            ],
          ),
        ),
      );

  /// 计算相对消息视口的实际遮挡底边。通话刚出现的首帧沿用单行高度。
  double _bannerBottom(bool hasCall) {
    final status = widget.groupStatusBanner == null ? 0.0 : _banners.status;
    final sticky = widget.groupStickyBanner == null ? 0.0 : _banners.sticky;
    if (!hasCall && status + sticky == 0) return 0;
    final call = hasCall ? (_banners.call > 0 ? _banners.call : 60.0) : 0.0;
    // 顶部留 8，网络提示自带间距，通话与置顶同时显示时才计入两者之间的空隙。
    return 8 + status + call + (hasCall && sticky > 0 ? 8 : 0) + sticky;
  }

  /// 只扩展反向列表的历史端，沿用无横幅和通话场景的原有间距。
  double _historyPadding(bool hasCall) {
    final bottom = _bannerBottom(hasCall);
    return bottom == 0 ? 16 : bottom + (hasCall ? 2 : 8);
  }

  /// 路由转场和网络提示换行可独立于列表重建，帧末只读取仍挂载的横幅。
  void _measureBanners() {
    if (_bannerMeasurementPending) return;
    _bannerMeasurementPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bannerMeasurementPending = false;
      if (!mounted) return;
      final next = (
        status: _statusKey.currentContext?.size?.height ?? 0.0,
        call: _callKey.currentContext?.size?.height ?? 0.0,
        sticky: _stickyKey.currentContext?.size?.height ?? 0.0,
      );
      if (next != _banners) setState(() => _banners = next);
    });
  }

  /// 分别观察各条横幅，等高替换时也能更新通话间距和未读入口。
  Widget _watchBanner(GlobalKey key, Widget child) {
    // 尺寸通知从第二次布局开始，首次挂载需主动读取一次。
    if (key.currentContext == null) _measureBanners();
    return NotificationListener<SizeChangedLayoutNotification>(
      key: key,
      onNotification: (_) {
        _measureBanners();
        return false;
      },
      child: SizeChangedLayoutNotifier(child: child),
    );
  }

  /// 未读入口跟随整组横幅的实际底边，避免被置顶摘要或网络提示挡住。
  Widget? _buildTopOverlay(JoinInGroupCallWidget? banner) {
    final sticky = widget.groupStickyBanner;
    final showUnread = widget.config.isSupportTongue &&
        _unreadTongueType == TongueType.unreadMessages;
    final hasBanners =
        banner != null || sticky != null || widget.groupStatusBanner != null;
    // 直接移除组件不会收到尺寸变化，及时清空上次布局的高度。
    if ((banner == null && _banners.call > 0) ||
        (sticky == null && _banners.sticky > 0) ||
        (widget.groupStatusBanner == null && _banners.status > 0)) {
      _measureBanners();
    }
    if (!hasBanners && widget.groupSelectBelow == null && !showUnread) {
      return null;
    }
    // 无横幅的单聊保留原先贴边的全宽快选线。
    final inset = !_isGroupConversation &&
            banner == null &&
            widget.groupStatusBanner == null &&
            _banners.sticky == 0 &&
            widget.groupSelectBelow != null
        ? 0.0
        : 8.0;
    return Positioned(
      top: inset,
      left: inset,
      right: inset,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 网络提示的读屏和点击范围只限自身，不能与整页收起键盘的手势合并。
          if (widget.groupStatusBanner case final status?)
            _watchBanner(_statusKey, Semantics(container: true, child: status)),
          if (banner != null) ...[
            // 只读时保留通话状态，禁止从横幅加入通话或点穿到下方消息。
            _watchBanner(
                _callKey,
                AbsorbPointer(
                    absorbing: widget.config.previewOnly, child: banner)),
            const SizedBox(height: 8),
          ],
          if (sticky != null) _watchBanner(_stickyKey, sticky),
          if (widget.groupSelectBelow case final selectBelow?) selectBelow,
          if (showUnread)
            Padding(
              // 通话下方已有 8 像素间距，单独通话时补足到原有的 10 像素。
              padding: EdgeInsets.only(
                  top: banner != null && _banners.sticky == 0 ? 2 : 8,
                  right: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: MessageTongueWidget(
                  tongueState: TongueState(
                    type: TongueType.unreadMessages,
                    unreadCount: _unreadTongueCount,
                    isLoading: _navigationState is _NavToUnread,
                  ),
                  onTap: _onUnreadTongueTap,
                  backToLatestText: _atomicLocale.backToLatest,
                  newMessageCountText: (count) =>
                      _atomicLocale.newMessageCount(count),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 独立入口与导航共用右下锚点，同时出现时在导航上方留出间距。
  Widget? _buildFloatingActions() {
    // 视口未创建时没有可阅读的正文，不能让宿主提醒提前开始显示计时。
    final action =
        _isInitialViewportReady ? widget.floatingMessageAction : null;
    final showNavigation =
        widget.config.isSupportTongue && _tongueType != TongueType.none;
    if (action == null && !showNavigation) return null;
    return Positioned(
      bottom: 16,
      right: 16,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        textDirection: TextDirection.ltr,
        children: [
          if (action != null)
            IgnorePointer(ignoring: widget.config.previewOnly, child: action),
          if (action != null && showNavigation) const SizedBox(height: 12),
          if (showNavigation)
            MessageTongueWidget(
              tongueState: TongueState(
                type: _tongueType,
                newMessageCount: _newMessageCount,
                atMentionText: _remainingAtInfoList.isEmpty
                    ? _atMentionText
                    : '有${_remainingAtInfoList.length}条@你',
                atMessageSeq: _atMessageSeq,
                isLoading: _navigationState is _NavToAtMention ||
                    _navigationState is _NavReloadingLatest,
              ),
              onTap: _onTongueTap,
              backToLatestText: _atomicLocale.backToLatest,
              newMessageCountText: (count) =>
                  _atomicLocale.newMessageCount(count),
              backToQuoteText: _atomicLocale.backToQuotePosition,
            ),
        ],
      ),
    );
  }

  /// 只在当前列表空闲且连接可用时接管本次恢复事件。
  bool get _canRefreshAfterReconnect =>
      _reconnectRefreshPending &&
      !widget.connectionUnavailable &&
      !_refreshingAfterReconnect &&
      !isLoading &&
      !_isLoadingNewer &&
      _navigationState is _NavIdle;

  /// 重连补拉复用已有列表和锚点，失败时继续显示断网前的消息。
  Future<void> _refreshAfterReconnect() async {
    if (!mounted || !_canRefreshAfterReconnect) return;
    _reconnectRefreshPending = false;
    _refreshingAfterReconnect = true;
    final anchor = selectMessageViewportAnchor(
          messages: _messages,
          positions: _itemPositionsListener.itemPositions.value,
        ) ??
        _currentViewportAnchor;
    _refreshViewportAnchor = anchor;
    try {
      if (anchor == null) {
        await _loadLatestMessages();
      } else {
        await _loadMessagesAround(anchor.message);
      }
    } on Object catch (error) {
      debugPrint('messageList, reconnect refresh failed: $error');
    } finally {
      _refreshViewportAnchor = null;
      _refreshingAfterReconnect = false;
      if (mounted) {
        // 补拉期间若再次重连，安排下一轮尝试。
        if (_reconnectRefreshPending) setState(() {});
        _scheduleOlderMessageCheck();
      }
    }
  }

  /// 只在前台当前会话提交本机的整会话已读。
  bool get _canClearUnread {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final route = ModalRoute.of(context);
    return route?.isCurrent != false &&
        route?.offstage != true &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
  }

  /// 首帧冻结旧未读提示后交给宿主，断网也允许宿主只清本机角标。
  void _scheduleOrdinaryEntryRead() {
    if (widget.config.onClearOrdinaryUnread == null ||
        _ordinaryEntryRead ||
        _ordinaryEntryReadPending) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_canClearUnread ||
          _ordinaryEntryRead ||
          _ordinaryEntryReadPending) {
        return;
      }
      unawaited(_submitOrdinaryEntryRead());
    });
  }

  /// 宿主成功后视为本次进场已提交，后续重进由新窗口重新判断。
  Future<void> _submitOrdinaryEntryRead() async {
    final clear = widget.config.onClearOrdinaryUnread;
    if (clear == null) return;
    _ordinaryEntryReadPending = true;
    try {
      _ordinaryEntryRead = await clear(List.unmodifiable(_remainingAtInfoList));
    } finally {
      _ordinaryEntryReadPending = false;
    }
  }

  /// 有待查看的提及时暂缓清未读，避免本机提前推进所有设备的群已读序号。
  void _clearUnreadCount() {
    if (!_canClearUnread) return;
    final clear = widget.config.onClearOrdinaryUnread;
    if (clear != null) {
      // 宿主统一保存提及；首次普通清零未确认时先由进场请求处理。
      if (_ordinaryEntryRead) {
        unawaited(clear(List.unmodifiable(_remainingAtInfoList)));
      }
      return;
    }
    if (widget.groupMentionConversations != null &&
        _remainingAtInfoList.isNotEmpty) {
      _deferredUnreadClear ??= _clearUnreadCount;
      return;
    }
    ConversationListStore conversationListStore =
        ConversationListStore.create();
    conversationListStore.clearConversationUnreadCount(
        conversationID: widget.conversationID);
  }

  /// 提及处理完后补交一次暂缓操作，页面被覆盖时等到再次可见。
  void _flushDeferredUnreadClear() {
    final clear = _deferredUnreadClear;
    if (clear == null || _remainingAtInfoList.isNotEmpty || !_canClearUnread) {
      return;
    }
    _deferredUnreadClear = null;
    clear();
  }

  // ==================== Tongue (小舌头) ====================

  /// 会话监听只随在线群聊窗口存在，数据源切换时解除旧绑定。
  void _listenForGroupMentionReads(
    ValueListenable<List<ConversationInfo>>? previous,
  ) {
    previous?.removeListener(_syncGroupMentionRead);
    final current = widget.groupMentionConversations;
    if (current == null && widget.config.onClearOrdinaryUnread == null) {
      _mentionLifecycle?.dispose();
      _mentionLifecycle = null;
      _deferredUnreadClear = null;
      return;
    }
    current?.addListener(_syncGroupMentionRead);
    _mentionLifecycle ??= AppLifecycleListener(
      onResume: () {
        _flushDeferredUnreadClear();
        _scheduleOrdinaryEntryRead();
      },
    );
    _syncGroupMentionRead();
  }

  /// 仅将当前群尚未同步已读的有效提及加入跳转队列。
  void _queueIncomingMention(MessageInfo message) {
    final sequence = message.sequence;
    if (message.conversationType != ConversationType.group ||
        message.isSentBySelf ||
        sequence == null ||
        sequence <= _groupMentionReadSequence ||
        widget.config.groupMentionReadSequences.contains(sequence) ||
        _remainingAtInfoList.any((item) => item.msgSeq == sequence)) {
      return;
    }
    final atType = resolveGroupAtType(
      message.atUserList,
      LoginStore.shared.loginState.loginUserInfo?.userID,
    );
    if (atType == null) return;
    _remainingAtInfoList.add(GroupAtInfo(msgSeq: sequence, atType: atType));
    _remainingAtInfoList.sort((a, b) => a.msgSeq.compareTo(b.msgSeq));
    _activateAtMentionTongueIfNeeded();
  }

  /// 跟随同账号的群已读序号，仅移除已覆盖的提及，保留较新的原有跳转目标。
  void _syncGroupMentionRead() {
    // 宿主管理的提及只能按原消息逐条扣减，普通清零也会推进 SDK 群序号。
    if (widget.config.onGroupMentionsRead != null) return;
    final conversation = widget.groupMentionConversations?.value
        .where((item) => item.conversationID == widget.conversationID)
        .firstOrNull;
    // AtomicX 5.0.2 的公开会话字段没有已读序号，需从保留的 SDK 会话读取。
    // ignore: invalid_use_of_internal_member
    final sequence = conversation?.rawConversation?.groupReadSequence ?? 0;
    if (sequence <= _groupMentionReadSequence) return;
    _groupMentionReadSequence = sequence;
    final count = _remainingAtInfoList.length;
    _remainingAtInfoList.removeWhere((item) => item.msgSeq <= sequence);
    if (_remainingAtInfoList.length == count) return;
    if (_isInitialLoad) {
      // 首屏还未就绪时只更新初始跳转目标，等布局完成再显示浮动按钮。
      _atMessageSeq = _remainingAtInfoList.firstOrNull?.msgSeq;
      _pendingAtType = _remainingAtInfoList.firstOrNull?.atType;
    } else {
      _activateAtMentionTongueIfNeeded();
    }
  }

  /// 消费当前前台聊天中实际看到的提及，屏外和后台消息继续保留。
  void _consumeVisibleMention(int sequence) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (ModalRoute.of(context)?.isCurrent == false ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
      return;
    }
    if (!_remainingAtInfoList.any((info) => info.msgSeq == sequence)) return;
    final report = widget.config.onGroupMentionsRead;
    if (widget.config.onClearOrdinaryUnread != null && report != null) {
      report({sequence});
      return;
    }
    _remainingAtInfoList.removeWhere((info) => info.msgSeq == sequence);
    _activateAtMentionTongueIfNeeded();
  }

  /// 撤回只移除仍未消费的提及，避免与 SDK 回调重复扣减。
  void _removeRevokedMention(String id) {
    final sequence =
        _messages.where((item) => item.msgID == id).firstOrNull?.sequence;
    if (!mounted ||
        sequence == null ||
        !_remainingAtInfoList.any((item) => item.msgSeq == sequence)) return;
    final report = widget.config.onGroupMentionsRead;
    if (widget.config.onClearOrdinaryUnread != null && report != null) {
      // 已撤回的提及不再有跳转目标，仍按原序号更新持久化提醒。
      report({sequence});
      return;
    }
    _remainingAtInfoList.removeWhere((item) => item.msgSeq == sequence);
    _activateAtMentionTongueIfNeeded();
  }

  /// 只处理当前前台视口已完成布局的提及，保留仍在屏外的条目。
  void _consumeVisibleMentions(Iterable<ItemPosition> positions) {
    if (!mounted ||
        !widget.conversationID.startsWith(groupConversationIDPrefix) ||
        (_remainingAtInfoList.isEmpty &&
            widget.config.onGroupMentionsRead == null) ||
        ModalRoute.of(context)?.isCurrent == false ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      return;
    }
    final pending = _remainingAtInfoList.map((item) => item.msgSeq).toSet();
    final currentUserId = LoginStore.shared.loginState.loginUserInfo?.userID;
    final visible = <int>{};
    // 布局缓存也会报告屏外条目，按实际裁切后的可见比例确认已读。
    for (final position in positions) {
      if (position.index < 0 || position.index >= _messages.length) continue;
      final start = position.itemLeadingEdge;
      final end = position.itemTrailingEdge;
      final height = (end - start).clamp(0.0, 1.0);
      final clipped = end.clamp(0.0, 1.0) - start.clamp(0.0, 1.0);
      final message = _messages[position.index];
      final sequence = message.sequence;
      if (sequence != null &&
          sequence > _groupMentionReadSequence &&
          height > 0 &&
          clipped >= height * 0.8 &&
          !widget.config.groupMentionReadSequences.contains(sequence) &&
          (pending.contains(sequence) ||
              (widget.config.onClearOrdinaryUnread == null &&
                  !message.isSentBySelf &&
                  resolveGroupAtType(message.atUserList, currentUserId) !=
                      null))) {
        visible.add(sequence);
      }
    }
    if (visible.isEmpty) return;
    // 先更新本地提示，宿主收到本批已读后可以同步其他设备。
    if (widget.config.onClearOrdinaryUnread == null &&
        visible.any(pending.contains)) {
      _remainingAtInfoList.removeWhere((info) => visible.contains(info.msgSeq));
      _activateAtMentionTongueIfNeeded();
    }
    widget.config.onGroupMentionsRead?.call(visible);
  }

  /// 缓存入场时确认的提及，列表布局完成后才开放跳转。
  void _initAtMentionTongue() {
    _mergeEntryMentions();
    if (_remainingAtInfoList.isEmpty) return;

    // 最早的提及作为首次跳转目标，后续按同一顺序消费。
    final oldest = _remainingAtInfoList.first;
    _atMessageSeq = oldest.msgSeq;

    // Store atType for later text resolution
    //
    // 存储 atType 以备后续文本解析
    _pendingAtType = oldest.atType;
  }

  /// 恢复和补查可能重复交付同一条提及，只合并尚未确认的序号。
  bool _mergeEntryMentions() {
    final pending = {
      for (final item in _remainingAtInfoList) item.msgSeq: item
    };
    final previous = pending.length;
    for (final item in [
      ...?widget.groupAtInfoList,
      ...widget.config.retainedGroupMentions,
    ]) {
      if (item.msgSeq > 0 &&
          !widget.config.groupMentionReadSequences.contains(item.msgSeq)) {
        pending.putIfAbsent(item.msgSeq, () => item);
      }
    }
    if (pending.length == previous) return false;
    _remainingAtInfoList = pending.values.toList()
      ..sort((a, b) => a.msgSeq.compareTo(b.msgSeq));
    return true;
  }

  /// 恢复已有视口的未读提示，或登记本次入场的首屏未读批次。
  void _initUnreadTongue() {
    if (!widget.config.isSupportTongue) return;
    if (widget.locateMessage != null) return;

    final snapshot = _restoreViewportSnapshot;
    if (snapshot != null) {
      // 恢复位置时保留两侧尚未浏览的消息；离开后新增的未读只会出现在当前锚点下方。
      _unreadTongueCount = snapshot.unreadAboveCount;
      _newMessageCount = snapshot.unreadBelowCount + widget.initialUnreadCount;
      _restoredUnreadSequence = snapshot.oldestUnreadSequence;
      _viewedUnreadMinSequence = snapshot.viewedUnreadMinSequence;
      _viewedUnreadMaxSequence = snapshot.viewedUnreadMaxSequence;
      _unreadTongueType =
          _unreadTongueCount > 0 ? TongueType.unreadMessages : TongueType.none;
      _showEntryUnreadDivider = _unreadTongueCount > 0;
      _tongueType =
          _newMessageCount > 0 ? TongueType.newMessages : TongueType.none;
      return;
    }

    // 普通单聊和群聊共用入口。通知、只读预览和选择历史不创建单聊未读分界。
    final isDirectEntry = widget.conversationID.startsWith('c2c_') &&
        widget.startAtLatest &&
        widget.initialSelection == null &&
        !widget.config.isAnnouncementConversation &&
        !widget.config.previewOnly;
    if (!_isGroupConversation && !isDirectEntry) return;
    if (widget.initialUnreadCount <= 0) {
      if (widget.startAtLatest && widget.initialSelection == null) {
        _entryUnreadProgressCache.remove(_viewportAnchorKey);
      }
      return;
    }

    _initialUnreadCount = widget.initialUnreadCount;
    _entryUnreadTotal = _initialUnreadCount;
    // 单聊没有群已读序号，使用实际来信条数定位，不按消息时间或序号推算。
    final readSequence =
        _isGroupConversation ? widget.initialGroupReadSequence : null;
    if (readSequence != null && readSequence > 0) {
      _entryGroupReadSequence = readSequence;
    }
    _pendingUnreadCheck = true;
  }

  /// Check if unread messages exceed visible count; if so, show unread tongue.
  /// Called after messages are loaded and layout is settled.
  /// Tongue is NOT shown until this check confirms it's needed (avoids flash).
  ///
  /// 检查未读消息是否超过可见数量；如果是，则显示未读气泡。在消息加载完成并布局稳定后调用。气泡不会显示，直到此检查确认需要（避免闪烁）
  void _scheduleUnreadTongueVisibilityCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _checkUnreadTongueVisibility();
      });
    });
  }

  /// 首屏同时确定右上提醒与分割线，提及队列沿用各自的跳转状态。
  void _checkUnreadTongueVisibility() {
    if (!_pendingUnreadCheck) return;
    _pendingUnreadCheck = false;

    // 原始末条即使被隐藏也能锚定入场区间，后续实时来信不能补入旧批次。
    final newest = _messageListStore.state.messageList.value.lastOrNull ??
        _messages.firstOrNull;
    if (newest != null) {
      final reuseProgress = widget.config.onClearOrdinaryUnread == null &&
          widget.startAtLatest &&
          widget.initialSelection == null;
      final previous =
          reuseProgress ? _entryUnreadProgressCache[_viewportAnchorKey] : null;
      final progress = previous != null &&
              previous.newestMessageId == newest.msgID &&
              previous.initialCount == _initialUnreadCount
          ? previous
          : (
              newestMessageId: newest.msgID,
              initialCount: _initialUnreadCount,
              seenMessageIds: <String>{},
            );
      _entryUnreadProgress = progress;
      _refreshEntryUnread(initial: true);
      if (reuseProgress) {
        _entryUnreadProgressCache[_viewportAnchorKey] = progress;
      }
    }

    final positions = _itemPositionsListener.itemPositions.value;
    final progress = _entryUnreadProgress;
    final remainingUnreadCount = progress == null
        ? _initialUnreadCount
        : _remainingEntryUnread(progress, positions);
    if (remainingUnreadCount <= 0) return;

    // 当前未读边界属于入场批次，开启提示后便独立于剩余条数。
    setState(() {
      _unreadTongueCount = remainingUnreadCount;
      _unreadTongueType = TongueType.unreadMessages;
      _showEntryUnreadDivider = true;
    });
  }

  /// 群聊实时计数复用收包时已解析的通知，独立于入场批次。
  bool _isRealtimeNotice(MessageInfo message, ConversationNotice? notice,
          StickyMessageEvent? sticky) =>
      notice != null ||
      sticky != null ||
      message.messageType == MessageType.tips ||
      message.status == MessageStatus.revoked;

  /// AtomicX 的公开消息模型未暴露本机已读和排除未读标记，缺失时不推断已读。
  ({bool? read, bool excluded}) _entryReadFlags(MessageInfo message) {
    // ignore: invalid_use_of_internal_member
    final raw = message.rawMessage;
    return (
      read: raw?.isRead,
      excluded: raw?.isExcludedFromUnreadCount == true
    );
  }

  /// 排除不会占用入场未读的系统提示、己方消息和 SDK 静默消息。
  bool _canCountEntryUnread(MessageInfo message) {
    return message.msgID.isNotEmpty &&
        !message.isSentBySelf &&
        (message.status == MessageStatus.sendSuccess ||
            (_isGroupConversation &&
                message.status == MessageStatus.localImported)) &&
        !_entryReadFlags(message).excluded &&
        !_isSystemMessage(message) &&
        (message.messageType != MessageType.custom ||
            !CallingMessageDataProvider.isOwnDirectBubble(message, _viewerId));
  }

  /// 用原始历史确定未读边界，再和聊天窗口最终保留的气泡取交集。
  /// 仅在消息窗口更新时重算，滚动期间只检查进入视口的消息标识。
  void _refreshEntryUnread({bool initial = false}) {
    final progress = _entryUnreadProgress;
    if (progress == null || (!initial && _unreadTongueCount == 0)) {
      return;
    }
    final state = _messageListStore.state;
    final history = state.messageList.value;
    final start = history
        .lastIndexWhere((message) => message.msgID == progress.newestMessageId);
    // 定位到历史窗口时不能按不完整的新窗口清空旧批次。
    if (start < 0) return;
    final read = _entryGroupReadSequence;
    final visible = {for (final message in _messages) message.msgID: message};
    final ids = <String>{};
    var complete = !state.hasOlderMessages.value;
    var hasUnread = false;
    for (var i = start; i >= 0 && ids.length < _entryUnreadTotal; i--) {
      final message = history[i];
      final sequence = message.sequence;
      if (read != null && sequence != null && sequence > 0) {
        if (sequence <= read) {
          complete = true;
          break;
        }
        if (sequence == read + 1) complete = true;
      } else if (!_isGroupConversation && !message.isSentBySelf) {
        // 整会话清零后可能全部已读，仅在存在明确未读来信时采信新旧交界。
        final flags = _entryReadFlags(message);
        if (hasUnread && flags.read == true && _canCountEntryUnread(message)) {
          complete = true;
          break;
        }
        if (flags.read == false && !flags.excluded) hasUnread = true;
      }
      // 本机恢复可能已将原消息替换为撤回占位，以最终展示行的状态为准。
      final bubble = visible[message.msgID];
      if (bubble != null && _canCountEntryUnread(bubble)) {
        ids.add(message.msgID);
      }
    }
    _entryUnreadIds = ids;
    if (!complete) return;
    // 上游可能已扣除了部分系统提示，以有效行数封顶，不能按隐藏数再次相减。
    _entryUnreadTotal = ids.length;
    progress.seenMessageIds.retainAll(ids);
    if (_unreadTongueCount > 0) {
      _unreadTongueCount = _entryUnreadTotal - progress.seenMessageIds.length;
      if (_unreadTongueCount == 0) _unreadTongueType = TongueType.none;
    }
  }

  /// 同一气泡多次进入视口也只抵扣一次，未加载的旧页继续保留原有未读。
  int _remainingEntryUnread(
      _EntryUnreadProgress progress, Iterable<ItemPosition> positions) {
    final seen = progress.seenMessageIds;
    if (_canClearUnread) {
      for (final position in positions) {
        if (position.index < 0 ||
            position.index >= _messages.length ||
            position.itemLeadingEdge >= 1 ||
            position.itemTrailingEdge <= 0) {
          continue;
        }
        final id = _messages[position.index].msgID;
        if (_entryUnreadIds.contains(id)) seen.add(id);
      }
    }
    return (_entryUnreadTotal - seen.length).clamp(0, _entryUnreadTotal);
  }

  /// 从当前窗口找入场时的首条未读，渲染与右上按钮共用同一落点。
  int _findUnreadDividerIndex({bool loadedAtReadSequence = false}) {
    if (!_showEntryUnreadDivider || !widget.config.isSupportTongue) return -1;
    final loadedMessageId = _loadedUnreadMessageId;
    if (loadedMessageId != null) {
      return _messages
          .indexWhere((message) => message.msgID == loadedMessageId);
    }
    final restored = _restoredUnreadSequence;
    if (restored != null && restored > 0) {
      return _messages.indexWhere(
        (message) => message.sequence == restored && message.msgID.isNotEmpty,
      );
    }

    // 能覆盖入场区间时直接使用计数的最后一个气泡，避免借用更早的已读消息。
    if (_entryUnreadIds.isNotEmpty &&
        _entryUnreadIds.length == _entryUnreadTotal) {
      final id = _entryUnreadIds.last;
      final index = _messages.indexWhere((message) => message.msgID == id);
      if (index >= 0) return index;
    }
    if (!loadedAtReadSequence) return -1;

    // 跨页跳转可能换掉整个最新窗口，按群已读点核对首条可见来信。
    final readSequence = _entryGroupReadSequence;
    if (readSequence != null) {
      var firstUnread = -1;
      for (var index = 0; index < _messages.length; index++) {
        final message = _messages[index];
        final sequence = message.sequence;
        if (sequence == null || sequence <= 0) continue;
        if (sequence <= readSequence) return firstUnread;
        if (_canCountEntryUnread(message)) firstUnread = index;
        if (sequence == readSequence + 1) return firstUnread;
      }
      return firstUnread;
    }
    return -1;
  }

  /// 消耗刚进入视口的未读消息，确保提示数字与实际可见范围同步。
  void _consumeVisibleUnread(Iterable<ItemPosition> positions) {
    int? visibleMinSequence;
    int? visibleMaxSequence;
    for (final position in positions) {
      if (position.index < 0 || position.index >= _messages.length) continue;
      final sequence = _messages[position.index].sequence;
      if (sequence == null) continue;
      if (visibleMinSequence == null || sequence < visibleMinSequence) {
        visibleMinSequence = sequence;
      }
      if (visibleMaxSequence == null || sequence > visibleMaxSequence) {
        visibleMaxSequence = sequence;
      }
    }

    // 恢复窗口继续沿用已有序号范围；正常进入的右上计数按实际可见消息抵扣。
    final progress = _entryUnreadProgress;
    final counts = consumeUnreadInVisibleRange(
      above: progress == null ? _unreadTongueCount : 0,
      below: _newMessageCount,
      viewedMinSequence: _viewedUnreadMinSequence,
      viewedMaxSequence: _viewedUnreadMaxSequence,
      visibleMinSequence: visibleMinSequence,
      visibleMaxSequence: visibleMaxSequence,
    );
    final remainingAbove = progress != null && _unreadTongueCount > 0
        ? _remainingEntryUnread(progress, positions)
        : counts.above;
    if (remainingAbove == _unreadTongueCount &&
        counts.below == _newMessageCount &&
        counts.viewedMinSequence == _viewedUnreadMinSequence &&
        counts.viewedMaxSequence == _viewedUnreadMaxSequence) {
      return;
    }

    setState(() {
      _unreadTongueCount = remainingAbove;
      _newMessageCount = counts.below;
      _viewedUnreadMinSequence = counts.viewedMinSequence;
      _viewedUnreadMaxSequence = counts.viewedMaxSequence;
      _unreadTongueType =
          remainingAbove > 0 ? TongueType.unreadMessages : TongueType.none;
      if (counts.below > 0 &&
          _tongueType != TongueType.atMention &&
          _tongueType != TongueType.backToQuote) {
        _tongueType = TongueType.newMessages;
      } else if (counts.below == 0 && _tongueType == TongueType.newMessages) {
        _tongueType = TongueType.none;
      }
    });
  }

  GroupAtType? _pendingAtType;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 群页面被其他路由覆盖或处于隐藏页签时暂停定时回查。
    _groupCallAttributes?.setVisible(ModalRoute.isCurrentOf(context) != false &&
        TickerMode.valuesOf(context).enabled);
    _atomicLocale = AppLocalization.of(context);
    _scheduleOrdinaryEntryRead();
    if (widget.groupMentionConversations != null &&
        ModalRoute.isCurrentOf(context) != false &&
        _deferredUnreadClear != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _flushDeferredUnreadClear();
      });
    }

    // 本机查询与路由并行；首轮屏外布局和非空窗口的 SDK 刷新等入场后执行。
    if (!_initialLoadStarted && _useCompactEntryCache) {
      final route = ModalRoute.of(context);
      final animation = route?.animation;
      // Hero 预布局时路由处于离屏状态，代理动画会短暂报告已完成。
      if (animation != null &&
          (route?.offstage == true || !animation.isCompleted)) {
        _entryAnimation = animation;
        animation.addStatusListener(_onEntryStatus);
      }
    }

    // Resolve @mention text after locale is available
    //
    // 在本地化信息可用后解析 @提及 文本
    if (_pendingAtType != null) {
      _atMentionText = _getAtMentionTextForType(_pendingAtType!);
      _pendingAtType = null;
    }

    // 不再等待路由动画结束，让 SDK 本地查询与页面转场并行进行。
    _startInitialLoad();
  }

  /// 进场最后一帧完成后才发起 SDK 刷新；侧滑取消时继续等待实际的完成或退出。
  Future<bool> _waitForEntry() async {
    if (_entryAnimation == null) return true;
    final completion = _entryFinished ??= Completer<bool>();
    if (!await completion.future || !mounted) return false;
    await WidgetsBinding.instance.endOfFrame;
    return mounted;
  }

  /// 只处理可见路由的最终状态；Hero 离屏预布局的完成状态不代表入场结束。
  void _onEntryStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed &&
        status != AnimationStatus.dismissed) {
      return;
    }
    if (ModalRoute.of(context)?.offstage == true) return;
    _entryAnimation?.removeStatusListener(_onEntryStatus);
    final entered = status == AnimationStatus.completed;
    _entryFinished?.complete(entered);
    _entryFinished = null;
    if (entered && _traceEntry) {
      ChatEntryTrace.mark('list.entry_animation.end');
    }
    if (entered) _scheduleOrdinaryEntryRead();
    setState(() => _entryAnimation = null);
  }

  /// 保证依赖变化或重复构建期间只触发一次首屏加载。
  void _startInitialLoad() {
    if (_initialLoadStarted || widget.offlineMessages != null) return;
    _initialLoadStarted = true;
    _loadInitialMessages();
  }

  String _getAtMentionTextForType(GroupAtType atType) {
    switch (atType) {
      case GroupAtType.atMe:
      case GroupAtType.atAllAtMe:
        return _atomicLocale.conversationListAtMe;
      case GroupAtType.atAll:
        return _atomicLocale.conversationListAtAll;
    }
  }

  void _onTongueTap() {
    switch (_tongueType) {
      case TongueType.atMention:
        _onAtMentionTongueTap();
        break;
      case TongueType.newMessages:
      case TongueType.backToLatest:
        _onBackToLatestTongueTap();
        break;
      case TongueType.backToQuote:
        _onBackToQuoteTongueTap();
        break;
      case TongueType.none:
      case TongueType.unreadMessages:
        break;
    }
  }

  /// 加载入场分界并在窗口布局后跳转，失败时保留右上提醒供重试。
  Future<void> _onUnreadTongueTap() async {
    if (_navigationState is! _NavIdle ||
        _unreadTongueCount <= 0 ||
        isLoading ||
        _isLoadingNewer) {
      return;
    }

    final navigation = _NavToUnread();
    setState(() => _navigationState = navigation);

    // 未读目标尚未载入时占用导航权，避免视口的自动分页与跳转请求竞争。
    if (_findUnreadDividerIndex() == -1) {
      try {
        await _loadUnreadBoundary(navigation);
      } on Object catch (error) {
        debugPrint(
            'messageList, unread boundary load failed: ${error.runtimeType}');
      }
    }
    if (!mounted || !identical(_navigationState, navigation)) return;

    // 等 SDK 窗口进入列表后再跳转，确保索引不会被上一帧的列表长度截断。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_navigationState, navigation)) return;
      final targetIndex = _findUnreadDividerIndex();
      if (_unreadTongueCount <= 0 ||
          targetIndex == -1 ||
          !_itemScrollController.isAttached) {
        setState(() => _navigationState = const _NavIdle());
        return;
      }

      // 只在实际落到未读分界时转移计数。之后收到的消息不会改变本次入场边界。
      final target = _messages[targetIndex];
      setState(() {
        _newMessageCount += _unreadTongueCount - 1;
        _unreadTongueCount = 0;
        _unreadTongueType = TongueType.none;
        _viewedUnreadMinSequence = target.sequence;
        _viewedUnreadMaxSequence = target.sequence;
        if (_newMessageCount > 0) _tongueType = _computeTongueType();
      });
      debugPrint('messageList, unread divider landed, '
          'readSeq: $_entryGroupReadSequence, targetSeq: ${target.sequence}');
      _jumpToUnreadMessage(targetIndex);

      // 先让分割线布局及位置监听完成，避免落点触发更新页加载。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !identical(_navigationState, navigation)) return;
          setState(() => _navigationState = const _NavIdle());
          _activateAtMentionTongueIfNeeded();
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 优先用入场已读点双向取历史，旧数据缺少游标时沿已载入窗口向上补页。
  Future<void> _loadUnreadBoundary(_NavToUnread navigation) async {
    // 序号双向补拉只用于群聊，单聊沿原消息游标向旧页追加。
    final cursor = _isGroupConversation
        ? _entryGroupReadSequence ?? _restoredUnreadSequence
        : null;
    if (cursor != null && cursor > 0) {
      setState(() => isLoading = true);
      try {
        final loaded = await _loadMessagesAround(MessageInfo(sequence: cursor));
        if (!mounted || !identical(_navigationState, navigation) || !loaded) {
          return;
        }
        final targetIndex = _findUnreadDividerIndex(
          loadedAtReadSequence: _entryGroupReadSequence != null,
        );
        if (targetIndex >= 0) {
          _loadedUnreadMessageId = _messages[targetIndex].msgID;
        }
      } finally {
        if (mounted && identical(_navigationState, navigation)) {
          setState(() => isLoading = false);
        }
      }
      return;
    }

    // 读取失败或没有更早游标时停下，避免同一页反复请求。
    final store = _messageListStore;
    while (mounted &&
        identical(_navigationState, navigation) &&
        _findUnreadDividerIndex() == -1 &&
        store.state.hasOlderMessages.value) {
      final oldest = store.state.messageList.value.firstOrNull?.msgID;
      await _loadPreviousMessages();
      if (store.state.messageList.value.firstOrNull?.msgID == oldest) break;
    }
  }

  /// 将首条未读及其分割线移入视口，长消息按分割线位置补齐滚动距离。
  void _jumpToUnreadMessage(int index) {
    // 反向列表的锚点在气泡下方，先为气泡和其上方的分割线留出空间。
    _itemScrollController.jumpTo(index: index, alignment: 0.65);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _navigationState is! _NavToUnread) return;
      final dividerContext = _unreadDividerKey.currentContext;
      if (dividerContext == null) return;

      _revealBelowBanners(dividerContext, unreadDivider: true);
    });
  }

  /// 反向列表向历史端滚动时偏移量增加，仅补足实际遮挡，已露出的原文保持原位。
  void _revealBelowBanners(BuildContext target, {bool unreadDivider = false}) {
    final box = target.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final viewport = RenderAbstractViewport.of(box);
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final boundary = _bannerBottom(_banners.call > 0);
    if (!top.isFinite || top >= boundary) return;

    // 首条未读沿用原来的视口留白，首条历史和超长气泡均不能越过实际滚动边界。
    final position = Scrollable.of(target, axis: Axis.vertical).position;
    final visibleTop =
        unreadDivider && position.viewportDimension * 0.15 > boundary
            ? position.viewportDimension * 0.15
            : boundary;
    final offset = (position.pixels + visibleTop - top)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (offset > position.pixels) position.jumpTo(offset);
  }

  /// 将右下按钮对准剩余最早的提及，消费完后恢复普通的返回入口。
  void _activateAtMentionTongueIfNeeded() {
    final nextAt = _remainingAtInfoList.firstOrNull;
    setState(() {
      _atMessageSeq = nextAt?.msgSeq;
      _atMentionText =
          nextAt == null ? null : _getAtMentionTextForType(nextAt.atType);
      // 浏览引用原文时仍保留返回引用的入口，最新位置无需返回底部提示。
      if (_tongueType == TongueType.backToQuote) return;
      if (nextAt == null &&
          _newMessageCount == 0 &&
          isAtConversationLatest(
            isAtLoadedWindowBottom: _isUserAtBottom(),
            hasNewerMessages: _messageListStore.state.hasNewerMessages.value,
          )) {
        _tongueType = TongueType.none;
      } else {
        _tongueType = _computeTongueType();
      }
    });
    _flushDeferredUnreadClear();
  }

  void _onBackToLatestTongueTap() {
    if (_messageListStore.state.hasNewerMessages.value) {
      // Keep the tongue visible with a loading spinner while reloading.
      // The _NavReloadingLatest state is cleared inside
      // _reloadLatestMessages AFTER scrollToBottom + layout settle.
      //
      // 重新加载时保持小舌头可见并显示加载动画。_NavReloadingLatest状态在_scrollToBottom+布局稳定后在_reloadLatestMessages中清除。
      setState(() {
        _newMessageCount = 0;
        _pendingNewMessages.clear();
        _navigationState = const _NavReloadingLatest();
      });

      _reloadLatestMessages();
    } else {
      setState(() {
        _tongueType = TongueType.none;
        _newMessageCount = 0;
        _pendingNewMessages.clear();
      });
      if (_itemScrollController.isAttached && _messages.isNotEmpty) {
        _itemScrollController.jumpTo(index: 0);
      }
    }
  }

  /// Handle tap on quote preview inside a message bubble — navigate to quoted message
  ///
  /// 处理消息气泡内引用预览的点击 — 导航到被引用的消息
  void _onQuotePreviewTap(MessageInfo message, [MessageQuoteInfo? replyQuote]) {
    final quoteInfo = replyQuote ?? message.quoteInfo;
    if (quoteInfo == null || quoteInfo.msgID.isEmpty) return;

    // Capture the full source MessageInfo (not just msgID) — the reverse
    // leg in `_onBackToQuoteTongueTap` needs seq/timestamp to reload
    // around the source when the forward leg wholesale-replaced the
    // list and the source is no longer in it.
    //
    // 捕获完整的源MessageInfo（不仅仅是msgID） —
    // 在`_onBackToQuoteTongueTap`中的反向操作需要序列号/时间戳，以便在前向操作整体替换列表后重新加载源消息周围内容，而源消息可能已经不在列表中。
    _quoteReturnSource = message;

    // Search for the quoted message in current loaded list
    //
    // 在当前加载列表中搜索引用的消息
    final targetMsgID = quoteInfo.msgID;
    final targetIndex = _messages.indexWhere((msg) => msg.msgID == targetMsgID);

    debugPrint(
        'messageList, _onQuotePreviewTap, sourceMsgID: ${message.msgID}, '
        'sourceSequence: ${message.sequence}, targetMsgID: $targetMsgID, '
        'targetMsgSequence: ${quoteInfo.sequence}, '
        'targetIndex: $targetIndex, listSize: ${_messages.length}');

    if (targetIndex != -1) {
      // Found in current list - scroll to it and highlight
      //
      // 在当前列表中找到 - 滚动到它并高亮显示
      _scrollToIndexAndHighlight(targetIndex, targetMsgID);
    } else {
      // Not in current list - need to reload around the quoted message
      //
      // 当前列表中未找到 - 需要围绕引用消息重新加载
      _loadAndNavigateToQuotedMessage(quoteInfo);
    }
  }

  void _scrollToIndexAndHighlight(int index, String msgID) {
    // Check if target is already visible on screen
    //
    // 检查目标是否已在屏幕上可见
    bool isVisible = false;
    if (_itemScrollController.isAttached) {
      final positions = _itemPositionsListener.itemPositions.value;
      isVisible = positions.any((pos) => pos.index == index);
    }

    if (!isVisible && _itemScrollController.isAttached) {
      // Target not visible - scroll to it and show "back to quote" tongue
      //
      // 目标不可见 - 滚动到它并显示“返回引用”提示
      _itemScrollController.jumpTo(index: index, alignment: 0.3);
      setState(() {
        _locationHighlight.show(msgID);
        _tongueType = TongueType.backToQuote;
      });
    } else {
      // Target already visible - just highlight, no scroll, no tongue
      //
      // 目标已可见 - 只需高亮，无需滚动，无需提示
      setState(() {
        _locationHighlight.show(msgID);
      });
    }
  }

  /// Forward leg of the quote round-trip: tap on a quote preview when the
  /// quoted target isn't in the currently-loaded list. Loads around the
  /// target (Store's `_fetchTwoSideMessageList`), jumps to it, highlights
  /// it, and commits a `backToQuote` tongue so the user can round-trip
  /// back to the source.
  ///
  /// The cursor is constructed from `quoteInfo`'s msgID/seq/timestamp
  /// (without a rawMessage) — Store falls back to `lastMsgSeq`-based
  /// positioning in that case.
  ///
  /// 引用往返的前向环节：当引用目标不在当前加载的列表中时，点击引用预览。会加载目标附近的数据（Store 的 `_fetchTwoSideMessageList`），跳转到目标，高亮它，并触发一个
  /// `backToQuote` 提示，让用户可以回到源消息。
  ///
  /// 光标是根据 `quoteInfo` 的 msgID/seq/timestamp 构建的（没有 rawMessage）——在这种情况下，Store 会退回到基于 `lastMsgSeq` 的定位。
  Future<void> _loadAndNavigateToQuotedMessage(MessageQuoteInfo quoteInfo) {
    final cursorMessage = MessageInfo(
      msgID: quoteInfo.msgID,
      timestamp: quoteInfo.timestamp,
      sequence: quoteInfo.sequence,
    );
    return _loadAndNavigateToMessage(
      cursorMessage: cursorMessage,
      targetMsgID: quoteInfo.msgID,
      tongueAfter: TongueType.backToQuote,
      highlightTarget: true,
      debugLabel: 'quote-forward',
    );
  }

  /// Generic "load around a message and jump to it" routine.
  ///
  /// Both forward navigation (tap on quote preview) and reverse
  /// navigation (tap on backToQuote tongue when the source got
  /// wholesale-replaced out of the list) feed through here. The two
  /// callers differ only in:
  ///   - which message is the navigation target (quoted target vs. the
  ///     source message of the quote round-trip), and
  ///   - what tongue to commit when the landing branch runs in
  ///     `_onMessageListStateChanged`.
  ///
  /// 通用的“加载某条消息附近的数据并跳转到它”的流程。
  ///
  /// 前向导航（点击引用预览）和反向导航（当来源消息在列表中被批量替换时点击 backToQuote 按钮）都会通过这里。两个调用者的不同之处仅在于：- 导航目标消息是哪条（引用的目标消息 vs.
  /// 引用往返的来源消息），以及 - 当落地分支在 `_onMessageListStateChanged` 里运行时要提交哪个按钮。
  Future<void> _loadAndNavigateToMessage({
    required MessageInfo cursorMessage,
    required String targetMsgID,
    required TongueType tongueAfter,
    required bool highlightTarget,
    String debugLabel = 'message',
    MessageInfo? searchTarget,
  }) async {
    debugPrint('messageList, _loadAndNavigateToMessage [$debugLabel], '
        'targetMsgID: $targetMsgID, '
        'seq: ${cursorMessage.sequence}, '
        'ts: ${cursorMessage.timestamp}, '
        'tongueAfter: $tongueAfter, '
        'highlight: $highlightTarget');

    // Enter "quote navigation in progress" state. The actual
    // setState/jumpTo/tongue work happens inside `_onMessageListStateChanged`
    // (the `_NavToQuotedMessage` case) when the Store fires
    // notifyListeners — same atomic-frame pattern as _NavToAtMention /
    // _NavToUnread.
    //
    // 进入“引用导航进行中”状态。实际的 setState/jumpTo/按钮操作是在 `_onMessageListStateChanged` 里面发生的（`_NavToQuotedMessage`
    // 情况），当 Store 触发 notifyListeners 时 —— 跟 _NavToAtMention 的原子帧模式一样。
    setState(() {
      _navigationState = _NavToQuotedMessage(
          targetMsgID, tongueAfter, highlightTarget, searchTarget);
      isLoading = true;
    });

    final option = MessageLoadOption(
      messageListType: MessageListType.history,
      cursor: cursorMessage,
      direction: MessageLoadDirection.both,
    );

    final result = await _loadSdkWindow(option);
    if (searchTarget != null &&
        mounted &&
        (!result.isSuccess || _findLocatedMessageIndex(searchTarget) == -1)) {
      // 明确失败或窗口里缺少原消息时，不能让跳转停留在加载状态。
      setState(() {
        isLoading = false;
        _navigationState = const _NavIdle();
      });
      Toast.error(context, '跳转失败，请稍后重试');
    }

    // Defer exiting the nav state by two frames so the scroll listener
    // that fires off the back of our synchronous jumpTo has settled
    // before _scrollListener / _updateTongueState are allowed to react
    // again. Mirrors the _NavToAtMention / _NavToUnread tail.
    //
    // 将退出导航状态的操作延迟两帧，以便在 _scrollListener / _updateTongueState 可以再次响应之前，触发我们同步 jumpTo 后的滚动监听器有时间稳定下来。对应
    // _NavToAtMention / _NavToUnread 的尾部操作。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _navigationState is _NavToQuotedMessage) {
          setState(() {
            _navigationState = const _NavIdle();
          });
        }
      });
    });
  }

  /// Handle tap on "back to quote position" tongue.
  ///
  /// Reverse leg of the quote round-trip: jump back to the source
  /// message whose quote preview the user tapped earlier.
  ///
  /// If the forward leg had to wholesale-reload the list around the
  /// quoted target (because the target wasn't in the loaded page),
  /// the source itself has been evicted — the previous implementation
  /// fell through to `_reloadLatestMessages()` here, which is the
  /// reported bug: tapping "back to quote" was silently jumping the
  /// user to the latest page instead of returning them to where they
  /// had tapped. Fix: when the source isn't in the current list,
  /// load around it the same way the forward leg loads around the
  /// quoted target, but pass `tongueAfter: TongueType.none` so we
  /// don't chain a second backToQuote tongue off the back-navigation.
  ///
  /// 处理点击“返回引用位置”提示的操作。
  ///
  /// 引用往返的逆向操作：跳回用户之前点击引用预览的源消息。
  ///
  /// 引用的目标（因为目标不在已加载的页面中），源本身已被驱逐——之前的实现会回退到这里的 `_reloadLatestMessages()`，这就是报告的
  /// bug：点击“返回引用”会悄悄地将用户跳到最新页面，而不是返回到他们点击的位置。修复方法：当源不在当前列表中时，像前向加载引用目标那样加载它周围的内容，但传入 `tongueAfter:
  /// TongueType.none`，这样我们就不会在后退导航上 chaining 第二个 backToQuote tongue。
  void _onBackToQuoteTongueTap() {
    final returnSource = _quoteReturnSource;
    _quoteReturnSource = null;
    if (returnSource == null) return;

    final returnMsgID = returnSource.msgID;
    if (returnMsgID == null || returnMsgID.isEmpty) {
      setState(() {
        _tongueType = _computeTongueType();
      });
      return;
    }

    final returnIndex = _messages.indexWhere((msg) => msg.msgID == returnMsgID);
    if (returnIndex != -1 && _itemScrollController.isAttached) {
      _itemScrollController.jumpTo(index: returnIndex, alignment: 0.3);
      // Tongue decision is split into "position-agnostic" and
      // "position-sensitive":
      //   - atMention / newMessages depend only on app state, so commit
      //     them here.
      //   - backToLatest depends on whether the post-jumpTo position
      //     is at the bottom — info we don't have until the next
      //     layout. Committing backToLatest here when the source
      //     happens to be the latest message would produce a visible
      //     1-frame "回到最新位置" flash before _updateTongueState
      //     (isAtBottom branch) wipes it. So coerce backToLatest → none
      //     and let the listener materialise it next frame if needed.
      //
      // 小舌头决策拆分为“与位置无关”和
      //
      // - atMention / newMessages 只依赖于应用状态，所以在这里提交它们。- backToLatest
      // 依赖于跳到某个位置后是否在底部——这个信息要到下一个布局才知道。如果在源消息恰好是最新消息时在这里提交 backToLatest，会产生可见的
      //
      // （isAtBottom 分支）会覆盖它。所以强制 backToLatest → none，让监听器在下一个帧里根据需要再实现它。
      setState(() {
        final derived = _computeTongueType();
        _tongueType =
            derived == TongueType.backToLatest ? TongueType.none : derived;
      });
      return;
    }

    // 源消息已离开当前窗口时加载其附近记录，往返结束后沿用普通消息背景。
    _loadAndNavigateToMessage(
      cursorMessage: returnSource,
      targetMsgID: returnMsgID,
      tongueAfter: TongueType.none,
      highlightTarget: false,
      debugLabel: 'quote-back',
    );
  }

  /// 重查会话最新一页，SDK 异常时释放分页状态并保留可用消息。
  Future<void> _reloadLatestMessages() async {
    setState(() {
      isLoading = true;
    });

    try {
      await _loadLatestMessages();
    } on Object catch (error) {
      debugPrint('messageList, reload latest failed: $error');
    }

    if (mounted) {
      setState(() {
        isLoading = false;
      });
      // Use a Completer so we can await the scroll + layout settling.
      // Frame 1: jumpTo executes the scroll.
      // Frame 2: layout completes, itemPositions are updated.
      // Only then is it safe to exit _NavReloadingLatest and hide the tongue.
      //
      // 使用 Completer，这样我们就可以等待滚动和布局稳定。第1帧：jumpTo 执行滚动。第2帧：布局完成，itemPositions 更新。只有这样才能安全退出
      // _NavReloadingLatest 并隐藏提示。
      final completer = Completer<void>();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_itemScrollController.isAttached && _messages.isNotEmpty) {
          _itemScrollController.jumpTo(index: 0);
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _navigationState is _NavReloadingLatest) {
            setState(() {
              _navigationState = const _NavIdle();
              _tongueType = TongueType.none;
            });
          }
          completer.complete();
        });
      });
      await completer.future;
    }
  }

  /// 定位当前提及；两个提示共用消息窗口，同时只处理一次跳转。
  Future<void> _onAtMentionTongueTap() async {
    if (_navigationState is! _NavIdle ||
        _atMessageSeq == null ||
        _remainingAtInfoList.isEmpty) {
      return;
    }

    final targetSeq = _atMessageSeq!;
    debugPrint(
        'messageList, _onAtMentionTongueTap, targetSeq: $targetSeq, messagesCount: ${_messages.length}');

    // 优先匹配当前窗口，只有缺少该序列号时才回查历史。
    final targetIndex =
        _messages.indexWhere((message) => message.sequence == targetSeq);

    if (targetIndex != -1) {
      final targetMessage = _messages[targetIndex];
      if (targetMessage.msgID.isEmpty) return;
      // 布局缓存也会报告屏外消息，只有实际完整可见时才省略滚动。
      final positions = _itemPositionsListener.itemPositions.value;
      final isVisible = positions.any((pos) =>
          pos.index == targetIndex &&
          pos.itemLeadingEdge >= 0 &&
          pos.itemTrailingEdge <= 1);
      if (!isVisible && _itemScrollController.isAttached) {
        _itemScrollController.jumpTo(index: targetIndex, alignment: 0.3);
      }
      setState(() {
        _locationHighlight.show(targetMessage.msgID);
      });
    } else {
      // Message not in current list, reload around the target seq.
      // Enter _NavToAtMention(targetSeq) so the _onMessageListStateChanged
      // switch handles messages / scroll / highlight atomically.
      //
      // 消息不在当前列表中，重新加载目标 seq 附近的内容。进入 _NavToAtMention(targetSeq) ，从而触发 _onMessageListStateChanged
      debugPrint(
          'messageList, _onAtMentionTongueTap, message NOT in list, will fetchMessageList for seq: $targetSeq');
      setState(() {
        _navigationState = _NavToAtMention(targetSeq);
        isLoading = true;
      });

      final atCursorMsg = MessageInfo(sequence: targetSeq);
      final option = MessageLoadOption()
        ..cursor = atCursorMsg
        ..direction = MessageLoadDirection.both
        ..pageCount = 20;

      try {
        final loaded = await _loadSdkWindow(option);
        if (!loaded.isSuccess && mounted) {
          setState(() {
            isLoading = false;
            _navigationState = const _NavIdle();
          });
        }
      } on Object {
        // 回查失败保留未读提及，允许用户再次点击同一条。
        if (mounted) {
          setState(() {
            isLoading = false;
            _navigationState = const _NavIdle();
          });
        }
      }
    }

    // 先让跳转后的布局和位置监听完成，避免在提及落点触发自动分页。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.ensureVisualUpdate();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_navigationState is _NavToAtMention) {
          setState(() {
            _navigationState = const _NavIdle();
          });
        }
        _consumeVisibleMentions(_itemPositionsListener.itemPositions.value);
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // ==================== Multi-select mode ====================
  //
  // ==================== 多选模式 ====================

  /// 以零条选择进入多选模式，只有用户后续点击消息才改变选中集合。
  void enterMultiSelectMode() {
    setState(() {
      _isMultiSelectMode = true;
      _selectedMessageIDs.clear();
    });
    _notifyMultiSelectModeChanged();
  }

  /// Exit multi-select mode
  ///
  /// 退出多选模式
  void exitMultiSelectMode() {
    setState(() {
      _isMultiSelectMode = false;
      _selectedMessageIDs.clear();
    });
    _notifyMultiSelectModeChanged();
  }

  /// 单条勾选共享产品上限和提醒消息边界，反选仍允许立即执行。
  void toggleMessageSelection(MessageInfo message) {
    final next = toggleChatMessageSelection(_selectedMessageIDs, message);
    if (next.limited) {
      AppToast.show('最多选择100条消息');
      return;
    }
    setState(() {
      _selectedMessageIDs
        ..clear()
        ..addAll(next.ids);
    });
    _notifyMultiSelectModeChanged();
  }

  /// 按分隔线实测位置补选；跨线消息不新增选中，已有选择保持不变。
  void selectMessagesBelow(double boundaryGlobalY) {
    if (!boundaryGlobalY.isFinite || !_isMultiSelectMode) return;
    final below = <String>{};
    // 直接读取已布局的消息正文边界，避免反向列表、时间标签和行间距干扰判断。
    void collect(Element element) {
      if (element.widget case MessageItem item) {
        final box = element.findRenderObject();
        if (box is RenderBox &&
            box.hasSize &&
            box.localToGlobal(Offset.zero).dy >= boundaryGlobalY) {
          below.add(item.message.msgID);
        }
        return;
      }
      element.visitChildren(collect);
    }

    (context as Element).visitChildren(collect);
    // 反向窗口索引越大越旧，从线下最旧的一条起补选到最新端；无实测候选时不全选。
    final topIndex =
        _messages.lastIndexWhere((message) => below.contains(message.msgID));
    if (topIndex < 0) return;
    final next = selectChatMessagesBelow(
        _selectedMessageIDs, _messages.take(topIndex + 1).toList().reversed);
    setState(() {
      _selectedMessageIDs
        ..clear()
        ..addAll(next.ids);
    });
    _notifyMultiSelectModeChanged();
    if (next.limited) AppToast.show('最多选择100条消息');
  }

  /// Check if message is selected
  ///
  /// 检查消息是否被选中
  bool isMessageSelected(MessageInfo message) {
    return message.msgID != null && _selectedMessageIDs.contains(message.msgID);
  }

  /// Notify multi-select mode change
  ///
  /// 通知多选模式变化
  void _notifyMultiSelectModeChanged() {
    widget.onMultiSelectModeChanged
        ?.call(_isMultiSelectMode, _selectedMessageIDs.length);

    // Notify full state
    //
    // 通知完整状态
    if (_isMultiSelectMode) {
      widget.onMultiSelectStateChanged?.call(MultiSelectState(
        isActive: true,
        selectedCount: _selectedMessageIDs.length,
        onCancel: exitMultiSelectMode,
        onDelete: deleteSelectedMessages,
        onForward: forwardSelectedMessages,
        onMergedForward: (context) =>
            forwardSelectedMessages(context, forwardType: ForwardType.merged),
        onSeparateForward: (context) =>
            forwardSelectedMessages(context, forwardType: ForwardType.separate),
        onSelectBelow: selectMessagesBelow,
        selectedMessages: _selectedInChatOrder,
      ));
    } else {
      widget.onMultiSelectStateChanged?.call(null);
    }
  }

  /// 确认后只清理实际删除的消息，并同步移除首屏本地候选。
  Future<void> deleteSelectedMessages() async {
    if (_selectedMessageIDs.isEmpty) return;

    // 确认前不触发删除，取消保留原选择集合。
    AtomicAlertDialog.showWithConfig(
      context,
      config: AlertDialogConfig(
        content: _atomicLocale.deleteMessagesConfirmTip,
        cancelConfig: ButtonConfig(text: _atomicLocale.cancel),
        confirmConfig: ButtonConfig(
          text: _atomicLocale.confirm,
          type: TextColorPreset.red,
          onClick: () async {
            // 旧选择集合也要重新校验，临时上传和操作提示不能提交给 SDK 删除。
            final messagesToDelete = _messages
                .where((message) => _selectedMessageIDs.contains(message.msgID))
                .where(canSelectChatMessage)
                .toList();
            final localDelete = widget.config.localDeleteHandler;
            if (localDelete != null) {
              final deleted = await localDelete(messagesToDelete);
              if (!mounted) return;
              if (widget.localMessagesLoader != null) {
                _localWindow.delete(deleted);
                _onMessageListStateChanged();
              }
              widget.onMessagesDeleted?.call(deleted);
              if (deleted.length == messagesToDelete.length) {
                exitMultiSelectMode();
              }
              return;
            }
            final result = await _messageListStore.deleteMessages(
                messageList: messagesToDelete);
            if (result.isSuccess) {
              final ids =
                  messagesToDelete.map((message) => message.msgID).toList();
              if (widget.localMessagesLoader != null) {
                _localWindow.delete(ids);
                if (mounted) _onMessageListStateChanged();
              }
              widget.onMessagesDeleted?.call(ids);
            }
            exitMultiSelectMode();
          },
        ),
      ),
    );
  }

  /// 宿主转发成功后才退出多选；取消和失败保留仍有效的消息，允许继续操作。
  Future<void> forwardSelectedMessages(BuildContext context,
      {ForwardType? forwardType}) async {
    if (_selectedMessageIDs.isEmpty) return;

    // 列表内部最新在前，提交前反转为原始时间顺序，不采用用户点击勾选的顺序。
    final messages = _selectedInChatOrder();

    if (widget.config.forwardHandler != null) {
      final type =
          forwardType ?? await ForwardService.showForwardTypeSelector(context);
      if (type == null || !context.mounted) return;
      final success = await ForwardService.forwardMessagesWithType(
          context: context,
          messages: messages,
          messageListStore: _messageListStore,
          config: widget.config,
          forwardType: type,
          sourceConversationID: widget.conversationID);
      if (success && mounted) exitMultiSelectMode();
      return;
    }

    // 1. Validate message status first (don't exit multi-select if failed)
    //
    // 1. 先验证消息状态（如果失败，不退出多选）
    final statusError =
        ForwardService.validateMessagesStatus(context, messages);
    if (statusError != null) {
      Toast.error(context, statusError);
      return;
    }

    // 2. Select forward type
    //
    // 2. 选择转发类型
    forwardType ??= await ForwardService.showForwardTypeSelector(context);
    if (forwardType == null || !context.mounted) {
      return;
    }

    // 3. Validate separate forward limit (don't exit multi-select if failed)
    //
    // 3. 验证单独转发限制（如果失败，不退出多选）
    final limitError = ForwardService.validateSeparateForwardLimit(
        context, messages, forwardType);
    if (limitError != null) {
      Toast.error(context, limitError);
      return;
    }

    // 4. Exit multi-select mode before showing target selector
    //
    // 4. 在显示目标选择器前退出多选模式
    exitMultiSelectMode();

    // 5. Continue with forward flow (target selection and execution)
    //
    // 5. 继续进行转发流程（目标选择和执行）
    ForwardService.forwardMessagesWithType(
      context: context,
      messages: messages,
      messageListStore: _messageListStore,
      config: widget.config,
      forwardType: forwardType,
      sourceConversationID: widget.conversationID,
    );
  }

  // ==================== Multi-select mode end ====================
  //
  // ==================== 多选模式结束 ====================

  bool _isSystemMessage(MessageInfo message) {
    if (message.messageType == MessageType.tips) {
      return true;
    }

    if (message.status == MessageStatus.revoked) {
      return true;
    }

    if (MessageUtil.isSystemStyleCustomMessagePayload(message, context)) {
      return true;
    }

    return false;
  }

  /// 按展示时间计算分隔条，隐藏行和撤回提示不单独占用时间分组。
  String? _getMessageTimeString(int index) {
    if (index < 0 || index >= _messages.length) return null;

    final message = _messages[index];

    // 撤回提示直接嵌入原消息位置，不再为该行单独生成时间分隔符。
    if (widget.conversationID.startsWith('c2c_') &&
        message.status == MessageStatus.revoked) {
      return null;
    }

    // Skip time display for system messages when they are hidden
    //
    // 当系统消息被隐藏时跳过时间显示
    if (!widget.config.isShowSystemMessage && _isSystemMessage(message)) {
      return null;
    }

    // 文件完成和通话结束后沿用原气泡时间，避免分隔条随着 SDK 发送时刻跳动。
    final timestamp = _displayTimestamp(message);
    // 未知时间不占用分隔条的高度。
    if (timestamp == null || timestamp <= 0) return null;
    if (index == _messages.length - 1) {
      return _getTimeString(timestamp);
    }

    // Find the previous message, skipping system messages if they are hidden
    //
    // 找到上一条消息，如果系统消息被隐藏就跳过它们
    int prevIndex = index + 1;
    MessageInfo? prevMessage;

    while (prevIndex < _messages.length) {
      final candidate = _messages[prevIndex];

      // 静默控制包始终不可见，不能影响相邻可见消息的时间分组。
      if (StickyMessageEvent.fromMessage(candidate)?.isControl == true ||
          (!widget.config.isShowSystemMessage && _isSystemMessage(candidate))) {
        prevIndex++;
        continue;
      }

      prevMessage = candidate;
      break;
    }

    // If no valid previous message found, show time for this message
    if (prevMessage == null) {
      return _getTimeString(timestamp);
    }

    final timeInterval =
        _getIntervalSeconds(timestamp, _displayTimestamp(prevMessage) ?? 0);
    if (timeInterval > _messageAggregationTime) {
      return _getTimeString(timestamp);
    }

    return null;
  }

  int _getIntervalSeconds(int timestamp1, int timestamp2) {
    return (timestamp2 - timestamp1).abs();
  }

  String _getTimeString(int timestamp) =>
      MessageUtil.formatMessageTime(timestamp, context);

  /// 本次登录没有参会证据时，从已加载的同群同场历史恢复重入资格。
  String? _groupCallHistoryParticipant(String groupId,
      GroupCallBannerData? data, CallMessageDeviceState? deviceState) {
    final account = LoginStore.shared.loginState.loginUserInfo?.userID;
    if (data == null ||
        account == null ||
        data.userIds.contains(account) ||
        deviceState?.joinedGroupCalls[data.callId] ==
            (groupId: groupId, accountId: account)) {
      return null;
    }
    return GroupCallRecordMessage.hasJoinedGroupCall(_messages,
            viewerId: account, groupId: groupId, callId: data.callId)
        ? account
        : null;
  }

  /// 群属性清空时撤下入口，历史参会记录不能单独恢复已经结束的场次。
  void _updateCallStatusWidget(String groupId, GroupCallBannerData? data) {
    if (!mounted ||
        widget.conversationID != '$groupConversationIDPrefix$groupId') {
      return;
    }
    // 兜底查询不应反复重建未发生变化的聊天列表。
    final previous = _callStatus?.data;
    if (previous?.callId == data?.callId &&
        previous?.mediaType == data?.mediaType &&
        previous?.confirmedDeparture == data?.confirmedDeparture &&
        listEquals(previous?.userIds, data?.userIds)) {
      return;
    }
    setState(() =>
        _callStatus = data == null ? null : (groupId: groupId, data: data));
  }

  // ==================== readReceipt ====================
  //
  // ==================== 已读回执 ====================

  void _handleMessageAppear(MessageInfo message) {
    if (message.isSentBySelf) return;

    if (!message.needReadReceipt) return;

    final msgID = message.msgID;
    if (msgID == null) return;

    if (_sentReceiptMessageIDs.contains(msgID)) return;

    _pendingReceiptMessageIDs.add(msgID);

    _debounceReadReceipt();
  }

  void _debounceReadReceipt() {
    _receiptTimer?.cancel();
    _receiptTimer = Timer(_receiptDebounceInterval, () {
      _sendBatchReadReceipts();
    });
  }

  Future<void> _sendBatchReadReceipts() async {
    if (_pendingReceiptMessageIDs.isEmpty) return;

    final messagesToSend = _messages.where((message) {
      final msgID = message.msgID;
      return msgID != null && _pendingReceiptMessageIDs.contains(msgID);
    }).toList();

    if (messagesToSend.isEmpty) {
      _pendingReceiptMessageIDs.clear();
      return;
    }

    debugPrint(
        'messageList, _sendBatchReadReceipts: ${messagesToSend.length} messages');

    final result = await _messageListStore.sendMessageReadReceipts(
        messageList: messagesToSend);

    if (result.isSuccess) {
      for (final message in messagesToSend) {
        final msgID = message.msgID;
        if (msgID != null) {
          _sentReceiptMessageIDs.add(msgID);
        }
      }
    }

    // 清空待发送列表
    _pendingReceiptMessageIDs.clear();
  }

  // ==================== ASR text bubble menu ====================
  //
  // ==================== ASR 文本气泡菜单 ====================

  /// Show ASR text bubble long press menu (popup above the target)
  ///
  /// 显示 ASR 文本气泡长按菜单（弹窗显示在目标上方）
  void _showAsrTextMenu(MessageInfo message, GlobalKey asrBubbleKey) {
    final asrText =
        (message.messagePayload as AudioMessagePayload?)?.asrText ?? '';
    if (asrText.isEmpty) return;

    showAsrPopupMenu(
      context: context,
      targetKey: asrBubbleKey,
      isSelf: message.isSentBySelf,
      actions: [
        // TODO: 暂时屏蔽"隐藏"入口，后续会重新支持，请勿删除
        // AsrPopupMenuAction(
        //   label: _atomicLocale.hide,
        //   iconAsset: 'chat_assets/icon/hide.svg',
        //   onTap: () => _hideAsrText(message),
        // ),
        //
        // 标签: _atomicLocale.hide, 图标资源: 'chat_assets/icon/hide.svg',
        AsrPopupMenuAction(
          label: _atomicLocale.forward,
          iconAsset: 'chat_assets/icon/forward.svg',
          onTap: () => _forwardAsrText(message),
        ),
        AsrPopupMenuAction(
          label: _atomicLocale.copy,
          iconAsset: 'chat_assets/icon/copy.svg',
          onTap: () => _copyAsrText(message),
        ),
      ],
    );
  }

  // TODO: 暂时屏蔽"隐藏"功能，后续会重新支持，请勿删除
  // /// Hide ASR text bubble (only for this session)
  // void _hideAsrText(MessageInfo message) {
  //   final messageID = message.msgID ?? '';
  //   _asrDisplayManager.hide(messageID);
  // }
  //
  // /// 隐藏 ASR 文本气泡（仅针对本次会话） void _hideAsrText(MessageInfo message) {

  /// Forward ASR text as text message
  ///
  /// 转发 ASR 文本为文本消息
  void _forwardAsrText(MessageInfo message) {
    if (widget.config.previewOnly) return;
    final asrText =
        (message.messagePayload as AudioMessagePayload?)?.asrText ?? '';
    if (asrText.isEmpty) return;

    ForwardService.forwardText(
      context: context,
      text: asrText,
      excludeConversationID: widget.conversationID,
    );
  }

  /// Copy ASR text to clipboard
  ///
  /// 将 ASR 文本复制到剪贴板
  void _copyAsrText(MessageInfo message) {
    if (widget.config.previewOnly) return;
    final asrText =
        (message.messagePayload as AudioMessagePayload?)?.asrText ?? '';
    if (asrText.isEmpty) return;

    Clipboard.setData(ClipboardData(text: asrText));
  }

  // ==================== Translation text bubble menu ====================
  //
  // ==================== 翻译文本气泡菜单 ====================

  /// Show translation text bubble long press menu (popup above the target)
  ///
  /// 显示翻译文本气泡长按菜单（在目标上方弹出）
  void _showTranslationTextMenu(
      MessageInfo message, GlobalKey translationBubbleKey) {
    final translatedTextMap =
        (message.messagePayload as TextMessagePayload?)?.translatedText;
    if (translatedTextMap == null || translatedTextMap.isEmpty) return;

    showAsrPopupMenu(
      context: context,
      targetKey: translationBubbleKey,
      isSelf: message.isSentBySelf,
      actions: [
        // TODO: 暂时屏蔽"隐藏"入口，后续会重新支持，请勿删除
        // AsrPopupMenuAction(
        //   label: _atomicLocale.hide,
        //   iconAsset: 'chat_assets/icon/hide.svg',
        //   onTap: () => _hideTranslationText(message),
        // ),
        //
        // 标签: _atomicLocale.hide, 图标资源: 'chat_assets/icon/hide.svg',
        AsrPopupMenuAction(
          label: _atomicLocale.forward,
          iconAsset: 'chat_assets/icon/forward.svg',
          onTap: () => _forwardTranslationText(message),
        ),
        AsrPopupMenuAction(
          label: _atomicLocale.copy,
          iconAsset: 'chat_assets/icon/copy.svg',
          onTap: () => _copyTranslationText(message),
        ),
      ],
    );
  }

  // TODO: 暂时屏蔽"隐藏"功能，后续会重新支持，请勿删除
  // /// Hide translation text bubble (only for this session)
  // void _hideTranslationText(MessageInfo message) {
  //   final messageID = message.msgID ?? '';
  //   _translationDisplayManager.hide(messageID);
  // }
  //
  // /// 隐藏翻译文本气泡（仅限本次会话）void _hideTranslationText(MessageInfo message) {

  /// Forward translated text as text message
  ///
  /// 将翻译后的文本作为文本消息转发
  void _forwardTranslationText(MessageInfo message) {
    if (widget.config.previewOnly) return;
    final translatedTextMap =
        (message.messagePayload as TextMessagePayload?)?.translatedText;
    if (translatedTextMap == null || translatedTextMap.isEmpty) return;

    // Build translated display text with emoji preserved (same as copy logic)
    //
    // 构建保留表情符的翻译显示文本（与复制逻辑相同）
    final originalText =
        (message.messagePayload as TextMessagePayload?)?.text ?? '';
    final translatedText = TranslationTextParser.buildTranslatedDisplayText(
      originalText,
      translatedTextMap,
      [],
    );
    if (translatedText.isEmpty) return;

    ForwardService.forwardText(
      context: context,
      text: translatedText,
      excludeConversationID: widget.conversationID,
    );
  }

  /// Copy translated text to clipboard
  ///
  /// 将翻译文本复制到剪贴板
  void _copyTranslationText(MessageInfo message) {
    if (widget.config.previewOnly) return;
    final translatedTextMap =
        (message.messagePayload as TextMessagePayload?)?.translatedText;
    if (translatedTextMap == null || translatedTextMap.isEmpty) return;

    // Get the translated display text with emoji preserved (no need to fetch atUserNames)
    //
    // 获取保留表情符的翻译显示文本（无需获取 atUserNames）
    final originalText =
        (message.messagePayload as TextMessagePayload?)?.text ?? '';
    final textToCopy = TranslationTextParser.buildTranslatedDisplayText(
      originalText,
      translatedTextMap,
      [],
    );

    Clipboard.setData(ClipboardData(text: textToCopy));
  }
}
