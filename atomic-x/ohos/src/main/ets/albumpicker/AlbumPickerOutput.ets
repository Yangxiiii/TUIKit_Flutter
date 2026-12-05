import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { AlbumImageRenderer } from './AlbumImageRenderer';
import AlbumPickerHelper, { AlbumPickMode, AlbumPickResult } from './AlbumPickerHelper';

export interface AlbumPickerSelection {
  /// 确认时含来源资料，复制成功后才有调用方可使用的沙盒路径。
  media: AlbumPickResult;
  /// 在图库授权有效时取得的描述符，复制结束或取消后关闭。
  source?: fileIo.File;
  /// 供聊天上传读取的应用级缓存根目录。
  cacheDir: string;
  /// 原图开关关闭时才处理标准档，编辑稿也沿用这个开关。
  compress: boolean;
  /// 确认时表示用户选了原图；处理完成时表示交付的是未经修改的来源文件。
  isOriginal: boolean;
  /// 处理前的文件名，使用编辑稿时不作为原件信息返回。
  sourceName?: string;
  /// 处理前来源文件的字节数，读取不到时由最终导出结果决定上传通道。
  sourceSize?: number;
}

/// 在图库授权有效时打开完整选集，弹层关闭后才复制和处理媒体。
export class AlbumPickerOutput {
  /// 安卓相册标准档的短边上限，单位为像素。
  private static readonly IMAGE_SHORT_EDGE_LIMIT = 1080;
  /// 安卓相册标准档的 JPEG 编码质量，取值范围为 0 至 100。
  private static readonly IMAGE_JPEG_QUALITY = 90;
  /// 安卓视频标准档的短边上限，单位为像素。
  private static readonly VIDEO_SHORT_EDGE_LIMIT = 720;
  /// 安卓视频标准档的画面目标码率，单位为比特每秒。
  private static readonly VIDEO_BITRATE = 1200000;
  /// 安卓视频标准档的音频目标码率，单位为比特每秒。
  private static readonly VIDEO_AUDIO_BITRATE = 64000;
  /// 预判采用低于标准档的 1 Mbps，单位为比特每秒。
  private static readonly PREFLIGHT_VIDEO_BITRATE = 1000000;
  /// MP4 的总平均码率超过目标总码率的 1.2 倍才转码。
  private static readonly VIDEO_BITRATE_TOLERANCE = 1.2;
  /// 单个视频的转码等待上限，超时交付原件。
  private static readonly VIDEO_TRANSCODE_TIMEOUT_MS = 60000;
  /// 在相册内打开整批媒体的等待上限，超时后允许重选。
  private static readonly PICKER_OPEN_TIMEOUT_MS = 30000;
  /// 单个占位等待文件复制、封面和压缩的上限，超时后由聊天结束该占位。
  private static readonly MEDIA_PROCESS_TIMEOUT_MS = 90000;

  /// 在弹层关闭前取得选集的只读描述符，授权失败时留在原页重试。
  static async prepare(paths: string[], original: boolean, context: common.Context): Promise<AlbumPickerSelection[]> {
    const cacheDir = context.getApplicationContext().cacheDir;
    // 只取得读取权限和分流所需的元数据；超时后的旧结果只回收，不能覆盖重选。
    return AlbumPickerOutput.withDeadline(AlbumPickerOutput.openSelection(paths, original, cacheDir),
      AlbumPickerOutput.PICKER_OPEN_TIMEOUT_MS, AlbumPickerOutput.discard);
  }

  /// 保留勾选顺序；任一来源打不开时释放已取得的描述符。
  private static async openSelection(paths: string[], original: boolean, cacheDir: string):
    Promise<AlbumPickerSelection[]> {
    const selections: AlbumPickerSelection[] = [];
    try {
      for (const path of paths) {
        const item = AlbumPickerHelper.describeMedia(path);
        const source = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
        const selection: AlbumPickerSelection = {
          media: item, source, cacheDir, compress: !original, isOriginal: original, sourceName: item.fileName,
        };
        selections.push(selection);
        try {
          // 按原件大小提前显示正确的聊天占位；大小未知时依然允许确认。
          const size = (await fileIo.stat(source.fd)).size;
          if (size > 0) selection.sourceSize = size;
        } catch (_) {
          // 复制后的沙盒大小仍会单独校验。
        }
      }
    } catch (error) {
      await AlbumPickerOutput.discard(selections);
      throw error as Error;
    }
    return selections;
  }

  /// 关闭相册后准备单个占位的沙盒文件，失败或迟到的副本由原任务回收。
  static async finishMedia(selection: AlbumPickerSelection, originalLimitBytes?: number): Promise<void> {
    const source = selection.source;
    if (source === undefined) throw new Error('相册文件未打开');
    // 复制中的描述符由当前任务持有，不能在界面提前结束占位时关闭。
    selection.source = undefined;
    const process = async (): Promise<AlbumPickerSelection> => {
      try {
        const item = selection.media;
        try {
          await AlbumPickerHelper.copyOpenedMedia(source, item, selection.cacheDir);
        } finally {
          await fileIo.close(source).catch(() => {});
        }
        // 用沙盒副本生成封面，标准档沿用安卓的压缩规则；编辑稿始终标记为非原件。
        const video = item.mediaTypeIndex === AlbumPickMode.VIDEO;
        if (video) await AlbumPickerHelper.completeVideoMetadata(item);
        const preferOriginal = selection.compress && selection.sourceName !== undefined &&
          await AlbumPickerOutput.shouldKeepOriginal(item, originalLimitBytes);
        const compressed = selection.compress && !preferOriginal && (video ?
          await AlbumPickerOutput.compressVideo(item) : await AlbumPickerOutput.compressImage(item));
        selection.isOriginal = selection.sourceName !== undefined && !compressed;
        return selection;
      } catch (error) {
        await AlbumPickerOutput.discard([selection]);
        throw error as Error;
      }
    };
    await AlbumPickerOutput.withDeadline(process(), AlbumPickerOutput.MEDIA_PROCESS_TIMEOUT_MS,
      (late: AlbumPickerSelection) => AlbumPickerOutput.discard([late]));
  }

  /// 只用可信的来源字节数和媒体元数据保守估算，未知或接近边界时继续标准档处理。
  private static async shouldKeepOriginal(item: AlbumPickResult, limit?: number): Promise<boolean> {
    if (limit === undefined || limit <= 0 || item.fileSize <= limit) return false;
    if (item.mediaTypeIndex === AlbumPickMode.VIDEO) {
      // 同时按减半后的原件和低码率估算，短视频即使很大也仍有压缩价值。
      return Math.min(item.fileSize / 2,
        item.durationMs * AlbumPickerOutput.PREFLIGHT_VIDEO_BITRATE / 8000) > limit;
    }
    if ((item.extension !== 'jpg' && item.extension !== 'jpeg') || item.fileSize <= 4 * limit) return false;
    let source: image.ImageSource | undefined;
    try {
      // 只读取已压缩 JPEG 的尺寸，按目标短边缩放后再预留四倍压缩空间。
      source = image.createImageSource(item.filePath);
      const info = await source.getImageInfo();
      const shortEdge = Math.min(info.size.width, info.size.height);
      if (shortEdge <= 0) return false;
      const scale = Math.min(1, AlbumPickerOutput.IMAGE_SHORT_EDGE_LIMIT / shortEdge);
      return item.fileSize * scale * scale / 4 > limit;
    } catch (_) {
      return false;
    } finally {
      await source?.release().catch(() => {});
    }
  }

  /// 原生文件和编解码调用可能迟到；只向界面交付一次，任务结束后再清理迟到的文件。
  private static withDeadline<T>(task: Promise<T>, limitMs: number, discard: (result: T) => Promise<void>): Promise<T> {
    return new Promise<T>((resolve, reject) => {
      let expired = false;
      const timer = setTimeout(() => {
        expired = true;
        reject(new Error('相册媒体处理超时'));
      }, limitMs);
      task.then((result: T) => {
        clearTimeout(timer);
        if (expired) {
          void discard(result);
        } else {
          resolve(result);
        }
      }, (error: Error) => {
        clearTimeout(timer);
        reject(error);
      });
    });
  }

  /// 放弃选集时关闭未接管的描述符，并回收已生成的媒体和封面。
  static async discard(selections: AlbumPickerSelection[]): Promise<void> {
    for (const selection of selections) {
      const source = selection.source;
      selection.source = undefined;
      if (source !== undefined) await fileIo.close(source).catch(() => {});
    }
    await AlbumPickerOutput.removeFiles(selections.map((selection: AlbumPickerSelection) => selection.media));
  }

  /// 将可解码图片输出为标准档 JPEG，解码或落盘失败时交付来源文件。
  private static async compressImage(item: AlbumPickResult): Promise<boolean> {
    const compressedPath = `${item.filePath}.compressed.jpg`;
    let bitmap: image.PixelMap | undefined;
    let packer: image.ImagePacker | undefined;
    let replacementSize = 0;

    try {
      // 解码时限制短边并转正像素，保证导出的 JPEG 无需依赖原有 EXIF 方向。
      bitmap = await AlbumImageRenderer.load(item.filePath, AlbumPickerOutput.IMAGE_SHORT_EDGE_LIMIT);
      packer = image.createImagePacker();
      const target = await fileIo.open(compressedPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY |
        fileIo.OpenMode.TRUNC);
      try {
        await packer.packToFile(bitmap, target.fd, { format: 'image/jpeg', quality: AlbumPickerOutput.IMAGE_JPEG_QUALITY });
      } finally {
        await fileIo.close(target);
      }
      replacementSize = (await fileIo.stat(compressedPath)).size;
    } catch (_) {
      // 编解码失败时仍可交付完整原件。
    } finally {
      await packer?.release().catch(() => {});
      await bitmap?.release().catch(() => {});
    }

    if (replacementSize <= 0) {
      await AlbumPickerOutput.unlink(compressedPath);
      return false;
    }
    // 安卓标准档以 JPEG 写入成功为准，文件比来源大时也采用，并同步 JPEG 后缀。
    await AlbumPickerOutput.replaceFile(item, compressedPath, replacementSize);
    const dot = item.fileName.lastIndexOf('.');
    item.fileName = `${dot > 0 ? item.fileName.slice(0, dot) : item.fileName}.jpg`;
    item.extension = 'jpg';
    return true;
  }

  /// 按安卓标准档判断并转码为 MP4，失败或无需转码时交付来源文件。
  private static async compressVideo(item: AlbumPickResult): Promise<boolean> {
    const compressedPath = `${item.filePath}.compressed.mp4`;
    let source: fileIo.File | undefined;
    let target: fileIo.File | undefined;
    let transcoder: media.AVTranscoder | undefined;
    let timeout = -1;
    let replacementSize = 0;

    try {
      source = await fileIo.open(item.filePath, fileIo.OpenMode.READ_ONLY);
      const input: media.AVFileDescriptor = { fd: source.fd, offset: 0, length: item.fileSize };
      const metadata = await AlbumPickerHelper.readVideoMetadata(input);
      const config = AlbumPickerOutput.videoConfig(item, metadata);
      if (config === undefined) {
        return false;
      }
      // 只有需要转码时才创建输出文件，避免为达标的 MP4 生成临时文件。
      target = await fileIo.open(compressedPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY |
        fileIo.OpenMode.TRUNC);
      const job = await media.createAVTranscoder();
      transcoder = job;
      job.fdSrc = input;
      job.fdDst = target.fd;

      // 先监听终态再开始转码，遇到系统错误或无回调时保留原文件。
      await new Promise<void>((resolve, reject) => {
        timeout = setTimeout(() => reject(new Error('视频转码超时')), AlbumPickerOutput.VIDEO_TRANSCODE_TIMEOUT_MS);
        job.on('complete', () => resolve());
        job.on('error', (error) => reject(error));
        job.prepare(config).then(() => job.start()).catch((error: Error) => reject(error));
      });

      // 媒体服务释放转码器后才完成 MP4 封装，不能提前读取或交付。
      await job.release();
      transcoder = undefined;
      await fileIo.close(target);
      target = undefined;
      replacementSize = (await fileIo.stat(compressedPath)).size;
    } catch (_) {
      // 设备缺少编解码能力或转码失败时仍可交付原件。
    } finally {
      clearTimeout(timeout);
      if (transcoder !== undefined) {
        try { await transcoder.release(); } catch (_) { /* 回收后续文件仍需继续。 */ }
      }
      if (target !== undefined) {
        try { await fileIo.close(target); } catch (_) { /* 下方统一处理转码文件。 */ }
      }
      if (source !== undefined) {
        try { await fileIo.close(source); } catch (_) { /* 关闭失败不删除原件。 */ }
      }
    }

    // 安卓在转码成功时采用新文件，即使小码率的其他格式转为 MP4 后体积增大。
    if (replacementSize <= 0) {
      await AlbumPickerOutput.unlink(compressedPath);
      return false;
    }
    await AlbumPickerOutput.replaceFile(item, compressedPath, replacementSize);
    item.extension = 'mp4';
    item.fileName = `${item.fileName.slice(0, item.fileName.lastIndexOf('.'))}.mp4`;
    return true;
  }

  /// 通过存储尺寸和平均码率复用安卓标准档的保留或转码判定。
  private static videoConfig(item: AlbumPickResult, metadata: media.AVMetadata): media.AVTranscoderConfig | undefined {
    const width = Number(metadata.videoWidth ?? 0);
    const height = Number(metadata.videoHeight ?? 0);
    const shortEdge = Math.min(width, height);
    if (!Number.isFinite(shortEdge) || shortEdge <= 0) {
      return undefined;
    }
    // 安卓用完整文件大小估算音视频总码率。非 MP4 优先转码以统一容器。
    const duration = Number(metadata.duration ?? item.durationMs);
    const bitrate = duration > 0 ? Math.floor(item.fileSize * 8000 / duration) : 0;
    const threshold = (AlbumPickerOutput.VIDEO_BITRATE + AlbumPickerOutput.VIDEO_AUDIO_BITRATE) *
      AlbumPickerOutput.VIDEO_BITRATE_TOLERANCE;
    if (item.extension === 'mp4' && (metadata.mimeType ?? 'video/mp4') === 'video/mp4' && bitrate <= threshold) {
      return undefined;
    }

    const config: media.AVTranscoderConfig = {
      fileFormat: media.ContainerFormatType.CFT_MPEG_4,
      videoCodec: media.CodecMimeType.VIDEO_AVC,
      audioCodec: media.CodecMimeType.AUDIO_AAC,
      videoBitrate: AlbumPickerOutput.VIDEO_BITRATE,
      audioBitrate: AlbumPickerOutput.VIDEO_AUDIO_BITRATE,
    };
    // 使用视频轨的存储宽高计算偶数尺寸，避免将旋转后的显示宽高传给编码器。
    const targetShortEdge = Math.min(shortEdge, AlbumPickerOutput.VIDEO_SHORT_EDGE_LIMIT);
    const targetWidth = Math.floor(width * targetShortEdge / (2 * shortEdge)) * 2;
    const targetHeight = Math.floor(height * targetShortEdge / (2 * shortEdge)) * 2;
    if (targetWidth !== width || targetHeight !== height) {
      config.videoFrameWidth = targetWidth;
      config.videoFrameHeight = targetHeight;
    }
    return config;
  }

  /// 调用方确认写入完成后，移除来源副本并更新交付文件的位置和大小。
  private static async replaceFile(item: AlbumPickResult, path: string, size: number): Promise<void> {
    await AlbumPickerOutput.unlink(item.filePath);
    item.filePath = path;
    item.fileSize = size;
  }

  /// 只清理本次生成的沙盒文件，原相册内容始终由图库管理。
  private static async removeFiles(media: AlbumPickResult[]): Promise<void> {
    for (const item of media) {
      if (item.filePath.length > 0) await AlbumPickerOutput.unlink(item.filePath);
      if (item.videoThumbnailPath.length > 0) {
        await AlbumPickerOutput.unlink(item.videoThumbnailPath);
      }
    }
  }

  private static async unlink(path: string): Promise<void> {
    try {
      await fileIo.unlink(path);
    } catch (_) {
      // 临时文件可能尚未创建，也可能已被系统回收。
    }
  }
}
