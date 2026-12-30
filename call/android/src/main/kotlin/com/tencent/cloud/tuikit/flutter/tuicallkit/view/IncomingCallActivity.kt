package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.RenderEffect
import android.graphics.Shader
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.ImageButton
import android.widget.Chronometer
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import com.bumptech.glide.Glide
import com.tencent.cloud.tuikit.flutter.tuicallkit.R
import kotlin.math.roundToInt

/** 仅在锁屏上展示本场来电和通话操作，媒体由同一个 CallKit 场次接管。 */
class IncomingCallActivity : Activity() {
    /** 按原邀请的剩余时间关闭窗口，Activity 退出时取消计时。 */
    private val handler = Handler(Looper.getMainLooper())
    private val expire = Runnable { finish() }

    /** 只有当前锁屏窗口的可见视频邀请可以持有本地预览。 */
    private lateinit var preview: IncomingCallCameraPreview
    private var shownCall: String? = null
    private var shownDisplay: IncomingCallDisplay? = null
    /** 暂停后系统可能撤回媒体的使用中权限，接听提交前必须再次检查。 */
    private var resumed = false
    /** 使用与通知相同的单调时钟，在熄屏再唤醒时也不会预览已过期的来电。 */
    private var expiresAt = 0L

    /** 接听或解锁交接期间暂停预览，并拒绝快速重复接听。 */
    private var accepting = false
    /** 接通后使用通话引擎的渲染窗口，响铃超时和 Camera2 预览不再参与。 */
    private var connected = false
    /** 仅在此窗口持有有效的 RTC 渲染引用，销毁时统一归还。 */
    private var callVideo: LockedCallVideo? = null
    /** 接通后由独立操作区展示当前通话的本人设备状态。 */
    private lateinit var connectedControls: LockedCallControls

    private val incomingNotification: NotificationView
        get() = NotificationView.getInstance(applicationContext)

    /** 仅固定锁屏窗口的字号，让来电布局与接通后动态生成的按钮使用同一倍率。 */
    override fun attachBaseContext(newBase: Context) {
        val fontConfig = Configuration().apply { fontScale = 1f }
        super.attachBaseContext(newBase.createConfigurationContext(fontConfig))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.tuicallkit_locked_incoming_call)
        preview = IncomingCallCameraPreview(findViewById<TextureView>(R.id.locked_call_preview))
        val endButton = findViewById<ImageButton>(R.id.locked_call_decline)
        connectedControls = LockedCallControls(
            findViewById(R.id.locked_call_connected_actions),
            endButton.parent as View,
        ) { action -> incomingNotification.lockScreenDeviceAction(this, intent, action) }
        configureAppearance()
        if (!incomingNotification.attachLockScreen(this, intent)) {
            finish()
            return
        }
        // 宿主主界面保持系统锁屏保护，只有本 Activity 可以在锁屏上显示。
        showOverKeyguard()
        findViewById<ImageButton>(R.id.locked_call_accept).setOnClickListener {
            incomingNotification.lockScreenAction(this, intent, accept = true)
        }
        findViewById<ImageButton>(R.id.locked_call_decline).setOnClickListener {
            incomingNotification.lockScreenAction(this, intent, accept = false)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // 系统可能迟到交付旧全屏操作，只有校验通过才替换当前窗口的凭据。
        if (incomingNotification.attachLockScreen(this, intent)) setIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        updatePreview()
    }

    override fun onPause() {
        resumed = false
        preview.stop()
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (::preview.isInitialized) updatePreview()
    }

    /** 同场的资料刷新沿用预览和到期时间，换场先回收旧镜头。 */
    internal fun render(callToken: String, display: IncomingCallDisplay, remainingMillis: Long) {
        val previous = shownDisplay.takeIf { shownCall == callToken }
        if (previous == null) {
            preview.stop()
            accepting = false
            setHangupEnabled(true)
        }
        shownCall = callToken
        shownDisplay = display
        expiresAt = SystemClock.elapsedRealtime() + remainingMillis
        handler.removeCallbacks(expire)
        if (!connected) handler.postDelayed(expire, remainingMillis)

        // 只刷新变化的资料，成员晚到不闪去头像，也不会重开同场的相机。
        if (previous?.avatarUrl != display.avatarUrl) renderCallerAvatar(display.avatarUrl)
        if (previous == null || previous.memberAvatars != display.memberAvatars ||
            previous.memberCount != display.memberCount || previous.isMulti != display.isMulti
        ) renderMembers(display)
        findViewById<TextView>(R.id.locked_call_name).text =
            display.name.ifBlank { getString(R.string.tuicallkit_incoming_call_channel) }
        if (!accepting && !connected) {
            findViewById<TextView>(R.id.locked_call_kind).text = display.subtitle(this)
        }
        if (previous?.isVideo != display.isVideo || previous?.isMulti != display.isMulti) {
            renderMediaLayout(display)
        }
        if (previous?.isVideo != display.isVideo) renderAcceptArtwork(display.isVideo)
        updatePreview()
    }

    /** 已显示的邀请只受理一次接听，暂停预览等待通话引擎接管。 */
    internal fun beginAccept(): Boolean {
        if (accepting || connected) return false
        accepting = true
        findViewById<TextView>(R.id.locked_call_kind).setText(R.string.tuicallkit_locked_call_connecting)
        preview.stop()
        return true
    }

    /** 解锁取消或接听失败时恢复仍有效的邀请，并归还本次尝试准备的视频控件。 */
    internal fun cancelAccept(showError: Boolean = false) {
        accepting = false
        handler.removeCallbacks(expire)
        handler.postDelayed(expire, expiresAt - SystemClock.elapsedRealtime())
        releaseCallVideo()
        shownDisplay?.let { findViewById<TextView>(R.id.locked_call_kind).text = it.subtitle(this) }
        if (showError) showActionError()
        updatePreview()
    }

    /** 锁屏 Activity 处于可见前台时，才允许用当前授权开始采集。 */
    internal fun canStartLockedMedia(): Boolean = resumed && hasWindowFocus() && !isFinishing

    /** 接听信令已提交，等待 SDK 确认连接或结束，免得响铃截止抢先关闭窗口。 */
    internal fun waitForLockedAnswer() {
        accepting = true
        findViewById<TextView>(R.id.locked_call_kind).setText(R.string.tuicallkit_locked_call_connecting)
        preview.stop()
        handler.removeCallbacks(expire)
    }

    /** 预览相机释放后为同一场视频提供 RTC 渲染引用，音频通话无需创建控件。 */
    internal fun bindCallVideo(submit: (LockedCallVideo.Addresses, () -> Unit) -> Unit) {
        val display = shownDisplay ?: return
        if ((!display.isVideo && !display.isMulti) || callVideo != null) return
        val video = LockedCallVideo(
            findViewById(R.id.locked_call_local_video),
            findViewById(R.id.locked_call_remote_video),
        ).also { callVideo = it }
        video.bind(submit)
    }

    /** SDK 接听成功后撤下响铃操作，保留本场时长和挂断按钮。 */
    internal fun showConnected(connectedAt: Long) {
        if (connected) return
        connected = true
        accepting = false
        handler.removeCallbacks(expire)
        findViewById<View>(R.id.locked_call_actions).visibility = View.GONE
        findViewById<View>(R.id.locked_call_decline).contentDescription = getString(R.string.tuicallkit_locked_call_hangup)
        findViewById<TextView>(R.id.locked_call_decline_label).setText(R.string.tuicallkit_locked_call_hangup)
        findViewById<Chronometer>(R.id.locked_call_duration).apply {
            base = connectedAt
            visibility = View.VISIBLE
            start()
        }
    }

    /** 群语音可按会控开镜头；没有画面时继续显示原来电资料。 */
    internal fun renderConnectedControls(display: IncomingCallDisplay, state: LockedCallControlState?) {
        findViewById<TextView>(R.id.locked_call_kind).text = display.connectedLabel(this)
        connectedControls.show(display.isVideo, display.isMulti)
        connectedControls.update(state)
        findViewById<View>(R.id.locked_call_local_video).visibility =
            if (state?.cameraOn ?: display.isVideo) View.VISIBLE else View.INVISIBLE
        findViewById<View>(R.id.locked_call_remote_video).visibility =
            if (state?.remoteCameraOn ?: display.isVideo) View.VISIBLE else View.INVISIBLE
    }

    /** 原生按钮恢复后以 SDK 最新快照显示成功或保留失败前的状态。 */
    internal fun completeDeviceAction(action: String, success: Boolean) {
        connectedControls.complete(action)
        if (!success) showActionError()
    }

    /** 锁屏页自行提示接听或挂断失败，错误回包不打开 OA。 */
    internal fun showActionError() {
        android.widget.Toast.makeText(this, R.string.tuicallkit_locked_call_action_failed, android.widget.Toast.LENGTH_SHORT).show()
    }

    /** 取消正在等待的接听时立即更新提示，失败时由原邀请恢复文案。 */
    internal fun setHangupEnabled(enabled: Boolean) {
        findViewById<View>(R.id.locked_call_decline).isEnabled = enabled
        if (accepting && !enabled) {
            findViewById<TextView>(R.id.locked_call_kind).setText(R.string.tuicallkit_locked_call_ending)
        }
    }

    /** 主叫取消、页面关闭或进入 App 时释放镜头，必要时等待硬件回执再交付动作。 */
    internal fun stopPreview(afterRelease: (() -> Unit)? = null) {
        preview.stop(afterRelease)
    }

    override fun onDestroy() {
        handler.removeCallbacks(expire)
        incomingNotification.detachLockScreen(this)
        findViewById<Chronometer>(R.id.locked_call_duration).stop()
        releaseCallVideo()
        preview.stop()
        super.onDestroy()
    }

    private fun updatePreview() {
        if (connected) return
        if (!accepting && shownCall != null && SystemClock.elapsedRealtime() >= expiresAt && !isFinishing) {
            preview.stop()
            finish()
            return
        }
        if (resumed && hasWindowFocus() && !isFinishing && !accepting && shownDisplay?.isVideo == true) {
            preview.start()
        } else {
            preview.stop()
        }
    }

    /** 此窗口结束后由新窗口重新绑定媒体，同一原生引用只释放一次。 */
    private fun releaseCallVideo() {
        val video = callVideo
        callVideo = null
        video?.release()
    }

    /** 对齐 OA 全屏的深色操作区，并为刘海和系统手势条预留实际边距。 */
    private fun configureAppearance() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowCompat.getInsetsController(window, window.decorView).apply {
            isAppearanceLightStatusBars = false
            isAppearanceLightNavigationBars = false
        }
        val content = findViewById<View>(R.id.locked_call_content)
        ViewCompat.setOnApplyWindowInsetsListener(content) { target, insets ->
            val safe = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout()
            )
            target.setPadding(safe.left + dp(24), safe.top, safe.right + dp(24), safe.bottom)
            insets
        }
        setActionArtwork(
            R.id.locked_call_decline,
            OaCallArtwork.load(this, OaCallArtwork.END),
            R.drawable.tuicallkit_oa_call_decline,
            R.color.tuicallkit_locked_call_decline,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            findViewById<ImageView>(R.id.locked_call_background).setRenderEffect(
                RenderEffect.createBlurEffect(30f, 30f, Shader.TileMode.CLAMP),
            )
        }
    }

    /** 单聊视频的来电人置于预览上方，多人和语音使用居中的来电资料。 */
    private fun renderMediaLayout(display: IncomingCallDisplay) {
        val singleVideo = display.isVideo && !display.isMulti
        val info = findViewById<LinearLayout>(R.id.locked_call_info)
        info.gravity = if (singleVideo) Gravity.TOP or Gravity.CENTER_HORIZONTAL else Gravity.CENTER
        info.setPadding(0, dp(if (singleVideo) 64 else 24), 0, dp(24))
        val avatar = findViewById<ImageView>(R.id.locked_call_avatar)
        val size = dp(if (singleVideo) 72 else 96)
        val params = avatar.layoutParams
        if (params.width != size) {
            params.width = size
            params.height = size
            avatar.layoutParams = params
        }
        // 接听前的本地摄像头画面不进入录屏或任务快照。
        if (display.isVideo || display.isMulti) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    private fun renderCallerAvatar(url: String) {
        val background = findViewById<ImageView>(R.id.locked_call_background)
        Glide.with(this).load(url.takeIf { it.isNotBlank() }).centerCrop().into(background)
        loadAvatar(findViewById(R.id.locked_call_avatar), url)
    }

    /** 群来电仅展示已有头像和剩余人数，资料缺失时继续保留接听入口。 */
    private fun renderMembers(display: IncomingCallDisplay) {
        val section = findViewById<View>(R.id.locked_call_members)
        val row = findViewById<LinearLayout>(R.id.locked_call_member_avatars)
        for (index in 0 until row.childCount) {
            (row.getChildAt(index) as? ImageView)?.let { Glide.with(this).clear(it) }
        }
        row.removeAllViews()
        section.visibility = if (display.isMulti && display.memberCount > 0) View.VISIBLE else View.GONE
        if (section.visibility != View.VISIBLE) return
        display.memberAvatars.forEach { url ->
            val avatar = ImageView(this)
            avatar.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            row.addView(avatar, memberInsets())
            loadAvatar(avatar, url)
        }
        val remaining = display.memberCount - display.memberAvatars.size
        if (remaining > 0) {
            val count = TextView(this).apply {
                gravity = Gravity.CENTER
                background = circle(R.color.tuicallkit_locked_call_background)
                setTextColor(ContextCompat.getColor(this@IncomingCallActivity, R.color.tuicallkit_locked_call_text))
                text = getString(R.string.tuicallkit_incoming_more_members, remaining)
            }
            row.addView(count, memberInsets())
        }
    }

    private fun memberInsets() = LinearLayout.LayoutParams(dp(40), dp(40)).apply {
        marginStart = dp(4)
        marginEnd = dp(4)
    }

    private fun loadAvatar(view: ImageView, url: String) {
        val placeholder = R.drawable.tuicallkit_ic_avatar
        Glide.with(this).load(url.takeIf { it.isNotBlank() })
            .placeholder(placeholder).error(placeholder).fallback(placeholder).circleCrop().into(view)
    }

    /** 视频沿用 OA 顶部横幅的实心摄像头，语音使用完整绿色电话圆钮。 */
    private fun renderAcceptArtwork(video: Boolean) = setActionArtwork(
        R.id.locked_call_accept,
        if (video) null else OaCallArtwork.load(this, OaCallArtwork.ACCEPT),
        if (video) R.drawable.tuicallkit_oa_call_video else R.drawable.tuicallkit_oa_call_voice,
        R.color.tuicallkit_locked_call_accept,
    )

    /** 原图自带颜色时只加圆形触摸反馈，素材缺失时继续显示可操作的图标。 */
    private fun setActionArtwork(viewId: Int, bitmap: Bitmap?, glyph: Int, colorId: Int) {
        val button = findViewById<ImageButton>(viewId)
        button.background = RippleDrawable(
            ColorStateList.valueOf(ContextCompat.getColor(this, R.color.tuicallkit_locked_call_pressed)),
            if (bitmap == null) circle(colorId) else null,
            circle(colorId),
        )
        val padding = if (bitmap == null) dp(14) else 0
        button.setPadding(padding, padding, padding, padding)
        if (bitmap == null) button.setImageResource(glyph) else button.setImageBitmap(bitmap)
    }

    private fun circle(colorId: Int) = GradientDrawable().apply {
        shape = GradientDrawable.OVAL
        setColor(ContextCompat.getColor(this@IncomingCallActivity, colorId))
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()

    @Suppress("DEPRECATION")
    private fun showOverKeyguard() {
        // 锁屏来电与接听共用独立窗口，交接给宿主或结束时由系统随窗口释放。
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        }
    }
}
