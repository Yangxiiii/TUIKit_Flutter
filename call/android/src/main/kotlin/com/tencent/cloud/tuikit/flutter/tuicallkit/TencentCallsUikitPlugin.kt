package com.tencent.cloud.tuikit.flutter.tuicallkit
import android.app.KeyguardManager
import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.tencent.cloud.tuikit.flutter.tuicallkit.view.NotificationView
import com.tencent.cloud.tuikit.flutter.tuicallkit.utils.CallingVibrator
import com.tencent.qcloud.tuicore.TUIConstants
import com.tencent.qcloud.tuicore.TUICore
import com.trtc.tuikit.common.foregroundservice.AudioForegroundService
import com.trtc.tuikit.common.foregroundservice.VideoForegroundService
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler

/** 提供通话原生窗口、前台服务、设备能力和系统电话状态。 */
class TencentCallsUikitPlugin: FlutterPlugin, MethodCallHandler {
  private lateinit var channel : MethodChannel
  private lateinit var appContext: Context
  private lateinit var callingVibrator: CallingVibrator

  /** 插件引擎与通话共用音频服务，解绑时归还本插件申请的设备路由。 */
  private lateinit var callAudioOutput: CallAudioOutput
  /** 引擎解绑时取消设备变更回调，避免向旧 Flutter 页面发送事件。 */
  private lateinit var callAudioEvents: EventChannel
  /** 主叫拨号音与通话设备共用通信路由，解绑时停止播放。 */
  private val dialingTone = CallDialingTone()

  /** 在主线程读取系统音频模式并向 Flutter 上报。 */
  private val phoneAudioHandler = Handler(Looper.getMainLooper())

  /** 监听只服务已接通的语音场次；结束或换场时作废。 */
  private var phoneObservedCallId: String? = null

  /** 系统电话接通及其重定向模式都可触发；响铃和应用 VoIP 模式继续监听。 */
  private val phoneAudioCheck = object : Runnable {
    override fun run() {
      val callId = phoneObservedCallId ?: return
      val audio = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
      val mode = audio.mode
      if (mode == AudioManager.MODE_IN_CALL ||
        (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && mode == AudioManager.MODE_CALL_REDIRECT)) {
        channel.invokeMethod("systemPhoneConnected", callId)
        return
      }
      phoneAudioHandler.postDelayed(this, 500)
    }
  }

  override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
    channel = MethodChannel(flutterPluginBinding.binaryMessenger, "tencent_calls_uikit")
    channel.setMethodCallHandler(this)
    appContext = flutterPluginBinding.applicationContext
    callingVibrator = CallingVibrator(appContext)
    callAudioOutput = CallAudioOutput(appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager)
    callAudioEvents = EventChannel(flutterPluginBinding.binaryMessenger, "tencent_calls_uikit/audio_outputs")
    callAudioEvents.setStreamHandler(callAudioOutput)
    Companion.channel = channel
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    observeSystemPhoneDuring(null)
    dialingTone.stop()
    callAudioOutput.onCancel(null)
    callAudioEvents.setStreamHandler(null)
    runCatching { callAudioOutput.release() }
    channel.setMethodCallHandler(null)
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "getCallAudioOutputs", "selectCallAudioOutput", "releaseCallAudioOutput" -> handleAudioOutput(call, result)
      "playCallDialingTone" -> playDialingTone(call, result)
      "stopCallDialingTone" -> {
        dialingTone.stop()
        result.success(null)
      }
      "getCameraCount" -> getCameraCount(result)
      "openNotificationView" -> openNotificationView(call, result)
      "closeNotificationView" -> closeNotificationView(call, result)
      "startVibration" -> startVibration(call, result)
      "stopVibration" -> stopVibration(call, result)
      "startForegroundService" -> startForegroundService(call, result)
      "stopForegroundService" -> stopForegroundService(call, result)
      "observeSystemPhoneDuring" -> {
        observeSystemPhoneDuring(call.arguments as? String)
        result.success(null)
      }
      "isScreenLocked" -> isScreenLocked(result)
      "imSDKInitSuccess" -> imSDKInitSuccess()
      else -> result.notImplemented()
    }
  }

  /** 只接受有效的本地拨号音参数，播放失败时让 Flutter 沿用 SDK 提示音。 */
  private fun playDialingTone(call: MethodCall, result: MethodChannel.Result) {
    val path = call.argument<String>("path")
    val loopCount = call.argument<Int>("loopCount")
    try {
      require(!path.isNullOrBlank() && loopCount != null && loopCount >= 0)
      dialingTone.start(path, loopCount)
      result.success(null)
    } catch (error: Exception) {
      result.error("CALL_DIALING_TONE_FAILED", "无法播放通话拨号音", null)
    }
  }

  /** 原生设备缺失、系统拒绝及权限异常统一回报 Flutter，菜单继续显示系统现状。 */
  private fun handleAudioOutput(call: MethodCall, result: MethodChannel.Result) {
    try {
      when (call.method) {
        "getCallAudioOutputs" -> result.success(callAudioOutput.snapshot())
        "selectCallAudioOutput" -> {
          val id = call.arguments as? String ?: throw IllegalArgumentException()
          callAudioOutput.select(id)
          result.success(null)
        }
        "releaseCallAudioOutput" -> {
          callAudioOutput.release()
          result.success(null)
        }
      }
    } catch (error: Exception) {
      result.error("CALL_AUDIO_OUTPUT_FAILED", "无法操作通话音频设备", null)
    }
  }

  /** 只统计前后朝向，避免多枚后置镜头被误判为可翻转到前置。 */
  private fun getCameraCount(result: MethodChannel.Result) {
    try {
      val manager = appContext.getSystemService(Context.CAMERA_SERVICE) as CameraManager
      val facing = manager.cameraIdList.mapNotNull {
        manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING)
      }.filter {
        it == CameraCharacteristics.LENS_FACING_FRONT || it == CameraCharacteristics.LENS_FACING_BACK
      }.toSet()
      result.success(facing.size)
    } catch (error: Exception) {
      result.error("CAMERA_QUERY_FAILED", "无法读取摄像头能力", null)
    }
  }

  private fun openNotificationView(call: MethodCall, result: MethodChannel.Result) {
    val args = call.arguments as? Map<*, *>
    val name = args?.get("name") as? String ?: ""
    val avatar = args?.get("avatar") as? String ?: ""
    val mediaTypeRaw = args?.get("mediaType")
    val mediaType = NotificationView.Companion.MediaType.entries.getOrNull(mediaTypeRaw as Int) ?: NotificationView.Companion.MediaType.Audio
    NotificationView.getInstance(appContext).showNotification(name, avatar, mediaType)
    result.success(null)
  }

  private fun closeNotificationView(call: MethodCall, result: MethodChannel.Result) {
    NotificationView.getInstance(appContext).cancelNotification()
    result.success(null)
  }

  private fun startVibration(call: MethodCall, result: MethodChannel.Result) {
    callingVibrator.startVibration()
    result.success(null)
  }

  private fun stopVibration(call: MethodCall, result: MethodChannel.Result) {
    callingVibrator.stopVibration()
    result.success(null)
  }

  private fun startForegroundService(call: MethodCall, result: MethodChannel.Result) {
    val args = call.arguments as? Map<*, *>
    val isVideo = args?.get("isVideo") as? Boolean ?: false
    if (isVideo) {
      VideoForegroundService.start(appContext, "", "", 0)
    } else {
      AudioForegroundService.start(appContext, "", "", 0)
    }
    result.success(null)
  }

  private fun stopForegroundService(call: MethodCall, result: MethodChannel.Result) {
    VideoForegroundService.stop(appContext)
    AudioForegroundService.stop(appContext)
    result.success(null)
  }

  /** 从 SDK 已接通的状态启动检测，与页面和前台服务的启动顺序无关。 */
  private fun observeSystemPhoneDuring(callId: String?) {
    phoneAudioHandler.removeCallbacks(phoneAudioCheck)
    phoneObservedCallId = callId
    if (callId != null) phoneAudioHandler.post(phoneAudioCheck)
  }

  private fun isScreenLocked(result: MethodChannel.Result) {
    val keyguardManager = appContext.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
    result.success(keyguardManager?.isKeyguardLocked ?: false)
  }

  private fun imSDKInitSuccess() {
    TUICore.notifyEvent(TUIConstants.TUILogin.EVENT_IMSDK_INIT_STATE_CHANGED, TUIConstants.TUILogin.EVENT_SUB_KEY_INIT_SUCCESS, null)
  }

  companion object {
    @Volatile internal var channel: MethodChannel? = null

    fun emit(event: String, args: Map<String, Any?>? = null) {
      try {
        channel?.invokeMethod(event, args)
      } catch (_: Throwable) {
        // swallow if channel not ready
        //
        // 如果通道未就绪则吞掉
      }
    }
  }
}
