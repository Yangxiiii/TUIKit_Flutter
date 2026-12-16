package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.Manifest
import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.graphics.drawable.IconCompat
import com.bumptech.glide.Glide
import com.bumptech.glide.request.target.CustomTarget
import com.bumptech.glide.request.transition.Transition
import com.tencent.cloud.tuikit.flutter.tuicallkit.R
import java.lang.ref.WeakReference
import java.util.UUID

/** 在 Android 通知中展示待接听邀请，绑定同一场次的按钮、锁屏窗口及撤销。 */
internal class NotificationView private constructor(private val context: Context) {
    /** 通知动作仅在当前进程中有效，超时前的系统按钮也必须匹配本场随机凭据。 */
    private class IncomingCall(
        val owner: Any,
        val callId: String,
        val userId: String,
        val requestCode: Int,
        val onAction: (String, String, String) -> Unit,
    ) {
        /** 只接受这个进程为本场通知生成的操作凭据。 */
        val token: String = UUID.randomUUID().toString()
        /** 使用单调时钟，系统时间变更不延长来电按钮的有效期。 */
        val expiresAt: Long = SystemClock.elapsedRealtime() + TIMEOUT_MILLIS
        /** 通知撤下后，异步头像回调不得将其再次发布。 */
        var visible: Boolean = false
        /** 接听和拒接共用一次机会，以先到的终止操作为准。 */
        var actionConsumed: Boolean = false
        var name: String = ""
        var isVideo: Boolean = false
    }

    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager

    /** PendingIntent 的标识包含递增请求码和动作，旧通知不会拿到新场次的凭据。 */
    private var nextRequestCode = 0

    /** 只保留当前邀请，供异步头像和通知按钮校验；换场立即使旧凭据失效。 */
    private var current: IncomingCall? = null

    /** 只跟踪当前邀请的专用锁屏页，撤销或换场时直接关闭旧页。 */
    private var lockScreenActivity: WeakReference<IncomingCallActivity>? = null

    /** 新的头像请求或通话结束会取消旧回调，避免迟到结果重发已撤下的通知。 */
    private var avatarTarget: CustomTarget<Bitmap>? = null

    /** 先发布有操作按钮的通知，再按需更新头像，联系人图像加载不会阻塞来电提示。 */
    fun show(
        owner: Any,
        callId: String,
        userId: String,
        name: String,
        avatar: String,
        isVideo: Boolean,
        onAction: (String, String, String) -> Unit,
    ) {
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) return
        val call = current?.takeIf { it.owner === owner && it.callId == callId && it.userId == userId } ?: run {
            close()
            IncomingCall(owner, callId, userId, ++nextRequestCode, onAction).also { current = it }
        }
        if (call.actionConsumed || remainingTime(call) <= 0) return
        createChannel()
        call.name = name
        call.isVideo = isVideo
        lockScreenActivity?.get()?.render(name, isVideo, remainingTime(call))
        call.visible = true
        clearAvatar()
        post(call, name, isVideo, null)
        if (avatar.isBlank() || !call.visible) return

        val target = object : CustomTarget<Bitmap>(96, 96) {
            override fun onResourceReady(resource: Bitmap, transition: Transition<in Bitmap>?) {
                if (avatarTarget === this && current === call && call.visible) {
                    post(call, name, isVideo, resource)
                }
            }

            override fun onLoadCleared(placeholder: Drawable?) = Unit
        }
        avatarTarget = target
        Glide.with(context).asBitmap().load(avatar).into(target)
    }

    /** 引擎只能清理自己发布的通知；回到前台时保留场次用于校验已交付的按钮。 */
    fun dismiss(owner: Any, callId: String?, hideOnly: Boolean) {
        val call = current ?: return
        if (call.owner !== owner || (callId != null && call.callId != callId)) return
        if (hideOnly) {
            hide(call.callId)
            closeLockScreen()
        } else {
            close()
        }
    }

    private fun hide(callId: String) {
        if (current?.callId != callId) return
        current?.visible = false
        clearAvatar()
        manager?.cancel(NOTIFICATION_ID)
    }

    /** 取消、超时或登出时一并释放通知、头像任务和原场次的锁屏权限。 */
    private fun close() {
        val call = current ?: return
        hide(call.callId)
        current = null
        closeLockScreen()
    }

    /** MainActivity 可被外部启动，只有系统 PendingIntent 携带的当前凭据才允许来电动作。 */
    fun handleActivityIntent(intent: Intent?): Boolean {
        intent ?: return false
        val action = intent.action
        if (action != ACTION_SHOW && action != ACTION_ACCEPT) return false
        val call = matchingCall(intent) ?: return false
        if (call.actionConsumed) return true
        if (action == ACTION_ACCEPT) call.actionConsumed = true
        closeLockScreen()
        hide(call.callId)
        call.onAction(if (action == ACTION_ACCEPT) "accept" else "show", call.callId, call.userId)
        return true
    }

    /** 拒接走受限广播，在现有 Flutter 引擎内处理，重复点击只交付一次。 */
    fun handleDecline(intent: Intent) {
        if (intent.action != ACTION_DECLINE) return
        val call = matchingCall(intent) ?: return
        decline(call)
    }

    private fun decline(call: IncomingCall) {
        if (call.actionConsumed) return
        call.actionConsumed = true
        closeLockScreen()
        hide(call.callId)
        call.onAction("reject", call.callId, call.userId)
    }

    /** 只允许当前通知的全屏 Intent 在锁屏显示来电内容。 */
    fun attachLockScreen(activity: IncomingCallActivity, intent: Intent): Boolean {
        val call = matchingCall(intent)?.takeIf { intent.action == ACTION_LOCK_SCREEN && !it.actionConsumed }
            ?: return false
        lockScreenActivity?.get()?.takeIf { it !== activity }?.finish()
        lockScreenActivity = WeakReference(activity)
        activity.render(call.name, call.isVideo, remainingTime(call))
        return true
    }

    /** 拒接留在锁屏页处理；接听先交给系统解锁，再将同场邀请带入 App。 */
    fun lockScreenAction(activity: IncomingCallActivity, intent: Intent, accept: Boolean) {
        if (lockScreenActivity?.get() !== activity) return
        val call = matchingCall(intent) ?: return closeLockScreen()
        if (!accept) return decline(call)
        val keyguard = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && keyguard?.isKeyguardLocked == true) {
            keyguard.requestDismissKeyguard(activity, object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() = openAcceptedCall(activity, call)
            })
        } else {
            openAcceptedCall(activity, call)
        }
    }

    private fun openAcceptedCall(activity: IncomingCallActivity, call: IncomingCall) {
        if (lockScreenActivity?.get() !== activity || current !== call || call.actionConsumed || remainingTime(call) <= 0) return
        val launch = actionIntent(call, ACTION_ACCEPT) ?: return
        activity.startActivity(launch)
        closeLockScreen()
    }

    private fun closeLockScreen() {
        val activity = lockScreenActivity?.get()
        lockScreenActivity = null
        activity?.finish()
    }

    /** 退回锁屏时仅解绑当前窗口，来电通知仍等待本次邀请的后续操作。 */
    fun detachLockScreen(activity: IncomingCallActivity) {
        if (lockScreenActivity?.get() === activity) lockScreenActivity = null
    }

    private fun matchingCall(intent: Intent): IncomingCall? = current?.takeIf {
        remainingTime(it) > 0 && runCatching { intent.getStringExtra(ACTION_TOKEN_EXTRA) }.getOrNull() == it.token
    }

    private fun remainingTime(call: IncomingCall): Long = call.expiresAt - SystemClock.elapsedRealtime()

    private fun actionIntent(call: IncomingCall, action: String): Intent? {
        val intent = when (action) {
            ACTION_DECLINE -> Intent(context, IncomingCallDeclineReceiver::class.java)
            ACTION_LOCK_SCREEN -> Intent(context, IncomingCallActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            else -> context.packageManager.getLaunchIntentForPackage(context.packageName)?.apply {
                addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
        }
        return intent?.setAction(action)?.putExtra(ACTION_TOKEN_EXTRA, call.token)
    }

    private fun activityIntent(call: IncomingCall, action: String): PendingIntent? =
        actionIntent(call, action)?.let {
            PendingIntent.getActivity(context, call.requestCode, it, PendingIntent.FLAG_IMMUTABLE)
        }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.tuicallkit_incoming_call_channel),
            NotificationManager.IMPORTANCE_HIGH,
        )
        // 铃声和振动沿用 Flutter 通话引擎，通知通道不再播放一遍。
        channel.setSound(null, null)
        channel.setShowBadge(true)
        manager?.createNotificationChannel(channel)
    }

    /** 未获全屏权限时仍发布可操作的高优先级通知，不通过后台直接拉起 Activity。 */
    private fun post(call: IncomingCall, name: String, isVideo: Boolean, avatar: Bitmap?) {
        val timeout = remainingTime(call)
        if (timeout <= 0) return
        val accept = activityIntent(call, ACTION_ACCEPT) ?: return
        val decline = actionIntent(call, ACTION_DECLINE)?.let {
            PendingIntent.getBroadcast(context, call.requestCode, it, PendingIntent.FLAG_IMMUTABLE)
        } ?: return
        val open = activityIntent(call, ACTION_SHOW) ?: return
        val caller = Person.Builder()
            .setName(name.ifBlank { context.getString(R.string.tuicallkit_incoming_call_channel) })
            .setImportant(true)
            .apply { if (avatar != null) setIcon(IconCompat.createWithBitmap(avatar)) }
            .build()
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.tuicallkit_ic_avatar)
            .setStyle(NotificationCompat.CallStyle.forIncomingCall(caller, decline, accept).setIsVideo(isVideo))
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentText(context.getString(if (isVideo) R.string.tuicallkit_incoming_video else R.string.tuicallkit_incoming_audio))
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setTimeoutAfter(timeout)
        val canUseFullScreen = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE -> manager?.canUseFullScreenIntent() == true
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ->
                context.checkSelfPermission(Manifest.permission.USE_FULL_SCREEN_INTENT) == PackageManager.PERMISSION_GRANTED
            else -> true
        }
        if (canUseFullScreen) {
            activityIntent(call, ACTION_LOCK_SCREEN)?.let { notification.setFullScreenIntent(it, true) }
        }
        try {
            manager?.notify(NOTIFICATION_ID, notification.build())
        } catch (_: SecurityException) {
            // 系统权限可能在检查后被撤销，等待中的邀请仍交给应用内通话界面。
            call.visible = false
        }
    }

    private fun clearAvatar() {
        val old = avatarTarget ?: return
        avatarTarget = null
        Glide.with(context).clear(old)
    }

    companion object {
        private const val CHANNEL_ID = "CallChannelId"
        private const val NOTIFICATION_ID = 9909
        private const val TIMEOUT_MILLIS = 45_000L
        private const val ACTION_SHOW = "com.tencent.tuicallkit.SHOW_INCOMING_CALL"
        private const val ACTION_LOCK_SCREEN = "com.tencent.tuicallkit.SHOW_LOCKED_INCOMING_CALL"
        private const val ACTION_ACCEPT = "com.tencent.tuicallkit.ACCEPT_INCOMING_CALL"
        private const val ACTION_DECLINE = "com.tencent.tuicallkit.DECLINE_INCOMING_CALL"
        private const val ACTION_TOKEN_EXTRA = "com.tencent.tuicallkit.INCOMING_CALL_TOKEN"

        /** 同一进程内共用展示状态，供系统广播和 Flutter 插件在主线程验证原通知。 */
        private var instance: NotificationView? = null

        fun getInstance(context: Context): NotificationView = instance
            ?: NotificationView(context.applicationContext).also { instance = it }
    }
}

/** 接收由系统通知持有的拒接操作，拒绝失效或重复的凭据。 */
class IncomingCallDeclineReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        NotificationView.getInstance(context).handleDecline(intent)
    }
}
