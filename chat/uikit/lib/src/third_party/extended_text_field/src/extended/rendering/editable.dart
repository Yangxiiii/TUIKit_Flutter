part of 'package:tencent_chat_uikit/src/third_party/extended_text_field/src/extended/widgets/text_field.dart';

/// 维护富文本原子元素的光标与绘制坐标，并向输入装饰层提供有效的视口基线。
class ExtendedRenderEditable extends _RenderEditable {
  ExtendedRenderEditable({
    super.text,
    required super.textDirection,
    super.textAlign = TextAlign.start,
    super.cursorColor,
    super.backgroundCursorColor,
    super.showCursor,
    super.hasFocus,
    required super.startHandleLayerLink,
    required super.endHandleLayerLink,
    super.maxLines = 1,
    super.minLines,
    super.expands = false,
    super.strutStyle,
    super.selectionColor,
    super.textScaler = TextScaler.noScaling,
    super.selection,
    required super.offset,
    super.ignorePointer = false,
    super.readOnly = false,
    super.forceLine = true,
    super.textHeightBehavior,
    super.textWidthBasis = TextWidthBasis.parent,
    super.obscuringCharacter = '•',
    super.obscureText = false,
    super.locale,
    super.cursorWidth = 1.0,
    super.cursorHeight,
    super.cursorRadius,
    super.paintCursorAboveText = false,
    super.cursorOffset = Offset.zero,
    super.devicePixelRatio = 1.0,
    super.selectionHeightStyle = ui.BoxHeightStyle.tight,
    super.selectionWidthStyle = ui.BoxWidthStyle.tight,
    super.enableInteractiveSelection,
    super.floatingCursorAddedMargin = const EdgeInsets.fromLTRB(4, 4, 4, 5),
    super.promptRectRange,
    super.promptRectColor,
    super.clipBehavior = Clip.hardEdge,
    required super.textSelectionDelegate,
    super.painter,
    super.foregroundPainter,
    super.children,
    bool centerCaretOnTextLine = false,
    this.supportSpecialText = false,
  }) : _centerCaretOnTextLine = centerCaretOnTextLine {
    _findSpecialInlineSpanBase(text);
  }

  bool supportSpecialText = false;
  bool _hasSpecialInlineSpanBase = false;
  bool get hasSpecialInlineSpanBase =>
      supportSpecialText && _hasSpecialInlineSpanBase;

  /// 是否用实际文字行校准光标，只有聊天编辑入口启用。
  bool _centerCaretOnTextLine;

  set centerCaretOnTextLine(bool value) {
    if (value == _centerCaretOnTextLine) return;
    _centerCaretOnTextLine = value;
    markNeedsPaint();
  }

  void _findSpecialInlineSpanBase(InlineSpan? span) {
    _hasSpecialInlineSpanBase = false;
    span?.visitChildren((InlineSpan span) {
      if (span is SpecialInlineSpanBase) {
        _hasSpecialInlineSpanBase = true;
        return false;
      }
      return true;
    });
  }

  @override
  set text(InlineSpan? value) {
    if (_textPainter.text == value) {
      return;
    }
    _findSpecialInlineSpanBase(value);
    super.text = value;
  }

  @override
  String get plainText {
    return ExtendedTextLibraryUtils.textSpanToActualText(_textPainter.text!);
  }

  /// 对外基线必须落在滚动视口内，段落中高于视口的媒体仍按原尺寸绘制和滚动。
  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) {
    // InputDecorator 会按基线计算底部补偿，越界基线会把整个可滚动区域移出输入框。
    return super
        .computeDistanceToActualBaseline(baseline)
        .clamp(0.0, size.height)
        .toDouble();
  }

  /// 按视觉行校准光标，图片行以占位元素为准，文字行沿用平台光标高度。
  @override
  Rect getLocalRectForCaret(TextPosition caretPosition) {
    final caretRect = super.getLocalRectForCaret(caretPosition);
    final displayedText = text?.toPlainText() ?? '';
    final followsHardBreak = caretPosition.offset > 0 &&
        caretPosition.offset <= displayedText.length &&
        displayedText.codeUnitAt(caretPosition.offset - 1) == 0x0A;
    // 段落引擎会把图片行高重复计入末尾空行，直接从上一视觉行底部开始新行。
    if (followsHardBreak) {
      final previousLine = _textPainter.getLineBoundary(
        TextPosition(
          offset: caretPosition.offset - 1,
          affinity: TextAffinity.upstream,
        ),
      );
      final previousBoxes = super.getBoxesForSelection(
        TextSelection(
          baseOffset: previousLine.start,
          extentOffset: previousLine.end,
        ),
      );
      if (previousBoxes.any(
        (box) => box.bottom - box.top > preferredLineHeight,
      )) {
        final previousBottom =
            previousBoxes.map((box) => box.bottom).reduce(math.max);
        return Rect.fromLTWH(
          caretRect.left,
          previousBottom,
          caretRect.width,
          preferredLineHeight,
        );
      }
    }
    if (cursorHeight <= preferredLineHeight) {
      return _centerCaretOnTextLine
          ? _centerTextCaret(caretPosition, caretRect)
          : caretRect;
    }
    // 含媒体的逻辑行可能已经折行，按当前位置判断实际视觉行是否仍有图片。
    final line = _textPainter.getLineBoundary(caretPosition);
    if (line.isCollapsed) {
      final defaultPrototype = Rect.fromLTWH(
        0,
        _kCaretHeightOffset,
        cursorWidth,
        preferredLineHeight - 2 * _kCaretHeightOffset,
      );
      final offset = _textPainter.getOffsetForCaret(
            caretPosition,
            defaultPrototype,
          ) +
          cursorOffset +
          _paintOffset;
      final rect = Rect.fromLTWH(
        caretRect.left,
        offset.dy - 2 * _kCaretHeightOffset,
        caretRect.width,
        preferredLineHeight,
      );
      return rect.shift(_snapToPhysicalPixel(rect.topLeft));
    }
    final boxes = super.getBoxesForSelection(
      TextSelection(baseOffset: line.start, extentOffset: line.end),
    );
    if (boxes.isEmpty) return caretRect;
    final tallest = boxes.reduce(
      (current, box) =>
          box.bottom - box.top > current.bottom - current.top ? box : current,
    );
    final boxHeight = tallest.bottom - tallest.top;
    final targetHeight =
        boxHeight >= caretRect.height ? caretRect.height : preferredLineHeight;
    return Rect.fromLTWH(
      caretRect.left,
      tallest.top + (boxHeight - targetHeight) / 2,
      caretRect.width,
      targetHeight,
    );
  }

  /// 空正文用首行高度兜底，已有内容以实际行高和滚动偏移定位。
  Rect _centerTextCaret(TextPosition position, Rect caretRect) {
    final lines = _textPainter.computeLineMetrics();
    var center = preferredLineHeight / 2;
    if (lines.isNotEmpty) {
      final line = lines[_lineNumberFor(position, lines).key];
      center = line.baseline + (line.descent - line.ascent) / 2;
    }
    final aligned = caretRect.shift(
      Offset(
          0, center + _paintOffset.dy + cursorOffset.dy - caretRect.center.dy),
    );
    return aligned.shift(_snapToPhysicalPixel(aligned.topLeft));
  }

  /// Move the selection to the beginning or end of a word.
  ///
  /// {@macro flutter.rendering.RenderEditable.selectPosition}
  @override
  void selectWordEdge({required SelectionChangedCause cause}) {
    _computeTextMetricsIfNeeded();
    assert(_lastTapDownPosition != null);
    final TextPosition position = _textPainter.getPositionForOffset(
        globalToLocal(_lastTapDownPosition!) - _paintOffset);
    final TextRange word = _textPainter.getWordBoundary(position);
    late TextSelection newSelection;
    if (position.offset <= word.start) {
      newSelection = TextSelection.collapsed(offset: word.start);
    } else {
      newSelection = TextSelection.collapsed(
          offset: word.end, affinity: TextAffinity.upstream);
    }

    /// zmtzawqlp
    newSelection = hasSpecialInlineSpanBase
        ? ExtendedTextLibraryUtils
            .convertTextPainterSelectionToTextInputSelection(
                text!, newSelection)
        : newSelection;
    _setSelection(newSelection, cause);
  }

  @override

  /// Select text between the global positions [from] and [to].
  ///
  /// [from] corresponds to the [TextSelection.baseOffset], and [to] corresponds
  /// to the [TextSelection.extentOffset].
  void selectPositionAt(
      {required Offset from,
      Offset? to,
      required SelectionChangedCause cause}) {
    _computeTextMetricsIfNeeded();
    TextPosition fromPosition =
        _textPainter.getPositionForOffset(globalToLocal(from) - _paintOffset);
    TextPosition? toPosition = to == null
        ? null
        : _textPainter.getPositionForOffset(globalToLocal(to) - _paintOffset);
    // zmtzawqlp
    if (hasSpecialInlineSpanBase) {
      fromPosition =
          ExtendedTextLibraryUtils.convertTextPainterPostionToTextInputPostion(
              text!, fromPosition)!;
      toPosition =
          ExtendedTextLibraryUtils.convertTextPainterPostionToTextInputPostion(
              text!, toPosition);
    }
    final int baseOffset = fromPosition.offset;
    final int extentOffset = toPosition?.offset ?? fromPosition.offset;

    final TextSelection newSelection = TextSelection(
      baseOffset: baseOffset,
      extentOffset: extentOffset,
      affinity: fromPosition.affinity,
    );

    _setSelection(newSelection, cause);
  }

  @override
  TextSelection getWordAtOffset(TextPosition position) {
    final TextSelection selection = super.getWordAtOffset(position);

    /// zmt
    return hasSpecialInlineSpanBase
        ? ExtendedTextLibraryUtils
            .convertTextPainterSelectionToTextInputSelection(text!, selection,
                selectWord: true)
        : selection;
  }

  @override
  List<TextSelectionPoint> getEndpointsForSelection(TextSelection selection) {
    // zmtzawqlp
    if (hasSpecialInlineSpanBase) {
      selection = ExtendedTextLibraryUtils
          .convertTextInputSelectionToTextPainterSelection(text!, selection);
    }

    return super.getEndpointsForSelection(selection);
  }

  @override
  set selection(TextSelection? value) {
    if (_selection == value) {
      return;
    }
    _selection = value;
    _selectionPainter.highlightedRange = getActualSelection();
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void setPromptRectRange(TextRange? newRange) {
    _autocorrectHighlightPainter.highlightedRange =
        getActualSelection(newRange: newRange);
  }

  TextSelection? getActualSelection({TextRange? newRange}) {
    TextSelection? value = selection;
    if (newRange != null) {
      value =
          TextSelection(baseOffset: newRange.start, extentOffset: newRange.end);
    }

    return hasSpecialInlineSpanBase
        ? ExtendedTextLibraryUtils
            .convertTextInputSelectionToTextPainterSelection(text!, value!)
        : value;
  }
}
