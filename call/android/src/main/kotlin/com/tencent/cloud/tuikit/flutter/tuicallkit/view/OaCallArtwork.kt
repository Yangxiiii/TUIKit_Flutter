package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.IOException

/** 从 Flutter 已打包的 OA 通话素材读取原生窗口共用的图像。 */
internal object OaCallArtwork {
    /** 全屏与横幅语音接听均使用自带绿底的素材。 */
    const val ACCEPT = "dialing.png"

    /** 拒接和已接通后的挂断共用 OA 的实心红色素材。 */
    const val END = "hangup.png"

    /** 小图以原始像素解码，缺少资源时由原生页面保留可辨识的操作。 */
    fun load(context: Context, asset: String): Bitmap? = try {
        context.assets.open("flutter_assets/packages/tuikit_atomic_x/call_assets/$asset").use {
            BitmapFactory.decodeStream(it)
        }
    } catch (_: IOException) {
        null
    }
}
