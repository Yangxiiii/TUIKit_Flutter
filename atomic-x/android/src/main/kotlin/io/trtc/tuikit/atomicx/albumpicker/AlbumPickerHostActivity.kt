package io.trtc.tuikit.atomicx.albumpicker

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Bundle
import android.provider.MediaStore
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.children
import io.trtc.tuikit.albumpickercore.api.AlbumPickerMediaGridView
import io.trtc.tuikit.albumpickercore.api.AlbumPickerMediaType
import io.trtc.tuikit.albumpickercore.api.AlbumPickerStore
import io.trtc.tuikit.albumpickercore.api.AlbumMediaModel
import io.trtc.tuikit.albumpickercore.api.CompressQuality
import io.trtc.tuikit.albumpickercore.api.ImageEditView

/// 承载腾讯相册界面，协调图片编辑色板、录像预览时长及确认时的原件导出。
class AlbumPickerHostActivity : AppCompatActivity() {

    companion object {
        private const val TAG = "AlbumPickerHostActivity"
        /** 仅在同一个应用内查找聊天录像组件，Atomic X 可继续独立使用。 */
        private const val ACTION_CAPTURE_ALBUM_VIDEO = "io.trtc.tuikit.action.CAPTURE_ALBUM_VIDEO"
        /** 应用内录像页成功交接文件时可附带的毫秒时长，旧版回包不含此项。 */
        private const val EXTRA_DURATION_MS = "io.trtc.tuikit.extra.ALBUM_VIDEO_DURATION_MS"
        /** 仅供当前相册的确认与导出回调使用，宿主销毁时解除绑定。 */
        var currentInstance: AlbumPickerHostActivity? = null
    }

    private var pickerView: AlbumPickerView? = null
    /** 摄像头权限回调仅作用于发起拍照的当前相册窗口。 */
    private var cameraPermission: AlbumCameraPermission? = null
    /** 等 SDK 的原生网格挂载完后替换拍照回调。 */
    private var gridObserver: ViewTreeObserver.OnGlobalLayoutListener? = null

    /** 相册网格、预览和权限提示共用窗口字号，其他配置继续由系统和主题管理。 */
    override fun attachBaseContext(newBase: Context) {
        val fontConfig = Configuration().apply { fontScale = 1f }
        super.attachBaseContext(newBase.createConfigurationContext(fontConfig))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        currentInstance = this

        val config = AlbumPickerHandler.pendingConfig
        val theme = AlbumPickerHandler.pendingTheme ?: AlbumPickerTheme()
        val listener = AlbumPickerHandler.pendingListener

        if (config == null || listener == null) {
            Log.e(TAG, "Missing config or listener, finishing activity")
            finish()
            return
        }

        val picker = AlbumPickerView(this)
        pickerView = picker
        setContentView(picker)
        picker.initialize(config = config, theme = theme, listener = listener)
        // 1.0.0.9 初始化时依次挂载网格页和预览页，两种样式均在预览页直接添加编辑器。
        val preview = picker.getChildAt(1) as? ViewGroup
        preview?.setOnHierarchyChangeListener(object : ViewGroup.OnHierarchyChangeListener {
            override fun onChildViewAdded(parent: View, child: View) {
                // 每次打开都创建新的编辑器，选色状态只跟随当前图片。
                if (child is ImageEditView) AlbumPreviewBrushPalette(child)
            }

            override fun onChildViewRemoved(parent: View, child: View) = Unit
        })
        AlbumPickerHandler.pendingCameraPrompt?.takeIf { config.showsCameraItem }
            ?.let { installCameraPermission(picker, it) }
    }

    /// 保留 SDK 的录像请求编号和输出地址，让应用内成片仍由原相册回调接收。
    @Suppress("OVERRIDE_DEPRECATION", "DEPRECATION")
    override fun startActivityForResult(intent: Intent, requestCode: Int, options: Bundle?) {
        if (intent.action == MediaStore.ACTION_VIDEO_CAPTURE && intent.hasExtra(MediaStore.EXTRA_OUTPUT)) {
            // 仅改派相册录像，保留 SDK 对拍照、选集与相机权限的处理。
            val inAppCapture = Intent(intent)
                .setComponent(null)
                .setAction(ACTION_CAPTURE_ALBUM_VIDEO)
                .setPackage(packageName)
            val recorder = inAppCapture.resolveActivity(packageManager)
            if (recorder != null) {
                super.startActivityForResult(inAppCapture.setComponent(recorder), requestCode, options)
                return
            }
        }
        super.startActivityForResult(intent, requestCode, options)
    }

    /// 在相册接收成片后补齐预览时长，保留取消、拍照和旧版录像的原有结果处理。
    @Suppress("OVERRIDE_DEPRECATION", "DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // 相册 SDK 在结果分发期间同步追加新录像并打开预览，必须先让它建立选集。
        super.onActivityResult(requestCode, resultCode, data)
        if (resultCode != RESULT_OK || data == null) return
        val uri = data.data ?: return
        val durationMs = data.getIntExtra(EXTRA_DURATION_MS, 0)
        if (durationMs > 0) pickerStore()?.restoreCapturedVideoDuration(uri, durationMs)
    }

    /** 透传其他网格操作，继续由 SDK 负责相机选项和拍摄结果交付。 */
    private fun installCameraPermission(picker: AlbumPickerView, copy: Map<String, String>) {
        val permission = AlbumCameraPermission(this, copy)
        cameraPermission = permission
        gridObserver = ViewTreeObserver.OnGlobalLayoutListener {
            val grid = findMediaGrid(picker) ?: return@OnGlobalLayoutListener
            removeGridObserver()
            permission.intercept(grid)
        }.also(picker.viewTreeObserver::addOnGlobalLayoutListener)
    }

    private fun findMediaGrid(view: View): AlbumPickerMediaGridView? = when (view) {
        is AlbumPickerMediaGridView -> view
        is ViewGroup -> view.children.firstNotNullOfOrNull(::findMediaGrid)
        else -> null
    }

    private fun removeGridObserver() {
        gridObserver?.let { pickerView?.viewTreeObserver?.removeOnGlobalLayoutListener(it) }
        gridObserver = null
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        cameraPermission?.onPermissionResult(requestCode, grantResults)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) cameraPermission?.onPermissionWindowShown()
    }

    /// 腾讯当前回调未公开勾选状态；读取其主视图持有的 Store，SDK 变更时由导出大小兜底。
    internal fun isSendingOriginal(): Boolean? = pickerStore()?.state?.isOriginalSelected?.value

    /// 1.0.0.9 先回调确认再读取选集进行编码，将确定直出的条目移交给桥接层。
    internal fun detachPreflightOriginals(limit: Long): Map<Uri, String> {
        val store = pickerStore() ?: return emptyMap()
        if (limit <= 0 || store.state.isOriginalSelected.value) return emptyMap()
        val shortEdge = if (store.config.compressQuality == CompressQuality.HIGH) 1440 else 1080
        val selected = store.state.selectedMedias.value
        val (originals, standard) = selected.partition { shouldKeepOriginal(it.media, limit, shortEdge) }
        if (originals.isEmpty()) return emptyMap()
        store.updateSelectedMedias(standard)
        return originals.associate { it.media.uri to it.media.mediaName }
    }

    /// 只对尺寸可读的 JPEG 和时长已知的视频预判，编辑稿仍由 SDK 导出。
    private fun shouldKeepOriginal(media: AlbumMediaModel, limit: Long, shortEdge: Int): Boolean {
        if (media.size <= limit || media.editedBitmap != null) return false
        val sourceSize = media.size.toDouble()
        if (media.type == AlbumPickerMediaType.VIDEO) {
            // 以低码率和原件减半估算，短视频继续压缩。
            return minOf(sourceSize / 2, media.duration * 125.0) > limit
        }
        val extension = media.mediaName.substringAfterLast('.', "").lowercase()
        if (sourceSize / 4 <= limit || (extension != "jpg" && extension != "jpeg")) return false
        // 查询图库已有的尺寸，按目标短边缩小并预留四倍压缩空间，不在确认时解码图片。
        val fields = arrayOf(
            MediaStore.MediaColumns.WIDTH, MediaStore.MediaColumns.HEIGHT, MediaStore.MediaColumns.MIME_TYPE,
        )
        return runCatching {
            contentResolver.query(media.uri, fields, null, null, null)?.use { metadata ->
                if (!metadata.moveToFirst() || metadata.getString(2) != "image/jpeg") return@use false
                val pixels = minOf(metadata.getInt(0), metadata.getInt(1))
                if (pixels <= 0) return@use false
                val scale = minOf(1.0, shortEdge.toDouble() / pixels)
                sourceSize * scale * scale / 4 > limit
            } ?: false
        }.getOrDefault(false)
    }

    /// 复用主视图的 Store，避免创建第二套选中状态。
    private fun pickerStore(): AlbumPickerStore? {
        val mainView = pickerView?.getChildAt(0) ?: return null
        return runCatching {
            val field = mainView.javaClass.declaredFields
                .singleOrNull { it.type == AlbumPickerStore::class.java }
                ?: return@runCatching null
            field.isAccessible = true
            field.get(mainView) as? AlbumPickerStore
        }.getOrNull()
    }

    override fun onDestroy() {
        removeGridObserver()
        cameraPermission?.dispose()
        cameraPermission = null
        super.onDestroy()
        if (currentInstance == this) {
            currentInstance = null
        }
        AlbumPickerHandler.cleanup()
    }
}

/// 相册 SDK 在导出前未填入录像时长。只修正本次回传且仍在预览的选中视频。
internal fun AlbumPickerStore.restoreCapturedVideoDuration(uri: Uri, durationMs: Int) {
    val video = state.currentPreviewMedia.value ?: return
    if (durationMs <= 0 || video.uri != uri || video.type != AlbumPickerMediaType.VIDEO || video.duration > 0) return
    val selected = state.selectedMedias.value
    val index = selected.indexOfFirst { it.media == video }
    if (index < 0) return

    // 缩略条观察选集，翻页使用预览列表。原地改字段不会触发状态通知，需保留顺序并替换同一条目。
    val updated = video.copy(duration = durationMs)
    val items = selected.toMutableList()
    items[index] = selected[index].copy(media = updated)
    updateSelectedMedias(items)
    updateCurrentPreviewMedia(updated)
    updatePreviewMedias(state.previewMedias.value.map { if (it == video) updated else it })
}
