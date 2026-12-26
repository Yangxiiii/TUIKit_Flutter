import 'dart:async';
import 'dart:math' as math;

import 'package:app_ui/app_ui.dart';
import 'package:flutter/cupertino.dart'
    show cupertinoTextSelectionHandleControls;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:tuikit_atomic_x/base_component/base_component.dart' show Toast;

import '../../../emoji_picker/emoji_manager.dart';
import '../../../message_input/message_clipboard.dart';
import '../../../message_input/src/chat_special_text_span_builder.dart';
import '../../../third_party/extended_text/extended_text.dart';
import '../../../third_party/extended_text/src/extended/rendering/paragraph.dart';
import '../../utils/rich_content_message.dart';
import '../message_actions_scope.dart';

/// 读取实时选区的复制操作，滑动收起菜单时通知气泡保留本次选区。
typedef MessageSelectionMenu = Future<void> Function(
    Future<void> Function()? Function() readCopy,
    VoidCallback clearSelection,
    VoidCallback keepSelection);

/// 控制根浮层手柄和工具条的可见期，滚动及路由转场不改变气泡的选区内容。
mixin MessageSelectionOverlayVisibility<T extends StatefulWidget> on State<T> {
  /// 当前选区持有的系统手柄，不存在有效选区时返回空值。
  SelectionOverlay? get messageSelectionOverlay;

  /// 端点坐标所用的正文渲染对象，滚动后从它重新计算屏幕位置。
  RenderBox? get messageSelectionBox;

  /// 正文局部坐标中的两个端点，无选区时没有端点。
  List<Offset> get messageSelectionHandlePoints;

  /// 在列表可见范围外的端点不挂载锚点，手柄无法绘制或接收触摸。
  ({bool start, bool end}) get messageSelectionAnchors =>
      _messageSelectionAnchors;

  ({bool start, bool end}) _messageSelectionAnchors = (start: true, end: true);

  /// 列表提供滚动状态与裁剪边界，同一气泡换窗时切换订阅。
  ValueListenable<bool>? _selectionScrolling;
  GlobalKey? _selectionViewport;

  /// 路由覆盖、转场和交互式返回期间暂停根浮层绘制。
  ModalRoute<dynamic>? _selectionRoute;
  ValueListenable<bool>? _navigationGesture;

  /// 列表刚停或路由刚恢复时，等待布局完成再判断端点可见性。
  bool _selectionVisibilityScheduled = false;

  /// 只允许稳定的当前聊天页显示根浮层控件。
  bool get canShowMessageSelectionControls {
    final route = _selectionRoute;
    return _selectionScrolling?.value != true &&
        _navigationGesture?.value != true &&
        (route == null ||
            (route.isCurrent &&
                route.animation?.isCompleted != false &&
                route.secondaryAnimation?.isDismissed != false));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = MessageActionsScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final gesture = route?.navigator?.userGestureInProgressNotifier;
    final scrolling = scope?.selectionScrolling;
    // 同一聊天可能复用气泡组件，先断开旧视口和路由再订阅新的状态。
    if (_selectionRoute != route ||
        _navigationGesture != gesture ||
        _selectionScrolling != scrolling) {
      _removeSelectionVisibilityListeners();
      _selectionRoute = route;
      _navigationGesture = gesture;
      _selectionScrolling = scrolling;
      _selectionRoute?.animation?.addStatusListener(_selectionTransition);
      _selectionRoute?.secondaryAnimation
          ?.addStatusListener(_selectionTransition);
      _navigationGesture?.addListener(_selectionVisibilityChanged);
      _selectionScrolling?.addListener(_selectionVisibilityChanged);
    }
    _selectionViewport = scope?.selectionViewport;
    _selectionVisibilityChanged();
  }

  @override
  void dispose() {
    _removeSelectionVisibilityListeners();
    super.dispose();
  }

  /// 当前列表或路由发生替换时释放旧订阅，避免恢复已离开的气泡手柄。
  void _removeSelectionVisibilityListeners() {
    _selectionRoute?.animation?.removeStatusListener(_selectionTransition);
    _selectionRoute?.secondaryAnimation
        ?.removeStatusListener(_selectionTransition);
    _navigationGesture?.removeListener(_selectionVisibilityChanged);
    _selectionScrolling?.removeListener(_selectionVisibilityChanged);
  }

  void _selectionTransition(AnimationStatus _) => _selectionVisibilityChanged();

  /// 遮罩先于列表收到拖动时先隐藏控件，无实际滚动时也能在下一帧恢复手柄。
  void hideMessageSelectionForScroll() {
    messageSelectionOverlay?.hide();
    _selectionVisibilityChanged();
  }

  /// 滚动或转场一开始移除浮层，停稳后才按当前视口恢复手柄。
  void _selectionVisibilityChanged() {
    if (messageSelectionOverlay == null) return;
    if (!canShowMessageSelectionControls) {
      messageSelectionOverlay?.hide();
      return;
    }
    if (_selectionVisibilityScheduled) return;
    _selectionVisibilityScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _selectionVisibilityScheduled = false;
      if (mounted) syncMessageSelectionHandles();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 视口边界按实时渲染位置判断，移出列表的端点保留选区但不绘制手柄。
  void syncMessageSelectionHandles() {
    final overlay = messageSelectionOverlay;
    if (overlay == null) return;
    if (!canShowMessageSelectionControls) {
      overlay.hide();
      return;
    }
    final box = messageSelectionBox;
    final points = messageSelectionHandlePoints;
    if (box == null || !box.attached || !box.hasSize || points.length != 2) {
      overlay.hide();
      return;
    }
    final viewport = _selectionViewport?.currentContext?.findRenderObject();
    bool visible(Offset point) =>
        viewport is! RenderBox ||
        !viewport.hasSize ||
        (Offset.zero & viewport.size)
            .contains(viewport.globalToLocal(box.localToGlobal(point)));
    final anchors = (start: visible(points.first), end: visible(points.last));
    if (anchors != messageSelectionAnchors) {
      setState(() => _messageSelectionAnchors = anchors);
    }
    if (anchors.start || anchors.end) {
      overlay.showHandles();
    } else {
      overlay.hide();
    }
  }
}

/// 在原富文本上协调拖选、复制及长按菜单。
class MessageTextSelection extends StatefulWidget {
  const MessageTextSelection({
    super.key,
    required this.onOpenMenu,
    required this.source,
    required this.conversationId,
    required this.child,
  });

  /// 原始消息正文，包含气泡绘制时隐藏的格式标记。
  final String source;

  /// 留给聊天剪贴板校验的来源会话。
  final String conversationId;

  /// 长按全选正文，滑动收起面板后仍可调整选区。
  final MessageSelectionMenu onOpenMenu;

  /// 同一个富文本段落负责展示和命中测试。
  final ExtendedText child;

  @override
  State<MessageTextSelection> createState() => _MessageTextSelectionState();
}

/// 从原段落读取字符位置，并协调高亮、手柄和平台工具条。
class _MessageTextSelectionState extends State<MessageTextSelection>
    with
        AutomaticKeepAliveClientMixin,
        MessageSelectionOverlayVisibility<MessageTextSelection> {
  final _paragraphKey = GlobalKey();
  final _startLink = LayerLink();
  final _endLink = LayerLink();

  /// 将工具条跟随到气泡避让后的位置。
  final _toolbarLink = LayerLink();

  /// 长按拖动的固定端，亲和性用于判断自动换行边界归属。
  TextPosition? _pressedPosition;

  /// 气泡内的按下点，底部面板避让造成的绘制位移不计入拖动距离。
  Offset? _pressOrigin;

  /// 按正文 UTF-16 偏移记录选区，始终按文档顺序交给两端手柄。
  TextSelection? _range;

  /// 两个手柄拖动时都从原文字行的中心计算触点，消除平台手柄外观的偏移。
  Offset? _handlePosition;

  /// 手柄和工具条浮在消息菜单上方，清除选区或气泡销毁时释放。
  SelectionOverlay? _overlay;

  /// 菜单打开期间禁止同一气泡发起另一次长按，即使选区已清除。
  bool _menuOpen = false;

  ExtendedRenderParagraph get _paragraph =>
      _paragraphKey.currentContext!.findRenderObject()!
          as ExtendedRenderParagraph;

  /// 滑动使气泡暂时离开屏幕时，保留选区供滚回后继续操作。
  @override
  bool get wantKeepAlive => _range != null;

  @override
  SelectionOverlay? get messageSelectionOverlay => _overlay;

  @override
  RenderBox? get messageSelectionBox =>
      _paragraphKey.currentContext?.findRenderObject() as RenderBox?;

  @override
  List<Offset> get messageSelectionHandlePoints => _range == null
      ? const []
      : [for (final point in _selectionEndpoints()) point.point];

  @override
  void dispose() {
    _overlay?.dispose();
    super.dispose();
  }

  /// 使用原段落的字形定位，包含行内组件和富文本各自的实际宽度。
  int _offsetAt(Offset global) =>
      _paragraph.getPositionForOffset(_paragraph.globalToLocal(global)).offset;

  /// 释放手柄并清除高亮，同时停止仍按住正文的触点继续拖选。
  void _clearSelection() {
    if (!mounted) return;
    _pressedPosition = null;
    _pressOrigin = null;
    _handlePosition = null;
    _overlay?.dispose();
    _overlay = null;
    if (_range != null) {
      setState(() => _range = null);
      updateKeepAlive();
    }
  }

  /// 空选区有可能出现在空行或拖回按下点时，保留上一段有效文字。
  void _select(int first, int second) {
    final range = TextSelection(
      baseOffset: first <= second ? first : second,
      extentOffset: first <= second ? second : first,
    );
    if (range.isCollapsed || _paragraph.getBoxesForSelection(range).isEmpty) {
      return;
    }
    setState(() => _range = range);
    updateKeepAlive();
  }

  /// 先读取正文快照，关闭面板或工具条后仍可写入这次选择的内容。
  Future<void> Function()? _readCopy() {
    final range = _range;
    if (!mounted || range == null) return null;
    final paragraph = _paragraph.text;
    final text = _selectedMessageText(paragraph, range);
    if (text.isEmpty) return null;

    // 段落中的表情只占一个位置，隐藏标签和回执不计入可见正文偏移。
    final prefix = _selectedMessageText(
        paragraph, TextSelection(baseOffset: 0, extentOffset: range.start));
    final source = selectedMessageMarkdown(widget.source, prefix.length, text);
    if (source == text) {
      final preview = EmojiManager.previewText(text);
      return () => copySelectedMessageText(context, preview);
    }
    final content = CopiedChatMessage.fromRichSelection(
        RichContentMessage([RichTextBlock(source)]), text);
    final conversation = widget.conversationId;
    return () => copySelectedMessageText(context, text,
        content: content, conversationId: conversation);
  }

  /// 选中正文的全部可复制字形，尾部展示标签和卡片不计入选区终点。
  void _selectAll() {
    var offset = 0;
    var end = 0;
    _paragraph.text.visitChildren((span) {
      offset += span is TextSpan ? (span.text?.length ?? 0) : 1;
      if (span is! ChatDisplayOnlySpan &&
          (span is! ExtendedWidgetSpan || span.actualText.isNotEmpty)) {
        end = offset;
      }
      return true;
    });
    _select(0, end);
  }

  /// 识别长按后全选正文并打开菜单，同一触点仍可继续拖选。
  Future<void> _startLongPress(LongPressStartDetails details) async {
    if (_menuOpen) return;
    _menuOpen = true;
    final origin =
        _pressOrigin = _paragraph.globalToLocal(details.globalPosition);
    _pressedPosition = _paragraph.getPositionForOffset(origin);
    _selectAll();
    var keepSelection = false;
    try {
      // 先插入消息菜单，再把原生样式的手柄放到它的遮罩上方。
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

  /// 长按继续移动时以按下的字符为锚点，保持正向和反向拖动的选区顺序。
  void _updateLongPress(LongPressMoveUpdateDetails details) {
    final pressed = _pressedPosition;
    final origin = _pressOrigin;
    if (pressed == null || origin == null) return;
    final offset = _paragraph
        .getPositionForOffset(origin + details.offsetFromOrigin)
        .offset;
    _select(pressed.offset, offset);
    _updateHandles();
  }

  /// 一次手柄拖动固定另一端，按原字号的行中心命中目标文字。
  void _startHandleDrag(bool start) {
    _overlay?.hideToolbar();
    final ends = _selectionEndpoints();
    final point = start ? ends.first : ends.last;
    _handlePosition = _paragraph
        .localToGlobal(point.point - Offset(0, _glyphHeight(start) / 2));
  }

  /// 拖动结束后才显示平台工具条，避免挡住手指和选区端点。
  void _showToolbar() {
    final overlay = _overlay;
    if (overlay == null || _range == null || !canShowMessageSelectionControls) {
      return;
    }
    showMessageSelectionToolbar(
      context: context,
      overlay: overlay,
      anchors: () => _range == null
          ? null
          : TextSelectionToolbarAnchors.fromSelection(
              renderBox: _paragraph,
              startGlyphHeight: _glyphHeight(true),
              endGlyphHeight: _glyphHeight(false),
              selectionEndpoints: _selectionEndpoints(),
            ),
      readCopy: _readCopy,
      clearSelection: _clearSelection,
      selectAll: () {
        _selectAll();
        _updateHandles();
      },
    );
  }

  /// 释放手柄拖动位置，工具条改用最终选区定位。
  void _endHandleDrag() {
    _handlePosition = null;
    _showToolbar();
  }

  /// 以手柄位移更新可移动端，保持另一端和富文本布局。
  void _moveHandle(bool start, DragUpdateDetails details) {
    final global = _handlePosition;
    final range = _range;
    if (global == null || range == null) return;
    final next = _handlePosition = global + details.delta;
    final offset = _offsetAt(next);
    final fixed = start ? range.end : range.start;
    if (start ? offset < fixed : offset > fixed) {
      _select(offset, fixed);
      _updateHandles();
    }
  }

  /// 取原段落选区的首尾字形边界，文字方向决定手柄朝向。
  List<TextSelectionPoint> _selectionEndpoints() {
    final boxes = _paragraph.getBoxesForSelection(_range!);
    return [
      TextSelectionPoint(
          Offset(boxes.first.start, boxes.first.bottom), boxes.first.direction),
      TextSelectionPoint(
          Offset(boxes.last.end, boxes.last.bottom), boxes.last.direction),
    ];
  }

  /// 依选区端点的实际字形高度定位平台手柄，适配行内组件造成的不同字高。
  double _glyphHeight(bool start) {
    final range = _range!;
    final boxes = _paragraph.getBoxesForSelection(range);
    final box = start ? boxes.first : boxes.last;
    return box.bottom - box.top;
  }

  /// 系统手柄跟随段落中的图层锚点，选区变化后更新朝向和行高。
  void _updateHandles() {
    if (_range == null) return;
    final endpoints = _selectionEndpoints();
    _overlay ??= SelectionOverlay(
      context: context,
      dragStartBehavior: DragStartBehavior.down,
      startHandleType: TextSelectionHandleType.left,
      lineHeightAtStart: _glyphHeight(true),
      onStartHandleDragStart: (_) => _startHandleDrag(true),
      onStartHandleDragUpdate: (details) => _moveHandle(true, details),
      onStartHandleDragEnd: (_) => _endHandleDrag(),
      endHandleType: TextSelectionHandleType.right,
      lineHeightAtEnd: _glyphHeight(false),
      onEndHandleDragStart: (_) => _startHandleDrag(false),
      onEndHandleDragUpdate: (details) => _moveHandle(false, details),
      onEndHandleDragEnd: (_) => _endHandleDrag(),
      selectionEndpoints: endpoints,
      selectionControls: messageTextSelectionControls(context),
      selectionDelegate: null,
      clipboardStatus: null,
      startHandleLayerLink: _startLink,
      endHandleLayerLink: _endLink,
      toolbarLayerLink: _toolbarLink,
    );
    _overlay!
      ..startHandleType = endpoints.first.direction == TextDirection.rtl
          ? TextSelectionHandleType.right
          : TextSelectionHandleType.left
      ..endHandleType = endpoints.last.direction == TextDirection.rtl
          ? TextSelectionHandleType.left
          : TextSelectionHandleType.right
      ..lineHeightAtStart = _glyphHeight(true)
      ..lineHeightAtEnd = _glyphHeight(false)
      ..selectionEndpoints = endpoints;
    syncMessageSelectionHandles();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final range = _range;
    final boxes = range == null ? null : _paragraph.getBoxesForSelection(range);
    final endpoints = range == null ? null : _selectionEndpoints();
    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: _startLongPress,
      onLongPressMoveUpdate: _updateLongPress,
      onLongPressEnd: (_) {
        _pressedPosition = null;
        _pressOrigin = null;
        _showToolbar();
      },
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          // 手柄锚点和高亮层不占布局空间，气泡尺寸始终由原段落决定。
          CustomPaint(
            foregroundPainter: boxes == null
                ? null
                : _MessageSelectionHighlight(
                    boxes.map((box) => box.toRect()).toList(),
                    DefaultSelectionStyle.of(context).selectionColor ??
                        Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.3),
                  ),
            child: KeyedSubtree(key: _paragraphKey, child: widget.child),
          ),
          if (endpoints != null) ...[
            messageSelectionAnchor(Offset.zero, _toolbarLink),
            if (messageSelectionAnchors.start)
              messageSelectionAnchor(endpoints.first.point, _startLink),
            if (messageSelectionAnchors.end)
              messageSelectionAnchor(endpoints.last.point, _endLink),
          ],
        ],
      ),
    );
  }
}

/// 工具条和手柄跟随气泡的绘制位置，锚点在叠层中不占正文空间。
Widget messageSelectionAnchor(Offset point, LayerLink link) => Positioned(
      left: point.dx,
      top: point.dy,
      child:
          CompositedTransformTarget(link: link, child: const SizedBox.shrink()),
    );

/// 复用 Flutter 的平台选择工具条，复制读取实时选区，全选只作用于当前气泡内容。
void showMessageSelectionToolbar({
  required BuildContext context,
  required SelectionOverlay overlay,
  required TextSelectionToolbarAnchors? Function() anchors,
  required Future<void> Function()? Function() readCopy,
  required VoidCallback clearSelection,
  required VoidCallback selectAll,
}) {
  if (overlay.toolbarIsVisible) return;
  overlay.showToolbar(
    context: context,
    contextMenuBuilder: (toolbarContext) {
      final position = anchors();
      if (position == null) return const SizedBox.shrink();
      final items = [
        ContextMenuButtonItem(
          type: ContextMenuButtonType.copy,
          onPressed: () {
            final copy = readCopy();
            if (copy == null) return;
            clearSelection();
            unawaited(copy());
          },
        ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.selectAll,
          onPressed: selectAll,
        ),
      ];
      final buttons = AdaptiveTextSelectionToolbar.getAdaptiveButtons(
          toolbarContext, items);
      return AdaptiveTextSelectionToolbar(
        anchors: position,
        children: [
          for (final (index, button) in buttons.indexed)
            Semantics(
              identifier:
                  'tim.message.selectionToolbar.${items[index].type.name}',
              child: button,
            ),
        ],
      );
    },
  );
}

/// 系统只接收可见文字，带格式或附件的选区同时保存聊天内可还原的片段。
Future<void> copySelectedMessageText(BuildContext context, String text,
    {CopiedChatMessage? content, String conversationId = ''}) async {
  try {
    if (content == null) {
      await Clipboard.setData(ClipboardData(text: text));
    } else {
      await MessageClipboard.copy(content, conversationId);
    }
    if (context.mounted) AppToast.show('已复制到剪贴板');
  } on Exception {
    if (context.mounted) Toast.error(context, '复制失败，请稍后重试');
  }
}

/// 普通正文和图文内容共用移动端的长按全选和复制规则。
bool supportsMessageTextSelection(TargetPlatform platform) =>
    platform == TargetPlatform.android ||
    platform == TargetPlatform.iOS ||
    platform == TargetPlatform.ohos;

/// 使用平台原始手柄图案，并让完整触摸区域优先于菜单遮罩接收拖动。
TextSelectionControls messageTextSelectionControls(BuildContext context) =>
    _MessageSelectionHandleControls(
      Theme.of(context).platform == TargetPlatform.iOS
          ? cupertinoTextSelectionHandleControls
          : materialTextSelectionHandleControls,
    );

/// 复用平台手柄的绘制和锚点，将 Flutter 的最小触摸区域保留给手柄。
class _MessageSelectionHandleControls extends TextSelectionControls
    with TextSelectionHandleControls {
  _MessageSelectionHandleControls(this._platform);

  final TextSelectionControls _platform;

  @override
  Size getHandleSize(double textLineHeight) {
    final size = _platform.getHandleSize(textLineHeight);
    return Size(math.max(kMinInteractiveDimension, size.width),
        math.max(kMinInteractiveDimension, size.height));
  }

  @override
  Offset getHandleAnchor(TextSelectionHandleType type, double textLineHeight) {
    final glyph = _platform.getHandleSize(textLineHeight);
    final target = getHandleSize(textLineHeight);
    return _platform.getHandleAnchor(type, textLineHeight) +
        Offset((target.width - glyph.width) / 2,
            (target.height - glyph.height) / 2);
  }

  @override
  Widget buildHandle(
      BuildContext context, TextSelectionHandleType type, double textLineHeight,
      [VoidCallback? onTap]) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      child: SizedBox.fromSize(
        size: getHandleSize(textLineHeight),
        child: Center(
          child: _platform.buildHandle(context, type, textLineHeight, onTap),
        ),
      ),
    );
  }
}

/// 在现有段落的字形矩形上叠加选区颜色，保持布局和点击区域。
class _MessageSelectionHighlight extends CustomPainter {
  const _MessageSelectionHighlight(this.rects, this.color);

  /// 原段落局部坐标中的字形矩形，换行和双向文字可以形成多个区域。
  final List<Rect> rects;

  /// 沿用主题的选区颜色，使字形和行内组件仍可辨认。
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (final rect in rects) {
      canvas.drawRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(_MessageSelectionHighlight oldDelegate) =>
      rects != oldDelegate.rects || color != oldDelegate.color;
}

/// 按排版使用的 UTF-16 范围提取正文，行内表情保留原令牌。
String _selectedMessageText(InlineSpan text, TextSelection range) {
  final result = StringBuffer();
  var offset = 0;
  text.visitChildren((span) {
    // WidgetSpan 在段落中只占一个位置，内部组件内容不参与字符偏移计算。
    final visible = span is TextSpan ? span.text ?? '' : '\uFFFC';
    final before = offset;
    offset += visible.length;
    if (offset <= range.start || span is ChatDisplayOnlySpan) return true;
    if (before >= range.end) return false;
    if (span is ExtendedWidgetSpan) {
      // 先用原令牌计算选区，写入系统剪贴板时才转换为表情名称。
      result.write(span.actualText);
    } else if (span is TextSpan) {
      final start = (range.start - before).clamp(0, visible.length);
      final end = (range.end - before).clamp(0, visible.length);
      result.write(visible.substring(start, end));
    }
    return true;
  });
  return result.toString();
}
