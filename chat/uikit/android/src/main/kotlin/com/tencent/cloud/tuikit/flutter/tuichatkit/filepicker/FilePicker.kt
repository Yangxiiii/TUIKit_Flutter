package com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker
import android.app.Activity
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.impl.SystemFilePicker

/** 在主线程交付本次选择的唯一结果，取消、超限和读取失败分别处理。 */
interface FilePickerListener {
    fun onPicked(result: List<FilePickerResult>)
    fun onCanceled()
    fun onLimitExceeded()
    fun onReadFailed()
}

data class FilePickerConfig(
    val allowedMimeTypes: List<String> = emptyList(),
    val maxCount: Int = 1,
)

data class FilePickerResult(
    val filePath: String,
    val fileName: String,
    val fileSize: Long,
    val extension: String
)

/** 把文件选择请求转交系统实现，统一使用发起选择的页面。 */
object FilePicker {
    private val instance = SystemFilePicker()

    /** 从仍有效的页面打开选择器，通过监听器返回文件或取消。 */
    fun pickFiles(
        activity: Activity,
        config: FilePickerConfig = FilePickerConfig(),
        listener: FilePickerListener
    ) {
        instance.pickFiles(activity, config, listener)
    }
}
