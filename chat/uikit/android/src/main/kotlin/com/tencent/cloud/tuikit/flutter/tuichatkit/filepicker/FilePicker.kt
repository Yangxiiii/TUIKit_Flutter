package com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker
import android.app.Activity
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.impl.SystemFilePicker

/** 在主线程交付本次选择的唯一结果，取消、超限和读取失败分别处理。 */
interface FilePickerListener {
    /** 只有成功复制的前若干项可交付，裁减标记供选择页提示。 */
    fun onPicked(result: List<FilePickerResult>, truncated: Boolean)
    fun onCanceled()
    fun onLimitExceeded()
    fun onReadFailed()
}

/** 系统选择器的文件类型、数量和超限策略，默认不接收部分结果。 */
data class FilePickerConfig(
    /** 空列表表示允许任意可打开的文档。 */
    val allowedMimeTypes: List<String> = emptyList(),
    /** 单次选择允许交给调用方的最大文件数。 */
    val maxCount: Int = 1,
    /** 普通文件选择页允许按返回顺序只复制前几项，富文本仍拒绝整批。 */
    val keepFirstOnOverflow: Boolean = false,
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
