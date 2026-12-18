import 'dart:convert';

import 'package:atomic_x_core/atomicxcore.dart';

/// 桌面和移动端共用的表情快照。只信任正文协议，摘要和扩展仅供降级展示。
final class OaStickerMessage {
  const OaStickerMessage._(this.id, this.assetId, this.name, this.url,
      this.thumbnailUrl, this.sha256);

  /// 同时作为自定义消息扩展，不能单独用于识别消息。
  static const businessID = 'oa_sticker';

  /// 会话、引用、转发和离线推送统一使用固定摘要。
  static const summary = '[表情]';

  /// 消息使用逻辑像素，不采用目录中原件的像素尺寸。
  static const extent = 120;

  /// 保留摘要和扩展字段的空间，正文按实际传输字节计数。
  static final _dataLimit =
      12 * 1024 - utf8.encode(summary + businessID).length;

  /// 避免跨端转换造成精度损失，标识限定为一至十九位正整数字符串。
  static final _id = RegExp(r'^[1-9][0-9]{0,18}$');

  /// 只接受原件字节的标准小写 SHA-256 摘要。
  static final _hash = RegExp(r'^[a-f0-9]{64}$');

  /// 表情业务标识，全链路使用十进制字符串。
  final String id;

  /// 发送时的不可变素材标识，换图后仍定位原版本。
  final String assetId;

  /// 辅助说明，最多 128 个 UTF-16 码元。
  final String name;

  /// 原图绝对 HTTPS 地址。
  final String url;

  /// 可选静态首帧，必须与原图同源。
  final String? thumbnailUrl;

  /// 下载和缓存命中都需核验的原件字节摘要。
  final String sha256;

  // 消息行重建时相同快照共享一次可见期间的读取，换图后不能复用旧资源。
  @override
  bool operator ==(Object other) =>
      other is OaStickerMessage &&
      id == other.id &&
      assetId == other.assetId &&
      name == other.name &&
      url == other.url &&
      thumbnailUrl == other.thumbnailUrl &&
      sha256 == other.sha256;

  @override
  int get hashCode => Object.hash(id, assetId, name, url, thumbnailUrl, sha256);

  /// 目录点选与历史接收共用同一校验边界，非法首帧不影响有效原件。
  static OaStickerMessage? validate({
    required String id,
    required String assetId,
    required String name,
    required String url,
    required String sha256,
    String? thumbnailUrl,
  }) {
    if (!_id.hasMatch(id) ||
        !_id.hasMatch(assetId) ||
        name.trim().isEmpty ||
        name.length > 128 ||
        !_hash.hasMatch(sha256)) {
      return null;
    }
    final original = _address(url);
    if (original == null) return null;
    final thumb = thumbnailUrl != null &&
            _address(thumbnailUrl)?.origin == original.origin
        ? thumbnailUrl
        : null;
    return OaStickerMessage._(id, assetId, name, url, thumb, sha256);
  }

  /// 消息会长期保存并跨账号转发，不允许将签名参数、凭据或非默认端口带入历史。
  static Uri? _address(String value) {
    if (value.length > 2048 || value.contains(RegExp(r'[\s\\]'))) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        value.split('/').elementAtOrNull(2)?.contains('@') == true) {
      return null;
    }
    return uri;
  }

  /// 只解码一次多态自定义正文。必须区分 JSON 整数版本、字符串长标识和可丢弃的首帧。
  static OaStickerMessage? tryParse(String? data) {
    if (data == null ||
        data.length > _dataLimit ||
        !data.trimLeft().startsWith('{') ||
        utf8.encode(data).length > _dataLimit) {
      return null;
    }
    try {
      final root = jsonDecode(data);
      if (root is! Map<String, dynamic> ||
          root['businessID'] != businessID ||
          root['version'] is! int ||
          root['version'] != 1) {
        return null;
      }
      // 忽略发送端提供的布局尺寸和未知字段，不能用它们控制渲染或下载。
      final row = root['payload'];
      if (row
          case {
            'id': String id,
            'assetId': String assetId,
            'name': String name,
            'url': String url,
            'sha256': String hash
          }) {
        final thumb = row['thumbnailUrl'];
        return validate(
            id: id,
            assetId: assetId,
            name: name,
            url: url,
            sha256: hash,
            thumbnailUrl: thumb is String ? thumb : null);
      }
    } on FormatException {
      // 其它自定义协议仍交由原分支处理。
    }
    return null;
  }

  /// 撤回、删除、违规优先于正文解析，失败行保留原件以便手动重试。
  static OaStickerMessage? fromMessage(MessageInfo message) {
    if (message.messageType != MessageType.custom ||
        const {
          MessageStatus.revoked,
          MessageStatus.deleted,
          MessageStatus.violation
        }.contains(message.status)) {
      return null;
    }
    final payload = message.messagePayload;
    return payload is CustomMessagePayload
        ? tryParse(payload.customData)
        : null;
  }

  /// 只序列化白名单中的快照字段，避免将目录预览地址或本地路径写入消息。
  CustomMessagePayload toPayload() {
    final data = jsonEncode({
      'businessID': businessID,
      'version': 1,
      'payload': {
        'id': id,
        'assetId': assetId,
        'name': name,
        'url': url,
        if (thumbnailUrl != null) 'thumbnailUrl': thumbnailUrl,
        'sha256': sha256,
        'width': extent,
        'height': extent,
      },
    });
    if (utf8.encode(data).length > _dataLimit) {
      throw const FormatException('表情消息超过长度限制');
    }
    return CustomMessagePayload(
        customData: data, description: summary, extensionInfo: businessID);
  }
}
