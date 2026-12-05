import 'dart:io';
import 'dart:ui' as ui;

/// 缓存普通相册消息与富文本共用的兜底封面；系统清理临时文件后可重新生成。
String? _cachedSnapshotPath;

/// 批量视频共用一次生成任务，避免同时读写同一个封面文件。
Future<String>? _pendingSnapshot;

/// 复用相册原有的黑色封面，等待文件完整写入后再交给预览和发送。
Future<String> loadAlbumVideoSnapshot() async {
  final cached = _cachedSnapshotPath;
  if (cached != null && File(cached).existsSync()) return cached;
  return _pendingSnapshot ??= _writeSnapshot().whenComplete(() {
    _pendingSnapshot = null;
  });
}

/// 生成与普通视频消息一致的 320 × 240 封面，并在编码结束后释放图像资源。
Future<String> _writeSnapshot() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xFF000000), ui.BlendMode.src);
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(320, 240);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return '';
      final file =
          File('${Directory.systemTemp.path}/album_picker_black_snapshot.png');
      // 仅在写入成功后缓存路径，失败时后续选择仍可重新生成。
      await file.writeAsBytes(data.buffer.asUint8List());
      _cachedSnapshotPath = file.path;
      return file.path;
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}
