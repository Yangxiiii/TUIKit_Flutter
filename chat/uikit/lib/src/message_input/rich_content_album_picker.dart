import 'dart:io';
import 'dart:math' as math;

import 'package:app_ui/app_ui.dart' show AppToast;
import 'package:flutter/material.dart';
import 'package:tuikit_atomic_x/album_picker/album_picker.dart';
import 'package:tuikit_atomic_x/permission/permission.dart';

import 'chat_media_sender.dart';
import 'mention/mention_text_editing_controller.dart';
import 'message_input_config.dart';
import 'rich_content_draft.dart';
import 'utils/album_video_snapshot.dart';
import 'utils/image_size_reader.dart';

/// 收起和展开的富文本输入共用相册限制；由调用方在确认时按最新草稿预留位置。
Future<void> pickRichContentAlbumMedia(
  BuildContext context, {
  required int remaining,
  required RichContentDraftAttachmentBlock? Function(AlbumMedia) reserve,
  required void Function(
    RichContentDraftAttachmentBlock,
    RichContentDraftAttachmentBlock,
  ) publish,
}) async {
  if (remaining == 0) {
    AppToast.show('图片和视频合计最多 ${RichContentDraft.maxMedia} 项', context: context);
    return;
  }
  if (!await Permission.checkAndRequest(context, [PermissionType.photos]) ||
      !context.mounted) {
    return;
  }

  // 同一次选择按媒体 ID 预留位置，重复的确认和进度事件不能追加两次。
  final placeholders = <int, RichContentDraftAttachmentBlock>{};
  final completed = <int>{};
  void reserveOnce(AlbumMedia media) {
    if (completed.contains(media.id) || placeholders.containsKey(media.id)) {
      return;
    }
    final block = placeholders.length < remaining ? reserve(media) : null;
    if (block == null) {
      completed.add(media.id);
    } else {
      placeholders[media.id] = block;
    }
  }

  final theme = Theme.of(context);
  final locale = Localizations.localeOf(context);
  await AlbumPicker.pickMedia(
    config: AlbumPickerConfig(
      mediaFilter: AlbumPickerMediaFilter.imageAndVideo,
      maxSelectionCount: remaining,
      itemsPerRow: 3,
      // 鸿蒙原生相册会将拍摄结果作为选中的图片返回，沿用富文本草稿的插入流程。
      showsCameraItem: theme.platform == TargetPlatform.iOS ||
          theme.platform == TargetPlatform.android ||
          theme.platform == TargetPlatform.ohos,
      cameraPermissionPrompt: Permission.albumCameraPrompt(context),
      // 富文本附件由宿主上传，相册只负责准备本地文件。
      maxOutputFileSizeInMB: AlbumPickerConfig.unrestrictedOutputFileSizeInMB,
      originalPreflightLimitBytes: ChatMediaKind.video.nativeLimitBytes,
      iosInitialAlbum: AlbumPickerIosInitialAlbum.smartAlbumRecentlyAdded,
      style: AlbumPickerStyle.likeWeChat,
      language: locale.languageCode == 'zh'
          ? AlbumPickerLanguage.zhHans
          : AlbumPickerLanguage.en,
    ),
    theme: AlbumPickerTheme(primaryColor: theme.colorScheme.primary),
    onPickConfirm: (media, _) => media.forEach(reserveOnce),
    onMediaProcessing: (media, progress, error) async {
      if (completed.contains(media.id)) return;
      // 个别平台可能先发进度再发确认，首次事件预留，完成时只替换原块。
      reserveOnce(media);
      final original = placeholders[media.id];
      if (original == null || (!error && progress < 1)) return;
      completed.add(media.id);
      final result = error
          ? original.copyWith(
              status: RichContentAttachmentStatus.preparationFailed)
          : await prepareRichContentAlbumMedia(original, media);
      publish(original, result);
    },
    onMediaProcessed: () {
      // 原生流程结束后，仍未返回结果的占位可以删除并重选。
      for (final entry in placeholders.entries) {
        if (completed.add(entry.key)) {
          publish(
              entry.value,
              entry.value.copyWith(
                status: RichContentAttachmentStatus.preparationFailed,
              ));
        }
      }
    },
  );
}

/// 插入原子媒体令牌，媒体独占一行，并保留后文的提及坐标。
void insertRichContentMediaToken(
    MentionTextEditingController controller, int id) {
  final text = controller.text;
  final selection = controller.selection.isValid
      ? controller.selection
      : TextSelection.collapsed(offset: text.length);
  final start = selection.start;
  final end = selection.end;
  final leading = start == 0 || text[start - 1] == '\n' ? '' : '\n';
  // 把已有的后续换行纳入替换，光标一次移到媒体的下一行。
  final after = text.startsWith('\n', end) ? end + 1 : end;
  controller.insertClipboardText(
    TextSelection(baseOffset: start, extentOffset: after),
    '$leading${richContentAttachmentToken(id)}\n',
    const [],
  );
}

/// 确认时文件路径可以为空；导出后再加入实际尺寸和视频封面。
RichContentLocalAttachment richContentAlbumAttachment(
  AlbumMedia media, {
  ImageSize? size,
  String? thumbnailPath,
}) {
  final isImage = media.mediaType == AlbumMediaType.image;
  final extension = media.fileExtension.toLowerCase().replaceFirst('.', '');
  return RichContentLocalAttachment(
    type: isImage
        ? RichContentAttachmentType.image
        : RichContentAttachmentType.file,
    localPath: media.mediaPath,
    fileName: media.mediaPath.isEmpty
        ? 'media_${media.id}'
        : media.mediaPath.split(Platform.pathSeparator).last,
    fileSize: media.fileSize,
    mimeType: isImage
        ? 'image/${extension == 'jpg' ? 'jpeg' : extension}'
        : _videoMimeType(extension),
    width: size?.width,
    height: size?.height,
    thumbnailPath: thumbnailPath,
    durationMs: isImage ? null : math.max(0, media.duration),
  );
}

/// 导出后准备预览并沿用原占位 ID；视频封面不可读时尝试复用相册的兜底封面。
Future<RichContentDraftAttachmentBlock> prepareRichContentAlbumMedia(
  RichContentDraftAttachmentBlock original,
  AlbumMedia media, {
  Future<ImageSize?> Function(String path)? readSize,
}) async {
  final isImage = media.mediaType == AlbumMediaType.image;
  var preview = isImage ? media.mediaPath : media.videoThumbnailPath;
  if (media.mediaPath.isNotEmpty) {
    try {
      final read = readSize ?? ImageSizeReader.read;
      var size = preview == null || preview.isEmpty ? null : await read(preview);
      if (!isImage && (size == null || size.width <= 0 || size.height <= 0)) {
        // 封面和视频由相册分别准备，只有视频文件已落盘才允许使用兜底封面。
        if (File(media.mediaPath).lengthSync() > 0) {
          preview = await loadAlbumVideoSnapshot();
          size = await read(preview);
        }
      }
      if (size != null && size.width > 0 && size.height > 0) {
        return RichContentDraftAttachmentBlock(
          original.id,
          attachment: richContentAlbumAttachment(
            media,
            size: size,
            thumbnailPath: isImage ? null : preview,
          ),
        );
      }
    } on Object {
      // 视频不可读或预览最终准备失败时保留占位，由用户删除或重选。
    }
  }
  return original.copyWith(
      status: RichContentAttachmentStatus.preparationFailed);
}

/// 相册已确认媒体是视频，扩展名只用于确定 MIME 子类型。
String _videoMimeType(String extension) => switch (extension) {
      'mov' => 'video/quicktime',
      'm4v' => 'video/x-m4v',
      'avi' => 'video/x-msvideo',
      'mkv' => 'video/x-matroska',
      '3gp' => 'video/3gpp',
      '' => 'video/*',
      _ => 'video/$extension',
    };
