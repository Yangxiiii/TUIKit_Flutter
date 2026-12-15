package com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker
import android.app.Activity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/** 管理文件通道，并把聊天插件的页面生命周期传给文件选择处理器。 */
class AtomicFilePickerPlugin : FlutterPlugin {
    private var methodChannel: MethodChannel? = null
    private var handler: FilePickerHandler? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel = MethodChannel(binding.binaryMessenger, "tencent_chat_uikit/file_picker")

        handler = FilePickerHandler(
            context = binding.applicationContext,
            methodChannel = methodChannel!!
        )

        methodChannel?.setMethodCallHandler(handler)
    }

    /** 更新可承载选择器的页面，页面分离时传入空值以释放引用。 */
    internal fun setHostActivity(activity: Activity?) {
        handler?.hostActivity = activity
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        handler?.dispose()
        handler = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
    }
}
