package com.tencent.cloud.tuikit.flutter.tuicallkit

import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import android.util.Log
import com.tencent.cloud.tuikit.engine.call.TUICallEngine
import com.tencent.cloud.tuikit.engine.common.TUICommonDefine

/** 仅在接通期间接收主任务移除事件。媒体采集和通知仍由原前台服务负责。 */
class CallTaskRemovalService : Service() {
    companion object {
        private const val TAG = "CallTaskRemoval"

        /** 仅主线程访问，进程重建后不恢复上次通话。 */
        private val session = TaskRemovalSession()

        /** 接通时启动非粘性服务，离场或所属引擎解绑时立即撤销。 */
        fun observe(context: Context, owner: Any, callId: String?) {
            val intent = Intent(context, CallTaskRemovalService::class.java)
            try {
                if (callId.isNullOrBlank()) {
                    if (session.clear(owner)) context.stopService(intent)
                    return
                }
                // 提前解析宿主入口，退出时不查询包管理器，也不把锁屏来电页关闭当成退出。
                val main = context.packageManager.getLaunchIntentForPackage(context.packageName)?.component
                if (main == null) {
                    if (session.clear(owner)) context.stopService(intent)
                    return
                }
                if (!session.connect(owner, callId, main.flattenToString())) return
                if (context.startService(intent) == null) session.clear(owner)
            } catch (error: RuntimeException) {
                // 系统可能限制后台启动服务，不能连带中止接听和正常媒体服务。
                session.clear(owner)
                Log.w(TAG, "无法更新通话退出监听", error)
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_NOT_STICKY

    /** 只提交本机挂断，不等待 Flutter 调度、主持交接或网络结果。 */
    override fun onTaskRemoved(rootIntent: Intent?) {
        if (!session.consume(rootIntent?.component?.flattenToString())) return
        try {
            TUICallEngine.createInstance(applicationContext).hangup(object : TUICommonDefine.Callback {
                override fun onSuccess() = Unit
                override fun onError(code: Int, message: String?) {
                    Log.w(TAG, "退出挂断失败，错误码为 $code")
                }
            })
        } catch (error: RuntimeException) {
            Log.w(TAG, "退出挂断提交失败", error)
        } finally {
            stopSelf()
        }
    }
}

/** 限定任务移除的作用范围，防止辅助任务、旧引擎或重复移除事件触发挂断。 */
internal class TaskRemovalSession {
    /** 只保存所属引擎的标记，不持有引擎或窗口。 */
    private var owner: Any? = null
    /** 同一通话重复同步时不重新开放已经消费的退出动作。 */
    private var callId: String? = null
    /** 只有当前场次的主任务能够消费该入口，消费后置空。 */
    private var main: String? = null

    /** 仅首次接通需要启动服务，离场后再次加入相同通话也视为新的接通。 */
    fun connect(engine: Any, id: String, component: String): Boolean {
        if (owner === engine && callId == id) return false
        owner = engine
        callId = id
        main = component
        return true
    }

    /** 只有所属引擎可以停止当前监听。 */
    fun clear(engine: Any): Boolean {
        if (owner !== engine) return false
        owner = null
        callId = null
        main = null
        return true
    }

    /** 先消费再交给 SDK，异步失败也不重试。 */
    fun consume(component: String?): Boolean {
        if (component == null || component != main) return false
        main = null
        return true
    }
}
