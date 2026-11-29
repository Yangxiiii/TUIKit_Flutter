import 'dart:ui' as ui;
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/gradient/gradient_config.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/rendering/paragraph.dart';
import 'package:tencent_chat_uikit/src/third_party/extended_text/src/extended/widgets/text_overflow_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

part 'package:tencent_chat_uikit/src/third_party/extended_text/src/official/widgets/rich_text.dart';

/// 将富文本样式和行内组件传给扩展段落排版。
class ExtendedRichText extends _RichText {
  ExtendedRichText({
    super.key,
    required super.text,
    super.textAlign = TextAlign.start,
    super.textDirection,
    super.softWrap = true,
    super.overflow = TextOverflow.clip,
    super.textScaler = TextScaler.noScaling,
    super.maxLines,
    super.locale,
    super.strutStyle,
    super.textWidthBasis = TextWidthBasis.parent,
    super.textHeightBehavior,
    super.selectionRegistrar,
    super.selectionColor,
    this.overflowWidget,
    this.ellipsis,
    this.canSelectPlaceholderSpan = true,
    this.gradientConfig,
  }) : super(
          children: _extractChildren(text, overflowWidget, textScaler),
        );

  final TextOverflowWidget? overflowWidget;

  /// 传给段落排版的截断文案，仅在省略模式下生效。
  final String? ellipsis;

  /// if false, it will skip PlaceholderSpan
  final bool canSelectPlaceholderSpan;

  /// Configuration for applying gradients to text.
  ///
  /// [gradient] is the gradient that will be applied to the text.
  /// [ignoreWidgetSpan] determines whether `WidgetSpan` elements should be
  /// included in the gradient application. By default, widget spans are ignored.
  /// [mode] specifies how the gradient should be applied to the text. The default
  /// is [GradientRenderMode.fullText], meaning the gradient will apply to the entire text.
  /// [ignoreRegex] is a regular expression used to exclude certain parts of the text
  /// from the gradient effect. For example, it can be used to exclude specific characters
  /// or words (like emojis or special symbols) from the gradient application.
  final GradientConfig? gradientConfig;
  @override
  ExtendedRenderParagraph createRenderObject(BuildContext context) {
    assert(textDirection != null || debugCheckHasDirectionality(context));
    return ExtendedRenderParagraph(
      text,
      textAlign: textAlign,
      textDirection: textDirection ?? Directionality.of(context),
      softWrap: softWrap,
      overflow: overflow,
      ellipsis: ellipsis,
      textScaler: textScaler,
      maxLines: maxLines,
      strutStyle: strutStyle,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
      locale: locale ?? Localizations.maybeLocaleOf(context),
      registrar: selectionRegistrar,
      selectionColor: selectionColor,
      overflowWidget: overflowWidget,
      canSelectPlaceholderSpan: canSelectPlaceholderSpan,
      gradientConfig: gradientConfig,
    );
  }

  @override
  void updateRenderObject(
      BuildContext context, ExtendedRenderParagraph renderObject) {
    assert(textDirection != null || debugCheckHasDirectionality(context));
    renderObject
      ..text = text
      ..textAlign = textAlign
      ..textDirection = textDirection ?? Directionality.of(context)
      ..softWrap = softWrap
      ..overflow = overflow
      ..ellipsis = ellipsis
      ..textScaler = textScaler
      ..maxLines = maxLines
      ..strutStyle = strutStyle
      ..textWidthBasis = textWidthBasis
      ..textHeightBehavior = textHeightBehavior
      ..locale = locale ?? Localizations.maybeLocaleOf(context)
      ..registrar = selectionRegistrar
      ..selectionColor = selectionColor
      ..overflowWidget = overflowWidget
      ..canSelectPlaceholderSpan = canSelectPlaceholderSpan
      ..gradientConfig = gradientConfig;
  }

  /// Traverses the InlineSpan tree and depth-first collects the list of
  /// child widgets that are created in WidgetSpans.
  // TODO(zmtzawqlp): _extractChildren has replace with WidgetSpan.extractFromInlineSpan
  static List<Widget> _extractChildren(
    InlineSpan span,
    TextOverflowWidget? overflowWidget,
    TextScaler textScaler,
  ) {
    final List<Widget> result = <Widget>[
      ...WidgetSpan.extractFromInlineSpan(span, textScaler)
    ];

    if (overflowWidget != null) {
      result.add(Semantics(
        tagForChildren: PlaceholderSpanIndexSemanticsTag(result.length),
        child: overflowWidget,
      ));
      if (overflowWidget.position == TextOverflowPosition.auto) {
        result.add(Semantics(
          tagForChildren: PlaceholderSpanIndexSemanticsTag(result.length),
          child: overflowWidget,
        ));
      }
    }
    return result;
  }
}
