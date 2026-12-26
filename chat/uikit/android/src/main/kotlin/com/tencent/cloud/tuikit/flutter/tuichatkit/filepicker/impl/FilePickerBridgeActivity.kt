package com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.impl

import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.lifecycle.lifecycleScope
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.FilePickerConfig
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.FilePickerListener
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.FilePickerResult
import com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.util.FilePickerUtils
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** 在原任务中接收系统文件授权，先检查数量，再在后台准备整批文件。 */
class FilePickerBridgeActivity : ComponentActivity() {

    /** 只允许本页结束自己的请求，避免迟到结果清空下一次选择。 */
    private var request: FilePickerListener? = null

    /** 系统选择器可在重建后交回结果，已经开始的复制则随旧页面取消。 */
    private var copying = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        makeStatusBarTransparent()

        val config = SystemFilePicker.filePickerConfig
        request = SystemFilePicker.filePickerListener
        if (config == null || request == null) {
            finish()
            return
        }

        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                complete { it.onCanceled() }
            }
        })
        val launcher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            val data = result.data
            if (result.resultCode == RESULT_OK && data != null) {
                handleSelection(data, config)
            } else {
                complete { it.onCanceled() }
            }
        }

        // 重建时由系统恢复待处理结果，不能重复弹出选择器。
        if (savedInstanceState == null) {
            try {
                launcher.launch(documentIntent(config))
            } catch (_: RuntimeException) {
                complete { it.onCanceled() }
            }
        }
    }

    /** 清除旧版半透明主题的状态栏底色和系统对比度遮罩。 */
    @Suppress("DEPRECATION")
    private fun makeStatusBarTransparent() {
        window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
        window.statusBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isStatusBarContrastEnforced = false
        }
    }

    /** 系统文档选择器只支持开关多选，数量上限在接到结果后执行。 */
    private fun documentIntent(config: FilePickerConfig) =
        Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            type = config.allowedMimeTypes.firstOrNull() ?: "*/*"
            if (config.allowedMimeTypes.size > 1) {
                putExtra(Intent.EXTRA_MIME_TYPES, config.allowedMimeTypes.toTypedArray())
            }
            addCategory(Intent.CATEGORY_OPENABLE)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, config.maxCount > 1)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }

    /** 按系统原始顺序确定保留范围，超出名额的文档不读取也不复制。 */
    private fun handleSelection(data: Intent, config: FilePickerConfig) {
        val clip = data.clipData
        val count = clip?.itemCount ?: if (data.data != null) 1 else 0
        if (count == 0) {
            complete { it.onCanceled() }
            return
        }
        val truncated = count > config.maxCount
        if (config.maxCount <= 0 || (truncated && !config.keepFirstOnOverflow)) {
            complete { it.onLimitExceeded() }
            return
        }
        // 保留范围内缺少授权时整批失败，不能用后续文件替补。
        val uris = if (clip != null) {
            List(minOf(count, config.maxCount)) { clip.getItemAt(it).uri }
        } else {
            listOf(data.data)
        }
        if (uris.any { it == null }) {
            complete { it.onReadFailed() }
            return
        }
        copySelection(uris.requireNoNulls(), truncated)
    }

    /** 依次查询、复制以保持选择顺序，主线程只负责交付结果和结束中转页。 */
    private fun copySelection(uris: List<Uri>, truncated: Boolean) {
        copying = true
        lifecycleScope.launch(Dispatchers.IO) {
            val files = mutableListOf<FilePickerResult>()
            var delivered = false
            try {
                for (uri in uris) {
                    ensureActive()
                    val name = checkNotNull(FilePickerUtils.getFileName(applicationContext, uri))
                    val copy = FilePickerUtils.copyFileToAppDir(applicationContext, uri, name)
                    files.add(FilePickerResult(copy.absolutePath, name, copy.length(), copy.extension.lowercase()))
                }
                withContext(Dispatchers.Main.immediate) {
                    if (!isFinishing && !isDestroyed) {
                        complete {
                            it.onPicked(files, truncated)
                            delivered = true
                        }
                    }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                withContext(Dispatchers.Main.immediate) {
                    complete { it.onReadFailed() }
                }
            } finally {
                // 失败、返回或重建时，清理本批已经复制完成但未交给 Flutter 的文件。
                if (!delivered) files.forEach { File(it.filePath).delete() }
            }
        }
    }

    /** 先释放本次监听，再回调；销毁和后台结果同时到达也只通知一次。 */
    private fun complete(notify: (FilePickerListener) -> Unit) {
        val listener = request ?: return
        request = null
        if (SystemFilePicker.filePickerListener === listener) {
            SystemFilePicker.filePickerListener = null
            SystemFilePicker.filePickerConfig = null
            notify(listener)
        }
        if (!isFinishing && !isDestroyed) finish()
    }

    override fun onDestroy() {
        if (!isChangingConfigurations || copying) {
            complete { it.onCanceled() }
        }
        super.onDestroy()
    }
}
