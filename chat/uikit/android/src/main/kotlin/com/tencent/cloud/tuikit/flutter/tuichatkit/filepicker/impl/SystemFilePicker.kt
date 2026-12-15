package com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.impl
import android.app.Activity
import android.content.Intent
import android.util.Log
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.FilePickerConfig
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.FilePickerListener

/** 在发起页面所属的任务内打开中转页，由中转页接收系统选择结果。 */
class SystemFilePicker {

    companion object {
        private const val TAG = "SystemFilePicker"

        /** 本次选择的结果监听器，供中转页在选中、取消或失败后通知调用方。 */
        internal var filePickerListener: FilePickerListener? = null

        /** 本次选择的参数，在中转页启动系统选择器时读取。 */
        internal var filePickerConfig: FilePickerConfig? = null
    }

    /** 从有效的前台页面启动中转页，启动失败时结束本次请求。 */
    fun pickFiles(activity: Activity, config: FilePickerConfig, listener: FilePickerListener) {
        filePickerListener = listener
        filePickerConfig = config

        try {
            // 让半透明的系统选择器与聊天页面处于同一任务，保留状态栏下的页面背景。
            activity.startActivity(Intent(activity, FilePickerBridgeActivity::class.java))
        } catch (error: RuntimeException) {
            // 中转页启动失败时没有系统回调，先清除请求，再让调用方恢复可操作状态。
            Log.e(TAG, "Failed to start file picker bridge", error)
            filePickerListener = null
            filePickerConfig = null
            listener.onCanceled()
        }
    }
}
