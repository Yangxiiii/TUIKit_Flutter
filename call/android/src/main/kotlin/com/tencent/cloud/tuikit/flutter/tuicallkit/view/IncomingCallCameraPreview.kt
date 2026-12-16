package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.Surface
import android.view.TextureView
import androidx.core.content.ContextCompat
import kotlin.math.abs
import kotlin.math.max

/** 管理可见的锁屏来电页上的本地前置预览，画面只交给当前 TextureView。 */
internal class IncomingCallCameraPreview(
    private val view: TextureView,
) : TextureView.SurfaceTextureListener {
    private val manager = view.context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
    private val displayManager = view.context.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
    private val handler = Handler(Looper.getMainLooper())

    /** 屏幕转过 180 度时纹理宽高可能不变，预览可见期间同时监听当前屏幕的变化。 */
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) {
            if (enabled && view.display?.displayId == displayId) active?.updateTransform()
        }
    }

    /** Activity 恢复或失去可见性时更新，阻止迟到的相机回调重新采集。 */
    private var enabled = false

    /** 机器占用、权限撤销等失败后保留头像，同一次显示期间不重复打开。 */
    private var unavailable = false

    /** 正在申请、预览或释放的会话；收到系统关闭回执前不能重开。 */
    private var active: Capture? = null

    /** 需要等待相机真正归还的接听或跳转动作。 */
    private val releaseCallbacks = mutableListOf<() -> Unit>()

    init {
        view.surfaceTextureListener = this
    }

    /** 有系统授权且预览表面可用时启动；资料刷新不会触发重复申请。 */
    fun start() {
        if (enabled) return
        enabled = true
        unavailable = false
        displayManager?.registerDisplayListener(displayListener, handler)
        openIfReady()
    }

    /** 立即撤下画面，等待系统释放设备后再执行需要接管相机的动作。 */
    fun stop(afterRelease: (() -> Unit)? = null) {
        if (enabled) displayManager?.unregisterDisplayListener(displayListener)
        enabled = false
        view.alpha = 0f
        afterRelease?.let(releaseCallbacks::add)
        val capture = active
        if (capture == null) notifyReleased() else capture.close()
    }

    @SuppressLint("MissingPermission")
    private fun openIfReady() {
        val surface = view.surfaceTexture ?: return
        val cameras = manager ?: return
        if (!enabled || unavailable || active != null || !view.isAvailable ||
            view.width == 0 || view.height == 0
        ) return
        // 锁屏仅使用已授予的权限；设备不可用时来电页继续展示头像。
        if (ContextCompat.checkSelfPermission(view.context, Manifest.permission.CAMERA) !=
            PackageManager.PERMISSION_GRANTED
        ) return

        try {
            val cameraId = cameras.cameraIdList.firstOrNull { id ->
                cameras.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_FRONT
            } ?: return
            val characteristics = cameras.getCameraCharacteristics(cameraId)
            val orientation = characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0
            val sizes = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?.getOutputSizes(SurfaceTexture::class.java).orEmpty()
            val size = sizes.filter { it.width <= 1920 && it.height <= 1080 }
                .minByOrNull { abs(it.width * it.height - 1280 * 720) }
                ?: sizes.minByOrNull { it.width * it.height }
                ?: return
            val capture = Capture(surface, size, orientation)
            active = capture
            cameras.openCamera(cameraId, capture, handler)
        } catch (_: Exception) {
            // 设备可能在权限检查后不可用，失败时释放这次申请并保留来电操作。
            unavailable = true
            active = null
            notifyReleased()
        }
    }

    /** 收到下一帧前保持头像可见，防止相机加载或失败时出现空白画面。 */
    override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {
        if (enabled && active?.isShowing(surface) == true) view.alpha = 1f
    }

    override fun onSurfaceTextureAvailable(surface: SurfaceTexture, width: Int, height: Int) = openIfReady()

    override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) {
        active?.updateTransform()
    }

    override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
        view.alpha = 0f
        active?.close()
        return true
    }

    private fun notifyReleased() {
        val pending = releaseCallbacks.toList()
        releaseCallbacks.clear()
        pending.forEach { it() }
    }

    /** 单次异步打开对应独立回调，避免旧 Surface 的回执使用下一次预览的资源。 */
    private inner class Capture(
        private val texture: SurfaceTexture,
        private val size: Size,
        private val sensorOrientation: Int,
    ) : CameraDevice.StateCallback() {
        /** 关闭可能发生在系统打开回执之前。 */
        private var closing = false
        private var device: CameraDevice? = null
        private var session: CameraCaptureSession? = null
        private var output: Surface? = null

        fun isShowing(surface: SurfaceTexture) = !closing && session != null && texture === surface

        override fun onOpened(camera: CameraDevice) {
            device = camera
            if (closing || !enabled || view.surfaceTexture !== texture) {
                close()
                return
            }
            try {
                // 唯一相机输出是页面纹理，接听前不会提交到通话引擎。
                texture.setDefaultBufferSize(size.width, size.height)
                val surface = Surface(texture).also { output = it }
                updateTransform()
                configure(camera, surface)
            } catch (_: Exception) {
                fail()
            }
        }

        @Suppress("DEPRECATION") // 兼容组件仍支持的 Android 5.0 相机会话接口。
        private fun configure(camera: CameraDevice, surface: Surface) {
            val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(surface)
            }.build()
            camera.createCaptureSession(listOf(surface), object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(configured: CameraCaptureSession) {
                    if (closing || !enabled || view.surfaceTexture !== texture) {
                        configured.close()
                        return
                    }
                    session = configured
                    try {
                        // 保留可绘制的纹理层，第一帧到达后才让它完全盖住头像。
                        view.alpha = 0.01f
                        configured.setRepeatingRequest(request, null, handler)
                    } catch (_: Exception) {
                        fail()
                    }
                }

                override fun onConfigureFailed(configured: CameraCaptureSession) {
                    configured.close()
                    fail()
                }
            }, handler)
        }

        /** 以纹理中心抵消屏幕方向变化，同时将画面等比铺满当前窗口。 */
        fun updateTransform() {
            val width = view.width.toFloat()
            val height = view.height.toFloat()
            if (width <= 0 || height <= 0) return
            val displayRotation = (view.display?.rotation ?: Surface.ROTATION_0) * 90
            val transform = IncomingPreviewTransform.calculate(
                width, height, size.width, size.height, sensorOrientation, displayRotation,
            )
            val centerX = width / 2f
            val centerY = height / 2f
            // Camera2 的纹理已旋转到设备默认方向并镜像前置画面，只补偿屏幕旋转。
            view.setTransform(Matrix().apply {
                setScale(transform.scaleX, transform.scaleY, centerX, centerY)
                postRotate(transform.rotationDegrees.toFloat(), centerX, centerY)
            })
        }

        override fun onDisconnected(camera: CameraDevice) {
            device = camera
            fail()
        }

        override fun onError(camera: CameraDevice, error: Int) {
            device = camera
            fail()
        }

        override fun onClosed(camera: CameraDevice) {
            output?.release()
            output = null
            if (active !== this) return
            active = null
            notifyReleased()
            openIfReady()
        }

        fun close() {
            closing = true
            session?.close()
            session = null
            device?.close()
            device = null
        }

        private fun fail() {
            if (active === this && !closing) {
                unavailable = true
                view.alpha = 0f
            }
            close()
        }
    }
}

/** 将 TextureView 默认拉伸的画面恢复为等比显示，统一计算屏幕转动后的中心裁切。 */
internal data class IncomingPreviewTransform(
    val scaleX: Float,
    val scaleY: Float,
    /** 在已处理传感器角度的纹理上追加的屏幕补偿角度。 */
    val rotationDegrees: Int,
) {
    companion object {
        /** 按传感器方向读取旋转后的纹理尺寸，缩放轴始终以屏幕旋转前的画面为准。 */
        fun calculate(
            viewWidth: Float,
            viewHeight: Float,
            bufferWidth: Int,
            bufferHeight: Int,
            sensorOrientation: Int,
            displayRotation: Int,
        ): IncomingPreviewTransform {
            val sensorSwapsDimensions = sensorOrientation % 180 != 0
            val textureWidth = if (sensorSwapsDimensions) bufferHeight else bufferWidth
            val textureHeight = if (sensorSwapsDimensions) bufferWidth else bufferHeight
            val displaySwapsDimensions = displayRotation % 180 != 0
            val previewWidth = if (displaySwapsDimensions) textureHeight else textureWidth
            val previewHeight = if (displaySwapsDimensions) textureWidth else textureHeight
            val coverScale = max(viewWidth / previewWidth, viewHeight / previewHeight)
            return IncomingPreviewTransform(
                scaleX = coverScale * textureWidth / viewWidth,
                scaleY = coverScale * textureHeight / viewHeight,
                rotationDegrees = -displayRotation,
            )
        }
    }
}
