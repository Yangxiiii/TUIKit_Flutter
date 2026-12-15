import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../../../message_input/chat_media_sender.dart';
import '../../utils/big_file_message.dart';

/// 通过原生解码获取视频首帧，复用 Flutter 图片缓存合并同一来源的加载。
final class RichVideoFrameImage extends ImageProvider<RichVideoFrameImage> {
  const RichVideoFrameImage(
    this._source, {
    BigFileMessage? cacheFile,
    ChatCachedVideoLookup? findCachedVideo,
  })  : _isLocalPreview = false,
        _cacheFile = cacheFile,
        _findCachedVideo = findCachedVideo;

  /// 从当前预览的已下载文件取帧，由原生选择适用的系统版本。
  const RichVideoFrameImage.local(this._source)
      : _isLocalPreview = true,
        _cacheFile = null,
        _findCachedVideo = null;

  /// 预览的本机绝对路径，或富文本协议校验过且保留查询参数的远端地址。
  final String _source;

  /// 区分本机预览与远端气泡的取帧方法及图片缓存。
  final bool _isLocalPreview;

  /// 沿用下载服务的文件描述，保证查询命中的是同一账号下通过校验的缓存。
  final BigFileMessage? _cacheFile;
  final ChatCachedVideoLookup? _findCachedVideo;

  /// 鸿蒙旧系统由原生回报，再选择是否查询本地缓存。
  static const remoteRequiresCache = 'REMOTE_VIDEO_REQUIRES_CACHE';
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
    final bytes = await _readFirstFrame();
    if (bytes == null || bytes.isEmpty) throw StateError('视频首帧不可用');
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    try {
      return ImageInfo(image: (await codec.getNextFrame()).image);
    } finally {
      codec.dispose();
    }
  }

  /// 仅旧版鸿蒙查询已有缓存，气泡渲染不会发起额外的整段视频下载。
  Future<Uint8List?> _readFirstFrame() async {
    try {
      return await _channel.invokeMethod<Uint8List>(
        _isLocalPreview ? 'readLocalFirstFrame' : 'readFirstFrame',
        _source,
      );
    } on PlatformException catch (error) {
      if (_isLocalPreview || error.code != remoteRequiresCache) rethrow;
      final file = _cacheFile;
      final path = file == null ? null : await _findCachedVideo?.call(file);
      if (path == null || path.isEmpty) return null;
      return _channel.invokeMethod<Uint8List>('readLocalFirstFrame', path);
    }
  }

  /// 文件名和大小参与下载服务校验，查询方法参与缓存隔离。
  Object get _cacheKey =>
      (_cacheFile?.name, _cacheFile?.size, _findCachedVideo);

  @override
  bool operator ==(Object other) =>
      other is RichVideoFrameImage &&
      other._source == _source &&
      other._isLocalPreview == _isLocalPreview &&
      other._cacheKey == _cacheKey;

  @override
  int get hashCode => Object.hash(_source, _isLocalPreview, _cacheKey);
}
