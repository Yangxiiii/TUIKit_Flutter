/// 原文中的 HTTP(S) 链接，偏移使用 Dart 字符串的 UTF-16 索引。
typedef ChatHttpLink = ({int start, int end, String text, Uri uri});

/// 空白、引用符和控制字符始终终止网址候选。
const _textBoundary = r'\s<>"\x00-\x1f\x7f\u200b【】“”‘’…';

/// 中文句读默认为正文边界，查询值有明确的后续参数时允许这些字符。
const _sentenceMarks = '，。；！？、';

/// 裸露的全角括号保留为正文边界，避免把包围链接的右括号并入地址。
const _boundary = '$_textBoundary$_sentenceMarks（）';

/// 路径在查询串和片段开始前结束。
const _pathCharacter = '[^$_boundary?#]';

/// 配对时避免把括号里的另一条网址并入当前路径。
const _pathParentheses = '（(?:(?!https?://)$_pathCharacter)*）';

/// 只有后接 &参数名= 且中间没有另一个网址，才将中文标点纳入当前参数值。
const _queryValueContinuation =
    '[$_sentenceMarks](?:(?!https?://)[^$_textBoundary（）&#])*'
    r'(?=&[\w.%~+\[\]-]+=)';

/// 一个查询参数可省略等号或值，只有等号之后可续接含中文标点的值。
const _queryField =
    '[^$_boundary&#=]*(?:=[^$_boundary&#]*(?:$_queryValueContinuation)?)?';

/// 分别按地址、路径、查询串和片段识别网址候选，避免把正文标点吞进地址。
final _candidate = RegExp(
  'https?://[^$_boundary/?#]+'
  '(?:/(?:$_pathCharacter|$_pathParentheses)*)?'
  r'(?:\?'
  '$_queryField(?:&$_queryField)*)?'
  '(?:#[^$_boundary]*)?',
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
