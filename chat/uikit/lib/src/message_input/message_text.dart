import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

import '../emoji_picker/emoji_manager.dart';
import 'mention/mention_info.dart';

/// 单条聊天文字或富文本消息体的 UTF-8 字节上限。
const messageTextByteLimit = 10 * 1024;

/// 按实际发送的 UTF-8 编码计数，中文和表情可能占用多个字节。
int messageTextByteCount(String text) => utf8.encode(text).length;

/// 匹配 CR 或 LF 之间的行内容，原文切片负责保留行间分隔符。
final _messageTextLine = RegExp(r'[^\r\n]+');

/// 仅移除正文两端的空白行，将提及移到新正文的 UTF-16 位置。
/// 富文本遇到相邻附件时，可以保留靠近附件一侧的空白行。
({String text, List<MentionInfo> mentions}) stripOuterBlankMessageLines(
  String text, {
  List<MentionInfo> mentions = const [],
  bool stripStart = true,
  bool stripEnd = true,
}) {
  int? first;
  var last = 0;
  for (final match in _messageTextLine.allMatches(text)) {
    if (match[0]!.trim().isEmpty) continue;
    first ??= match.start;
    last = match.end;
  }
  if (first == null) return (text: '', mentions: const []);

  // 从第一个有效行的行首截到最后一个有效行的行尾，中间空白和行内空格都在原文切片内。
  final start = stripStart ? first : 0;
  final end = stripEnd ? last : text.length;
  if (start == 0 && end == text.length) {
    return (text: text, mentions: mentions);
  }
  return (
    text: text.substring(start, end),
    mentions: [
      for (final mention in mentions)
        if (mention.startIndex >= start && mention.startIndex < end)
          mention.copyWith(startIndex: mention.startIndex - start),
    ],
  );
}

/// 提交输入后按字节上限截断，保留完整字素和应用内表情令牌。
TextEditingValue limitMessageText(TextEditingValue value) {
  if ((value.composing.isValid && !value.composing.isCollapsed) ||
      messageTextByteCount(value.text) <= messageTextByteLimit) {
    return value;
  }
  var bytes = 0;
  var end = 0;
  for (final character in value.text.characters) {
    bytes += messageTextByteCount(character);
    if (bytes > messageTextByteLimit) break;
    end += character.length;
  }
  for (final token in EmojiManager.tokenPattern.allMatches(value.text)) {
    if (token.start < end && token.end > end) {
      end = token.start;
      break;
    }
  }
  return TextEditingValue(
    text: value.text.substring(0, end),
    selection: TextSelection(
      baseOffset: value.selection.baseOffset.clamp(0, end),
      extentOffset: value.selection.extentOffset.clamp(0, end),
    ),
  );
}

/// 按可见字素计数；业务表情令牌和CRLF各视为一个字符。
int messageTextCharacterCount(String text) => text
    .replaceAll(EmojiManager.tokenPattern, '\uFFFC')
    .replaceAll('\r\n', '\n')
    .characters
    .length;

/// 删除光标前的完整表情或字素，同时返回与删除边界一致的选区。
TextEditingValue deleteMessageCharacterBefore(TextEditingValue value) {
  final text = value.text;
  final caret = value.selection.baseOffset.clamp(0, text.length);
  if (caret == 0) return value;

  // 业务表情在底层由多个字符表示，删除时必须保留其原子性。
  for (final match in EmojiManager.tokenPattern.allMatches(text)) {
    if (caret > match.start && caret <= match.end) {
      return value.copyWith(
        text: text.replaceRange(match.start, match.end, ''),
        selection: TextSelection.collapsed(offset: match.start),
        composing: TextRange.empty,
      );
    }
  }

  // 组合Emoji可能包含多个码点，不能按一个UTF-16单元退格。
  var start = 0;
  for (final character in text.characters) {
    final end = start + character.length;
    if (caret <= end) {
      return value.copyWith(
        text: text.replaceRange(start, end, ''),
        selection: TextSelection.collapsed(offset: start),
        composing: TextRange.empty,
      );
    }
    start = end;
  }
  return value;
}
