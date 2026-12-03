/// 原文中的 HTTP(S) 链接，偏移使用 Dart 字符串的 UTF-16 索引。
typedef ChatHttpLink = ({int start, int end, String text, Uri uri});

/// 查找网址候选，中文句读和空白结束链接，保留网址内部的查询串与片段。
final _candidate = RegExp(
  r'https?://[^\s<>"\x00-\x1f\x7f\u200b，。；！？、（）【】“”‘’…]+',
  caseSensitive: false,
);

/// 只去掉正文中紧跟在网址末尾的常用标点。
final _sentenceEnd = RegExp(r'[.,;!?]+$');

/// 校验域名标签，允许单标签的局域网地址继续由用户手动打开。
final _hostName = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.?$',
  caseSensitive: false,
);

/// 同时供正文、输入高亮与卡片定位使用，始终保留消息中的原文范围。
Iterable<ChatHttpLink> chatHttpLinks(String source) sync* {
  for (final match in _candidate.allMatches(source)) {
    final text = _withoutTrailingPunctuation(match[0]!);
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.userInfo.isNotEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (!uri.host.contains(':') && !_hostName.hasMatch(uri.host))) {
      continue;
    }
    yield (
      start: match.start,
      end: match.start + text.length,
      text: text,
      uri: uri
    );
  }
}

/// 保留网址内部合法的括号，只排除成对引用网址时多出的闭合符。
String _withoutTrailingPunctuation(String candidate) {
  var text = candidate;
  final balance = <int, int>{41: 0, 93: 0};
  for (final unit in candidate.codeUnits) {
    switch (unit) {
      case 40:
        balance[41] = balance[41]! + 1;
      case 91:
        balance[93] = balance[93]! + 1;
      case 41:
      case 93:
        balance[unit] = balance[unit]! - 1;
    }
  }
  while (text.isNotEmpty) {
    final trimmed = text.replaceFirst(_sentenceEnd, '');
    final last = trimmed.codeUnitAt(trimmed.length - 1);
    if ((balance[last] ?? 0) >= 0) return trimmed;
    balance[last] = balance[last]! + 1;
    text = trimmed.substring(0, trimmed.length - 1);
  }
  return text;
}
