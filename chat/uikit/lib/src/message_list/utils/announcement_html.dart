import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import 'rich_content_message.dart';

part 'announcement_layout.dart';

/// 识别 TinyMCE 常见标签，避免把纯文本中的比较符号或自定义占位符当作 HTML。
final _announcementHtmlTag = RegExp(
  r'<!--|<!doctype\s|</?(?:html|head|body|p|div|section|span|br|hr|h[1-6]|'
  r'ul|ol|li|blockquote|a|img|figure|figcaption|strong|b|em|i|u|s|strike|del|'
  r'sup|sub|mark|font|video|table|tr|td|th|pre|code|script|style|template|noscript|iframe)(?=[\s/>])',
  caseSensitive: false,
);

/// 摘要和排版都不能遍历脚本、样式及嵌入页面的子树。
const _ignoredTags = {
  'head',
  'title',
  'script',
  'style',
  'template',
  'noscript',
  'iframe',
  'object',
  'embed',
};

/// 将后台 HTML 正文转换成公告使用的图文块。返回 null 表示应按普通文本处理。
RichContentMessage? parseAnnouncementHtml(String source) {
  if (!_announcementHtmlTag.hasMatch(source)) return null;
  final builder = _AnnouncementHtmlBlocks();
  builder.add(html.parseFragment(source));
  return builder.finish();
}

/// 同一份公告的排版和媒体快照。只有清理过的正文可以进入 HTML 排版组件。
final class AnnouncementDocument {
  const AnnouncementDocument._(this.markup, this.content);

  /// 保留文字样式和表格结构，媒体只留下当前快照的块序号。
  final String markup;

  /// 图片和视频预览、保存、转发所用的原始顺序，排版信息不进入消息协议。
  final RichContentMessage content;

  /// 仅正文排版副本可按需保留空段落，摘要和媒体索引仍由原始节点生成。
  static AnnouncementDocument? tryParse(String source,
      {bool preserveEmptyParagraphs = false}) {
    if (!_announcementHtmlTag.hasMatch(source)) return null;
    final fragment = html.parseFragment(source);
    final indexes = <dom.Element, int>{};
    final builder = _AnnouncementHtmlBlocks(indexes)..add(fragment);
    return AnnouncementDocument._(
        _announcementLayout(fragment, indexes,
            preserveEmptyParagraphs: preserveEmptyParagraphs),
        builder.finish());
  }
}

/// 按页面阅读顺序提取摘要文字和可预览的媒体。
final class _AnnouncementHtmlBlocks {
  _AnnouncementHtmlBlocks([this._indexes]);

  /// 按节点身份关联快照，避免重复地址导致预览和转发指向第一张图片。
  final Map<dom.Element, int>? _indexes;
  final _blocks = <RichContentBlock>[];
  final _text = StringBuffer();

  /// 遍历 HTML 节点。嵌套样式跟随文字，图片和视频独立成块并保留原位置。
  void add(
    dom.Node node, {
    Set<String> markers = const {},
    Uri? link,
    String indent = '',
    bool startsListItem = false,
  }) {
    if (node is dom.Text) {
      _addText(node.data, markers, link);
      return;
    }
    final tag = node is dom.Element ? node.localName : null;
    if (_ignoredTags.contains(tag)) return;
    // 先处理媒体和列表，避免把子节点再次拼入正文。
    switch (tag) {
      case 'img':
        _addImage(node as dom.Element, markers, link);
        return;
      case 'video':
        _addVideo(node as dom.Element);
        return;
      case 'br':
        _text.write('  \n$indent');
        return;
      case 'hr':
        _text.write('\n\n---\n\n$indent');
        return;
      case 'ul' || 'ol':
        _addList(node as dom.Element, markers, link, indent);
        return;
    }

    // 标题和段落在 Markdown 中需要独立分块，表格按行保留可读文字。
    final heading = tag != null && RegExp(r'^h[1-6]$').hasMatch(tag);
    final paragraph = heading ||
        switch (tag) {
          'p' ||
          'div' ||
          'section' ||
          'blockquote' ||
          'figure' ||
          'figcaption' ||
          'table' ||
          'tr' ||
          'pre' =>
            true,
          _ => false,
        };
    if (paragraph && !startsListItem) _text.write('\n\n$indent');
    if (heading) _text.write('${'#' * int.parse(tag[1])} ');
    if (tag == 'a') link = _webUri((node as dom.Element).attributes['href']);
    if (node is dom.Element) markers = _formatMarkers(node, markers);
    for (final child in node.nodes) {
      add(child, markers: markers, link: link, indent: indent);
    }
    if (paragraph) _text.write('\n\n');
    if (tag == 'td' || tag == 'th') _text.write(' ');
  }

  /// 保留 HTML 行内间距，并转义正文中的 Markdown 符号，避免用户文字生成额外格式。
  void _addText(String source, Set<String> markers, Uri? link) {
    final text = source.replaceAll(RegExp(r'[ \t\r\n\f]+'), ' ');
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _text.write(text);
      return;
    }
    final escaped = trimmed.replaceAllMapped(
      RegExp(r'[\\`*_{}\[\]()#+.!~<>|=&-]'),
      (match) => '\\${match[0]}',
    );
    final marked =
        '${markers.join()}$escaped${markers.toList().reversed.join()}';
    if (text != text.trimLeft()) _text.write(' ');
    _text.write(link == null ? marked : '[$marked](<$link>)');
    if (text != text.trimRight()) _text.write(' ');
  }

  /// 兼容 TinyMCE 用 span 的行内样式表达加粗、斜体、下划线或删除线的情况。
  Set<String> _formatMarkers(dom.Element element, Set<String> inherited) {
    final tag = element.localName;
    final style = element.attributes['style']?.toLowerCase() ?? '';
    return {
      if (inherited.contains('**') ||
          tag == 'strong' ||
          tag == 'b' ||
          RegExp(r'font-weight:\s*(?:bold|[6-9]00)\b').hasMatch(style))
        '**',
      if (inherited.contains('*') ||
          tag == 'em' ||
          tag == 'i' ||
          RegExp(r'font-style:\s*italic\b').hasMatch(style))
        '*',
      if (inherited.contains('~') ||
          tag == 'u' ||
          RegExp(r'text-decoration(?:-line)?:[^;]*\bunderline\b')
              .hasMatch(style))
        '~',
      if (inherited.contains('~~') ||
          tag == 's' ||
          tag == 'strike' ||
          tag == 'del' ||
          RegExp(r'text-decoration(?:-line)?:[^;]*\bline-through\b')
              .hasMatch(style))
        '~~',
    };
  }

  /// 补齐列表标记和嵌套缩进，编号按 HTML 列表起始值计算。
  void _addList(
      dom.Element list, Set<String> markers, Uri? link, String indent) {
    final ordered = list.localName == 'ol';
    var index =
        (int.tryParse(list.attributes['start'] ?? '') ?? 1).clamp(0, 999999999);
    _text.write('\n');
    for (final item
        in list.children.where((child) => child.localName == 'li')) {
      final marker = ordered ? '${index++}. ' : '- ';
      _text.write('$indent$marker');
      final itemIndent = indent + ' ' * marker.length;
      // 编辑器可能给列表项套一层段落，首段承接标记，后续分段使用列表缩进。
      final first = item.nodes.indexWhere(
        (child) =>
            child is dom.Element ||
            child is dom.Text && child.data.trim().isNotEmpty,
      );
      for (final (position, child) in item.nodes.indexed) {
        if (position < first) continue;
        add(child,
            markers: markers,
            link: link,
            indent: itemIndent,
            startsListItem: position == first);
      }
      _text.write('\n');
    }
    _text.write('\n');
  }

  /// 图片缺少可加载的网络地址时保留替代文字；尺寸缺失时沿用媒体解码。
  void _addImage(dom.Element image, Set<String> markers, Uri? link) {
    final url = _webUri(image.attributes['src']);
    if (url == null) {
      _addText(image.attributes['alt'] ?? '', markers, link);
      return;
    }
    _flushText();
    _indexes?[image] = _blocks.length;
    _blocks.add(RichImageBlock(
      url.toString(),
      _dimension(image.attributes['width']),
      _dimension(image.attributes['height']),
    ));
  }

  /// 编辑器只写视频地址，旧内容也可能用子节点列出多个来源。
  void _addVideo(dom.Element video) {
    final url = _webUri(video.attributes['src']) ??
        video.children
            .where((child) => child.localName == 'source')
            .map((child) => _webUri(child.attributes['src']))
            .nonNulls
            .firstOrNull;
    if (url == null) {
      _addText(video.text, const {}, null);
      return;
    }
    // 文件大小未知时沿用旧视频的零值，下载器会校验实际下载的文件。
    final name =
        (url.pathSegments.lastOrNull ?? '').split(RegExp(r'[/\\]')).last;
    final mime = switch (name.split('.').last.toLowerCase()) {
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'm4v' => 'video/x-m4v',
      _ => 'video/mp4',
    };
    _flushText();
    _indexes?[video] = _blocks.length;
    _blocks.add(RichFileBlock(
      url.toString(),
      name.isEmpty ? '视频.mp4' : name,
      0,
      mime,
      thumbnailUrl: _webUri(video.attributes['poster'])?.toString(),
      width: _dimension(video.attributes['width']),
      height: _dimension(video.attributes['height']),
    ));
  }

  /// 正文和摘要都从同一份有序块读取，只有排版空白的 HTML 不产生内容块。
  RichContentMessage finish() {
    _flushText();
    return RichContentMessage(List.unmodifiable(_blocks));
  }

  /// 在媒体前结束上一段文字，让图片和视频使用独立的预览入口。
  void _flushText() {
    final value = _text.toString().trim();
    if (value.isNotEmpty) _blocks.add(RichTextBlock(value));
    _text.clear();
  }
}

/// 公告没有可靠的页面基址，仅允许可交给现有链接和媒体组件的绝对 HTTP(S) 地址。
Uri? _webUri(String? raw) {
  final uri = raw == null ? null : Uri.tryParse(raw.trim());
  return uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}

int? _dimension(String? raw) {
  final dimension = int.tryParse(raw ?? '');
  return dimension != null && dimension > 0 ? dimension : null;
}
