package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import android.widget.Button
import android.widget.TextView
import com.tencent.cloud.tuikit.flutter.tuicallkit.R

/** 在锁屏上只展示当前来电，接听解锁后再由通话页处理媒体权限。 */
class IncomingCallActivity : Activity() {
    /** 按原邀请的剩余时间关闭窗口，Activity 退出时取消计时。 */
    private val handler = Handler(Looper.getMainLooper())
    private val expire = Runnable { finish() }

    private val incomingNotification: NotificationView
        get() = NotificationView.getInstance(applicationContext)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.tuicallkit_locked_incoming_call)
        if (!incomingNotification.attachLockScreen(this, intent)) {
            finish()
            return
        }
        // 宿主主界面保持系统锁屏保护，只有本 Activity 可以在锁屏上显示。
        showOverKeyguard()
        findViewById<Button>(R.id.locked_call_accept).setOnClickListener {
            incomingNotification.lockScreenAction(this, intent, accept = true)
        }
        findViewById<Button>(R.id.locked_call_decline).setOnClickListener {
            incomingNotification.lockScreenAction(this, intent, accept = false)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (!incomingNotification.attachLockScreen(this, intent)) finish()
    }

    /** 资料更新只刷新内容，窗口仍按同一通知的到期时间关闭。 */
    internal fun render(name: String, isVideo: Boolean, remainingMillis: Long) {
        val kind = getString(if (isVideo) R.string.tuicallkit_incoming_video else R.string.tuicallkit_incoming_audio)
        findViewById<TextView>(R.id.locked_call_kind).text = kind
        findViewById<TextView>(R.id.locked_call_name).text = name
        handler.removeCallbacks(expire)
        handler.postDelayed(expire, remainingMillis)
    }

    override fun onDestroy() {
        handler.removeCallbacks(expire)
        incomingNotification.detachLockScreen(this)
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun showOverKeyguard() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        }
    }
}
