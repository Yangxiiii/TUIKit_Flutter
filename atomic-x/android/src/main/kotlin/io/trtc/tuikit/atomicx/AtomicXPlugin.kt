package io.trtc.tuikit.atomicx

import android.app.Activity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.trtc.tuikit.atomicx.permission.Permission
import io.trtc.tuikit.atomicx.device_info.Device
import io.trtc.tuikit.atomicx.albumpicker.AtomicAlbumPickerPlugin
import io.trtc.tuikit.atomicx.imageuploader.AtomicImageUploaderPlugin

/** 绑定当前引擎的设备、权限和画中画能力，窗口重建时交接原生回调。 */
class AtomicXPlugin: FlutterPlugin, ActivityAware {
  /** 通话宿主只调整返回分发，画中画资格仍由当前引擎的通话状态决定。 */
  interface PipHost {
    /** 窗口绑定或资格改变时同步，解绑后恢复宿主原先的返回行为。 */
    fun onCallPipBackChanged(enabled: Boolean)
  }

  companion object {
      private const val TAG = "AtomicXPlugin"
  }

  private var permission: Permission? = null
  private var device: Device? = null
  /** 每个引擎独享，避免预热引擎接收前台通话事件。 */
  private var pipManager: PictureInPictureManager? = null
  private var albumPickerPlugin: AtomicAlbumPickerPlugin? = null
  private var imageUploaderPlugin: AtomicImageUploaderPlugin? = null

  override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
    permission = Permission(flutterPluginBinding)
    device = Device(flutterPluginBinding)
    pipManager = PictureInPictureManager(flutterPluginBinding)
    albumPickerPlugin = AtomicAlbumPickerPlugin(flutterPluginBinding)
    imageUploaderPlugin = AtomicImageUploaderPlugin(flutterPluginBinding)
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    permission?.dispose()
    permission = null
    pipManager?.dispose()
    pipManager = null
    albumPickerPlugin?.dispose()
    albumPickerPlugin = null
    imageUploaderPlugin?.dispose()
    imageUploaderPlugin = null
    device?.dispose()
    device = null
  }

  /** 主窗口没有可退页面时尝试进入画中画，返回真表示宿主应保留当前窗口。 */
  fun onHostBack(host: Activity): Boolean = pipManager?.onHostBack(host) == true

  /** 转交主窗口的主动离开事件，旧版 Android 需要显式发起画中画。 */
  fun onHostLeaving(host: Activity) {
    pipManager?.onHostLeaving(host)
  }

  /** 只有当前引擎实际绑定的窗口可以触发通话布局切换。 */
  fun onHostPipChanged(host: Activity, inPip: Boolean) {
    pipManager?.onModeChanged(host, inPip)
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    pipManager?.attachToActivity(binding.activity)
    permission?.onAttachedToActivity(binding)
    albumPickerPlugin?.attachActivity(binding)
    imageUploaderPlugin?.onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivityForConfigChanges() {
    pipManager?.updateActivity(null)
    permission?.onDetachedFromActivityForConfigChanges()
    albumPickerPlugin?.detachActivity()
    imageUploaderPlugin?.onDetachedFromActivityForConfigChanges()
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    pipManager?.updateActivity(binding.activity)
    permission?.onReattachedToActivityForConfigChanges(binding)
    albumPickerPlugin?.attachActivity(binding)
    imageUploaderPlugin?.onReattachedToActivityForConfigChanges(binding)
  }

  override fun onDetachedFromActivity() {
    pipManager?.detachFromActivity()
    permission?.onDetachedFromActivity()
    albumPickerPlugin?.detachActivity(permanent = true)
    imageUploaderPlugin?.onDetachedFromActivity()
  }
}
