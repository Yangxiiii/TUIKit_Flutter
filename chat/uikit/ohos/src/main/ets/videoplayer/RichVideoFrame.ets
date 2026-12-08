import { url } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';

/** 封面最长边像素数，与其他平台一致，限制解码图片和通道传输体积。 */
const MAX_FRAME_SIDE: number = 512;

/** 通过原生网络媒体源提取起点关键帧，无需先把视频保存到本地文件。 */
export async function readRemoteVideoFrame(source: string | null): Promise<Uint8Array | null> {
  if (typeof source !== 'string') return null;
  let extractor: media.AVMetadataExtractor | null = null;
  let frame: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    if (!isRemoteVideoSource(source)) return null;
    extractor = await media.createAVMetadataExtractor();
    // API 20 起支持远端取帧，应用最低版本为 API 24。
    extractor.setUrlSource(source);
    const size = videoDisplaySize(await extractor.fetchMetadata());
    const width = size.width;
    const height = size.height;
    if (!(width > 0 && height > 0)) return null;

    // 系统按视频方向输出画面，缩略尺寸也以旋转后的宽高计算以免竖屏画面变形。
    const scale = Math.min(1, MAX_FRAME_SIDE / Math.max(width, height));
    const dimensions: media.PixelMapParams = {
      width: Math.max(1, Math.round(width * scale)),
      height: Math.max(1, Math.round(height * scale)),
    };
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
    const metadata = await extractor.fetchMetadata();
    const size = videoDisplaySize(metadata);
    const width = size.width;
    const height = size.height;
    const durationMs = Number(metadata.duration);
    const result = new Map<string, number>();
    // 单独返回能读到的字段，缺少一项尺寸时保留草稿原有尺寸。
    if (Number.isInteger(width) && width > 0 && Number.isInteger(height) && height > 0) {
      result.set('width', width);
      result.set('height', height);
    }
    if (Number.isInteger(durationMs) && durationMs > 0) result.set('durationMs', durationMs);
    return result;
  } catch (_) {
    return null;
  } finally {
    await extractor?.release().catch(() => {});
  }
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
