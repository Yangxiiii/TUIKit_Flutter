/// 编辑器写入和读取格式标签时的固定优先级，也是消息展示的格式识别顺序。
const richContentMarkdownFormatOrder = ['**', '~~', '*', '~'];

/// 只在可能开启格式、链接或代码块的位置调用完整解析。
final richContentMarkdownStartPattern = RegExp(r'[*~\[`]');

/// 格式配对时还要检查转义和行尾，正文可以整段跳过。
final _markdownFormatBoundaryPattern = RegExp(r'[*~\\`\n]');

/// 光标样式识别需跳过被转义的标记。
final _markdownCursorBoundaryPattern = RegExp(r'[*~\[\\`]');

/// 按原文光标返回显式格式；正文起点不选中、末尾沿用左侧样式，嵌套叠加，忽略代码及链接地址。
Set<String> richContentMarkdownFormatsAt(String text, int offset) {
  if (offset < 0 || offset > text.length) return const {};
  var cursor = 0;
  while (cursor < offset &&
      (cursor = text.indexOf(_markdownCursorBoundaryPattern, cursor)) >= 0 &&
      cursor < offset) {
    // 转义和代码中的字面标记不代表编辑格式，不能点入这些内容后误选工具条。
    if (text[cursor] == '\\') {
      cursor += 2;
      continue;
    }
    if (text[cursor] == '`') {
      final run = RegExp(r'`+').matchAsPrefix(text, cursor)!.group(0)!;
      final end = text.indexOf(run, cursor + run.length);
      cursor = end < 0 ? text.length : end + run.length;
      continue;
    }
    final link = text[cursor] == '['
        ? richContentMarkdownPattern.matchAsPrefix(text, cursor)
        : null;
    final label = link?.group(10);
    if (link != null && label != null) {
      final labelStart = cursor + 1;
      if (offset >= labelStart && offset <= labelStart + label.length) {
        return richContentMarkdownFormatsAt(label, offset - labelStart);
      }
      if (offset == link.end) {
        return richContentMarkdownFormatsAt(label, label.length);
      }
      cursor = link.end;
      continue;
    }
    final format = parseRichContentMarkdownFormatAt(text, cursor);
    if (format == null) {
      cursor++;
      continue;
    }
    // 左开右闭：正文前不继承右侧格式，末尾及隐藏闭合标签后仍沿用左侧样式。
    if (offset > format.contentStart && offset <= format.closeEnd) {
      final innerOffset =
          offset.clamp(format.contentStart, format.contentEnd).toInt() -
              format.contentStart;
      return {
        ...format.markers,
        ...richContentMarkdownFormatsAt(
            text.substring(format.contentStart, format.contentEnd),
            innerOffset),
      };
    }
    cursor = format.closeEnd;
  }
  return const {};
}

/// 编辑器和消息展示共用的单段格式规则；匹配结果保留原文边界。
final richContentMarkdownPattern = RegExp(
  r'(\*\*([^*\n]+)\*\*)|(~~([^~\n]+)~~)|(\*([^*\n]+)\*)|(~([^~\n]+)~)|(\[([^\]\n]+)\]\((https?://[^)\s]+)\))|(```([\s\S]*?)```)',
);

/// 按可见选区拆分 Markdown，给剪贴板片段和剪切后的正文分别补齐格式边界。
({String selected, String remaining}) splitRichContentMarkdownSelection(
    String source, int start, int end) {
  assert(start >= 0 && start <= end && end <= source.length);
  final selected = StringBuffer();
  final remaining = StringBuffer();

  // 普通文字保留原文，只有跨过选区端点的格式、链接和代码块需要重组。
  void splitText(int from, int to) {
    final selectedStart = start.clamp(from, to);
    final selectedEnd = end.clamp(from, to);
    selected.write(source.substring(selectedStart, selectedEnd));
    remaining
      ..write(source.substring(from, selectedStart))
      ..write(source.substring(selectedEnd, to));
  }

  var cursor = 0;
  var search = 0;
  while (search < end) {
    final open = source.indexOf(_markdownCursorBoundaryPattern, search);
    if (open < 0 || open >= end) break;
    search = open + 1;
    if (source[open] == '\\') {
      search++;
      continue;
    }
    final format = parseRichContentMarkdownFormatAt(source, open);
    final match = format == null
        ? richContentMarkdownPattern.matchAsPrefix(source, open)
        : null;
    final isLink = match?.group(10) != null;
    final isCode = match?.group(13) != null;
    if (format == null && !isLink && !isCode) continue;
    final close = format?.closeEnd ?? match!.end;
    search = close;
    if (close <= start) continue;

    splitText(cursor, open);
    cursor = close;
    if (start <= open && end >= close) {
      selected.write(source.substring(open, close));
      continue;
    }

    // 只截取边界内的可见字符，链接地址和格式标记随各自保留的正文成对写回。
    final contentStart = format?.contentStart ?? open + (isLink ? 1 : 3);
    final contentEnd = format?.contentEnd ??
        (isLink ? contentStart + match!.group(10)!.length : close - 3);
    final body = source.substring(contentStart, contentEnd);
    final left = start.clamp(contentStart, contentEnd) - contentStart;
    final right = end.clamp(contentStart, contentEnd) - contentStart;
    final parts = isCode
        ? (
            selected: body.substring(left, right),
            remaining: body.replaceRange(left, right, ''),
          )
        : splitRichContentMarkdownSelection(body, left, right);
    final opening = source.substring(open, contentStart);
    final closing = source.substring(contentEnd, close);
    if (parts.selected.isNotEmpty) {
      selected.write('$opening${parts.selected}$closing');
    }
    if (parts.remaining.isNotEmpty) {
      remaining.write('$opening${parts.remaining}$closing');
    }
  }
  splitText(cursor, source.length);
  return (selected: selected.toString(), remaining: remaining.toString());
}

/// 从指定位置识别任意顺序的多层 Markdown 格式标签。
///
/// 打开标签不能重复，关闭标签必须与打开顺序相反，正文不能跨行。
({
  List<String> markers,
  int contentStart,
  int contentEnd,
  int closeEnd,
})? parseNestedMarkdownFormat(String text, int start) {
  // 按编辑器的标记优先级识别连续的打开标签，保证三处得到相同的嵌套边界。
  var contentStart = start;
  final markers = <String>[];
  while (true) {
    String? matched;
    for (final marker in richContentMarkdownFormatOrder) {
      if (!markers.contains(marker) && text.startsWith(marker, contentStart)) {
        matched = marker;
        break;
      }
    }
    if (matched == null) break;
    markers.add(matched);
    contentStart += matched.length;
  }
  if (markers.length < 2) return null;

  // 关闭标签必须逆序且位于同一行，未完成的输入继续作为普通文字保留。
  final closing = markers.reversed.join();
  final contentEnd = text.indexOf(closing, contentStart);
  if (contentEnd <= contentStart ||
      text.substring(contentStart, contentEnd).contains('\n')) {
    return null;
  }
  return (
    markers: List.unmodifiable(markers),
    contentStart: contentStart,
    contentEnd: contentEnd,
    closeEnd: contentEnd + closing.length,
  );
}

/// 移除富文本格式标签，只保留会话摘要需要展示的可见文字。
String richContentMarkdownToPlainText(String text) {
  var offset = text.indexOf(richContentMarkdownStartPattern);
  if (offset < 0) return text;
  final output = StringBuffer();
  var plainStart = 0;
  // 仅解析候选标记，连续普通正文只拷贝一次。
  while (offset >= 0) {
    final nested = parseRichContentMarkdownFormatAt(text, offset);
    final match = nested == null
        ? richContentMarkdownPattern.matchAsPrefix(text, offset)
        : null;
    if (nested != null) {
      output.write(text.substring(plainStart, offset));
      output.write(richContentMarkdownToPlainText(
        text.substring(nested.contentStart, nested.contentEnd),
      ));
      plainStart = offset = nested.closeEnd;
    } else if (match != null) {
      output.write(text.substring(plainStart, offset));
      output.write(
        match.group(2) ??
            match.group(4) ??
            match.group(6) ??
            match.group(8) ??
            match.group(10) ??
            match.group(13) ??
            '',
      );
      plainStart = offset = match.end;
    } else {
      offset++;
    }
    offset = text.indexOf(richContentMarkdownStartPattern, offset);
  }
  output.write(text.substring(plainStart));
  return output.toString();
}

/// 识别编辑器可生成的单层或完整嵌套格式，原文偏移同时供光标映射和消息解析使用。
({List<String> markers, int contentStart, int contentEnd, int closeEnd})?
    parseRichContentMarkdownFormatAt(String text, int start) {
  if (start >= text.length || (text[start] != '*' && text[start] != '~')) {
    return null;
  }
  final nested = parseNestedMarkdownFormat(text, start);
  if (nested != null) return nested;
  // 匹配顺序与编辑器写入顺序一致，紧邻片段只消费第一段。
  final marker = richContentMarkdownFormatOrder
      .where((candidate) => text.startsWith(candidate, start))
      .firstOrNull;
  if (marker == null) return null;
  final contentStart = start + marker.length;
  var cursor = contentStart;
  while (cursor < text.length &&
      (cursor = text.indexOf(_markdownFormatBoundaryPattern, cursor)) >= 0 &&
      text[cursor] != '\n') {
    // 转义字符和代码中的字面标记不能参与外层格式配对。
    if (text[cursor] == '\\') {
      cursor += 2;
      continue;
    }
    if (text[cursor] == '`') {
      final run = RegExp(r'`+').matchAsPrefix(text, cursor)!.group(0)!;
      final end = text.indexOf(run, cursor + run.length);
      if (end >= 0 && !text.substring(cursor, end).contains('\n')) {
        cursor = end + run.length;
        continue;
      }
    }
    final candidate = richContentMarkdownFormatOrder
        .where((value) => text.startsWith(value, cursor))
        .firstOrNull;
    // 不同格式可以嵌在正文中；例如斜体内部的双星号优先识别为加粗，识别失败才关闭斜体。
    // 三个同类字符也可能是短标签结束后紧接长标签，此时优先结束当前段。
    if (candidate != null &&
        candidate != marker &&
        !(candidate.startsWith(marker) &&
            text.startsWith('$marker$candidate', cursor))) {
      final inner = parseRichContentMarkdownFormatAt(text, cursor);
      if (inner != null) {
        cursor = inner.closeEnd;
        continue;
      }
    }
    if (text.startsWith(marker, cursor)) {
      if (cursor == contentStart) return null;
      return (
        markers: List.unmodifiable([marker]),
        contentStart: contentStart,
        contentEnd: cursor,
        closeEnd: cursor + marker.length,
      );
    }
    cursor++;
  }
  return null;
}
