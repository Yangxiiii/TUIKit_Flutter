part of 'announcement_html.dart';

/// 只允许管理端正文需要的排版属性，禁止样式在媒体预览流程之外加载资源。
final _layoutProperty = RegExp(
  r'^(?:color|background-color|font-(?:family|size|weight|style)|'
  r'text-(?:align|decoration|decoration-line|indent)|line-height|vertical-align|'
  r'white-space|list-style-type|width|height|max-width|'
  r'(?:margin|padding)(?:-(?:left|right|top|bottom))?|'
  r'border(?:-(?:left|right|top|bottom))?(?:-(?:width|style|color|collapse|spacing))?)$',
);

/// 仅复制正文结构和安全属性，避免编辑器粘贴的链接、资源或自定义标记绕过宿主。
String _announcementLayout(
    dom.DocumentFragment source, Map<dom.Element, int> indexes,
    {required bool preserveEmptyParagraphs}) {
  final result = dom.DocumentFragment();

  // 重新创建节点，让原文中的标签字符按文字转义，媒体序号只能来自本次解析。
  void copy(dom.Node parent, dom.Node node) {
    if (node is dom.Text) {
      parent.append(dom.Text(node.data));
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName;
    if (_ignoredTags.contains(tag)) return;
    final styles = _layoutStyles(node);
    if (tag == 'img' || tag == 'video') {
      final index = indexes[node];
      if (index == null) {
        parent.append(
            dom.Text(tag == 'img' ? node.attributes['alt'] : node.text));
        return;
      }
      final placeholder = dom.Element.tag('span');
      placeholder.attributes['data-media'] = '$index';
      for (final dimension in ['width', 'height']) {
        final value = styles[dimension] ?? node.attributes[dimension];
        if (value != null) placeholder.attributes['data-$dimension'] = value;
      }
      parent.append(placeholder);
      return;
    }

    // 未识别的容器只保留内容，表格和列表保留布局所需的结构属性。
    if (!const {
      'p',
      'div',
      'section',
      'span',
      'br',
      'hr',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'ul',
      'ol',
      'li',
      'blockquote',
      'a',
      'figure',
      'figcaption',
      'strong',
      'b',
      'em',
      'i',
      'u',
      's',
      'strike',
      'del',
      'sup',
      'sub',
      'mark',
      'font',
      'table',
      'caption',
      'thead',
      'tbody',
      'tfoot',
      'tr',
      'td',
      'th',
      'pre',
      'code',
    }.contains(tag)) {
      for (final child in node.nodes) {
        copy(parent, child);
      }
      return;
    }
    final element = dom.Element.tag(tag);
    parent.append(element);
    // 管理端表格依赖编辑器的默认边线和内边距，显式属性仍优先。
    if (tag == 'table') {
      element.attributes
          .addAll({'border': '1', 'cellpadding': '6', 'cellspacing': '0'});
      styles.putIfAbsent('border-collapse', () => 'collapse');
    }
    for (final key in const [
      'align',
      'valign',
      'start',
      'type',
      'dir',
      'width',
      'height',
      'border',
      'cellpadding',
      'cellspacing',
      'color',
      'face',
      'size'
    ]) {
      final value = node.attributes[key];
      if (value != null) element.attributes[key] = value;
    }
    for (final key in const ['rowspan', 'colspan']) {
      final value = _dimension(node.attributes[key]);
      if (value != null) {
        element.attributes[key] = value.clamp(1, 1000).toString();
      }
    }
    // 只允许原有 HTTP(S) 外链，媒体和非网页地址不传给外部应用。
    if (tag == 'a') {
      final url = _webUri(node.attributes['href']);
      if (url != null) element.attributes['href'] = url.toString();
    }
    // 排版库支持段落缩进的内边距，首行缩进单独占用首行的水平空间。
    final indent = styles.remove('text-indent');
    if (indent != null) {
      element
          .append(dom.Element.tag('span')..attributes['data-indent'] = indent);
    }
    // 排版库只识别 pre，公告编辑器的其他保留换行模式也需要保留文本节点中的回车。
    if (preserveEmptyParagraphs &&
        const {'pre-wrap', 'pre-line', 'break-spaces'}
            .contains(styles['white-space']?.toLowerCase())) {
      styles['white-space'] = 'pre';
    }
    if (styles.isNotEmpty) {
      element.attributes['style'] =
          styles.entries.map((e) => '${e.key}:${e.value}').join(';');
    }
    // 空段落只有缩进时高度为零，用不换行空格撑起一行，随正文字号一起缩放。
    if (preserveEmptyParagraphs && _isEmptyParagraph(node)) {
      element.append(dom.Text('\u00a0'));
      return;
    }
    for (final child in node.nodes) {
      copy(element, child);
    }
  }

  for (final node in source.nodes) {
    copy(result, node);
  }
  return result.outerHtml;
}

/// 只识别编辑器空段落，不把外层容器或图片、视频占位当作空行。
bool _isEmptyParagraph(dom.Element node) {
  final paragraphDiv = node.localName == 'div' &&
      (node.classes.isEmpty || node.classes.contains('rich-text-paragraph'));
  if (node.localName != 'p' && !paragraphDiv) return false;

  // 编辑器可能用空的行内样式或单个换行标签占位，多个换行仍按原文排版。
  var breaks = 0;
  bool empty(dom.Node child) {
    if (child is dom.Text) return child.data.trim().isEmpty;
    if (child is! dom.Element) return false;
    if (child.localName == 'br') return ++breaks == 1;
    return const {'span', 'b', 'strong', 'i', 'em', 'u', 's'}
            .contains(child.localName) &&
        child.nodes.every(empty);
  }

  return node.nodes.every(empty);
}

/// 兼容编辑器的简单背景色简写，丢弃外部资源、样式表引用和转义表达式。
Map<String, String> _layoutStyles(dom.Element element) {
  final styles = <String, String>{};
  // 逐条筛选属性，单个不支持的值不影响同一段文字的其他声明。
  for (final declaration in (element.attributes['style'] ?? '').split(';')) {
    final colon = declaration.indexOf(':');
    if (colon < 1) continue;
    final key = declaration.substring(0, colon).trim().toLowerCase();
    final value = declaration.substring(colon + 1).trim();
    if (value.isEmpty ||
        RegExp(r'[\\{}@]|url\s*\(', caseSensitive: false).hasMatch(value)) {
      continue;
    }
    final property = key == 'background' ? 'background-color' : key;
    if (_layoutProperty.hasMatch(property)) styles[property] = value;
  }
  return styles;
}
