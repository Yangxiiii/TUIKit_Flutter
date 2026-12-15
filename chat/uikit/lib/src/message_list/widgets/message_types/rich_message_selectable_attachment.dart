import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../utils/rich_content_message.dart';

/// 把已有附件组件登记为一个选区单位，保留媒体原有布局和预览点击。
class RichMessageSelectableAttachment extends SingleChildRenderObjectWidget {
  const RichMessageSelectableAttachment({
    super.key,
    required this.block,
    required this.radius,
    required super.child,
  });

  /// 复制时使用原附件数据，包括历史消息的缺省尺寸。
  final RichContentBlock block;

  /// 高亮与附件外框使用相同圆角，单位为逻辑像素。
  final double radius;

  @override
  RenderRichMessageAttachment createRenderObject(BuildContext context) =>
      RenderRichMessageAttachment(block)..sync(context, block, radius);

  @override
  void updateRenderObject(
      BuildContext context, RenderRichMessageAttachment renderObject) {
    renderObject.sync(context, block, radius);
  }
}

/// 按附件边界参与 Flutter 的跨块拖选，并按原尺寸绘制整块高亮。
class RenderRichMessageAttachment extends RenderProxyBox
    with Selectable, SelectionRegistrant {
  RenderRichMessageAttachment(this._block);

  /// 选区长度固定为一，选中时交回完整附件供聊天剪贴板恢复。
  RichContentBlock get block => _block;

  RichContentBlock _block;
  Color _color = Colors.transparent;
  double _radius = 0;

  /// 两个边界分别记录选区事件的位置，空值表示该边界尚未到达附件。
  int? _start;
  int? _end;

  /// 外层选区代理通过此对象订阅端点和高亮变化。
  final _geometry = ValueNotifier(
    const SelectionGeometry(status: SelectionStatus.none, hasContent: true),
  );

  /// 同步主题和原附件，登记后由正文代理统一管理手柄浮层。
  void sync(BuildContext context, RichContentBlock block, double radius) {
    _block = block;
    final theme = Theme.of(context);
    final color = DefaultSelectionStyle.of(context).selectionColor ??
        theme.colorScheme.primary.withValues(alpha: 0.3);
    if (_color != color || _radius != radius) {
      _color = color;
      _radius = radius;
      markNeedsPaint();
    }
    registrar = SelectionContainer.maybeOf(context);
  }

  @override
  int get contentLength => 1;

  @override
  List<Rect> get boundingBoxes => hasSize ? [Offset.zero & size] : const [];

  @override
  SelectionGeometry get value => _geometry.value;

  @override
  void addListener(VoidCallback listener) => _geometry.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _geometry.removeListener(listener);

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    // 两端的绘制锚点由气泡统一提供，附件只报告局部几何位置。
  }

  @override
  SelectedContentRange? getSelection() {
    final start = _start;
    final end = _end;
    return start == null || end == null
        ? null
        : SelectedContentRange(startOffset: start, endOffset: end);
  }

  @override
  SelectedContent? getSelectedContent() =>
      value.status == SelectionStatus.uncollapsed
          ? SelectedContent(
              plainText: switch (_block) {
              RichImageBlock() => '[图片]',
              RichFileBlock(:final mimeType, :final name) =>
                mimeType.startsWith('video/') ? '[视频]' : name,
              RichTextBlock(:final text) => text,
            })
          : null;

  /// 把落在附件内的端点吸附到整块两侧，上下滑过附件时继续查找相邻内容。
  SelectionResult _updateEdge(SelectionEdgeUpdateEvent event) {
    final point = globalToLocal(event.globalPosition);
    final result = point.dy < 0
        ? SelectionResult.previous
        : point.dy >= size.height
            ? SelectionResult.next
            : SelectionResult.end;
    if (event.type == SelectionEventType.startEdgeUpdate) {
      _start = result == SelectionResult.next ? 1 : 0;
    } else {
      _end = result == SelectionResult.previous ? 0 : 1;
    }
    return result;
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    if (!hasSize) return SelectionResult.none;
    // 附件内部没有字符或段落，按词或按段命中时同样选择完整块。
    final result = switch (event) {
      SelectionEdgeUpdateEvent() => _updateEdge(event),
      ClearSelectionEvent() => _clearEdges(),
      SelectAllSelectionEvent() ||
      SelectWordSelectionEvent() ||
      SelectParagraphSelectionEvent() =>
        _selectBlock(),
      _ => SelectionResult.none,
    };
    _updateGeometry();
    return result;
  }

  SelectionResult _clearEdges() {
    _start = _end = null;
    return SelectionResult.none;
  }

  SelectionResult _selectBlock() {
    _start = 0;
    _end = 1;
    return SelectionResult.end;
  }

  /// 端点落在附件底部两角，手柄拖动从块内的中线计算命中。
  void _updateGeometry() {
    final start = _start;
    final end = _end;
    final selected = start != null && end != null && start != end;
    SelectionPoint? point(int? edge) => edge == null
        ? null
        : SelectionPoint(
            localPosition: Offset(edge == 0 ? 0 : size.width, size.height),
            lineHeight: size.height,
            handleType: edge == 0
                ? TextSelectionHandleType.left
                : TextSelectionHandleType.right,
          );
    _geometry.value = SelectionGeometry(
      status: start == null && end == null
          ? SelectionStatus.none
          : selected
              ? SelectionStatus.uncollapsed
              : SelectionStatus.collapsed,
      hasContent: true,
      startSelectionPoint: point(start),
      endSelectionPoint: point(end),
      selectionRects: selected ? boundingBoxes : const [],
    );
    markNeedsPaint();
  }

  @override
  void performLayout() {
    final previous = hasSize ? size : null;
    super.performLayout();
    // 封面异步加载后尺寸可能变化，已有手柄应跟随真实边界。
    if (size != previous && value.hasSelection) _updateGeometry();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (value.status == SelectionStatus.uncollapsed) {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(offset & size, Radius.circular(_radius)),
        Paint()..color = _color,
      );
    }
  }

  @override
  void dispose() {
    registrar = null;
    _geometry.dispose();
    super.dispose();
  }
}
