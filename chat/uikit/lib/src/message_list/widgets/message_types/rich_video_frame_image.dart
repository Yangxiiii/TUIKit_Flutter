import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

/// 通过原生解码获取视频首帧，复用 Flutter 图片缓存合并同一来源的加载。
final class RichVideoFrameImage extends ImageProvider<RichVideoFrameImage> {
  const RichVideoFrameImage(this._source) : _isLocalPreview = false;

  /// Android 全屏预览从当前已下载的视频提取起点帧。
  const RichVideoFrameImage.local(this._source) : _isLocalPreview = true;

  /// 预览的本机绝对路径，或富文本协议校验过且保留查询参数的远端地址。
  final String _source;

  /// 区分本机预览与远端气泡的取帧方法及图片缓存。
  final bool _isLocalPreview;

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

  /// 原生只返回缩小后的静态图片，避免创建额外播放器或保存视频副本。
  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final bytes = await _channel.invokeMethod<Uint8List>(
      _isLocalPreview ? 'readLocalFirstFrame' : 'readFirstFrame',
      _source,
    );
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
      other is RichVideoFrameImage &&
      other._source == _source &&
      other._isLocalPreview == _isLocalPreview;

  @override
  int get hashCode => Object.hash(_source, _isLocalPreview);
}
