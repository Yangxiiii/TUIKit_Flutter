import 'package:app_ui/app_ui.dart';
import 'dart:io';

import 'package:tencent_chat_uikit/tencent_chat_uikit.dart' hide AlertDialog;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;

import 'file_picker_platform.dart';

class PickerResult {
  final String filePath;
  final String fileName;
  final int fileSize;
  final String extension;

  const PickerResult({
    required this.filePath,
    required this.fileName,
    required this.fileSize,
    required this.extension,
  });

  @override
  String toString() {
    return 'PickerResult(filePath: $filePath, fileName: $fileName, fileSize: $fileSize, extension: $extension)';
  }
}

/// 为不同业务入口指定系统文件多选上限及超限处理方式。
class FilePickerConfig {
  /// 为空时沿用SDK默认九项，独立文件发送由宿主显式指定十项。
  final int? maxCount;

  /// 鸿蒙先返回授权 URI 与大小，调用方在确认发送时再获取沙盒副本。
  final bool deferSandboxCopy;

  /// 普通文件发送超量时用短时提示，富文本等其他入口默认保留确认弹窗。
  final bool showLimitToast;

  /// 仅供回填后还需用户确认发送的入口使用，默认超限时整批拒绝。
  final bool keepFirstOnOverflow;

  FilePickerConfig({
    this.maxCount,
    this.deferSandboxCopy = false,
    this.showLimitToast = false,
    this.keepFirstOnOverflow = false,
  });
}

/// 通过系统文档选择器获取文件授权，并使用平台能力打开本地文件。
class FilePicker {
  /// 未指定数量时沿用富文本附件的九项上限。
  static const int maxFileCount = 9;

  /// 供现有调用方复用的选择器实例，不保存跨请求的选择结果。
  static final FilePicker instance = FilePicker._internal();

  FilePicker._internal();

  /// HarmonyOS detection. `Platform.isOhos` only exists in the Flutter-OH SDK,
  /// so we compare the OS string to stay compilable under standard Flutter.
  ///
  /// HarmonyOS 检测。`Platform.isOhos` 仅存在于 Flutter-OH SDK 中，所以我们比较操作系统字符串，以保证在标准 Flutter 下可编译
  static bool get _isOhos => Platform.operatingSystem == 'ohos';

  /// 普通选择页允许按系统顺序保留前几项，取消或导入失败不替换已有选择。
  static Future<List<PickerResult>> pickFiles({
    required BuildContext context,
    FilePickerConfig? config,
  }) async {
    final maxCount = config?.maxCount ?? maxFileCount;
    final keepFirst = config?.keepFirstOnOverflow ?? false;
    List<PickerResult> retained = const [];
    try {
      // 系统文档选择器按所选资源授予访问权，不能用照片权限阻挡普通文件选择。
      final results = await FilePickerPlatform.pickFiles(
        maxCount: maxCount,
        deferSandboxCopy: config?.deferSandboxCopy ?? false,
        keepFirstOnOverflow: keepFirst,
      );
      if (!results.truncated) return results.files;
      if (keepFirst) retained = results.files;
    } catch (e) {
      // 旧安卓通道只返回超限错误，不能在没有文件授权时构造选择结果。
      if (e is! PlatformException || e.code != 'FILE_LIMIT_EXCEEDED') {
        if (context.mounted) {
          AppToast.show(AppLocalization.of(context).appFileChooseFailed,
              context: context);
        }
        return [];
      }
    }

    // 超限只反馈一次，富文本仍需用户关闭提示框后重新选择。
    if (context.mounted && ModalRoute.of(context)?.isCurrent != false) {
      final local = AppLocalization.of(context);
      final message = local.maxCountFile(maxCount);
      if (config?.showLimitToast == true) {
        final tip = keepFirst && local.locale.languageCode == 'zh'
            ? '已达上限，$message'
            : message;
        AppToast.show(tip, context: context);
      } else {
        _showErrorDialog(context, message);
      }
    }
    return retained;
  }

  /// 将鸿蒙选择器返回的授权文档复制到 SDK 可读的独立沙盒文件。
  static Future<String> copyPickedDocument(String uri) =>
      FilePickerPlatform.copyPickedDocument(uri);

  /// 用平台文档预览或外部应用打开文件；传入 [fileName] 时使用消息里的文件名。
  /// 文件准备结束后由 [canOpen] 复核页面和消息是否仍允许拉起系统应用。
  static Future<bool> openFile(
    String filePath, {
    String? fileName,
    bool Function()? canOpen,
  }) async {
    try {
      if (!Platform.isAndroid && !Platform.isIOS && !_isOhos) {
        throw UnsupportedError(
            'File opening only supports Android, iOS and HarmonyOS');
      }

      // 鸿蒙文档选择器可能返回系统 URI，交给原生层处理。Android 和 iOS 使用本地路径。
      if (!_isOhos) {
        final file = File(filePath);
        if (!file.existsSync()) {
          debugPrint('FilePicker.openFile: File does not exist: $filePath');
          return false;
        }
      }

      // 原生侧从文件路径提取文件名和类型，先为 UUID 或摘要缓存准备可读路径。
      final openPath = await prepareFileForOpen(filePath, fileName);
      if (canOpen?.call() == false) return false;
      return await FilePickerPlatform.openFile(openPath);
    } catch (e) {
      debugPrint('FilePicker.openFile error: $e');
      return false;
    }
  }

  static void _showErrorDialog(BuildContext context, String message) {
    AppLocalizedText atomicLocal = AppLocalization.of(context);
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(atomicLocal.error),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(atomicLocal.confirm),
            ),
          ],
        );
      },
    );
  }
}
