package io.trtc.tuikit.atomicx

import android.app.Activity
import android.app.KeyguardManager
import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import android.util.Rational
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** 只为当前引擎的通话窗口配置系统画中画，设备不支持时保留普通后台通话。 */
class PictureInPictureManager(binding: FlutterPlugin.FlutterPluginBinding) :
    EventChannel.StreamHandler, MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(binding.binaryMessenger, "atomic_x/pip")
    private val events = EventChannel(binding.binaryMessenger, "atomic_x_pip_events")
    private var eventSink: EventChannel.EventSink? = null

    /** 旋转或折叠屏重建时暂时为空，保留本次通话的启用意图。 */
    private var activity: Activity? = null
    /** 来自 Flutter 的通话资格，不能由窗口恢复事件自行开启。 */
    private var enabled = false
    /** 已通知的系统状态，重复回调不重复切路由。 */
    private var inPip = false

    init {
        channel.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        eventSink = sink
        if (inPip) sink.success("state_enter_pip")
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "enablePictureInPicture" -> {
                val enable = call.argument<Map<String, Any>>("params")?.get("enable") as? Boolean
                if (enable == null) {
                    result.error("INVALID_PARAMS", "缺少画中画开关", null)
                    return
                }
                enabled = enable
                val host = activity
                // 配置变更期间先保存意图，宿主重新绑定后再同步系统状态。
                result.success(host == null || configure(host))
            }
            "closePictureInPicture" -> result.success(closeIfPinned())
            else -> result.notImplemented()
        }
    }

    /** 重新绑定后同步系统实际状态，避免普通窗口收到旧窗口的恢复回调。 */
    fun updateActivity(host: Activity?) {
        activity = host
        if (host != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (enabled) configure(host)
            onModeChanged(host, host.isInPictureInPictureMode)
        }
    }

    /** 预热引擎在宿主就绪后补齐通话配置。 */
    fun attachToActivity(host: Activity?) = updateActivity(host)

    /** 窗口真正解绑时撤销自动进入，不能让后续非通话页面沿用配置。 */
    fun detachFromActivity() {
        val host = activity
        if (enabled && host != null) {
            enabled = false
            configure(host)
        }
        activity = null
        inPip = false
    }

    /** 引擎退出时解除两个通道，迟到的窗口事件不会再发往 Dart。 */
    fun dispose() {
        detachFromActivity()
        eventSink = null
        channel.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    /** Android 12 起系统处理返回桌面的动画，旧系统仅在用户离开时发起。 */
    private fun configure(host: Activity): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            !host.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        return try {
            host.setPictureInPictureParams(
                PictureInPictureParams.Builder().setAspectRatio(Rational(9, 16))
                    .setAutoEnterEnabled(enabled).build()
            )
            true
        } catch (error: RuntimeException) {
            Log.w("CallPip", "系统未接受画中画配置", error)
            false
        }
    }

    /** 页面暂停也可能由系统弹窗或锁屏引起，只有用户主动离开才允许旧系统缩小。 */
    fun onHostLeaving(host: Activity) {
        if (host !== activity || !enabled || Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S || host.isFinishing || host.isDestroyed ||
            host.isChangingConfigurations || host.isInPictureInPictureMode ||
            host.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true ||
            !host.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return
        try {
            host.enterPictureInPictureMode(
                PictureInPictureParams.Builder().setAspectRatio(Rational(9, 16)).build()
            )
        } catch (error: RuntimeException) {
            Log.w("CallPip", "进入画中画失败，保留后台通话", error)
        }
    }

    /** 请求受理不代表已进入，布局只跟随系统回调。 */
    fun onModeChanged(host: Activity, active: Boolean) {
        if (host !== activity || active == inPip) return
        if (active && !enabled) {
            // 发起后通话已经结束，避免在系统小窗里展示聊天内容。
            closeIfPinned()
            return
        }
        inPip = active
        eventSink?.success(if (active) "state_enter_pip" else "state_leave_pip")
    }

    /** 通话结束时只收起仍处于画中画的任务，不能把已恢复的前台页面推到后台。 */
    private fun closeIfPinned(): Boolean {
        val host = activity ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || !host.isInPictureInPictureMode) return false
        return try {
            host.moveTaskToBack(false)
        } catch (error: RuntimeException) {
            Log.w("CallPip", "关闭画中画失败", error)
            false
        }
    }
}
