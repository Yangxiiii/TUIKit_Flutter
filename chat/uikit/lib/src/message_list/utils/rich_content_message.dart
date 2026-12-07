import 'dart:convert';

import 'rich_content_markdown_parser.dart';

/// 解析应用图文内容，统一校验自定义消息和公告正文中的内容块。
final class RichContentMessage {
  /// 当前应用图文消息的业务标识，与其他自定义消息区分。
  static const businessID = 'oa_rich_content';

  /// 当前图文消息体的结构版本；版本变化时须保留旧版本解析或明确降级。
  static const version = 1;

  /// 图片块的腾讯 IM 搜索词，发送和查询共用。
  static const imageSearchKeyword = 'oarichimage';

  /// 视频块的腾讯 IM 搜索词，发送和查询共用。
  static const videoSearchKeyword = 'oarichvideo';

  /// 气泡内按发送时顺序排列的内容块。
  final List<RichContentBlock> blocks;

  const RichContentMessage(this.blocks);

  /// 编码为腾讯 IM 自定义消息的 customData；图片和视频必须提供正整数宽高。
  /// 转发已接收的旧附件时允许保留原有的缺省尺寸。
  /// 已知的视频时长以 videoDuration 写入，单位为整数秒，与预览角标一致。
  String toCustomData({bool preserveLegacyDimensions = false}) {
    return jsonEncode({
      'businessID': businessID,
      'version': version,
      'payload': {
        'blocks': blocks
            .map((block) => _encodeBlock(block, preserveLegacyDimensions))
            .toList(),
      },
    });
  }

  /// 提取离线推送和会话摘要可用的纯文本内容。
  String get plainTextPreview => blocks
      .whereType<RichTextBlock>()
      .map((block) => block.text)
      .join(' ')
      .trim();

  /// 仅从发送方明确标记的首个文字块读取标题，历史普通加粗正文不作标题。
  String get title => switch (blocks.firstOrNull) {
        RichTextBlock block => block.leadingTitle?.text ?? '',
        _ => '',
      };

  /// 转发提及时保留可读文字和媒体位置，移除原富文本样式。
  String get plainTextForForward => blocks
      .map((block) => switch (block) {
            RichTextBlock(:final text) => richContentMarkdownPlainText(text),
            RichImageBlock() => '[图片]',
            RichFileBlock(:final mimeType, :final name) =>
              mimeType.startsWith('video/') ? '[视频]' : '[文件] $name',
          })
      .where((text) => text.isNotEmpty)
      .join('\n');

  /// 保持正文顺序，仅提取可在媒体结果中单独预览的块。
  Iterable<RichContentBlock> get mediaBlocks => blocks.where((block) =>
      block is RichImageBlock ||
      block is RichFileBlock && block.mimeType.startsWith('video/'));

  /// 把媒体索引词放在原有可搜索正文前，推送仍独立使用正文摘要。
  String searchDescription([String? text]) => [
        if (mediaBlocks.any((block) => block is RichImageBlock))
          imageSearchKeyword,
        if (mediaBlocks.any((block) => block is RichFileBlock))
          videoSearchKeyword,
        if (text != null && text.isNotEmpty) text,
      ].join(' ');

  /// 默认解析完整的图文自定义消息。公告正文可开启 [allowBareBlocks]，
  /// 接受块数组或顶层含 blocks 的对象；无效内容返回 null。
  static RichContentMessage? tryParse(
    String? raw, {
    bool allowBareBlocks = false,
  }) {
    if (raw == null || raw.isEmpty) return null;

    // 自定义消息来自会话成员，不能让无效 JSON 或错误字段类型打断整页消息渲染。
    try {
      final decoded = jsonDecode(raw);
      if (allowBareBlocks && decoded is List) return _parseBlocks(decoded);
      if (decoded is! Map<String, dynamic>) return null;

      // 带协议标识或版本的内容仍须通过协议校验，避免误读其他业务消息。
      if (allowBareBlocks &&
          !decoded.containsKey('businessID') &&
          !decoded.containsKey('version')) {
        return _parseBlocks(decoded['blocks']);
      }
      if (decoded['businessID'] != businessID ||
          decoded['version'] != version) {
        return null;
      }

      final payload = decoded['payload'];
      if (payload is! Map<String, dynamic>) return null;
      return _parseBlocks(payload['blocks']);
    } on FormatException {
      return null;
    }
  }

  /// 按原顺序解析所有块，任何无效块都使整段内容走降级展示。
  static RichContentMessage? _parseBlocks(Object? rawBlocks) {
    if (rawBlocks is! List || rawBlocks.isEmpty) return null;

    final blocks = <RichContentBlock>[];
    for (final rawBlock in rawBlocks) {
      if (rawBlock is! Map<String, dynamic>) return null;
      final block = _parseBlock(rawBlock);
      if (block == null) return null;
      blocks.add(block);
    }
    return RichContentMessage(List.unmodifiable(blocks));
  }

  /// 校验并解析单个内容块；拒绝未知类型，避免静默丢失消息中的一段内容。
  static RichContentBlock? _parseBlock(Map<String, dynamic> data) {
    switch (data['type']) {
      case 'text':
        final text = data['text'];
        return text is String && text.isNotEmpty
            ? RichTextBlock(text, title: data['title'] == true)
            : null;
      case 'image':
        final url = data['url'];
        final width = data['width'];
        final height = data['height'];
        // 历史消息可能只有地址，接收仍兼容缺省尺寸；新发送在编码边界强制补齐。
        if (!_isWebUrl(url) ||
            (width != null && (width is! int || width <= 0)) ||
            (height != null && (height is! int || height <= 0))) {
          return null;
        }
        return RichImageBlock(url, width, height);
      case 'file':
        final url = data['url'];
        final name = data['name'];
        final size = data['size'];
        final mimeType = data['mimeType'];
        final thumbnailUrl = data['thumbnailUrl'];
        final width = data['width'];
        final height = data['height'];
        final videoDuration = data['videoDuration'];
        if (!_isWebUrl(url) ||
            name is! String ||
            name.isEmpty ||
            size is! int ||
            size < 0 ||
            mimeType is! String ||
            mimeType.isEmpty ||
            (thumbnailUrl != null && !_isWebUrl(thumbnailUrl)) ||
            (width != null && (width is! int || width <= 0)) ||
            (height != null && (height is! int || height <= 0))) {
          return null;
        }
        // 时长是可选的预览信息，缺失或无效时仍解析视频块。
        return RichFileBlock(url, name, size, mimeType,
            thumbnailUrl: thumbnailUrl,
            width: width,
            height: height,
            videoDuration: mimeType.startsWith('video/') &&
                    videoDuration is int &&
                    videoDuration >= 0
                ? videoDuration
                : null);
      default:
        return null;
    }
  }

  /// 将已校验的内容块编码为协议字段。
  static Map<String, Object> _encodeBlock(
    RichContentBlock block,
    bool preserveLegacyDimensions,
  ) {
    return switch (block) {
      RichTextBlock block => {
          'type': 'text',
          'text': block.text,
          if (block.title) 'title': true,
        },
      RichImageBlock block => {
          'type': 'image',
          'url': block.url,
          if (!preserveLegacyDimensions || block.width != null)
            'width': _requirePositiveDimension(block.width),
          if (!preserveLegacyDimensions || block.height != null)
            'height': _requirePositiveDimension(block.height),
        },
      RichFileBlock block => {
          'type': 'file',
          'url': block.url,
          'name': block.name,
          'size': block.size,
          'mimeType': block.mimeType,
          if (block.thumbnailUrl != null) 'thumbnailUrl': block.thumbnailUrl!,
          if (block.mimeType.startsWith('video/') &&
              (block.videoDuration ?? -1) >= 0)
            'videoDuration': block.videoDuration!,
          if (block.width != null ||
              !preserveLegacyDimensions && block.mimeType.startsWith('video/'))
            'width': _requirePositiveDimension(block.width),
          if (block.height != null ||
              !preserveLegacyDimensions && block.mimeType.startsWith('video/'))
            'height': _requirePositiveDimension(block.height),
        },
    };
  }

  /// 发送边界拒绝缺省或无效尺寸，避免接收端只能等待解码后确定媒体比例。
  static int _requirePositiveDimension(int? value) {
    if (value == null || value <= 0) {
      throw ArgumentError.value(value, 'dimension', '媒体宽高必须是正整数');
    }
    return value;
  }

  /// 只接受可供网络图片和文件组件访问的 HTTP(S) 地址。
  static bool _isWebUrl(Object? value) {
    if (value is! String) return false;
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }
}

/// 图文气泡内的一个有序内容块。
sealed class RichContentBlock {
  const RichContentBlock();
}

/// 保留原始 Markdown、换行和空格的文字段。
final class RichTextBlock extends RichContentBlock {
  /// 原始 Markdown 文本，不进行 trim，以免改变用户输入的排版。
  final String text;

  /// 文字块首个非空行包含发送方编码的标题。
  final bool title;

  const RichTextBlock(this.text, {this.title = false});

  /// 标题与首段正文共用同一协议块，回填时分开以免再次编码时重复标题。
  ({String text, String body})? get leadingTitle {
    if (!title) return null;
    final boundary = text.indexOf('\n\n');
    final heading = boundary < 0 ? text : text.substring(0, boundary);
    return (
      text: richContentMarkdownPlainText(heading, preserveEdgeWhitespace: true),
      body: boundary < 0 ? '' : text.substring(boundary + 2),
    );
  }
}

/// 使用远端 URL 展示的图片段。
final class RichImageBlock extends RichContentBlock {
  /// 已上传图片的可访问地址。
  final String url;

  /// 与 height 一起确定气泡中图片的展示比例；大于 0，单位为像素，历史消息可缺省。
  final int? width;

  /// 与 width 一起确定气泡中图片的展示比例；大于 0，单位为像素，历史消息可缺省。
  final int? height;

  const RichImageBlock(this.url, [this.width, this.height]);
}

/// 使用远端 URL 下载的文件段。
final class RichFileBlock extends RichContentBlock {
  /// 已上传文件的可访问地址。
  final String url;

  /// 接收端展示的原始文件名。
  final String name;

  /// 文件大小，单位为字节。
  final int size;

  /// 文件的 MIME 类型。
  final String mimeType;

  /// 视频可选的远端首帧封面；旧消息缺省时保留视频占位，不影响正文解析。
  final String? thumbnailUrl;

  /// 视频画面宽度，与 height 一起描述视频的宽高比；大于 0，单位为像素。
  /// 新视频必填，历史消息及普通文件可缺省。
  final int? width;

  /// 视频画面高度，与 width 一起描述视频的宽高比；大于 0，单位为像素。
  /// 新视频必填，历史消息及普通文件可缺省。
  final int? height;

  /// 视频时长，单位为整数秒；旧消息和普通文件可缺省。
  final int? videoDuration;

  const RichFileBlock(this.url, this.name, this.size, this.mimeType,
      {this.thumbnailUrl, this.width, this.height, this.videoDuration});
}
