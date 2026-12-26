import 'dart:async';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../../message_input/message_clipboard.dart';
import '../../../message_input/rich_content_draft.dart';
import '../../utils/rich_content_message.dart';
import 'message_text_selection.dart';
import 'rich_message_selectable_attachment.dart';

/// 让 Flutter 在原图文段落间建立选区，长按时同时展示消息菜单。
class RichMessageTextSelection extends StatefulWidget {
  const RichMessageTextSelection({
    super.key,
    required this.onOpenMenu,
    required this.content,
    required this.conversationId,
    required this.child,
  });

  /// 长按打开菜单，滑动收起后允许继续拖选。
  final MessageSelectionMenu onOpenMenu;

  /// 整条内容全选时复用原始 Markdown 和有序附件。
  final RichContentMessage content;

  /// 当前聊天剪贴板的会话归属。
  final String conversationId;

  /// 原 Markdown 正文和按原顺序插入的附件。
  final Widget child;

  @override
  State<RichMessageTextSelection> createState() =>
      _RichMessageTextSelectionState();
}

/// 协调长按、系统样式手柄及菜单生命周期，正文仍由原 Markdown 组件绘制。
class _RichMessageTextSelectionState extends State<RichMessageTextSelection>
    with
        AutomaticKeepAliveClientMixin,
        MessageSelectionOverlayVisibility<RichMessageTextSelection> {
  final _contentKey = GlobalKey();
  final _selection = _RichMessageSelectionDelegate();
  final _startLink = LayerLink();
  final _endLink = LayerLink();

  /// 将工具条跟随到气泡避让后的位置。
  final _toolbarLink = LayerLink();

  /// 长按移动达到四个逻辑像素后才从默认全选切换为跨段拖选。
  static const double _stationarySlop = 4;

  /// 记录气泡内按下点，面板避让抬高气泡时仍可用原触点作为选词锚点。
  Offset? _pressOrigin;
  bool _draggingSelection = false;

  /// 将手柄位移换算成正文内部的触点，避免平台手柄图案造成位置偏差。
  Offset? _handlePosition;

  /// 手柄和工具条覆盖在消息面板上，清除选区或气泡销毁时释放。
  SelectionOverlay? _handles;

  /// 记录纠正折行归属后的端点，手柄绘制和拖动命中共用同一坐标。
  ({SelectionPoint start, SelectionPoint end})? _handleEndpoints;

  /// 菜单打开期间禁止同一气泡发起另一次长按，即使选区已清除。
  bool _menuOpen = false;

  /// 附件加载或重新排版时合并端点更新，避免在布局阶段插入手柄。
  bool _handleUpdateScheduled = false;

  RenderBox get _content =>
      _contentKey.currentContext!.findRenderObject()! as RenderBox;

  /// 滑动使气泡暂时离开屏幕时，保留选区供滚回后继续操作。
  @override
  bool get wantKeepAlive => _handleEndpoints != null;

  @override
  SelectionOverlay? get messageSelectionOverlay => _handles;

  @override
  RenderBox? get messageSelectionBox =>
      _contentKey.currentContext?.findRenderObject() as RenderBox?;

  @override
  List<Offset> get messageSelectionHandlePoints {
    final endpoints = _handleEndpoints;
    return endpoints == null
        ? const []
        : [endpoints.start.localPosition, endpoints.end.localPosition];
  }

  @override
  void initState() {
    super.initState();
    _selection.addListener(_scheduleHandleUpdate);
  }

  @override
  void dispose() {
    _selection.removeListener(_scheduleHandleUpdate);
    _handles?.dispose();
    _selection.dispose();
    super.dispose();
  }

  /// 附件尺寸异步变化时，在布局结束后沿用同一选区更新手柄位置。
  void _scheduleHandleUpdate() {
    if (_handleUpdateScheduled || !_selection.value.hasSelection) return;
    _handleUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _handleUpdateScheduled = false;
      if (mounted && _selection.value.hasSelection) _updateHandles();
    });
  }

  /// 复制调度前快照附件和可见文字，使关闭面板后仍能读取这次选区。
  Future<void> Function()? _readCopy() {
    if (!mounted) return null;
    final parts = _selection.selectedBlocks(widget.content);
    if (parts.isEmpty) return null;
    final text = parts.map((part) => part.text).join('\n');
    if (parts.every((part) => switch (part.block) {
          null => true,
          RichTextBlock(:final text) => text == part.text,
          _ => false,
        })) {
      return () => copySelectedMessageText(context, text);
    }
    // 输入框直接拼接草稿块，相邻文字块之间要显式保留气泡中的分行。
    final blocks = <RichContentBlock>[];
    for (final part in parts) {
      final block = part.block ?? RichTextBlock(escapeMarkdown(part.text));
      if (block is RichTextBlock && blocks.lastOrNull is RichTextBlock) {
        blocks.add(RichTextBlock('\n${block.text}'));
      } else {
        blocks.add(block);
      }
    }
    final copied =
        CopiedChatMessage.fromRichSelection(RichContentMessage(blocks), text);
    final conversationId = widget.conversationId;
    return () => copySelectedMessageText(context, text,
        content: copied, conversationId: conversationId);
  }

  /// 长按识别后全选图文内容，立即打开菜单并将手柄置于遮罩上方。
  Future<void> _startLongPress(LongPressStartDetails details) async {
    if (_menuOpen) return;
    _menuOpen = true;
    unawaited(HapticFeedback.selectionClick());
    _pressOrigin = _content.globalToLocal(details.globalPosition);
    _selection.dispatchSelectionEvent(const SelectAllSelectionEvent());
    var keepSelection = false;
    try {
      final menu = widget.onOpenMenu(_readCopy, _clearSelection, () {
        keepSelection = true;
        hideMessageSelectionForScroll();
      });
      _updateHandles();
      await menu;
    } finally {
      _menuOpen = false;
      if (!keepSelection) _clearSelection();
    }
  }

  /// 停止拖选并释放手柄，再清空各段高亮，避免手柄继续读取失效端点。
  void _clearSelection() {
    if (!mounted) return;
    _endLongPress();
    _handles?.dispose();
    _handles = null;
    _handlePosition = null;
    _selection.dispatchSelectionEvent(const ClearSelectionEvent());
    _setHandleEndpoints(null);
  }

  /// 长按后继续移动沿用 Flutter 的整词拖选，手柄微调仍按单字符更新。
  void _updateLongPress(LongPressMoveUpdateDetails details) {
    final origin = _pressOrigin;
    if (origin == null ||
        (!_draggingSelection &&
            details.offsetFromOrigin.distance < _stationarySlop)) {
      return;
    }
    if (!_draggingSelection) {
      _draggingSelection = true;
      _selection.dispatchSelectionEvent(const ClearSelectionEvent());
      _selection.dispatchSelectionEvent(SelectWordSelectionEvent(
          globalPosition: _content.localToGlobal(origin)));
    }
    _moveEdge(false, _content.localToGlobal(origin + details.offsetFromOrigin),
        granularity: TextGranularity.word);
    _updateHandles();
  }

  void _endLongPress() {
    _pressOrigin = null;
    _draggingSelection = false;
  }

  void _moveEdge(bool start, Offset position, {TextGranularity? granularity}) =>
      _selection.dispatchSelectionEvent(start
          ? SelectionEdgeUpdateEvent.forStart(
              globalPosition: position, granularity: granularity)
          : SelectionEdgeUpdateEvent.forEnd(
              globalPosition: position, granularity: granularity));

  /// Flutter 的端点在文字底边，以行中心作为拖动命中测试的起点。
  void _startHandleDrag(bool start) {
    _handles?.hideToolbar();
    final endpoints = _handleEndpoints;
    final point = start ? endpoints?.start : endpoints?.end;
    if (point == null) return;
    _handlePosition = _content
        .localToGlobal(point.localPosition - Offset(0, point.lineHeight / 2));
  }

  /// 将工具条锚定在纠正后的正文端点，全选沿用 Flutter 的跨块选区。
  void _showToolbar() {
    final overlay = _handles;
    if (overlay == null ||
        _handleEndpoints == null ||
        !canShowMessageSelectionControls) {
      return;
    }
    showMessageSelectionToolbar(
      context: context,
      overlay: overlay,
      anchors: () {
        final endpoints = _handleEndpoints;
        if (endpoints == null) return null;
        // 从下往上拖动时，平台工具条仍以画面上方的端点为主锚。
        final (top, bottom) =
            endpoints.start.localPosition.dy <= endpoints.end.localPosition.dy
                ? (endpoints.start, endpoints.end)
                : (endpoints.end, endpoints.start);
        return TextSelectionToolbarAnchors.fromSelection(
          renderBox: _content,
          startGlyphHeight: top.lineHeight,
          endGlyphHeight: bottom.lineHeight,
          selectionEndpoints: [
            TextSelectionPoint(top.localPosition, null),
            TextSelectionPoint(bottom.localPosition, null),
          ],
        );
      },
      readCopy: _readCopy,
      clearSelection: _clearSelection,
      selectAll: () {
        _selection.dispatchSelectionEvent(const SelectAllSelectionEvent());
        _updateHandles();
      },
    );
  }

  /// 手柄松开后用最终选区恢复平台工具条。
  void _endHandleDrag() {
    _handlePosition = null;
    _showToolbar();
  }

  Offset _handleTextPosition(SelectionPoint point) => _content
      .localToGlobal(point.localPosition - Offset(0, point.lineHeight / 2));

  /// 两端重合时保留上一个有效端点，避免当前手柄从手指下消失。
  void _updateHandleDrag(bool start, DragUpdateDetails details) {
    final position = _handlePosition;
    if (position == null) return;
    final endpoints = _handleEndpoints;
    final previous = start ? endpoints?.start : endpoints?.end;
    final next = _handlePosition = position + details.delta;
    _moveEdge(start, next);
    if (previous != null &&
        _selection.value.status != SelectionStatus.uncollapsed) {
      _moveEdge(start, _handleTextPosition(previous));
    }
    _updateHandles();
  }

  /// 使用选区字形底边纠正 Flutter 将折行末尾落到下一行开头的端点。
  SelectionPoint _correctWrappedEndpoint(SelectionPoint point, Rect glyphs) {
    if (point.localPosition.dy - point.lineHeight / 2 <= glyphs.bottom) {
      return point;
    }
    return SelectionPoint(
      localPosition: point.handleType == TextSelectionHandleType.left
          ? glyphs.bottomLeft
          : glyphs.bottomRight,
      lineHeight: glyphs.height,
      handleType: point.handleType,
    );
  }

  /// 将系统样式手柄定位到实际选区端点，同时保留原段落的绘制方式。
  void _updateHandles() {
    final geometry = _selection.value;
    var start = geometry.startSelectionPoint;
    var end = geometry.endSelectionPoint;
    if (geometry.status != SelectionStatus.uncollapsed ||
        start == null ||
        end == null) {
      _handles?.hide();
      _setHandleEndpoints(null);
      return;
    }

    // Flutter 用向下游的亲和性计算端点，软换行处应贴在被高亮的那一行。
    final rects = geometry.selectionRects;
    if (rects.isNotEmpty) {
      final range = _selection.getSelection();
      final forward = range == null || range.startOffset <= range.endOffset;
      start =
          _correctWrappedEndpoint(start, forward ? rects.first : rects.last);
      end = _correctWrappedEndpoint(end, forward ? rects.last : rects.first);
    }
    final handleEndpoints = (start: start, end: end);
    _setHandleEndpoints(handleEndpoints);
    final endpoints = [
      TextSelectionPoint(start.localPosition, null),
      TextSelectionPoint(end.localPosition, null),
    ];
    _handles ??= SelectionOverlay(
      context: context,
      dragStartBehavior: DragStartBehavior.down,
      startHandleType: start.handleType,
      lineHeightAtStart: start.lineHeight,
      onStartHandleDragStart: (_) => _startHandleDrag(true),
      onStartHandleDragUpdate: (details) => _updateHandleDrag(true, details),
      onStartHandleDragEnd: (_) => _endHandleDrag(),
      endHandleType: end.handleType,
      lineHeightAtEnd: end.lineHeight,
      onEndHandleDragStart: (_) => _startHandleDrag(false),
      onEndHandleDragUpdate: (details) => _updateHandleDrag(false, details),
      onEndHandleDragEnd: (_) => _endHandleDrag(),
      selectionEndpoints: endpoints,
      selectionControls: messageTextSelectionControls(context),
      selectionDelegate: null,
      clipboardStatus: null,
      startHandleLayerLink: _startLink,
      endHandleLayerLink: _endLink,
      toolbarLayerLink: _toolbarLink,
    );
    _handles!
      ..startHandleType = start.handleType
      ..lineHeightAtStart = start.lineHeight
      ..endHandleType = end.handleType
      ..lineHeightAtEnd = end.lineHeight
      ..selectionEndpoints = endpoints;
    syncMessageSelectionHandles();
  }

  /// 拖选和清理均在端点状态更新后通知列表是否需要保活当前气泡。
  void _setHandleEndpoints(
      ({SelectionPoint start, SelectionPoint end})? value) {
    if (_handleEndpoints == value) return;
    setState(() => _handleEndpoints = value);
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final endpoints = _handleEndpoints;
    return GestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.translucent,
      onLongPressStart: _startLongPress,
      onLongPressMoveUpdate: _updateLongPress,
      onLongPressEnd: (_) {
        _endLongPress();
        _showToolbar();
      },
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          // 原 Markdown 和附件决定全部布局，手柄锚点只参与合成。
          SelectionContainer(
            key: _contentKey,
            delegate: _selection,
            child: widget.child,
          ),
          if (endpoints != null) ...[
            messageSelectionAnchor(Offset.zero, _toolbarLink),
            if (messageSelectionAnchors.start)
              messageSelectionAnchor(endpoints.start.localPosition, _startLink),
            if (messageSelectionAnchors.end)
              messageSelectionAnchor(endpoints.end.localPosition, _endLink),
          ],
        ],
      ),
    );
  }
}

/// 向上报告一个完整的 Markdown 文字块，使跨块复制可以保留块间换行。
class RichMessageSelectionBlock extends StatefulWidget {
  const RichMessageSelectionBlock({super.key, required this.child});

  /// 沿用现有的 Markdown 组件及其全部行内排版。
  final Widget child;

  @override
  State<RichMessageSelectionBlock> createState() =>
      _RichMessageSelectionBlockState();
}

/// 持有原文字块的 Flutter 选区代理，确保重建后手柄仍跟随同一段正文。
class _RichMessageSelectionBlockState extends State<RichMessageSelectionBlock> {
  final _selection = StaticSelectionContainerDelegate();

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SelectionContainer(delegate: _selection, child: widget.child);
}

/// 按气泡文字块的顺序复制内容，保持跨块换行和每块原有的行内文本。
class _RichMessageSelectionDelegate extends StaticSelectionContainerDelegate {
  @override
  void add(Selectable selectable) {
    super.add(selectable);
    // 内层文字块可能在布局帧之后才注册，通知外层委托完成下一帧的登记。
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 每个文字块和附件各登记一次，按原位置读取选区，重复内容互不影响。
  List<({String text, RichContentBlock? block})> selectedBlocks(
      RichContentMessage content) {
    final parts = <({String text, RichContentBlock? block})>[];
    for (final (index, selectable) in selectables.indexed) {
      final text = selectable.getSelectedContent()?.plainText;
      if (text == null || text.isEmpty) continue;
      if (selectable is RenderRichMessageAttachment) {
        parts.add((text: text, block: selectable.block));
        continue;
      }

      // 文字块尚未全部登记时不推测原文归属，避免带出未选中的段落。
      final source = selectables.length == content.blocks.length
          ? content.blocks[index]
          : null;
      final range = selectable.getSelection();
      RichTextBlock? block;
      if (source is RichTextBlock && range != null) {
        final start = range.startOffset < range.endOffset
            ? range.startOffset
            : range.endOffset;
        // 整块保留原始换行和链接，标题随正文粘贴，不占用目标草稿的标题栏。
        final full = (range.endOffset - range.startOffset).abs() ==
            selectable.contentLength;
        final markdown = full
            ? source.text
            : selectedMessageMarkdown(source.text, start, text);
        if (full || markdown != text) block = RichTextBlock(markdown);
      }
      parts.add((text: text, block: block));
    }
    return parts;
  }
}
