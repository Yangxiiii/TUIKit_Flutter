import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrint;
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

  /// 同时返回可用文件和超限标记，区分恰好选满与原生已裁减的结果。
  static Future<({List<PickerResult> files, bool truncated})> pickFiles({
    int maxCount = 1,
    List<String> allowedMimeTypes = const [],
    bool deferSandboxCopy = false,
    bool keepFirstOnOverflow = false,
  }) async {
    try {
      final result = await _methodChannel.invokeMethod('pickFiles', {
        'maxCount': maxCount,
        'allowedMimeTypes': allowedMimeTypes,
        if (deferSandboxCopy) 'deferSandboxCopy': true,
        if (keepFirstOnOverflow) 'keepFirstOnOverflow': true,
      });

      // 仅原生实际裁减时返回带标记的对象，旧版和鸿蒙仍直接返回列表。
      final truncated = result is Map && result['truncated'] == true;
      final Object? items = truncated ? result['files'] : result;
      if (items is! List) {
        return (files: <PickerResult>[], truncated: false);
      }

      final List<PickerResult> pickerResults = [];
      // 旧通道可能交回全部文件，超出名额的条目不参与解析与校验。
      final overflow = items.length > maxCount;
      final retained = keepFirstOnOverflow ? items.take(maxCount) : items;
      for (final item in retained) {
        if (item is Map) {
          pickerResults.add(PickerResult(
            filePath: item['filePath'] as String? ?? '',
            fileName: item['fileName'] as String? ?? '',
            fileSize: (item['fileSize'] as num?)?.toInt() ?? 0,
            extension: item['extension'] as String? ?? '',
          ));
        }
      }

      return (files: pickerResults, truncated: truncated || overflow);
    } catch (e) {
      debugPrint('FilePickerPlatform.pickFiles error: $e');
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
      debugPrint('FilePickerPlatform.openFile error: $e');
      return false;
    }
  }
}
