package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.app.PendingIntent
import android.content.Context
import android.graphics.Bitmap
import android.view.View
import android.widget.RemoteViews
import androidx.core.app.NotificationCompat
import com.tencent.cloud.tuikit.flutter.tuicallkit.R
import kotlin.math.roundToInt

/** 为 Android 自定义通知布局绑定 OA 来电资料与同场的系统操作。 */
internal class IncomingCallNotificationContent(private val context: Context) {
    /** 素材按通知显示尺寸缓存，避免头像刷新反复解码或向系统传输原尺寸图片。 */
    private val acceptArtwork by lazy { loadButton(OaCallArtwork.ACCEPT) }
    private val endArtwork by lazy { loadButton(OaCallArtwork.END) }

    /** 为同一场来电绑定通知栏和顶部横幅，头像回填时沿用原来的打开、拒接和接听操作。 */
    fun bind(
        notification: NotificationCompat.Builder,
        brand: String,
        manufacturer: String?,
        display: IncomingCallDisplay,
        callerName: CharSequence,
        avatar: Bitmap?,
        open: PendingIntent,
        decline: PendingIntent,
        accept: PendingIntent,
    ) {
        val content = render(display, callerName, avatar, open, decline, accept)
        // 老荣耀可能沿用华为系统。仅新荣耀和 OPPO 单独绘制无头像的顶部横幅，通知栏仍保留头像。
        val hideAvatar = brand.equals("OPPO", ignoreCase = true) ||
            manufacturer.equals("HONOR", ignoreCase = true)
        val headsUp = if (avatar != null && hideAvatar) {
            render(display, callerName, null, open, decline, accept)
        } else {
            content
        }
        notification.setCustomContentView(content)
        notification.setCustomBigContentView(content)
        notification.setCustomHeadsUpContentView(headsUp)
    }

    /** 按当前展示位置绑定来电资料，无头像时释放姓名左侧的空间。 */
    private fun render(
        display: IncomingCallDisplay,
        callerName: CharSequence,
        avatar: Bitmap?,
        open: PendingIntent,
        decline: PendingIntent,
        accept: PendingIntent,
    ): RemoteViews = RemoteViews(context.packageName, R.layout.tuicallkit_incoming_call_notification).apply {
        setTextViewText(R.id.call_notification_caller, callerName)
        setTextViewText(R.id.call_notification_subtitle, display.subtitle(context))
        setOnClickPendingIntent(R.id.call_notification_open, open)
        if (avatar != null) {
            setImageViewBitmap(R.id.call_notification_avatar, avatar)
            setViewVisibility(R.id.call_notification_avatar, View.VISIBLE)
            setOnClickPendingIntent(R.id.call_notification_avatar, open)
        } else {
            // 系统可能复用已展示的布局，刷新时显式清除上次的可见状态。
            setViewVisibility(R.id.call_notification_avatar, View.GONE)
        }

        // 视频用 OA 横幅的实心摄像头字形，电话接听和拒接保留各自的完整圆钮图片。
        setButton(
            R.id.call_notification_decline,
            endArtwork,
            R.drawable.tuicallkit_oa_call_decline,
            R.drawable.tuicallkit_locked_call_decline_circle,
        )
        setButton(
            R.id.call_notification_accept,
            if (display.isVideo) null else acceptArtwork,
            display.mediaIcon,
            R.drawable.tuicallkit_locked_call_accept_circle,
        )
        setOnClickPendingIntent(R.id.call_notification_decline, decline)
        setOnClickPendingIntent(R.id.call_notification_accept, accept)
    }

    /** 只有独立字形需要另加圆底，完整圆钮图片直接填充按钮。 */
    private fun RemoteViews.setButton(id: Int, artwork: Bitmap?, glyph: Int, circle: Int) {
        if (artwork != null) {
            setImageViewBitmap(id, artwork)
        } else {
            val padding = dp(8)
            setInt(id, "setBackgroundResource", circle)
            setViewPadding(id, padding, padding, padding, padding)
            setImageViewResource(id, glyph)
        }
    }

    /** 限制系统通知传输的位图尺寸，大部分设备仍可按按钮实际像素清晰显示。 */
    private fun loadButton(asset: String): Bitmap? {
        val original = OaCallArtwork.load(context, asset) ?: return null
        val size = dp(40).coerceAtMost(128)
        if (original.width <= size && original.height <= size) return original
        return Bitmap.createScaledBitmap(original, size, size, true)
    }

    private fun dp(value: Int) = (context.resources.displayMetrics.density * value).roundToInt()
}
