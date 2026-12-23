part of 'custom_message_widget.dart';

/// 保留公告的 HTML 排版，图片和视频交回图文正文以共用预览工具栏。
final class _AnnouncementHtmlBody extends StatelessWidget {
  const _AnnouncementHtmlBody({
    required this.document,
    required this.style,
    required this.maxWidth,
    required this.mediaBuilder,
  });

  /// 清理后的排版和本次预览所用的媒体快照。
  final AnnouncementDocument document;

  /// 未指定行内格式的文字沿用公告页的字号与主题色。
  final TextStyle style;

  /// 所在页面传入的正文宽度，单位为逻辑像素。
  final double maxWidth;

  /// 按图文块序号构建图片或视频，序号包含媒体前的文字块。
  final Widget Function(BuildContext, int) mediaBuilder;

  @override
  Widget build(BuildContext context) {
    return fwfh.HtmlWidget(
      document.markup,
      textStyle: style,
      factoryBuilder: _AnnouncementWidgetFactory.new,
      // 媒体地址不写入排版，同样的文字切换公告时必须刷新点击回调和媒体。
      rebuildTriggers: [document, maxWidth],
      onTapUrl: (url) =>
          launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
      customWidgetBuilder: (element) {
        // 首行缩进作为行内空白参与换行，不改变后续各行的起点。
        final indent = _length(element.attributes['data-indent']);
        if (indent != null) {
          return fwfh.InlineCustomWidget(child: SizedBox(width: indent));
        }
        final index = int.tryParse(element.attributes['data-media'] ?? '');
        if (index == null) return null;
        final width = _length(element.attributes['data-width']);
        final height = _length(element.attributes['data-height']);
        return Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxWidth: width ?? maxWidth,
                maxHeight: height ?? double.infinity),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Builder(builder: (tile) => mediaBuilder(tile, index)),
            ),
          ),
        );
      },
    );
  }

  /// 编辑器可保存百分比、像素、磅或相对字号，非法尺寸沿用正文约束。
  double? _length(String? input) {
    if (input == null) return null;
    final match = RegExp(r'^(\d+(?:\.\d+)?)(px|pt|em|%)?$').firstMatch(input);
    if (match == null) return null;
    final value = double.tryParse(match[1]!);
    if (value == null || !value.isFinite || value <= 0) return null;
    final factor = switch (match[2]) {
      '%' => maxWidth / 100,
      'em' => style.fontSize ?? 14,
      'pt' => 96 / 72,
      _ => 1.0,
    };
    return math.min(maxWidth, value * factor);
  }
}

/// 为窄屏表格保留可读列宽，并沿用聊天已注册的行内表情。
final class _AnnouncementWidgetFactory extends fwfh.WidgetFactory {
  /// 按最长一行的列数为窄屏表格保留可读宽度。
  @override
  Widget? buildHorizontalScrollView(fwfh.BuildTree tree, Widget child) {
    if (tree.element.localName == 'table' && child is fwfh.CssSizingHint) {
      // 合并单元格按跨列数计入，避免窄屏下每行只能放下一个汉字。
      var columns = 0;
      for (final row in tree.element.querySelectorAll('tr')) {
        var count = 0;
        for (final cell in row.children) {
          count += int.tryParse(cell.attributes['colspan'] ?? '') ?? 1;
        }
        columns = math.max(columns, count);
      }
      // 给每列留出约六个正文字的排版空间，超出视口仍由原滚动容器处理。
      final readableWidth = columns * 84.0;
      child = fwfh.CssSizingHint(
        minWidth: math.max(child.minWidth ?? 0, readableWidth),
        maxWidth: math.max(child.maxWidth ?? 0, readableWidth),
        child: child.child,
      );
    }
    return super.buildHorizontalScrollView(tree, child);
  }

  /// 已知表情转换为行内图片，未知编码和原有手势交由排版库处理。
  @override
  InlineSpan? buildTextSpan({
    List<InlineSpan>? children,
    GestureRecognizer? recognizer,
    TextStyle? style,
    String? text,
  }) {
    if (text == null || !EmojiManager.tokenPattern.hasMatch(text)) {
      return super.buildTextSpan(
          children: children, recognizer: recognizer, style: style, text: text);
    }
    return TextSpan(
      style: style,
      recognizer: recognizer,
      children: [
        ...EmojiManager.buildInlineSpans(text, size: style?.fontSize ?? 14),
        ...?children,
      ],
    );
  }
}
