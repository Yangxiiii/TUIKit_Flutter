package com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.view

import android.Manifest
import android.app.Application
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.core.content.IntentCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.MutableLiveData
import androidx.lifecycle.viewModelScope
import com.zhongde.app_platform.AndroidPermissionNotice
import com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.RecordMode
import com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.VideoRecorderConfig
import com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.config.VideoRecorderConfigInternal
import com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.config.VideoRecorderConstants
import io.trtc.tuikit.atomicx.basecomponent.theme.ThemeState
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/// 打开聊天已有的应用内录像预览，用户确认后将成片交回发起请求的相册。
class AlbumVideoCaptureActivity : ComponentActivity() {
    /** 透明中转页自行申请录音权限，进入录像预览之前撤下说明。 */
    private val notice = AndroidPermissionNotice()
    private val output by viewModels<AlbumVideoOutput>()

    /** 相册 SDK 为本次录像分配的缓存地址，也是相册生成封面的输入。 */
    private val outputUri: Uri? by lazy {
        IntentCompat.getParcelableExtra(intent, MediaStore.EXTRA_OUTPUT, Uri::class.java)
            ?.takeIf { it.scheme == ContentResolver.SCHEME_CONTENT &&
                it.authority == "$packageName.albumpicker.fileprovider" }
    }

    /** 只有录像预览页确认后的文件才可交给原相册。 */
    private val recorder = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { result ->
        val destination = outputUri
        val path = result.data?.getStringExtra(VideoRecorderConstants.PARAM_NAME_EDITED_FILE_PATH)
        if (result.resultCode == RESULT_OK && destination != null && !path.isNullOrBlank()) {
            output.copyVideo(path, destination)
        } else {
            finish()
        }
    }

    /** 摄像头由相册授权，改为应用内录像后录音权限由当前应用取得。 */
    private val microphonePermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        notice.dismiss()
        if (granted) startVideoRecorder() else finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val destination = outputUri
        if (destination == null) {
            finish()
            return
        }

        // 结果只有在完整写入后返回，相册可立刻使用预分配的地址读取视频和封面。
        output.result.observe(this) { copied ->
            if (copied) setResult(RESULT_OK, Intent().setData(destination))
            finish()
        }
        if (savedInstanceState == null) {
            notice.request(this, listOf(Manifest.permission.RECORD_AUDIO)) {
                microphonePermission.launch(Manifest.permission.RECORD_AUDIO)
            }
        } else if (savedInstanceState.getBoolean(STATE_COPYING) && !output.copyStarted) {
            // 进程重启后，没有原相册会话来继续接收正在复制的成片。
            finish()
        }
    }

    override fun onDestroy() {
        notice.dismiss()
        super.onDestroy()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_COPYING, output.copyStarted)
    }

    /// 相册录像只有视频模式，沿用相册原入口未设置录制时长的行为。
    private fun startVideoRecorder() {
        val config = VideoRecorderConfigInternal.getInstance()
        config.setConfig(VideoRecorderConfig(
            recordMode = RecordMode.VIDEO_ONLY,
            minDurationMs = 0,
            maxDurationMs = Int.MAX_VALUE,
        ))
        config.setThemeColor(ThemeState.shared.currentPrimaryColor)
        val intent = Intent(this, VideoRecorderActivity::class.java)
            .putExtra(VideoRecorderConstants.PARAM_NAME_RETURN_TO_ALBUM, true)
        recorder.launch(intent)
    }

    private companion object {
        /** 用于区分复制期间的界面重建和不会恢复内存任务的进程重启。 */
        const val STATE_COPYING = "albumVideoCopying"
    }
}

/// 在后台交接已确认的成片，界面重建时继续使用同一次写入和结果。
internal class AlbumVideoOutput(application: Application) : AndroidViewModel(application) {
    /** 此次交接的终态，只在写入完成或清理失败文件后发布。 */
    val result = MutableLiveData<Boolean>()

    /** 每个相册录像请求仅消费一次确认回调。 */
    var copyStarted = false
        private set

    /// 复制确认页交付的本地文件，失败时清理相册目标，避免留下可误选的残片。
    fun copyVideo(path: String, destination: Uri) {
        if (copyStarted) return
        copyStarted = true
        viewModelScope.launch {
            result.value = withContext(Dispatchers.IO) {
                val source = File(path)
                val resolver = getApplication<Application>().contentResolver
                try {
                    // 按流交接原视频，长录像也无需整段读入内存。
                    val bytes = source.inputStream().use { input ->
                        checkNotNull(resolver.openOutputStream(destination, "wt")).use { output ->
                            input.copyTo(output)
                        }
                    }
                    check(bytes > 0)
                    true
                } catch (error: Exception) {
                    Log.w("AlbumVideoCapture", "写入相册录像失败", error)
                    runCatching { resolver.delete(destination, null, null) }
                    false
                } finally {
                    // 原录像只供录制页预览，确认后由相册缓存接管成片。
                    source.delete()
                }
            }
        }
    }
}
