import { url } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';

/** 封面最长边像素数，与其他平台一致，限制解码图片和通道传输体积。 */
const MAX_FRAME_SIDE: number = 512;

/** 系统从 API 20 起能直接对远端视频读取元数据和首帧。 */
export const REMOTE_VIDEO_MIN_API: number = 20;

/** jpeg 编码的新接口从 API 13 起提供，API 12 使用 packing。 */
const PACK_TO_DATA_MIN_API: number = 13;

/** 通过原生网络媒体源提取起点关键帧，无需先把视频保存到本地文件。 */
export async function readRemoteVideoFrame(source: string | null): Promise<Uint8Array | null> {
  if (typeof source !== 'string') return null;
  let extractor: media.AVMetadataExtractor | null = null;
  let frame: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    if (!isRemoteVideoSource(source)) return null;
    extractor = await media.createAVMetadataExtractor();
    // 调用方已判断系统版本；直接读取远端流可避免下载整段视频。
    extractor.setUrlSource(source);
    const size = videoDisplaySize(await extractor.fetchMetadata());
    const dimensions = frameDimensions(size.width, size.height);
    if (dimensions === null) return null;
    frame = await extractor.fetchFrameByTime(0, media.AVImageQueryOptions.AV_IMAGE_QUERY_NEXT_SYNC, dimensions);
    packer = image.createImagePacker();
    return new Uint8Array(await packer.packToData(frame, { format: 'image/jpeg', quality: 85 }));
  } catch (_) {
    // 网络不可用或解码失败时保留原有的气泡占位和播放入口。
    return null;
  } finally {
    // 分别释放资源，某一步清理失败也不能跳过其他对象。
    await packer?.release().catch(() => {});
    await frame?.release().catch(() => {});
    await extractor?.release().catch(() => {});
  }
}

/** 只读取远端视频的显示尺寸与毫秒时长，不创建解码帧。 */
export async function readRemoteVideoMetadata(source: string | null): Promise<Map<string, number> | null> {
  if (typeof source !== 'string') return null;
  let extractor: media.AVMetadataExtractor | null = null;
  try {
    if (!isRemoteVideoSource(source)) return null;
    extractor = await media.createAVMetadataExtractor();
    extractor.setUrlSource(source);
    return toVideoMetadata(await extractor.fetchMetadata());
  } catch (_) {
    return null;
  } finally {
    await extractor?.release().catch(() => {});
  }
}

/** API 12 起可从已下载的视频取首帧，缓存和重试均由原有下载入口负责。 */
export async function readLocalVideoFrame(path: string | null): Promise<Uint8Array | null> {
  if (typeof path !== 'string' || !path.startsWith('/')) return null;
  let file: fileIo.File | null = null;
  let generator: media.AVImageGenerator | null = null;
  let frame: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    const metadata = await readLocalMetadata(path);
    if (metadata === null) return null;
    const dimensions = frameDimensions(Number(metadata.videoWidth), Number(metadata.videoHeight));
    if (dimensions === null) return null;

    // 元数据读取已关闭自己的文件句柄，取帧器独占此句柄直到释放。
    file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    generator = await media.createAVImageGenerator();
    generator.fdSrc = { fd: file.fd, offset: 0, length: (await fileIo.stat(file.fd)).size };
    frame = await generator.fetchFrameByTime(0, media.AVImageQueryOptions.AV_IMAGE_QUERY_NEXT_SYNC, dimensions);
    const rotation = Number(metadata.videoOrientation);
    if (rotation === 90 || rotation === 180 || rotation === 270) await frame.rotate(rotation);
    packer = image.createImagePacker();
    const options: image.PackingOption = { format: 'image/jpeg', quality: 85 };
    const bytes = deviceInfo.sdkApiVersion >= PACK_TO_DATA_MIN_API
      ? await packer.packToData(frame, options)
      : await packer.packing(frame, options);
    return new Uint8Array(bytes);
  } catch (_) {
    return null;
  } finally {
    await packer?.release().catch(() => {});
    await frame?.release().catch(() => {});
    await generator?.release().catch(() => {});
    if (file !== null) await fileIo.close(file).catch(() => {});
  }
}

/** 草稿已有本地视频时，旧系统可读取尺寸和时长而无需访问远端地址。 */
export async function readLocalVideoMetadata(path: string | null): Promise<Map<string, number> | null> {
  if (typeof path !== 'string' || !path.startsWith('/')) return null;
  const metadata = await readLocalMetadata(path);
  return metadata === null ? null : toVideoMetadata(metadata);
}

/** 元数据提取器释放后才能关闭其数据源，文件消失时由上层保留原始信息。 */
async function readLocalMetadata(path: string): Promise<media.AVMetadata | null> {
  let file: fileIo.File | null = null;
  let extractor: media.AVMetadataExtractor | null = null;
  try {
    file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    extractor = await media.createAVMetadataExtractor();
    extractor.fdSrc = { fd: file.fd, offset: 0, length: (await fileIo.stat(file.fd)).size };
    return await extractor.fetchMetadata();
  } catch (_) {
    return null;
  } finally {
    await extractor?.release().catch(() => {});
    if (file !== null) await fileIo.close(file).catch(() => {});
  }
}

/** 限制最长边并保持视频比例，缺少有效尺寸时沿用页面占位。 */
function frameDimensions(width: number, height: number): media.PixelMapParams | null {
  if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) return null;
  const scale = Math.min(1, MAX_FRAME_SIDE / Math.max(width, height));
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

/** 单独返回能读取的时长或一对尺寸，缺失项由草稿沿用原值。 */
function toVideoMetadata(metadata: media.AVMetadata): Map<string, number> {
  const size = videoDisplaySize(metadata);
  const durationMs = Number(metadata.duration);
  const result = new Map<string, number>();
  if (Number.isInteger(size.width) && size.width > 0 && Number.isInteger(size.height) && size.height > 0) {
    result.set('width', size.width);
    result.set('height', size.height);
  }
  if (Number.isInteger(durationMs) && durationMs > 0) result.set('durationMs', durationMs);
  return result;
}

/** 系统按视频方向输出画面，取帧和预览布局共用旋转后的尺寸。 */
function videoDisplaySize(metadata: media.AVMetadata): image.Size {
  const rotation = Number(metadata.videoOrientation);
  const rotated = rotation === 90 || rotation === 270;
  return {
    width: Number(rotated ? metadata.videoHeight : metadata.videoWidth),
    height: Number(rotated ? metadata.videoWidth : metadata.videoHeight),
  };
}

/** 平台通道只读取不含用户信息的 HTTP(S) 地址，并保留完整签名参数。 */
function isRemoteVideoSource(source: string): boolean {
  const uri = url.URL.parseURL(source);
  return (uri.protocol === 'http:' || uri.protocol === 'https:') &&
    !!uri.hostname && !uri.username && !uri.password;
}
