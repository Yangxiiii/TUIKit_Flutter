package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.Space
import android.widget.TextView
import androidx.core.content.ContextCompat
import com.tencent.cloud.tuikit.flutter.tuicallkit.R
import com.tencent.cloud.tuikit.flutter.tuicallkit.callCameraFacingCount
import kotlin.math.roundToInt

/** Android 锁屏展示区分一对一、真实群聊和临时多人，旧消息仍可使用多人标记。 */
internal enum class LockedCallKind(val wireName: String) {
    SINGLE("single"),
    GROUP("group"),
    TEMPORARY_MULTI("temporaryMulti");

    companion object {
        fun fromWire(value: String?, multi: Boolean): LockedCallKind =
            entries.firstOrNull { it.wireName == value } ?: if (multi) TEMPORARY_MULTI else SINGLE
    }
}

/** 设备状态和开启资格由同一 SDK 场次提供，页面只保存按钮的提交进度。 */
internal data class LockedCallControlState(
    val microphoneOn: Boolean,
    val microphoneEnabled: Boolean,
    val speakerOn: Boolean,
    val cameraOn: Boolean,
    val cameraEnabled: Boolean,
    val remoteCameraOn: Boolean,
)

/** 锁屏接通区按 OA 的单聊和多人布局排列本人设备按钮，复用原来的红色挂断按钮。 */
internal class LockedCallControls(
    private val container: LinearLayout,
    private val end: View,
    private val onDevice: (String) -> Unit,
) {
    private val context: Context = container.context
    private data class Button(val icon: ImageButton, val label: TextView)
    private val buttons = mutableMapOf<String, Button>()

    /** 通道回包前保持原状态图标，并阻止同一设备的重复操作。 */
    private val pending = mutableSetOf<String>()

    /** 视频单聊和所有多人采用两排按钮，语音单聊使用一排。 */
    private var layout: Pair<Boolean, Boolean>? = null

    /** 最近一次来自 SDK 的设备快照。 */
    private var state: LockedCallControlState? = null

    /** 只有同时存在前后置摄像头时才允许翻转。查询失败时保留其他操作。 */
    private val canFlip by lazy { runCatching { callCameraFacingCount(context) > 1 }.getOrDefault(false) }

    /** 同场设备更新只改状态，保留原挂断按钮与待处理点击。 */
    fun show(video: Boolean, multi: Boolean) {
        val next = video to multi
        if (layout != next) {
            layout = next
            (end.parent as? ViewGroup)?.removeView(end)
            container.removeAllViews()
            buttons.clear()
            val microphone = button("microphone")
            val speaker = button("speaker")
            // 视频或多人将采集设备放在首排，挂断独占第二排中间槽位。
            if (video || multi) {
                container.addView(row(microphone, speaker, button("camera")))
                // 空列只分配行宽，避免占用资料区的剩余高度并将按钮顶到上方。
                container.addView(row(Space(context), end, button("flip")).apply {
                    (layoutParams as LinearLayout.LayoutParams).topMargin = dp(18)
                })
            } else {
                container.addView(row(microphone, end, speaker))
            }
        }
        container.visibility = View.VISIBLE
        render()
    }

    fun update(next: LockedCallControlState?) {
        state = next
        render()
    }

    fun complete(action: String) {
        pending.remove(action)
        render()
    }

    private fun row(vararg items: View) = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        for (item in items) addView(item, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
    }

    private fun button(action: String): View = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        val icon = ImageButton(context).apply {
            val selectable = android.util.TypedValue()
            context.theme.resolveAttribute(android.R.attr.selectableItemBackgroundBorderless, selectable, true)
            setBackgroundResource(selectable.resourceId)
            setPadding(0, 0, 0, 0)
            scaleType = android.widget.ImageView.ScaleType.FIT_CENTER
            setOnClickListener {
                if (pending.add(action)) {
                    render()
                    onDevice(action)
                }
            }
        }
        val label = TextView(context).apply {
            setTextColor(ContextCompat.getColor(context, R.color.tuicallkit_locked_call_text))
            textSize = 14f
            gravity = Gravity.CENTER
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            setOnClickListener { if (icon.isEnabled) icon.performClick() }
        }
        addView(icon, LinearLayout.LayoutParams(dp(64), dp(64)))
        addView(label, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(12)
        })
        buttons[action] = Button(icon, label)
    }

    /** 关闭仍以引擎状态为准，开启同时受会控和已有系统授权约束。 */
    private fun render() {
        val facts = state
        val micOn = facts?.microphoneOn == true
        val speakerOn = facts?.speakerOn == true
        val cameraOn = facts?.cameraOn == true
        updateButton("microphone", if (micOn) "mute.png" else "mute_on.png",
            if (micOn) R.string.tuicallkit_locked_mic_on else R.string.tuicallkit_locked_mic_off,
            facts?.microphoneEnabled == true && (micOn || granted(Manifest.permission.RECORD_AUDIO)))
        updateButton("speaker", if (speakerOn) "handsfree_on.png" else "handsfree.png",
            if (speakerOn) R.string.tuicallkit_locked_speaker_on else R.string.tuicallkit_locked_speaker_off,
            facts != null)
        updateButton("camera", if (cameraOn) "camera_on.png" else "camera_off.png",
            if (cameraOn) R.string.tuicallkit_locked_camera_on else R.string.tuicallkit_locked_camera_off,
            facts?.cameraEnabled == true && "flip" !in pending && (cameraOn || granted(Manifest.permission.CAMERA)))
        val flipAvailable = facts?.cameraEnabled == true && cameraOn && "camera" !in pending && canFlip
        updateButton("flip", "switch_camera_group.png", R.string.tuicallkit_locked_flip, flipAvailable)
    }

    private fun granted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    private fun updateButton(action: String, asset: String, labelId: Int, available: Boolean) {
        val button = buttons[action] ?: return
        val label = context.getString(labelId)
        if (button.icon.tag != asset) {
            // 使用 OA 通话页已打包的同一图片，原生窗口无需再复制一份资源。
            button.icon.setImageBitmap(OaCallArtwork.load(context, asset))
            button.icon.tag = asset
        }
        val enabled = available && action !in pending
        button.icon.isEnabled = enabled
        button.icon.alpha = if (enabled) 1f else 0.45f
        button.icon.contentDescription = label
        button.label.text = label
        button.label.isEnabled = enabled
    }

    private fun dp(value: Int) = (context.resources.displayMetrics.density * value).roundToInt()
}
