import 'dart:typed_data';

/// 宿主异步解析的网页资料，正文与跳转地址继续从原消息取得。
final class ChatLinkPreview {
  const ChatLinkPreview({
    required this.host,
    required this.title,
    this.description,
    this.favicon,
  });

  /// 完成重定向后实际提供网页资料的网站域名。
  final String host;

  /// 网页标题。网页未提供标题时使用域名。
  final String title;

  /// 网页简介。空值时由卡片显示原网址。
  final String? description;

  /// 已校验来源的站点图标，允许在卡片显示后再返回。
  final Future<Uint8List?>? favicon;
}
