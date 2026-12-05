import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

/// 通过原生解码获取远端视频首帧，复用 Flutter 图片缓存合并同一地址的加载。
final class RichVideoFrameImage extends ImageProvider<RichVideoFrameImage> {
  const RichVideoFrameImage(this._url);

  /// 富文本协议校验过的完整视频地址，保留查询参数供原生解码器访问。
  final String _url;

  static const _channel = MethodChannel('tencent_chat_uikit/video_frame');

  @override
  Future<RichVideoFrameImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    RichVideoFrameImage key,
    ImageDecoderCallback decode,
  ) =>
      OneFrameImageStreamCompleter(key._load(decode));

  /// 原生只返回缩小后的静态图片，避免在气泡内启动播放器或保存视频副本。
  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final bytes =
        await _channel.invokeMethod<Uint8List>('readFirstFrame', _url);
    if (bytes == null || bytes.isEmpty) throw StateError('视频首帧不可用');
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    try {
      return ImageInfo(image: (await codec.getNextFrame()).image);
    } finally {
      codec.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is RichVideoFrameImage && other._url == _url;

  @override
  int get hashCode => _url.hashCode;
}
