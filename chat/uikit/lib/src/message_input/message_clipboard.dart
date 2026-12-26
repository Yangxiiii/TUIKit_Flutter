import 'dart:async';
import 'dart:math';

import 'package:atomic_x_core/atomicxcore.dart';
import 'package:flutter/services.dart';

import '../emoji_picker/emoji_manager.dart';
import '../message_list/utils/rich_content_markdown_parser.dart';
import '../message_list/utils/rich_content_markdown_format.dart';
import '../message_list/utils/rich_content_message.dart';
import '../message_list/widgets/message_types/rich_video_frame_image.dart';
import 'mention/mention_info.dart';
import 'message_input_config.dart';
import 'rich_content_draft.dart';

/// 将气泡可见文字的 UTF-16 区间映射回原文，复用编辑器的格式边界补齐规则。
/// 显示名称或历史排版与原文不一致时，只复制用户实际选中的文字。
String selectedMessageMarkdown(String source, int start, String visible) {
  if (visible.isEmpty ||
      start < 0 ||
      !richContentMarkdownStartPattern.hasMatch(source)) {
    return visible;
  }
  final end = start + visible.length;
  var position = 0;
  int? first;
  int? last;
  final selected = StringBuffer();

  // 只记录选区首尾的原文位置，不能按字符串查找，否则同名片段会串用格式。
  void append(int from, int to) {
    final length = to - from;
    final left = (start - position).clamp(0, length);
    final right = (end - position).clamp(0, length);
    if (left < right) {
      first ??= from + left;
      last = from + right;
      selected.write(source.substring(from + left, from + right));
    }
    position += length;
  }

  // 嵌套样式和链接只计算正文，代码块内的标记按字面量计数。
  void visit(int from, int to) {
    var cursor = from;
    while (cursor < to && position < end) {
      final open = source.indexOf(richContentMarkdownStartPattern, cursor);
      if (open < 0 || open >= to) {
        append(cursor, to);
        return;
      }
      append(cursor, open);
      final format = parseRichContentMarkdownFormatAt(source, open);
      final match = format == null
          ? richContentMarkdownPattern.matchAsPrefix(source, open)
          : null;
      final close = format?.closeEnd ?? match?.end;
      if (close == null || close > to) {
        append(open, open + 1);
        cursor = open + 1;
        continue;
      }
      if (format != null) {
        visit(format.contentStart, format.contentEnd);
      } else if (match?.group(10) case final label?) {
        visit(open + 1, open + 1 + label.length);
      } else if (match?.group(13) != null) {
        append(open + 3, close - 3);
      } else {
        append(open, close);
      }
      cursor = close;
    }
  }

  visit(0, source.length);
  if (first == null || last == null || selected.toString() != visible) {
    return visible;
  }
  return splitRichContentMarkdownSelection(source, first!, last!).selected;
}

/// 将聊天消息拆成系统可见的纯文本与应用内可还原的草稿。
final class CopiedChatMessage {
  /// 系统剪贴板和其他应用读取的可见文字。
  final String preview;

  /// 普通正文或业务表情原始令牌。
  final String text;

  /// 图文原文及有序附件，由现有草稿渲染和发送。
  final RichContentDraft? richDraft;

  /// 原消息的提及目标，粘贴时还需按目标会话校验。
  final List<String> atUserIds;

  const CopiedChatMessage._(
      this.preview, this.text, this.richDraft, this.atUserIds);

  /// 返回复制菜单支持的消息类型；普通自定义消息仍走各自的业务动作。
  static bool supports(MessagePayload? payload) => switch (payload) {
        TextMessagePayload() ||
        FaceMessagePayload() ||
        ImageMessagePayload() ||
        VideoMessagePayload() =>
          true,
        CustomMessagePayload() => _richMessage(payload) != null,
        _ => false,
      };

  /// 快照原文和远端媒体信息，避免复制后受列表下载回调修改。
  /// 预览传入当前已定位的 [selectedBlock] 时，只恢复该附件及自身的媒体信息。
  static CopiedChatMessage? fromMessage(
    MessageInfo message, {
    RichContentBlock? selectedBlock,
  }) {
    if (selectedBlock != null) {
      return fromRichSelection(
          RichContentMessage([selectedBlock]), _plainBlock(selectedBlock));
    }
    final payload = message.messagePayload;
    final rich = _richMessage(payload);
    final text = switch (payload) {
      TextMessagePayload() => payload.text,
      FaceMessagePayload() => payload.faceData ?? '',
      _ => '',
    };
    // 腾讯图片和视频与应用图文统一还原为草稿附件，系统只接收可见占位。
    final preview = switch (payload) {
      TextMessagePayload() => richContentMarkdownToPlainText(text),
      ImageMessagePayload() => '[图片]',
      VideoMessagePayload() => '[视频]',
      FaceMessagePayload() when text.isEmpty => '[表情]',
      _ => rich?.blocks.map(_plainBlock).join('\n') ?? text,
    };
    if (preview.isEmpty) return null;
    return CopiedChatMessage._(
      _previewWithEmojiLabels(preview),
      text,
      rich == null
          ? _localMediaDraft(payload)
          : RichContentDraft.fromMessage(rich),
      List.unmodifiable(message.atUserList),
    );
  }

  /// 复制图文气泡选中的片段，系统预览不包含附件地址，聊天可还原所选附件。
  static CopiedChatMessage fromRichSelection(
      RichContentMessage content, String visibleText) {
    return CopiedChatMessage._(
      _previewWithEmojiLabels(visibleText),
      '',
      RichContentDraft.fromMessage(content),
      const [],
    );
  }

  /// 把编辑器选区快照为可见文字和有序附件；尚不能恢复的媒体会使本次操作失败。
  static CopiedChatMessage? fromEditorSelection(
    String source,
    Map<int, RichContentDraftAttachmentBlock> attachments,
  ) {
    final blocks = <RichContentDraftBlock>[];
    var offset = 0;
    var textBlockId = attachments.keys.fold(0, max) + 1;
    var hasAttachment = false;
    // 编辑器原文中的媒体令牌只在当前草稿有效，粘贴时需要真实附件和新令牌。
    for (final match in richContentAttachmentTokenPattern.allMatches(source)) {
      final attachment = attachments[int.parse(match.group(1)!)];
      if (attachment == null ||
          attachment.status == RichContentAttachmentStatus.preparing ||
          attachment.status == RichContentAttachmentStatus.preparationFailed) {
        return null;
      }
      if (offset < match.start) {
        blocks.add(RichContentDraftTextBlock(
            textBlockId++, source.substring(offset, match.start)));
      }
      hasAttachment = true;
      // 粘贴会创建独立附件，原草稿的上传回调不会结束新附件的上传状态。
      blocks.add(attachment.status == RichContentAttachmentStatus.uploading
          ? attachment.copyWith(status: RichContentAttachmentStatus.pending)
          : attachment);
      offset = match.end;
    }
    if (offset < source.length) {
      blocks.add(
          RichContentDraftTextBlock(textBlockId, source.substring(offset)));
    }

    // 外部应用只读文字和媒体标签，应用内粘贴从快照恢复格式与附件。
    final preview = blocks
        .map((block) => switch (block) {
              RichContentDraftTextBlock(:final text) => text.trim().isEmpty ||
                      (!hasAttachment &&
                          richContentMarkdownToPlainText(text) == text)
                  ? text
                  : richContentMarkdownPlainText(text,
                      preserveEdgeWhitespace: true),
              RichContentDraftAttachmentBlock(:final attachment) =>
                attachment.type == RichContentAttachmentType.image
                    ? '[图片]'
                    : attachment.isVideo
                        ? '[视频]'
                        : attachment.fileName,
            })
        .join('\n');
    if (preview.isEmpty) return null;
    return CopiedChatMessage._(
      _previewWithEmojiLabels(preview),
      hasAttachment ? '' : source,
      hasAttachment
          ? RichContentDraft(blocks: List.unmodifiable(blocks))
          : null,
      const [],
    );
  }

  /// 系统只显示已注册表情的名称，聊天内仍使用可还原为图片的令牌。
  static String _previewWithEmojiLabels(String preview) =>
      preview.replaceAllMapped(EmojiManager.tokenPattern,
          (match) => '[${EmojiManager.getEmoji(match[0]!)!.label}]');

  /// 提取支持复用的远端媒体；未知自定义消息和缺少地址的媒体仅可复制其占位。
  static RichContentMessage? _richMessage(MessagePayload? payload) {
    final RichContentBlock? block;
    // 腾讯旧消息以 0 表示缺少尺寸，草稿持久化使用 null 表示同一状态。
    switch (payload) {
      case CustomMessagePayload():
        return RichContentMessage.tryParse(payload.customData);
      case ImageMessagePayload():
        final url = [
          payload.originalImageURL,
          payload.largeImageURL,
          payload.thumbImageURL
        ].whereType<String>().where(isValidRichContentUrl).firstOrNull;
        if (url == null) return null;
        block = RichImageBlock(
            url,
            _positiveDimension(payload.originalImageWidth),
            _positiveDimension(payload.originalImageHeight));
      case VideoMessagePayload():
        final url = payload.videoURL;
        if (url == null || !isValidRichContentUrl(url)) return null;
        final type = payload.videoType?.toLowerCase();
        final extension = type != null && RegExp(r'^[a-z0-9]+$').hasMatch(type)
            ? type
            : 'mp4';
        block = RichFileBlock(
            url, 'video.$extension', payload.videoSize, 'video/$extension',
            thumbnailUrl: isValidRichContentUrl(payload.videoSnapshotURL)
                ? payload.videoSnapshotURL
                : null,
            width: _positiveDimension(payload.videoSnapshotWidth),
            height: _positiveDimension(payload.videoSnapshotHeight),
            videoDuration:
                payload.videoDuration > 0 ? payload.videoDuration : null);
      default:
        return null;
    }
    return RichContentMessage([block]);
  }

  /// 本地发送记录未取得远端地址时，沿用草稿已有的本地预览与上传流程。
  static RichContentDraft? _localMediaDraft(MessagePayload? payload) {
    final attachment = switch (payload) {
      ImageMessagePayload(originalImagePath: final String path)
          when path.startsWith('/') =>
        RichContentLocalAttachment(
          type: RichContentAttachmentType.image,
          localPath: path,
          fileName: Uri.file(path).pathSegments.lastOrNull ?? 'media',
          fileSize: payload.originalImageSize,
          mimeType: 'image/*',
          width: _positiveDimension(payload.originalImageWidth),
          height: _positiveDimension(payload.originalImageHeight),
        ),
      VideoMessagePayload(videoPath: final String path)
          when path.startsWith('/') =>
        RichContentLocalAttachment(
          type: RichContentAttachmentType.file,
          localPath: path,
          fileName: Uri.file(path).pathSegments.lastOrNull ?? 'media',
          fileSize: payload.videoSize,
          mimeType: 'video/mp4',
          thumbnailPath: payload.videoSnapshotPath,
          width: _positiveDimension(payload.videoSnapshotWidth),
          height: _positiveDimension(payload.videoSnapshotHeight),
          durationMs: _videoDurationMs(payload.videoDuration),
        ),
      _ => null,
    };
    if (attachment == null) return null;
    return RichContentDraft(
      blocks: [RichContentDraftAttachmentBlock(0, attachment: attachment)],
    );
  }

  static int? _positiveDimension(int value) => value > 0 ? value : null;

  /// SDK 以秒返回视频时长，缺省为 0；草稿使用毫秒并保留未知状态。
  static int? _videoDurationMs(int seconds) =>
      seconds > 0 ? seconds * 1000 : null;

  static String _plainBlock(RichContentBlock block) => switch (block) {
        RichTextBlock() => richContentMarkdownPlainText(block.text),
        RichImageBlock() => '[图片]',
        RichFileBlock() =>
          block.mimeType.startsWith('video/') ? '[视频]' : block.name,
      };
}

/// 粘贴完成后校正已插入远端视频的尺寸与时长，草稿仍可继续编辑。
void refreshPastedVideoMetadata(
  String insertion,
  Map<int, RichContentDraftAttachmentBlock> attachments,
  void Function(
    RichContentDraftAttachmentBlock original,
    RichContentDraftAttachmentBlock result,
  ) publish,
) {
  final requests = <String, Future<Map<String, Object?>?>>{};
  final ids = richContentAttachmentTokenPattern
      .allMatches(insertion)
      .map((match) => int.parse(match.group(1)!))
      .toSet();
  for (final id in ids) {
    final block = attachments[id];
    if (block == null || !block.attachment.isVideo) continue;
    final url = block.remoteUrl;
    if (url == null || !isValidRichContentUrl(url)) continue;
    // 同一次粘贴中重复出现的视频共用一次读取，写回时仍逐块核对原附件身份。
    final metadata = requests.putIfAbsent(
        url, () => _readVideoMetadata(url, block.attachment.localPath));
    unawaited(metadata.then((data) {
      if (data == null) return;
      final original = block.attachment;
      final videoWidth = data['width'];
      final videoHeight = data['height'];
      final validSize = videoWidth is int &&
          videoWidth > 0 &&
          videoHeight is int &&
          videoHeight > 0;
      final width = validSize ? videoWidth : original.width;
      final height = validSize ? videoHeight : original.height;
      final videoDuration = data['durationMs'];
      final durationMs = videoDuration is int && videoDuration > 0
          ? videoDuration
          : original.durationMs;
      // 只有成对的有效尺寸才替换原尺寸，部分读取成功时保留其余原消息字段。
      if (width == original.width &&
          height == original.height &&
          durationMs == original.durationMs) {
        return;
      }
      publish(
        block,
        RichContentDraftAttachmentBlock(
          block.id,
          attachment: RichContentLocalAttachment.withVideoMetadata(
            original,
            width: width,
            height: height,
            durationMs: durationMs,
          ),
          remoteUrl: block.remoteUrl,
          thumbnailUrl: block.thumbnailUrl,
          status: block.status,
        ),
      );
    }));
  }
}

/// 仅读取媒体头，平台失败或超时后沿用原消息中的预览信息。
Future<Map<String, Object?>?> _readVideoMetadata(
    String url, String localPath) async {
  const channel = MethodChannel('tencent_chat_uikit/video_frame');
  Future<Map<String, Object?>?> read() async {
    try {
      return await channel.invokeMapMethod<String, Object?>(
          'readVideoMetadata', url);
    } on PlatformException catch (error) {
      // 鸿蒙旧系统只读取已有文件；远端草稿继续使用原消息提供的预览信息。
      if (error.code != RichVideoFrameImage.remoteRequiresCache ||
          localPath.isEmpty) {
        rethrow;
      }
      return channel.invokeMapMethod<String, Object?>(
          'readLocalVideoMetadata', localPath);
    }
  }

  try {
    return await read().timeout(const Duration(seconds: 8));
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  } on TimeoutException {
    return null;
  }
}

/// 将系统剪贴板的条目身份与当前登录账号内的结构化消息快照绑定。
final class MessageClipboard {
  /// 原生通道只交接可见纯文本与条目身份。
  static const _channel = MethodChannel('tencent_chat_uikit');

  /// 只保留最近一次复制的消息；账号切换或剪贴板条目替换时不能读取。
  static ({
    String token,
    String? account,
    String conversation,
    CopiedChatMessage message
  })? _entry;

  /// 写入纯文本和随机身份；平台剪贴板不保存消息原文、媒体地址或提及目标。
  static Future<void> copy(
      CopiedChatMessage message, String conversation) async {
    final random = Random.secure();
    final token = List.generate(4, (_) => random.nextInt(1 << 32)).join('-');
    _entry = (
      token: token,
      account: LoginStore.shared.loginState.loginUserInfo?.userID,
      conversation: conversation,
      message: message,
    );
    try {
      await _channel.invokeMethod<void>('writeMessageClipboard', {
        'text': message.preview,
        'token': token,
      });
    } on MissingPluginException {
      await Clipboard.setData(ClipboardData(text: message.preview));
    } on PlatformException {
      await Clipboard.setData(ClipboardData(text: message.preview));
    }
  }

  /// 确认系统键盘提交了完整的复制预览，再定位输入格式化后的实际替换范围。
  static TextSelection? richPreviewSelection(
    TextEditingValue before,
    TextEditingValue submitted,
    TextEditingValue applied,
  ) {
    final message = _entry?.message;
    final selection = before.selection;
    if (message == null ||
        (message.richDraft == null &&
            (message.text.isEmpty || message.text == message.preview)) ||
        !before.composing.isCollapsed ||
        !submitted.composing.isCollapsed ||
        !selection.isValid ||
        selection.end > before.text.length) {
      return null;
    }
    // 用键盘原始提交识别预览，当前工具条的格式不能参与条目匹配。
    final start = selection.start;
    final end = start + message.preview.length;
    if (before.text == submitted.text ||
        !submitted.selection.isCollapsed ||
        submitted.selection.extentOffset != end ||
        submitted.text !=
            before.text.replaceRange(start, selection.end, message.preview)) {
      return null;
    }

    // 仅替换本次插入的内容及格式包装，选区外的原文必须保持一致。
    final suffix = before.text.substring(selection.end);
    final appliedEnd = applied.text.length - suffix.length;
    if (appliedEnd <= start ||
        !applied.text.startsWith(before.text.substring(0, start)) ||
        !applied.text.endsWith(suffix)) {
      return null;
    }
    return TextSelection(baseOffset: start, extentOffset: appliedEnd);
  }

  /// 只有原生剪贴板身份仍匹配时才返回原格式，其他条目由输入框按普通文本粘贴。
  static Future<({CopiedChatMessage message, bool sameConversation})?> read(
      String conversation) async {
    final entry = _entry;
    if (entry == null) return null;
    final String? token;
    try {
      token = await _channel.invokeMethod<String>('readMessageClipboardToken');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
    // 读取期间可能发生另一次复制或切换账号，迟到的结果不得恢复旧消息。
    if (!identical(_entry, entry) ||
        token != entry.token ||
        LoginStore.shared.loginState.loginUserInfo?.userID != entry.account) {
      return null;
    }
    return (
      message: entry.message,
      sameConversation: conversation == entry.conversation,
    );
  }
}

/// 将可见的 @ 名称与群成员身份匹配，保留空格昵称并跳过无法消歧的同名成员。
List<MentionInfo> matchCopiedMentions(
    String text, Map<String, Set<String>> namesByUser) {
  final matches = <MentionInfo>[];
  // SDK 仅返回提及 ID，没有正文范围；每个 ID 只有一个无歧义位置时才恢复通知。
  for (final entry in namesByUser.entries) {
    final candidates = <MentionInfo>[];
    for (final name in entry.value.where((name) => name.isNotEmpty)) {
      final pattern = RegExp('(?<![\\w/])@${RegExp.escape(name)}(?= |\$)');
      for (final match in pattern.allMatches(text)) {
        candidates.add(MentionInfo(
          userID: entry.key,
          displayName: name,
          startIndex: match.start,
        ));
      }
    }
    if (candidates.length == 1) matches.add(candidates.single);
  }
  return matches
      .where((match) => !matches.any((other) =>
          !identical(match, other) &&
          match.startIndex < other.endIndex &&
          other.startIndex < match.endIndex))
      .toList();
}
