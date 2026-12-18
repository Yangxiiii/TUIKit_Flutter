package io.trtc.tuikit.atomicx.albumpicker

import android.graphics.Color
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.os.Build
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import androidx.core.content.ContextCompat
import androidx.core.view.children
import io.trtc.tuikit.atomicx.R as AtomicR
import io.trtc.tuikit.albumpickercore.R
import io.trtc.tuikit.albumpickercore.api.ImageEditView
import kotlin.math.roundToInt

/** 为相册选图与独立预览适配 SDK 的画笔色板与文字面板，沿用原生输入及选色回调。 */
internal class AlbumPreviewBrushPalette(private val editor: ImageEditView) :
    View.OnAttachStateChangeListener, ViewTreeObserver.OnPreDrawListener {
    private val sdkColors = editor.resources.getIntArray(R.array.album_picker_edit_palette_colors).toList()
    private val red = ContextCompat.getColor(editor.context, R.color.album_picker_edit_palette_red)
    private val padding = Rect()
    private val textPalette = AlbumPreviewTextPalette(sdkColors, red)

    /** 画笔栏在切换工具时会重建，新实例恢复本次编辑最后选用的颜色。 */
    private var selectedColor = red
    private var palette: LinearLayout? = null
    private var swatches: Map<Int, View> = emptyMap()

    init {
        if (red in sdkColors && sdkColors.toSet().size == sdkColors.size) {
            editor.addOnAttachStateChangeListener(this)
            // 相册的子视图回调发生在挂载后，独立预览则在挂载前创建适配器。
            if (editor.isAttachedToWindow) editor.viewTreeObserver.addOnPreDrawListener(this)
        }
    }

    override fun onViewAttachedToWindow(view: View) {
        view.viewTreeObserver.addOnPreDrawListener(this)
    }

    override fun onViewDetachedFromWindow(view: View) {
        view.viewTreeObserver.removeOnPreDrawListener(this)
    }

    override fun onPreDraw(): Boolean {
        val textReady = textPalette.applyTo(editor)
        val row = findPalette()
        if (row == null || row === palette) {
            rememberSelectedColor()
        } else {
            // 色块与 SDK 色表逐一对应。移动视图仍保留原点击回调，选中态和笔迹一起更新。
            swatches = sdkColors.zip(row.children.toList()).toMap()
            val redSwatch = swatches.getValue(red)
            if (redSwatch.id == View.NO_ID) redSwatch.id = AtomicR.id.album_preview_brush_color_red
            palette = row
            if (row.getChildAt(0) !== redSwatch) {
                row.removeView(redSwatch)
                row.addView(redSwatch, 0)
                row.requestLayout()
            }
            swatches.getValue(selectedColor).performClick()
            // 等色块重新布局后再显示，避免先绘出 SDK 的默认顺序和白色选中态。
            return false
        }
        return textReady
    }

    /** 只匹配当前画笔栏的横向色块列表，跳过文字、马赛克和正在退场的旧栏。 */
    private fun findPalette(): LinearLayout? {
        return editor.children.toList().asReversed().asSequence()
            .filterIsInstance<LinearLayout>()
            .flatMap { it.children.filterIsInstance<HorizontalScrollView>() }
            .mapNotNull { it.getChildAt(0) as? LinearLayout }
            .firstOrNull { row ->
                row.childCount == sdkColors.size &&
                    row.children.all { it.isClickable && it.background is InsetDrawable }
            }
    }

    /** 该版本 SDK 用更小的内边距放大选中色块，橡皮擦模式各色块内边距相同。 */
    private fun rememberSelectedColor() {
        var smallestInset = Int.MAX_VALUE
        var colorAtSmallestInset: Int? = null
        for ((color, swatch) in swatches) {
            swatch.background.getPadding(padding)
            when {
                padding.left < smallestInset -> {
                    smallestInset = padding.left
                    colorAtSmallestInset = color
                }
                padding.left == smallestInset -> colorAtSmallestInset = null
            }
        }
        colorAtSmallestInset?.let { selectedColor = it }
    }
}

/** 仅在当前版本 SDK 的文字面板可见时调整光标与色板。 */
private class AlbumPreviewTextPalette(private val colors: List<Int>, private val red: Int) {
    /** 同一个输入框会重复显示，每次进入面板重新核对光标设置。 */
    private var visibleInput: EditText? = null

    /** 色板首次布局可能晚于输入框，只在新建空白文本时补上红色默认值。 */
    private var awaitingDefaultColor = false

    /** SDK 按色表顺序新建色块，按原视图身份区分重排前后的行。 */
    private var redSwatch: View? = null

    /** 首次打开时配置光标和选色，尺寸或色块顺序变化后等待布局再绘制。 */
    fun applyTo(editor: ImageEditView): Boolean {
        val panel = editor.children.filterIsInstance<FrameLayout>()
            .firstOrNull { it.isShown && it.children.any { child -> child is EditText } }
        if (panel == null) {
            visibleInput = null
            awaitingDefaultColor = false
            return true
        }
        val input = panel.children.filterIsInstance<EditText>().singleOrNull() ?: return true
        val cursorReady = if (visibleInput !== input) {
            visibleInput = input
            awaitingDefaultColor = input.text.isEmpty()
            configureCursor(input)
        } else {
            true
        }

        return reorderPalette(panel, input) && cursorReady
    }

    /** 空框的最小宽度包含两侧内边距，确保系统裁剪区域能完整绘制光标。 */
    private fun configureCursor(input: EditText): Boolean {
        val density = input.resources.displayMetrics.density
        val caretWidth = (2 * density).roundToInt().coerceAtLeast(1)
        val minimumWidth = input.compoundPaddingLeft + input.compoundPaddingRight +
            (16 * density).roundToInt().coerceAtLeast(caretWidth * 4)
        val needsLayout = input.minWidth < minimumWidth
        if (needsLayout) input.minWidth = minimumWidth

        // 沿用 SDK 恢复的文字选区和输入法组合状态，只配置光标的绘制。
        input.isCursorVisible = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            input.textCursorDrawable = GradientDrawable().apply {
                setColor(Color.rgb(20, 121, 251))
                setSize(caretWidth, caretWidth)
            }
        }
        if (input.id == View.NO_ID) input.id = AtomicR.id.album_preview_text_input
        return !needsLayout
    }

    /** 使用 SDK 的同一色块回调同步选中态和实际文字颜色。 */
    private fun reorderPalette(panel: FrameLayout, input: EditText): Boolean {
        // 文字输入框与色板必须同属一个 SDK 面板，结构变化时让原生控件自行处理。
        val row = panel.visibleDescendants().filterIsInstance<HorizontalScrollView>()
            .mapNotNull { it.getChildAt(0) as? LinearLayout }
            .singleOrNull {
                it.childCount == colors.size &&
                    it.children.all { view -> view.isClickable && view.background is InsetDrawable }
            } ?: return true
        val swatch = redSwatch?.takeIf { it.parent === row }
            ?: row.getChildAt(colors.indexOf(red)).also { redSwatch = it }
            ?: return true
        if (swatch.id == View.NO_ID) swatch.id = AtomicR.id.album_preview_text_color_red
        val reordered = row.getChildAt(0) !== swatch
        if (reordered) {
            row.removeView(swatch)
            row.addView(swatch, 0)
        }
        if (awaitingDefaultColor) {
            awaitingDefaultColor = false
            if (input.text.isEmpty()) swatch.performClick()
        }
        return !reordered
    }

    /** 只查找当前可见面板里的色板，跳过 SDK 隐藏的其他工具。 */
    private fun ViewGroup.visibleDescendants(): Sequence<View> = sequence {
        for (child in children) {
            if (!child.isShown) continue
            yield(child)
            if (child is ViewGroup) yieldAll(child.visibleDescendants())
        }
    }
}
