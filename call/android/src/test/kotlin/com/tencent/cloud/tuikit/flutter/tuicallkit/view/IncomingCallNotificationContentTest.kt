package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.res.AssetManager
import android.content.res.Resources
import android.graphics.Bitmap
import android.util.DisplayMetrics
import android.view.View
import android.widget.RemoteViews
import androidx.core.app.NotificationCompat
import com.tencent.cloud.tuikit.flutter.tuicallkit.R
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import org.mockito.Mockito.anyString
import org.mockito.Mockito.mock
import org.mockito.Mockito.mockConstruction
import org.mockito.Mockito.never
import org.mockito.Mockito.verify
import org.mockito.Mockito.`when`

/** 核对来电类别的预建范围和三个自定义布局，避免头像回填到新荣耀或 OPPO 顶部横幅。 */
class IncomingCallNotificationContentTest {
    private val context = mock(Context::class.java)
    private val open = mock(PendingIntent::class.java)
    private val decline = mock(PendingIntent::class.java)
    private val accept = mock(PendingIntent::class.java)
    private val avatar = mock(Bitmap::class.java)
    private val content = IncomingCallNotificationContent(context)

    init {
        // 无需加载真实素材，让语音和视频按钮走已有的资源回退路径。
        val assets = mock(AssetManager::class.java)
        val resources = mock(Resources::class.java)
        `when`(context.assets).thenReturn(assets)
        `when`(assets.open(anyString())).thenThrow(IOException())
        `when`(context.resources).thenReturn(resources)
        `when`(resources.displayMetrics).thenReturn(mock(DisplayMetrics::class.java))
        `when`(context.getString(R.string.tuicallkit_invited_group_audio)).thenReturn("群语音")
        `when`(context.getString(R.string.tuicallkit_invited_group_video)).thenReturn("群视频")
    }

    @Test
    fun onlyOppoAndNewHonorPrepareMissingCallChannels() {
        val manager = mock(NotificationManager::class.java)
        `when`(context.getSystemService(NotificationManager::class.java)).thenReturn(manager)
        `when`(context.getString(R.string.tuicallkit_incoming_call_channel)).thenReturn("来电")
        mockConstruction(NotificationChannel::class.java) { _, creation ->
            assertEquals(listOf("CallChannelId", "来电", NotificationManager.IMPORTANCE_HIGH), creation.arguments())
        }.use { channels ->
            // 旧荣耀和同一制造商的其他品牌仍等首次来电才创建类别。
            NotificationView.prepareIncomingChannel(context, "HONOR", "HUAWEI")
            NotificationView.prepareIncomingChannel(context, "OnePlus", "OPPO")
            NotificationView.prepareIncomingChannel(context, "realme", "OPPO")
            verify(manager, never()).getNotificationChannel("CallChannelId")

            NotificationView.prepareIncomingChannel(context, "oppo", "OPPO")
            NotificationView.prepareIncomingChannel(context, "HONOR", "Honor")
            assertEquals(2, channels.constructed().size)
            for (channel in channels.constructed()) {
                verify(channel).setSound(null, null)
                verify(manager).createNotificationChannel(channel)
            }

            // 重新登录时不覆盖用户调整过的同名类别。
            `when`(manager.getNotificationChannel("CallChannelId")).thenReturn(channels.constructed().first())
            NotificationView.prepareIncomingChannel(context, "OPPO", "OPPO")
            assertEquals(2, channels.constructed().size)
        }
    }

    @Test
    fun oppoAndNewHonorKeepHeadsUpAvatarHiddenAfterCallerLoads() {
        for (kind in LockedCallKind.entries) {
            for (video in listOf(false, true)) {
                val display = IncomingCallDisplay(
                    "主叫", "", video, kind != LockedCallKind.SINGLE, "来电邀请", emptyList(), 0, kind,
                )
                for (brand in listOf("OPPO", "HONOR", "Honor")) {
                    checkViews(brand, display, null, separateBanner = false)
                    checkViews(brand, display, avatar, separateBanner = true)
                }
            }
        }
    }

    @Test
    fun otherBrandsKeepCallerAvatarInAllViews() {
        val display = IncomingCallDisplay("主叫", "", false, false, "来电邀请", emptyList(), 0)
        for (brand in listOf("vivo", "OnePlus", "realme", "Xiaomi", "Google")) {
            checkViews(brand, display, avatar, separateBanner = false)
        }
        checkViews("HONOR", display, avatar, separateBanner = false, manufacturer = "HUAWEI")
    }

    /** 在首发和头像回填时分别验证各位置的头像、邀请文案及同场点击目标。 */
    private fun checkViews(
        brand: String, display: IncomingCallDisplay, photo: Bitmap?, separateBanner: Boolean,
        manufacturer: String = brand,
    ) {
        val notification = mock(NotificationCompat.Builder::class.java)
        mockConstruction(RemoteViews::class.java).use { views ->
            content.bind(notification, brand, manufacturer, display, display.name, photo, open, decline, accept)

            // 通知栏始终保留收到的头像，横幅按品牌选择是否共用同一份布局。
            assertEquals(if (separateBanner) 2 else 1, views.constructed().size)
            val row = views.constructed().first()
            val banner = views.constructed().last()
            verify(notification).setCustomContentView(row)
            verify(notification).setCustomBigContentView(row)
            verify(notification).setCustomHeadsUpContentView(banner)
            if (photo != null) {
                verify(row).setImageViewBitmap(R.id.call_notification_avatar, photo)
                verify(row).setViewVisibility(R.id.call_notification_avatar, View.VISIBLE)
            }
            if (separateBanner || photo == null) {
                verify(banner).setViewVisibility(R.id.call_notification_avatar, View.GONE)
                verify(banner, never()).setImageViewBitmap(R.id.call_notification_avatar, avatar)
            }
            verify(banner).setTextViewText(R.id.call_notification_caller, display.name)
            verify(banner).setTextViewText(R.id.call_notification_subtitle, display.subtitle(context))
            verify(banner).setOnClickPendingIntent(R.id.call_notification_open, open)
            verify(banner).setOnClickPendingIntent(R.id.call_notification_decline, decline)
            verify(banner).setOnClickPendingIntent(R.id.call_notification_accept, accept)
        }
    }
}
