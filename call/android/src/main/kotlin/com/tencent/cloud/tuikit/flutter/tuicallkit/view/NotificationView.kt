package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.Manifest
import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.IconCompat
import com.bumptech.glide.Glide
import com.bumptech.glide.request.target.CustomTarget
import com.bumptech.glide.request.transition.Transition
import com.tencent.cloud.tuikit.flutter.tuicallkit.R
import java.lang.ref.WeakReference
import java.util.UUID

/** 向拥有同一场次的 Flutter 引擎交付锁屏操作，并回传 SDK 的执行结果。 */
internal fun interface LockedCallActions {
    fun submit(
        action: String,
        callId: String,
        userId: String,
        video: LockedCallVideo.Addresses?,
        complete: (Boolean) -> Unit,
    )
}

/** 只携带当前来电的界面资料，接听权限和场次归系统通知单独校验。 */
internal data class IncomingCallDisplay(
    val name: String,
    val avatarUrl: String,
    val isVideo: Boolean,
    val isMulti: Boolean,
    val subtitle: String?,
    val memberAvatars: List<String>,
    val memberCount: Int,
    val kind: LockedCallKind = LockedCallKind.fromWire(null, isMulti),
) {
    /** Flutter 尚未初始化应用语言时，使用 Android 当前语言的同款来电文案。 */
    fun subtitle(context: Context): String = if (kind == LockedCallKind.GROUP) {
        context.getString(if (isVideo) R.string.tuicallkit_invited_group_video else R.string.tuicallkit_invited_group_audio)
    } else subtitle?.takeIf { it.isNotBlank() }
        ?: context.getString(when {
            isMulti && isVideo -> R.string.tuicallkit_invited_multi_video
            isMulti -> R.string.tuicallkit_invited_multi_audio
            isVideo -> R.string.tuicallkit_incoming_video
            else -> R.string.tuicallkit_incoming_audio
        })

    /** 接通后保留单聊、群聊和临时多人各自的标题。 */
    fun connectedLabel(context: Context): String = context.getString(when (kind) {
        LockedCallKind.SINGLE -> if (isVideo) R.string.tuicallkit_locked_video else R.string.tuicallkit_locked_voice
        LockedCallKind.GROUP -> if (isVideo) R.string.tuicallkit_locked_group_video else R.string.tuicallkit_locked_group_voice
        LockedCallKind.TEMPORARY_MULTI -> if (isVideo) R.string.tuicallkit_locked_multi_video else R.string.tuicallkit_locked_multi_voice
    })

    /** 通知小图标与锁屏操作共用 OA 的语音、视频字形，由 Android 按通知规则着色。 */
    val mediaIcon: Int
        get() = if (isVideo) R.drawable.tuicallkit_oa_call_video else R.drawable.tuicallkit_oa_call_voice
}

/** 在 Android 通知中展示待接听邀请，绑定同一场次的按钮、锁屏窗口及撤销。 */
internal class NotificationView private constructor(private val context: Context) {
    /** 通知动作仅在当前进程中有效，超时前的系统按钮也必须匹配本场随机凭据。 */
    private class IncomingCall(
        val owner: Any,
        val callId: String,
        val userId: String,
        var display: IncomingCallDisplay,
        val lockedActions: LockedCallActions?,
        val onAction: (String, String, String) -> Unit,
    ) {
        /** 系统可跨进程保留旧操作。每场使用独立类别，同场刷新仍复用原操作。 */
        val pendingIntentCategory: String = "$ACTION_CATEGORY_PREFIX.${UUID.randomUUID()}"
        /** 只接受这个进程为本场通知生成的操作凭据。 */
        val token: String = UUID.randomUUID().toString()
        /** 使用单调时钟，系统时间变更不延长来电按钮的有效期。 */
        val expiresAt: Long = SystemClock.elapsedRealtime() + TIMEOUT_MILLIS
        /** 通知撤下后，异步头像回调不得将其再次发布。 */
        var visible: Boolean = false
        /** 同一次展示只启动一次小米通知核对，头像或资料刷新不重复排队。 */
        var pushCheck: Runnable? = null
        /** 接听和拒接共用一次机会，以先到的终止操作为准。 */
        var actionConsumed: Boolean = false
        /** 等待锁屏接听回执时只受理结束操作。 */
        var lockedAccepting: Boolean = false
        /** 同一窗口失败重试后，旧接听回执不能覆盖新一次按钮操作。 */
        var answerRevision: Int = 0
        /** 只有 Flutter 确认接听成功才进入通话，响铃到期后仍可挂断该场。 */
        var lockedConnectedAt: Long? = null
        /** Flutter 接听回执和设备快照可能先后到达，接通时恢复本场最后一个快照。 */
        var lockedControls: LockedCallControlState? = null
        /** Glide 结果只属于当前头像地址，更换资料或关闭通知时一并清理。 */
        var avatar: Bitmap? = null
    }

    private val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
    private val notificationContent by lazy { IncomingCallNotificationContent(context) }
    /** 通知的发布、撤下和同场校验统一在主线程串行处理。 */
    private val notificationHandler = Handler(Looper.getMainLooper())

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
        display: IncomingCallDisplay,
        lockedActions: LockedCallActions? = null,
        onAction: (String, String, String) -> Unit,
    ) {
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            traceIncoming("原生通知权限关闭")
            return
        }
        traceIncoming("原生收到来电展示请求")
        val call = current?.takeIf { it.owner === owner && it.callId == callId && it.userId == userId } ?: run {
            close()
            IncomingCall(owner, callId, userId, display, lockedActions, onAction)
                .also { current = it }
        }
        if (call.actionConsumed || call.lockedAccepting || remainingTime(call) <= 0) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) createChannel(context, manager)
        // 成员或文案变化时沿用同一个头像请求，避免刷新通知时头像闪回占位。
        if (call.display.avatarUrl != display.avatarUrl) clearAvatar(call)
        call.display = display
        lockScreenActivity?.get()?.render(call.token, display, remainingTime(call))
        call.visible = true
        post(call)
        if (display.avatarUrl.isBlank() || !call.visible || avatarTarget != null) return

        val target = object : CustomTarget<Bitmap>(96, 96) {
            override fun onResourceReady(resource: Bitmap, transition: Transition<in Bitmap>?) {
                if (avatarTarget === this && current === call && call.visible) {
                    call.avatar = resource
                    post(call)
                }
            }

            override fun onLoadCleared(placeholder: Drawable?) = Unit
        }
        avatarTarget = target
        Glide.with(context).asBitmap().load(display.avatarUrl).circleCrop().into(target)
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
        val call = current?.takeIf { it.callId == callId } ?: return
        call.visible = false
        stopPushCheck(call)
        clearAvatar(call)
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
        if (call.actionConsumed || call.lockedAccepting) return true
        if (action == ACTION_ACCEPT) call.actionConsumed = true
        hide(call.callId)
        // 若锁屏预览尚在释放，先等镜头交还，再让 Flutter 处理同一场通知操作。
        closeLockScreen {
            if (current === call && remainingTime(call) > 0) {
                call.onAction(if (action == ACTION_ACCEPT) "accept" else "show", call.callId, call.userId)
            }
        }
        return true
    }

    /** 拒接走受限广播，在现有 Flutter 引擎内处理，重复点击只交付一次。 */
    fun handleDecline(intent: Intent) {
        if (intent.action != ACTION_DECLINE) return
        val call = matchingCall(intent) ?: return
        decline(call)
    }

    private fun decline(call: IncomingCall) {
        if (call.lockedAccepting) return cancelAnswer(call)
        if (call.actionConsumed) return
        call.actionConsumed = true
        closeLockScreen()
        hide(call.callId)
        call.onAction("reject", call.callId, call.userId)
    }

    /** 只允许当前通知的全屏 Intent 在锁屏显示来电内容。 */
    fun attachLockScreen(activity: IncomingCallActivity, intent: Intent): Boolean {
        val call = matchingCall(intent)?.takeIf {
            intent.action == ACTION_LOCK_SCREEN && (!it.actionConsumed || it.lockedConnectedAt != null)
        }
            ?: return false
        val previous = lockScreenActivity?.get()
        previous?.takeIf { it !== activity }?.let { old ->
            old.stopPreview()
            old.finish()
        }
        lockScreenActivity = WeakReference(activity)
        activity.render(call.token, call.display, remainingTime(call))
        if (call.lockedAccepting) activity.waitForLockedAnswer()
        if (previous !== activity) {
            showLockedConnected(activity, call)
        }
        return true
    }

    /** 接听尚未返回时也受理红色按钮，交给原引擎按实时状态拒接或挂断。 */
    private fun cancelAnswer(call: IncomingCall) {
        val actions = call.lockedActions ?: return
        if (call.actionConsumed) return
        call.actionConsumed = true
        call.answerRevision++
        lockScreenActivity?.get()?.setHangupEnabled(false)
        actions.submit("cancelAnswer", call.callId, call.userId, null) { success ->
            if (current !== call) return@submit
            call.lockedAccepting = false
            if (success || remainingTime(call) <= 0) {
                close()
            } else {
                // 仅恢复当前邀请，旧接听回执不能覆盖用户的结束操作。
                call.actionConsumed = false
                lockScreenActivity?.get()?.let {
                    it.setHangupEnabled(true)
                    it.cancelAccept(showError = true)
                }
                call.visible = true
                post(call)
            }
        }
    }

    /** 锁屏页只操作自己持有的场次，缺少授权时才使用系统解锁和宿主授权流程。 */
    fun lockScreenAction(activity: IncomingCallActivity, intent: Intent, accept: Boolean) {
        if (lockScreenActivity?.get() !== activity) return
        val call = matchingCall(intent) ?: return closeLockScreen()
        if (call.lockedConnectedAt != null) {
            if (!accept) {
                val actions = call.lockedActions ?: return
                activity.setHangupEnabled(false)
                actions.submit("hangup", call.callId, call.userId, null) { success ->
                    if (!success && current === call && lockScreenActivity?.get() === activity) {
                        activity.setHangupEnabled(true)
                        activity.showActionError()
                    }
                }
            }
            return
        }
        if (!accept) return decline(call)
        if (!activity.beginAccept()) return
        val keyguard = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        val locked = keyguard?.isKeyguardLocked == true
        val actions = call.lockedActions
        if (locked && actions != null && hasCallPermissions(call)) {
            acceptWhileLocked(activity, call, actions)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && locked && keyguard != null) {
            keyguard.requestDismissKeyguard(activity, object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() = openAcceptedCall(activity, call)
                override fun onDismissCancelled() = activity.cancelAccept()
                override fun onDismissError() = activity.cancelAccept()
            })
        } else {
            openAcceptedCall(activity, call)
        }
    }

    /** 锁屏接听只使用已授权的媒体能力，权限请求仍由解锁后的宿主页处理。 */
    private fun hasCallPermissions(call: IncomingCall): Boolean {
        fun granted(permission: String) = ContextCompat.checkSelfPermission(context, permission) ==
            PackageManager.PERMISSION_GRANTED
        return granted(Manifest.permission.RECORD_AUDIO) &&
            (!call.display.isVideo || granted(Manifest.permission.CAMERA))
    }

    /** 先归还预览相机，再由可见的锁屏窗口把同场接听交给 CallKit。 */
    private fun acceptWhileLocked(activity: IncomingCallActivity, call: IncomingCall, actions: LockedCallActions) {
        activity.stopPreview {
            if (lockScreenActivity?.get() !== activity || current !== call ||
                call.actionConsumed || remainingTime(call) <= 0
            ) return@stopPreview
            // 等镜头释放期间用户可能熄屏或离开此页，此时还没有提交接听。
            if (!activity.canStartLockedMedia() || !hasCallPermissions(call)) {
                Log.w(TAG, "锁屏页失去焦点或媒体授权，接听未提交")
                activity.cancelAccept(showError = true)
                return@stopPreview
            }
            call.lockedAccepting = true
            val revision = ++call.answerRevision
            activity.waitForLockedAnswer()
            hide(call.callId)
            Log.i(TAG, "提交锁屏接听，视频=${call.display.isVideo}")
            actions.submit("accept", call.callId, call.userId, null) { success ->
                if (current !== call || revision != call.answerRevision) return@submit
                call.lockedAccepting = false
                // 接通后保留锁屏窗口；失败且场次仍在时恢复原按钮供重试。
                if (success) {
                    Log.i(TAG, "锁屏接听已成功，系统仍锁定=${isScreenLocked()}")
                    call.actionConsumed = true
                    call.lockedConnectedAt = SystemClock.elapsedRealtime()
                    lockScreenActivity?.get()?.let { showLockedConnected(it, call) }
                } else if (remainingTime(call) > 0) {
                    Log.w(TAG, "锁屏接听失败，恢复当前来电")
                    lockScreenActivity?.get()?.cancelAccept(showError = true)
                    call.visible = true
                    post(call)
                } else {
                    close()
                }
            }
        }
    }

    /** 记录接听回执时的实际锁屏状态，日志无需包含通话或账号标识。 */
    private fun isScreenLocked(): Boolean =
        (context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager)?.isKeyguardLocked == true

    /** 原生窗口只显示所属引擎、账号和邀请的设备快照。 */
    fun updateLockedControls(
        owner: Any,
        callId: String,
        userId: String,
        kind: LockedCallKind,
        avatars: List<String>,
        memberCount: Int,
        controls: LockedCallControlState,
    ) {
        val call = current?.takeIf {
            it.owner === owner && it.callId == callId && it.userId == userId &&
                (it.lockedAccepting || it.lockedConnectedAt != null)
        } ?: return
        call.display = call.display.copy(
            isMulti = kind != LockedCallKind.SINGLE,
            kind = kind,
            memberAvatars = avatars,
            memberCount = memberCount,
        )
        call.lockedControls = controls
        lockScreenActivity?.get()?.let { showLockedConnected(it, call) }
    }

    /** 设备操作仅由当前可见的已接通窗口发起，迟到回执不能更新替换后的窗口。 */
    fun lockScreenDeviceAction(activity: IncomingCallActivity, intent: Intent, action: String) {
        val call = matchingCall(intent)
        if (call?.lockedConnectedAt == null || lockScreenActivity?.get() !== activity ||
            !activity.canStartLockedMedia()
        ) {
            activity.completeDeviceAction(action, false)
            return
        }
        val actions = call.lockedActions ?: return activity.completeDeviceAction(action, false)
        actions.submit(action, call.callId, call.userId, null) { success ->
            if (current === call && lockScreenActivity?.get() === activity) {
                activity.completeDeviceAction(action, success)
            }
        }
    }

    /** 推送窗口可能在信令回包前重建。接通后只将当前窗口的引用交给引擎。 */
    private fun showLockedConnected(activity: IncomingCallActivity, call: IncomingCall) {
        val connectedAt = call.lockedConnectedAt ?: return
        if (activity.isFinishing || activity.isDestroyed) return
        activity.showConnected(connectedAt)
        activity.render(call.token, call.display, remainingTime(call))
        activity.renderConnectedControls(call.display, call.lockedControls)
        val actions = call.lockedActions ?: return
        activity.bindCallVideo { video, release ->
            actions.submit("video", call.callId, call.userId, video) { release() }
        }
    }

    private fun openAcceptedCall(activity: IncomingCallActivity, call: IncomingCall) {
        activity.stopPreview {
            if (lockScreenActivity?.get() !== activity || current !== call ||
                call.actionConsumed || remainingTime(call) <= 0
            ) return@stopPreview
            val launch = actionIntent(call, ACTION_ACCEPT) ?: return@stopPreview activity.cancelAccept()
            activity.startActivity(launch)
            closeLockScreen()
        }
    }

    /** 撤销窗口并释放镜头。接听或打开 App 时可在镜头归还后交付动作。 */
    private fun closeLockScreen(onReleased: () -> Unit = {}) {
        val activity = lockScreenActivity?.get()
        lockScreenActivity = null
        if (activity == null) {
            onReleased()
            return
        }
        activity.stopPreview(onReleased)
        activity.finish()
    }

    /** 退回锁屏时仅解绑当前窗口，来电通知仍等待本次邀请的后续操作。 */
    fun detachLockScreen(activity: IncomingCallActivity) {
        if (lockScreenActivity?.get() === activity) lockScreenActivity = null
    }

    private fun matchingCall(intent: Intent): IncomingCall? = current?.takeIf {
        (it.lockedConnectedAt != null || it.lockedAccepting || remainingTime(it) > 0) &&
            runCatching { intent.getStringExtra(ACTION_TOKEN_EXTRA) }.getOrNull() == it.token
    }

    private fun remainingTime(call: IncomingCall): Long = call.expiresAt - SystemClock.elapsedRealtime()

    /** 类别参与 PendingIntent 匹配，独立于只在附加参数中传递的操作凭据。 */
    private fun actionIntent(call: IncomingCall, action: String): Intent? {
        val intent = when (action) {
            ACTION_DECLINE -> Intent(context, IncomingCallDeclineReceiver::class.java)
            ACTION_LOCK_SCREEN -> Intent(context, IncomingCallActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            else -> context.packageManager.getLaunchIntentForPackage(context.packageName)?.apply {
                addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
        }
        return intent?.setAction(action)
            ?.addCategory(call.pendingIntentCategory)
            ?.putExtra(ACTION_TOKEN_EXTRA, call.token)
    }

    private fun activityIntent(call: IncomingCall, action: String): PendingIntent? =
        actionIntent(call, action)?.let {
            PendingIntent.getActivity(context, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }

    /** 未获全屏权限时仍发布可操作的高优先级通知，不通过后台直接拉起 Activity。 */
    private fun post(call: IncomingCall) {
        val timeout = remainingTime(call)
        if (timeout <= 0) return
        val display = call.display
        val accept = activityIntent(call, ACTION_ACCEPT) ?: return
        val decline = actionIntent(call, ACTION_DECLINE)?.let {
            PendingIntent.getBroadcast(context, 0, it, PendingIntent.FLAG_IMMUTABLE)
        } ?: return
        val open = activityIntent(call, ACTION_SHOW) ?: return
        val callerName = display.name.ifBlank { context.getString(R.string.tuicallkit_incoming_call_channel) }
        val caller = Person.Builder()
            .setName(callerName)
            .setImportant(true)
            .apply { call.avatar?.let { setIcon(IconCompat.createWithBitmap(it)) } }
            .build()
        val subtitle = display.subtitle(context)
        fun builder() = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(display.mediaIcon)
            .setContentTitle(callerName)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentText(subtitle)
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setTimeoutAfter(timeout)
        val fullScreen = activityIntent(call, ACTION_LOCK_SCREEN)
        if (fullScreen != null && useSystemCallStyle()) {
            try {
                val style = NotificationCompat.CallStyle.forIncomingCall(caller, decline, accept)
                    .setIsVideo(display.isVideo)
                    .setDeclineButtonColorHint(ContextCompat.getColor(context, R.color.tuicallkit_locked_call_decline))
                    .setAnswerButtonColorHint(ContextCompat.getColor(context, R.color.tuicallkit_locked_call_accept))
                val notification = builder()
                    .setStyle(style)
                    .setFullScreenIntent(fullScreen, true)
                manager?.notify(NOTIFICATION_ID, notification.build())
                traceIncoming("原生提交系统来电模板")
                checkXiaomiCallPush(call, open)
                return
            } catch (_: IllegalArgumentException) {
                // 有些系统直接拒绝无可用全屏权限的 CallStyle，沿同一渠道改发带操作的通知。
            } catch (_: SecurityException) {
                // 宿主或系统若禁止提交全屏 Intent，仍尝试展示普通来电通知。
            }
        }
        // 自定义通知可能被系统折叠，降级后须保留厂商的离线提醒。
        stopPushCheck(call)
        // 系统可装饰自定义内容；保留同场全屏 Intent，让 Android 决定是否降级为顶部横幅。
        try {
            val notification = builder()
                .setStyle(NotificationCompat.DecoratedCustomViewStyle())
            notificationContent.bind(
                notification, Build.BRAND, Build.MANUFACTURER, display, callerName, call.avatar, open, decline, accept,
            )
            if (fullScreen != null) notification.setFullScreenIntent(fullScreen, true)
            manager?.notify(NOTIFICATION_ID, notification.build())
            traceIncoming("原生提交自定义通知")
            return
        } catch (_: IllegalArgumentException) {
            // 个别系统拒绝自定义通知或全屏请求时仍使用标准通知提供接听和拒接。
        } catch (_: SecurityException) {
            // 全屏权限被撤销时重新按普通通知提交。
        }
        try {
            val notification = builder()
                .setStyle(NotificationCompat.BigTextStyle().bigText(subtitle))
                .setLargeIcon(call.avatar)
                .addAction(R.drawable.tuicallkit_oa_call_decline, context.getString(R.string.tuicallkit_incoming_decline), decline)
                .addAction(display.mediaIcon, context.getString(R.string.tuicallkit_incoming_accept), accept)
            manager?.notify(NOTIFICATION_ID, notification.build())
            traceIncoming("原生提交普通来电通知")
        } catch (_: SecurityException) {
            traceIncoming("原生提交被系统拒绝")
            // 系统权限可能在检查后被撤销，等待中的邀请仍交给应用内通话界面。
            call.visible = false
        }
    }

    /** 小米厂商推送和实时邀请先后顺序不定，短时复查已发布的本应用通知。 */
    private fun checkXiaomiCallPush(call: IncomingCall, open: PendingIntent) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            !Build.MANUFACTURER.equals("Xiaomi", ignoreCase = true) || call.pushCheck != null
        ) return
        val notifications = manager ?: return
        var attempt = 0
        val check = object : Runnable {
            override fun run() {
                // 同一通知编号可能已被下一通复用，撤下、接听和换场均终止旧任务。
                if (current !== call || call.pushCheck !== this || !call.visible ||
                    call.actionConsumed || call.lockedAccepting || remainingTime(call) <= 0
                ) return
                try {
                    val active = notifications.activeNotifications
                    // 只有本场带操作的来电通知仍在，才可撤销另一条厂商提醒。
                    val ready = active.any {
                        it.id == NOTIFICATION_ID && it.tag == null &&
                            it.notification.channelId == CHANNEL_ID && it.notification.contentIntent == open
                    }
                    if (ready) {
                        val duplicate = active.firstOrNull {
                            it.id != NOTIFICATION_ID && it.tag == null && it.packageName == context.packageName &&
                                XiaomiCallPush.isCandidate(context.packageName, it.opPkg, it.notification.channelId) &&
                                XiaomiCallPush.matches(it.notification.extras.getByteArray("push_meta"), call.callId)
                        }
                        if (duplicate != null) {
                            notifications.cancel(duplicate.id)
                            traceIncoming("已请求撤销同场小米来电推送")
                            return
                        }
                    }
                } catch (_: RuntimeException) {
                    // 系统拒绝查询或厂商字段不可读时保留提醒，不能影响接听操作。
                    traceIncoming("小米来电推送核对失败")
                    return
                }
                if (attempt < PUSH_CHECK_DELAYS.size) {
                    notificationHandler.postDelayed(this, PUSH_CHECK_DELAYS[attempt++])
                }
            }
        }
        call.pushCheck = check
        notificationHandler.post(check)
    }

    /** 回到前台、结束或降级时取消待执行的复查，后续重新展示可独立启动。 */
    private fun stopPushCheck(call: IncomingCall) {
        call.pushCheck?.let { notificationHandler.removeCallbacks(it) }
        call.pushCheck = null
    }

    /** 仅在调试包输出固定的发布阶段，避免把通知或系统操作内容写进日志。 */
    private fun traceIncoming(stage: String) {
        if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            Log.d(TAG, "OA来电诊断 $stage")
        }
    }

    /** 允许全屏时，锁屏、熄屏和小米亮屏来电优先使用系统绘制的接听与拒接按钮。 */
    private fun useSystemCallStyle(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
            manager?.canUseFullScreenIntent() == false
        ) return false
        // 小米系统会折叠自定义来电横幅，解锁时也优先使用原生模板，与推送通道无关。
        if (Build.MANUFACTURER.equals("Xiaomi", ignoreCase = true)) return true
        val power = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        return power?.isInteractive != true || isScreenLocked()
    }

    private fun clearAvatar(call: IncomingCall) {
        call.avatar = null
        val old = avatarTarget ?: return
        avatarTarget = null
        Glide.with(context).clear(old)
    }

    companion object {
        private const val TAG = "OALockedCall"
        private const val CHANNEL_ID = "CallChannelId"
        private const val NOTIFICATION_ID = 9909
        private const val TIMEOUT_MILLIS = 45_000L
        /** 首次立即检查，之后优先覆盖横幅生成前的几百毫秒，逐步退避并限时结束。 */
        private val PUSH_CHECK_DELAYS = longArrayOf(40, 80, 160, 320, 640, 1280, 2560)
        private const val ACTION_SHOW = "com.tencent.tuicallkit.SHOW_INCOMING_CALL"
        private const val ACTION_LOCK_SCREEN = "com.tencent.tuicallkit.SHOW_LOCKED_INCOMING_CALL"
        private const val ACTION_ACCEPT = "com.tencent.tuicallkit.ACCEPT_INCOMING_CALL"
        private const val ACTION_DECLINE = "com.tencent.tuicallkit.DECLINE_INCOMING_CALL"
        /** 使用应用私有命名空间，类别只用于区分系统持有的通知操作。 */
        private const val ACTION_CATEGORY_PREFIX = "com.tencent.tuicallkit.INCOMING_CALL_INSTANCE"
        private const val ACTION_TOKEN_EXTRA = "com.tencent.tuicallkit.INCOMING_CALL_TOKEN"

        /** 同一进程内共用展示状态，供系统广播和 Flutter 插件在主线程验证原通知。 */
        private var instance: NotificationView? = null

        /** 仅为 OPPO 品牌和新荣耀制造商预建缺失的来电类别，保留用户已有设置。 */
        @RequiresApi(Build.VERSION_CODES.O)
        fun prepareIncomingChannel(context: Context, brand: String, manufacturer: String) {
            if (!brand.equals("OPPO", ignoreCase = true) && !manufacturer.equals("HONOR", ignoreCase = true)) return
            try {
                val manager = context.getSystemService(NotificationManager::class.java) ?: return
                if (manager.getNotificationChannel(CHANNEL_ID) == null) createChannel(context, manager)
            } catch (_: RuntimeException) {
                // 查询失败时不覆盖未知设置，首次真实来电仍会按原流程创建渠道。
                if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
                    Log.d(TAG, "OA来电诊断 来电渠道暂不可用")
                }
            }
        }

        /** 登录时的准备和首次真实来电共用同一渠道配置，不代发来电。 */
        @RequiresApi(Build.VERSION_CODES.O)
        private fun createChannel(context: Context, manager: NotificationManager?) {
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
