package com.tencent.cloud.tuikit.flutter.tuichatkit.videoplayer

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URI
import kotlin.math.roundToInt

/** 封面最长边像素数，限制每个气泡的解码图片和通道传输体积。 */
private const val MAX_FRAME_SIDE = 512

/** 全屏预览保留更大的首帧，同时限制位图和通道传输大小。 */
private const val MAX_PREVIEW_FRAME_SIDE = 1280

/** 在后台从远端视频取起点关键帧并压成 JPEG，失败时让气泡继续显示占位。 */
internal fun readRemoteVideoFrame(source: String?): ByteArray? {
    val videoUrl = remoteVideoUrl(source) ?: return null
    return readVideoFrame(MAX_FRAME_SIDE) { it.setDataSource(videoUrl, emptyMap()) }
}

/** 读取播放器已打开的本机文件，补足 Android 暂停后不重绘的首帧。 */
internal fun readLocalVideoFrame(path: String?): ByteArray? {
    if (path.isNullOrEmpty() || !File(path).isAbsolute) return null
    return readVideoFrame(MAX_PREVIEW_FRAME_SIDE) { it.setDataSource(path) }
}

/** 取帧和压缩都在平台通道的后台队列执行，解码失败时由调用方保留原画面。 */
private fun readVideoFrame(maxSide: Int, setDataSource: (MediaMetadataRetriever) -> Unit): ByteArray? {
    val retriever = MediaMetadataRetriever()
    return try {
        setDataSource(retriever)
        val mode = MediaMetadataRetriever.OPTION_NEXT_SYNC
        // 旧系统只支持取原尺寸，压缩前再等比缩小。
        val frame = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            retriever.getScaledFrameAtTime(0L, mode, maxSide, maxSide)
        } else {
            retriever.getFrameAtTime(0L, mode)
        } ?: return null
        try {
            encodeFrame(frame, maxSide)
        } finally {
            frame.recycle()
        }
    } catch (_: Exception) {
        null
    } finally {
        // 解码成功或失败都要释放数据源，释放失败不改变封面结果。
        runCatching { retriever.release() }
    }
}

/** 在后台读取粘贴视频的实际显示尺寸与毫秒时长，不解码画面。 */
internal fun readRemoteVideoMetadata(source: String?): Map<String, Number>? {
    val videoUrl = remoteVideoUrl(source) ?: return null
    val retriever = MediaMetadataRetriever()
    return try {
        retriever.setDataSource(videoUrl, emptyMap())
        val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull()
        val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull()
        val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull()
        val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
        val metadata = mutableMapOf<String, Number>()
        // 元数据宽高是编码尺寸，旋转 90 或 270 度时按实际显示方向交换。
        if (width != null && width > 0 && height != null && height > 0) {
            val rotated = rotation == 90 || rotation == 270
            metadata["width"] = if (rotated) height else width
            metadata["height"] = if (rotated) width else height
        }
        if (durationMs != null && durationMs > 0) metadata["durationMs"] = durationMs
        metadata
    } catch (_: Exception) {
        null
    } finally {
        runCatching { retriever.release() }
    }
}

/** 取帧和读取视频信息都只接受不含用户信息的 HTTP(S) 地址，并保留签名参数。 */
private fun remoteVideoUrl(source: String?): String? {
    val uri = source?.let { runCatching { URI(it) }.getOrNull() } ?: return null
    return source.takeIf {
        uri.scheme in listOf("http", "https") && !uri.host.isNullOrEmpty() && uri.userInfo == null
    }
}

/** 保持画面比例，并在返回通道结果前回收可能生成的中间位图。 */
private fun encodeFrame(frame: Bitmap, maxSide: Int): ByteArray? {
    val scale = maxSide.toDouble() / maxOf(frame.width, frame.height)
    val thumbnail = if (scale < 1) {
        Bitmap.createScaledBitmap(
            frame, (frame.width * scale).roundToInt().coerceAtLeast(1),
            (frame.height * scale).roundToInt().coerceAtLeast(1), true
        )
    } else frame
    return try {
        val output = ByteArrayOutputStream()
        if (thumbnail.compress(Bitmap.CompressFormat.JPEG, 85, output)) output.toByteArray() else null
    } finally {
        if (thumbnail !== frame) thumbnail.recycle()
    }
}
