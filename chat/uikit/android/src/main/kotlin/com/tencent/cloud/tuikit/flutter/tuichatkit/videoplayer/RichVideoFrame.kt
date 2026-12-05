package com.tencent.cloud.tuikit.flutter.tuichatkit.videoplayer

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import java.io.ByteArrayOutputStream
import java.net.URI
import kotlin.math.roundToInt

/** 封面最长边像素数，限制每个气泡的解码图片和通道传输体积。 */
private const val MAX_FRAME_SIDE = 512

/** 在后台从远端视频取起点关键帧并压成 JPEG，失败时让气泡继续显示占位。 */
internal fun readRemoteVideoFrame(source: String?): ByteArray? {
    // 平台通道接受外部消息间接提供的地址，只读取不含用户信息的 HTTP(S) 资源。
    val uri = source?.let { runCatching { URI(it) }.getOrNull() } ?: return null
    if (uri.scheme !in listOf("http", "https") || uri.host.isNullOrEmpty() || uri.userInfo != null) {
        return null
    }
    val retriever = MediaMetadataRetriever()
    return try {
        retriever.setDataSource(source, emptyMap())
        val mode = MediaMetadataRetriever.OPTION_NEXT_SYNC
        // 旧系统只支持取原尺寸，压缩前再等比缩小。
        val frame = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            retriever.getScaledFrameAtTime(0L, mode, MAX_FRAME_SIDE, MAX_FRAME_SIDE)
        } else {
            retriever.getFrameAtTime(0L, mode)
        } ?: return null
        try {
            encodeFrame(frame)
        } finally {
            frame.recycle()
        }
    } catch (_: Exception) {
        null
    } finally {
        // 解码成功或失败都要释放远端数据源，释放失败不改变封面结果。
        runCatching { retriever.release() }
    }
}

/** 保持画面比例，并在返回通道结果前回收可能生成的中间位图。 */
private fun encodeFrame(frame: Bitmap): ByteArray? {
    val scale = MAX_FRAME_SIDE.toDouble() / maxOf(frame.width, frame.height)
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
