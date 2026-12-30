import 'package:app_ui/app_ui.dart';
import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart';
import 'package:tencent_chat_uikit/src/message_input/src/chat_special_text_span_builder.dart';
import 'package:tencent_chat_uikit/src/message_list/message_list_config.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/forward/forward_sheet_back_gesture.dart';
import 'package:tencent_chat_uikit/src/message_list/widgets/merged_message_detail_page.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/extended_text.dart';

/// 展示合并消息摘要，并从统一详情 Sheet 查看原包的内层消息。
class MergedMessageWidget extends StatefulWidget {
  /// 原合并消息的标题、摘要及下载载荷。
  final MessageInfo message;

  /// 使用原发送方向选择气泡背景，不改变下载包内发送者。
  final bool isSelf;

  /// 父消息行分配的可用宽度，长标题按两行省略。
  final double maxWidth;

  /// 沿用来源圆角、媒体和宿主转发能力。
  final MessageListConfigProtocol config;

  /// 来源允许时打开消息操作，详情只读模式可为空。
  final VoidCallback? onLongPress;

  /// 外部浮层定位的稳定气泡锚点。
  final GlobalKey? bubbleKey;

  /// 来源消息Store，仅用于公开消息操作，不重新加载包外历史。
  final MessageListStore? messageListStore;

  /// 合并详情不显示包外发送回执，媒体使用包内静态集合。
  final bool isInMergedDetailView;

  /// 可选的合并记录气泡底色；未提供时沿用收发方向的主题色。
  final Color? bubbleColor;

  const MergedMessageWidget({
    super.key,
    required this.message,
    required this.isSelf,
    required this.maxWidth,
    required this.config,
    this.onLongPress,
    this.bubbleKey,
    required this.messageListStore,
    this.isInMergedDetailView = false,
    this.bubbleColor,
  });

  @override
  State<MergedMessageWidget> createState() => _MergedMessageWidgetState();
}

/// 呈现三条摘要，可由宿主修正历史文案，不改变原包详情入口。
class _MergedMessageWidgetState extends State<MergedMessageWidget> {
  @override
  Widget build(BuildContext context) {
    final colors = SemanticColorScheme.of(context);
    final mergedInfo = (widget.message.messagePayload as MergedMessagePayload?);
    Widget renderSummary(List<String>? lines) =>
        _buildAbstractList(context, lines ?? mergedInfo?.abstractList, colors);

    return GestureDetector(
      onTap: widget.messageListStore == null
          ? null
          : () => _openMergedMessagePayloadDetail(context),
      onLongPress: widget.onLongPress,
      child: Container(
        key: widget.bubbleKey,
        constraints: BoxConstraints(
          maxWidth: widget.maxWidth,
          minWidth: 120,
        ),
        decoration: BoxDecoration(
          color: widget.bubbleColor ??
              (widget.isSelf
                  ? colors.bgColorBubbleOwn
                  : colors.bgColorBubbleReciprocal),
          borderRadius: _getBubbleBorderRadius(),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 标题最多两行，摘要与其分区留白，不增加设计中不存在的分隔线。
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: Text(
                mergedInfo?.title ?? _getDefaultTitle(context),
                style: TextStyle(
                    fontSize: 16, height: 1.5, color: colors.textColorPrimary),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // 回执与时间由外层统一展示。历史摘要修正仍使用同一套卡片排版。
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: widget.config.mergedSummaryBuilder
                      ?.call(widget.message, renderSummary) ??
                  renderSummary(null),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAbstractList(
    BuildContext context,
    List<String>? abstractList,
    SemanticColorScheme colors,
  ) {
    final foreground = context.appColors.chatMessageSecondary;
    if (abstractList == null || abstractList.isEmpty) {
      return Text(
        _getChatRecordsText(context),
        style: FontScheme.caption3Regular.copyWith(
          color: foreground,
        ),
      );
    }

    // 产品展示前三条摘要，收到更多SDK摘要时也不改变固定卡片密度。
    final displayList = abstractList.take(3).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: displayList.map((abstract) {
        // Use ExtendedText with ChatSpecialTextSpanBuilder to render emoji images
        //
        // 使用 ExtendedText 和 ChatSpecialTextSpanBuilder 渲染表情图片
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: ExtendedText(
            abstract,
            specialTextSpanBuilder: ChatSpecialTextSpanBuilder(
              colorScheme: colors,
              onTapUrl: (_) {},
              spaceMessageEmoji: true,
            ),
            style: TextStyle(fontSize: 14, height: 22 / 14, color: foreground),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        );
      }).toList(),
    );
  }

  BorderRadius _getBubbleBorderRadius() {
    if (widget.config.textBubbleCornerRadius != 18) {
      return BorderRadius.circular(widget.config.textBubbleCornerRadius);
    }
    if (widget.isSelf) {
      return const BorderRadius.only(
        topLeft: Radius.circular(18),
        topRight: Radius.circular(18),
        bottomLeft: Radius.circular(18),
        bottomRight: Radius.circular(0),
      );
    } else {
      return const BorderRadius.only(
        topLeft: Radius.circular(18),
        topRight: Radius.circular(18),
        bottomLeft: Radius.circular(0),
        bottomRight: Radius.circular(18),
      );
    }
  }

  /// 详情显示在根浮层，打开前先禁止来源聊天路由接管系统侧滑。
  Future<void> _openMergedMessagePayloadDetail(BuildContext context) async {
    // 进入详情前释放聊天输入焦点，避免系统键盘挤压详情区域。
    FocusManager.instance.primaryFocus?.unfocus();
    // 包内卡片位于根浮层，没有独立路由，沿用最外层记录对聊天页的保护。
    final route = ModalRoute.of(context);
    final guard = _MergedRecordPopEntry();
    route?.registerPopEntry(guard);
    try {
      await AppDialog.showSheet<void>(
        showCloseButton: false,
        topRadius: 16,
        maxHeightFactor: 1,
        backgroundColor: context.appColors.surface,
        child: ChatForwardSheetBackGesture(
          child: MergedMessageDetailPage(
            message: widget.message,
            messageListStore: widget.messageListStore!,
            config: widget.config,
          ),
        ),
      );
    } finally {
      // 聊天行可能已随列表回收，始终在原路由上解除保护。
      route?.unregisterPopEntry(guard);
      guard.canPopNotifier.dispose();
    }
  }

  String _getDefaultTitle(BuildContext context) {
    final locale = AppLocalization.of(context);
    return locale.chatHistory;
  }

  String _getChatRecordsText(BuildContext context) {
    final locale = AppLocalization.of(context);
    return locale.chatHistory;
  }
}

/// 合并记录展示期间阻止聊天页退栈，普通返回先交给当前最上层弹窗。
final class _MergedRecordPopEntry extends PopEntry<Object?> {
  /// 预测性返回在起手时检查此值，直到最外层记录关闭才注销。
  @override
  final ValueNotifier<bool> canPopNotifier = ValueNotifier(false);

  @override
  void onPopInvokedWithResult(bool didPop, Object? result) {
    // 路由先收到返回时仍沿用顶层弹窗的媒体、键盘和关闭规则。
    if (!didPop) AppDialog.prepareBack()?.call();
  }
}
