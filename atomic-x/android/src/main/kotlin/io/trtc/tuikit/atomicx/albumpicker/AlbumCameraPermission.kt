package io.trtc.tuikit.atomicx.albumpicker

import android.Manifest
import android.app.Dialog
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.Typeface
import android.net.Uri
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.zhongde.app_platform.AndroidPermissionNotice
import io.trtc.tuikit.albumpickercore.api.AlbumPickerMediaGridView
import io.trtc.tuikit.atomicx.permission.PermissionHandler
import kotlin.math.roundToInt

/** 从原生相册请求摄像头权限，获得授权后继续处理原来那次点击。 */
internal class AlbumCameraPermission(
    private val activity: AlbumPickerHostActivity,
    private val prompt: Map<String, String>,
) {
    /** 请求和设置引导期间仅保留一次拍照操作。 */
    private var onGranted: (() -> Unit)? = null
    /** 持有当前窗口的设置提示，离开相册时主动关闭。 */
    private var settingsDialog: Dialog? = null
    /** 原生相册覆盖 Flutter 窗口，说明需挂在当前相册上。 */
    private val notice = AndroidPermissionNotice()

    /** 权限窗口会接管当前窗口的焦点，用于识别旧版本已拒绝且没有应用历史的情况。 */
    private var permissionWindowShown = false

    /** Android SDK 没有公开 setter，只替换当前网格的监听器，其他行为仍由原监听器处理。 */
    fun intercept(grid: AlbumPickerMediaGridView) {
        try {
            val field = AlbumPickerMediaGridView::class.java.getDeclaredField("listener")
            field.isAccessible = true
            val original = field.get(grid) as? AlbumPickerMediaGridView.Listener ?: return
            field.set(grid, object : AlbumPickerMediaGridView.Listener by original {
                override fun onCameraClick() = request { original.onCameraClick() }
            })
        } catch (error: Exception) {
            Log.w("AlbumCameraPermission", "Unable to intercept the album camera", error)
        }
    }

    /** 已授权时直接进入拍摄，只有实际申请时才在相册顶部显示说明。 */
    private fun request(launch: () -> Unit) {
        if (onGranted != null || settingsDialog != null || activity.isFinishing) return
        if (ContextCompat.checkSelfPermission(activity, CAMERA) == PackageManager.PERMISSION_GRANTED) {
            launch()
            return
        }
        permissionWindowShown = false
        onGranted = launch
        try {
            notice.request(activity, listOf(CAMERA)) {
                ActivityCompat.requestPermissions(activity, arrayOf(CAMERA), REQUEST_CODE)
            }
        } catch (error: RuntimeException) {
            onGranted = null
            throw error
        }
    }

    /** 在系统请求尚未返回时，记录原生权限窗口接管了焦点。 */
    fun onPermissionWindowShown() {
        if (onGranted != null) permissionWindowShown = true
    }

    /** 只消费相册发出的系统请求，用户在设置开启后可直接重试原按钮。 */
    fun onPermissionResult(requestCode: Int, grants: IntArray) {
        if (requestCode != REQUEST_CODE) return
        notice.dismiss()
        val launch = onGranted ?: return
        onGranted = null
        val status = grants.firstOrNull() ?: return
        PermissionHandler.markCameraRequested(activity)
        if (activity.isFinishing || activity.isDestroyed) return
        if (status == PackageManager.PERMISSION_GRANTED) {
            launch()
        } else if (!permissionWindowShown &&
            !ActivityCompat.shouldShowRequestPermissionRationale(activity, CAMERA)
        ) {
            showSettingsPrompt()
        }
    }

    /** 相册退出后清空迟到的系统回包，并释放原生弹窗窗口。 */
    fun dispose() {
        notice.dismiss()
        onGranted = null
        settingsDialog?.dismiss()
    }

    /** 在相册窗口内使用 Flutter 下发的主题绘制圆角弹窗，保留选图状态。 */
    private fun showSettingsPrompt() {
        val dialog = Dialog(activity)
        settingsDialog = dialog
        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = rounded("surface", 32)
            setPadding(dp(16), dp(24), dp(16), dp(16))
        }
        card.addView(label("title", 16).apply { setTypeface(typeface, Typeface.BOLD) })
        card.addView(label("message", 14).apply { setPadding(dp(8), dp(20), dp(8), dp(24)) })
        val actions = LinearLayout(activity)
        actions.addView(button("cancel", "secondary", "secondaryText") { dialog.dismiss() },
            LinearLayout.LayoutParams(0, dp(42), 1f))
        actions.addView(button("confirm", "primary", "primaryText") {
            dialog.dismiss()
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", activity.packageName, null))
            runCatching { activity.startActivity(intent) }.onFailure {
                Log.w("AlbumCameraPermission", "Unable to open camera settings", it)
            }
        }, LinearLayout.LayoutParams(0, dp(42), 1f).apply { marginStart = dp(10) })
        card.addView(actions, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(42)))
        dialog.setContentView(card)
        dialog.setCanceledOnTouchOutside(false)
        dialog.setOnDismissListener { settingsDialog = null }
        dialog.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            setDimAmount(Color.alpha(color("scrim")) / 255f)
        }
        dialog.show()
        val width = activity.resources.displayMetrics.widthPixels - dp(32)
        dialog.window?.setLayout(minOf(dp(300), width), ViewGroup.LayoutParams.WRAP_CONTENT)
    }

    private fun label(key: String, size: Int) = TextView(activity).apply {
        text = prompt[key]
        textSize = size.toFloat()
        gravity = Gravity.CENTER
        setTextColor(color("foreground"))
    }

    private fun button(key: String, fill: String, textColor: String, click: () -> Unit) =
        Button(activity).apply {
            text = prompt[key]
            textSize = 16f
            isAllCaps = false
            background = rounded(fill, 40)
            backgroundTintList = null
            setTextColor(color(textColor))
            setPadding(0, 0, 0, 0)
            setOnClickListener { click() }
        }

    private fun rounded(key: String, radius: Int) = GradientDrawable().apply {
        setColor(color(key))
        cornerRadius = dp(radius).toFloat()
    }

    private fun color(key: String) = Color.parseColor(prompt.getValue(key))

    private fun dp(value: Int) = (value * activity.resources.displayMetrics.density).roundToInt()

    private companion object {
        const val CAMERA = Manifest.permission.CAMERA
        /** 避开 Flutter 插件和 SDK 相册各自的系统权限回调编号。 */
        const val REQUEST_CODE = 9463
    }
}
