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
    // 平台通道只允许读取不含用户信息的 HTTP(S) 资源。
    const uri = url.URL.parseURL(source);
    if ((uri.protocol !== 'http:' && uri.protocol !== 'https:') || !uri.hostname || uri.username || uri.password) {
      return null;
    }
    extractor = await media.createAVMetadataExtractor();
    // API 20 起支持远端取帧，应用最低版本为 API 24。
    extractor.setUrlSource(source);
    const metadata = await extractor.fetchMetadata();
    const rotation = Number(metadata.videoOrientation);
    const rotated = rotation === 90 || rotation === 270;
    const width = Number(rotated ? metadata.videoHeight : metadata.videoWidth);
    const height = Number(rotated ? metadata.videoWidth : metadata.videoHeight);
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
