import 'package:tencent_chat_uikit/tencent_chat_uikit.dart';
import 'package:flutter/material.dart';

import 'video_recorder_platform.dart';

enum RecordMode {
  mixed,
  photoOnly,
  videoOnly,
}

enum VideoRecordQuality {
  low,
  medium,
  high,
}

enum RecordMediaType {
  photo,
  video,
}

class VideoRecorderResult {
  final RecordMediaType mediaType;
  final String filePath;
  final int? durationMs;
  final String? thumbnailPath;

  VideoRecorderResult({
    required this.mediaType,
    required this.filePath,
    this.durationMs,
    this.thumbnailPath,
  });

  @override
  String toString() {
    if (mediaType == RecordMediaType.photo) {
      return 'VideoRecorderResult(mediaType: photo, filePath: $filePath)';
    } else {
      return 'VideoRecorderResult(mediaType: video, filePath: $filePath, durationMs: $durationMs, thumbnailPath: $thumbnailPath)';
    }
  }
}

class VideoRecorderConfig {
  final RecordMode? recordMode;
  final VideoRecordQuality? videoQuality;
  final int? minDurationMs;
  final int? maxDurationMs;
  final bool? isDefaultFrontCamera;
  final bool? isSupportTorch;

  const VideoRecorderConfig({
    this.recordMode,
    this.videoQuality,
    this.minDurationMs,
    this.maxDurationMs,
    this.isDefaultFrontCamera,
    this.isSupportTorch,
  });
}

/// 检查拍摄所需的系统权限后再打开原生录制界面。
class VideoRecorder {
  static final VideoRecorder instance = VideoRecorder._internal();

  VideoRecorder._internal();

  /// 拍照只用摄像头，包含视频录制的入口还需使用麦克风。
  static Future<VideoRecorderResult> startRecord({
    required BuildContext context,
    VideoRecorderConfig? config,
  }) async {
    final permissions = [
      PermissionType.camera,
      if (config?.recordMode != RecordMode.photoOnly) PermissionType.microphone,
    ];
    if (!await Permission.checkAndRequest(context, permissions)) {
      throw Exception('无法获取拍摄所需的权限');
    }

    if (!context.mounted) {
      throw Exception('Context is no longer mounted');
    }

    final primaryColor = Theme.of(context).colorScheme.primary.toARGB32();
    return VideoRecorderPlatform.startRecordNative(
      config: config ?? const VideoRecorderConfig(),
      locale: Localizations.localeOf(context),
      primaryColor:
          '#${(primaryColor & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}',
    );
  }
}
