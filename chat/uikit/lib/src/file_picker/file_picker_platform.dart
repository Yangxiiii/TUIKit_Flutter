import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'file_picker.dart' show PickerResult;

/// 在方法通道传递文档元数据，文件内容留在原生文件系统。
class FilePickerPlatform {
  static const MethodChannel _methodChannel =
      MethodChannel('tencent_chat_uikit/file_picker');

  /// HarmonyOS detection. `Platform.isOhos` only exists in the Flutter-OH SDK,
  /// so we compare the OS string to stay compilable under standard Flutter.
  ///
  /// HarmonyOS 检测。`Platform.isOhos` 只存在于 Flutter-OH SDK 中，所以我们通过比较 OS 字符串来保持在标准 Flutter 下可编译。
  static bool get _isOhos => Platform.operatingSystem == 'ohos';

  /// 请求系统文档选择器；鸿蒙按调用方约定决定是否推迟沙盒复制。
  static Future<List<PickerResult>> pickFiles({
    int maxCount = 1,
    List<String> allowedMimeTypes = const [],
    bool deferSandboxCopy = false,
  }) async {
    try {
      final result = await _methodChannel.invokeMethod('pickFiles', {
        'maxCount': maxCount,
        'allowedMimeTypes': allowedMimeTypes,
        if (deferSandboxCopy) 'deferSandboxCopy': true,
      });

      if (result == null || result is! List) {
        return [];
      }

      final List<PickerResult> pickerResults = [];
      for (final item in result) {
        if (item is Map) {
          pickerResults.add(PickerResult(
            filePath: item['filePath'] as String? ?? '',
            fileName: item['fileName'] as String? ?? '',
            fileSize: (item['fileSize'] as num?)?.toInt() ?? 0,
            extension: item['extension'] as String? ?? '',
          ));
        }
      }

      return pickerResults;
    } catch (e) {
      print('FilePickerPlatform.pickFiles error: $e');
      rethrow;
    }
  }

  /// 只在用户确认后请求鸿蒙创建副本；缺失路径视为准备失败。
  static Future<String> copyPickedDocument(String uri) async {
    final path = await _methodChannel
        .invokeMethod<String>('copyPickedDocument', {'uri': uri});
    if (path == null || path.isEmpty) throw const FileSystemException('文件不可用');
    return path;
  }

  /// Open file with system default application
  ///
  /// 使用系统默认应用打开文件
  static Future<bool> openFile(String filePath) async {
    if (!Platform.isAndroid && !Platform.isIOS && !_isOhos) {
      throw UnsupportedError(
          'Native file opening is only supported on Android, iOS and HarmonyOS');
    }

    try {
      final result = await _methodChannel.invokeMethod<bool>('openFile', {
        'filePath': filePath,
      });
      return result ?? false;
    } catch (e) {
      print('FilePickerPlatform.openFile error: $e');
      return false;
    }
  }
}
