package com.tencent.cloud.tuikit.flutter.tuicallkit
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import com.tencent.cloud.tuikit.engine.call.TUICallEngine
import com.tencent.cloud.tuikit.flutter.tuicallkit.view.IncomingCallDisplay
import com.tencent.cloud.tuikit.flutter.tuicallkit.view.LockedCallActions
import com.tencent.cloud.tuikit.flutter.tuicallkit.view.LockedCallControlState
import com.tencent.cloud.tuikit.flutter.tuicallkit.view.LockedCallKind
import com.tencent.cloud.tuikit.flutter.tuicallkit.view.NotificationView
import com.tencent.cloud.tuikit.flutter.tuicallkit.utils.CallingVibrator
import com.tencent.qcloud.tuicore.TUIConstants
import com.tencent.qcloud.tuicore.TUICore
import com.trtc.tuikit.common.foregroundservice.AudioForegroundService
import com.trtc.tuikit.common.foregroundservice.VideoForegroundService
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.PluginRegistry.NewIntentListener

/** 提供通话原生窗口、前台服务、设备能力和系统电话状态。 */
class TencentCallsUikitPlugin: FlutterPlugin, ActivityAware, MethodCallHandler {
  private lateinit var channel : MethodChannel
  private lateinit var appContext: Context
  private lateinit var callingVibrator: CallingVibrator
  /** 锁屏和普通通话页共用本引擎的媒体服务通知。 */
  private lateinit var foregroundNotification: CallForegroundNotification

  /** 仅在 Activity 挂接期间接收通知 Intent，已预热的引擎无需持有 Activity。 */
  private var activityBinding: ActivityPluginBinding? = null

  /** 引擎可能先于窗口就绪，重建 Activity 时还要把当前请求交给新窗口。 */
  private var callScreenOnRequested = false

  /** 只移除通话在当前窗口添加的标记，保留宿主原有的常亮设置。 */
  private var ownsScreenOnFlag = false

  private val incomingIntentListener = NewIntentListener { intent ->
    NotificationView.getInstance(appContext).handleActivityIntent(intent)
  }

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

  /** 区分预热引擎和主引擎，旧插件解绑不能撤销新引擎的通话监听。 */
  private val taskRemovalOwner = Any()

  /** 只在应用内被叫振铃期间监听息屏，结束或引擎解绑时释放。 */
  private var incomingScreenReceiver: BroadcastReceiver? = null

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
    foregroundNotification = CallForegroundNotification(appContext)
    callingVibrator = CallingVibrator(appContext)
    callAudioOutput = CallAudioOutput(appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager)
    callAudioEvents = EventChannel(flutterPluginBinding.binaryMessenger, "tencent_calls_uikit/audio_outputs")
    callAudioEvents.setStreamHandler(callAudioOutput)
    Companion.channel = channel
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    callScreenOnRequested = false
    updateCallScreen(false)
    NotificationView.getInstance(appContext).dismiss(this, null, false)
    observeSystemPhoneDuring(null)
    CallTaskRemovalService.observe(appContext, taskRemovalOwner, null)
    observeIncomingScreenOff(null)
    foregroundNotification.cancelUpdate()
    dialingTone.stop()
    callAudioEvents.setStreamHandler(null)
    callAudioOutput.close()
    channel.setMethodCallHandler(null)
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activityBinding = binding
    updateCallScreen(callScreenOnRequested)
    binding.addOnNewIntentListener(incomingIntentListener)
    // 冷启动没有 onNewIntent，挂接预热的 Flutter 引擎时处理启动 Intent。
    binding.activity.intent?.let(incomingIntentListener::onNewIntent)
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

  override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

  override fun onDetachedFromActivity() {
    val binding = activityBinding ?: return
    updateCallScreen(false)
    binding.removeOnNewIntentListener(incomingIntentListener)
    activityBinding = null
  }

  /** 只对当前可见窗口保持常亮，不主动唤醒已锁定的设备。 */
  private fun updateCallScreen(enabled: Boolean) {
    val window = activityBinding?.activity?.window ?: return
    val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
    if (enabled && (window.attributes.flags and flag) == 0) {
      window.addFlags(flag)
      ownsScreenOnFlag = true
    } else if (!enabled && ownsScreenOnFlag) {
      window.clearFlags(flag)
      ownsScreenOnFlag = false
    }
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "setCallScreenOn" -> {
        callScreenOnRequested = call.arguments == true
        updateCallScreen(callScreenOnRequested)
        result.success(null)
      }
      "setRemoteCallMuted" -> {
        // 只切换通话引擎的远端流，缺少布尔值时保留当前播放状态。
        val muted = call.arguments as? Boolean
        if (muted != null) {
          val cloud = TUICallEngine.createInstance(appContext).getTRTCCloudInstance()
          cloud?.muteAllRemoteAudio(muted)
          cloud?.muteAllRemoteVideoStreams(muted)
        }
        result.success(null)
      }
      "getCallAudioOutputs", "selectCallAudioOutput", "releaseCallAudioOutput" -> callAudioOutput.handle(call, result)
      "playCallDialingTone" -> playDialingTone(call, result)
      "stopCallDialingTone" -> {
        dialingTone.stop()
        result.success(null)
      }
      "getCameraCount" -> getCameraCount(result)
      "openNotificationView" -> openNotificationView(call, result)
      "updateLockedCallControls" -> updateLockedCallControls(call, result)
      "closeNotificationView" -> closeNotificationView(call, result)
      "startVibration" -> startVibration(call, result)
      "stopVibration" -> stopVibration(call, result)
      "startForegroundService" -> startForegroundService(call, result)
      "updateForegroundNotification" -> {
        (call.arguments as? Boolean)?.let(foregroundNotification::update)
        result.success(null)
      }
      "stopForegroundService" -> stopForegroundService(call, result)
      "observeTaskRemovalDuring" -> {
        CallTaskRemovalService.observe(appContext, taskRemovalOwner, call.arguments as? String)
        result.success(null)
      }
      "observeSystemPhoneDuring" -> {
        observeSystemPhoneDuring(call.arguments as? String)
        result.success(null)
      }
      "observeIncomingScreenOff" -> {
        observeIncomingScreenOff(call.arguments as? Number)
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
    try {
      require(!path.isNullOrBlank())
      // 新宿主显式要求持续播放，旧宿主仍按原来的非负重复次数播放。
      val repeats = if (call.argument<Boolean>("loop") == true) null else {
        requireNotNull(call.argument<Int>("loopCount")).also { require(it >= 0) }
      }
      dialingTone.start(path, repeats)
      result.success(null)
    } catch (error: Exception) {
      result.error("CALL_DIALING_TONE_FAILED", "无法播放通话拨号音", null)
    }
  }

  /** 只统计前后朝向，避免多枚后置镜头被误判为可翻转到前置。 */
  private fun getCameraCount(result: MethodChannel.Result) {
    try {
      result.success(callCameraFacingCount(appContext))
    } catch (error: Exception) {
      result.error("CAMERA_QUERY_FAILED", "无法读取摄像头能力", null)
    }
  }

  /** 联系人资料可以缺失，场次和被叫账号必须齐备才能绑定通知按钮。 */
  private fun openNotificationView(call: MethodCall, result: MethodChannel.Result) {
    val callId = call.argument<String>("callId")
    val userId = call.argument<String>("userId")
    if (callId.isNullOrBlank() || userId.isNullOrBlank()) {
      result.error("INVALID_INCOMING_CALL", "来电缺少通话或账号标识", null)
      return
    }
    // 新的展示字段只用于布局和文案，旧引擎缺少这些字段时仍可展示原始邀请。
    val avatars = (call.argument<Any>("memberAvatars") as? List<*>)
      ?.filterIsInstance<String>()?.take(3).orEmpty()
    val kind = LockedCallKind.fromWire(call.argument<String>("callKind"), call.argument<Boolean>("multi") == true)
    val display = IncomingCallDisplay(
      name = call.argument<String>("name").orEmpty(),
      avatarUrl = call.argument<String>("avatar").orEmpty(),
      isVideo = call.argument<Boolean>("isVideo") == true,
      isMulti = kind != LockedCallKind.SINGLE,
      subtitle = call.argument<String>("subtitle"),
      memberAvatars = avatars,
      memberCount = (call.argument<Number>("memberCount")?.toInt() ?: 0).coerceAtLeast(avatars.size),
      kind = kind,
    )
    val lockedActions = LockedCallActions { action, expectedCallId, expectedUserId, video, complete ->
      channel.invokeMethod("androidLockedCallAction", mapOf(
        "action" to action, "callId" to expectedCallId, "userId" to expectedUserId,
        "localView" to video?.local, "remoteView" to video?.remote,
      ), object : MethodChannel.Result {
        override fun success(result: Any?) = complete(result == true)
        override fun error(code: String, message: String?, details: Any?) = complete(false)
        override fun notImplemented() = complete(false)
      })
    }
    NotificationView.getInstance(appContext).show(this, callId, userId, display, lockedActions) { action, expectedCallId, expectedUserId ->
      channel.invokeMethod("androidIncomingCallAction", mapOf(
        "action" to action, "callId" to expectedCallId, "userId" to expectedUserId,
      ))
    }
    result.success(null)
  }

  /** 缺失场次和账号的快照不参与锁屏更新，失效场次由窗口统一丢弃。 */
  private fun updateLockedCallControls(call: MethodCall, result: MethodChannel.Result) {
    val callId = call.argument<String>("callId")
    val userId = call.argument<String>("userId")
    if (!callId.isNullOrBlank() && !userId.isNullOrBlank()) {
      val kind = LockedCallKind.fromWire(call.argument<String>("callKind"), false)
      val avatars = (call.argument<Any>("memberAvatars") as? List<*>)
        ?.filterIsInstance<String>()?.take(3).orEmpty()
      val count = (call.argument<Number>("memberCount")?.toInt() ?: 0).coerceAtLeast(avatars.size)
      val controls = LockedCallControlState(
        microphoneOn = call.argument<Boolean>("microphoneOn") == true,
        microphoneEnabled = call.argument<Boolean>("microphoneEnabled") == true,
        speakerOn = call.argument<Boolean>("speakerOn") == true,
        cameraOn = call.argument<Boolean>("cameraOn") == true,
        cameraEnabled = call.argument<Boolean>("cameraEnabled") == true,
        remoteCameraOn = call.argument<Boolean>("remoteCameraOn") == true,
      )
      NotificationView.getInstance(appContext).updateLockedControls(this, callId, userId, kind, avatars, count, controls)
    }
    result.success(null)
  }

  private fun closeNotificationView(call: MethodCall, result: MethodChannel.Result) {
    NotificationView.getInstance(appContext).dismiss(
      this, call.argument<String>("callId"), call.argument<Boolean>("hideOnly") == true,
    )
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

  /** Android 拒绝创建媒体服务时向调用方返回失败，由原来电页恢复接听操作。 */
  private fun startForegroundService(call: MethodCall, result: MethodChannel.Result) {
    val args = call.arguments as? Map<*, *>
    val isVideo = args?.get("isVideo") as? Boolean ?: false
    try {
      foregroundNotification.start(isVideo, args?.get("connectedVideo") as? Boolean)
      result.success(null)
    } catch (error: RuntimeException) {
      android.util.Log.w("OALockedCall", "启动通话媒体服务失败：${error.javaClass.simpleName}")
      result.error("CALL_FOREGROUND_SERVICE_FAILED", "无法启动通话媒体服务", null)
    }
  }

  private fun stopForegroundService(call: MethodCall, result: MethodChannel.Result) {
    foregroundNotification.stop()
    result.success(null)
  }

  /** 从 SDK 已接通的状态启动检测，与页面和前台服务的启动顺序无关。 */
  private fun observeSystemPhoneDuring(callId: String?) {
    phoneAudioHandler.removeCallbacks(phoneAudioCheck)
    phoneObservedCallId = callId
    if (callId != null) phoneAudioHandler.post(phoneAudioCheck)
  }

  /** 每次监听绑定 Flutter 的振铃序号，旧广播不能静音下一通来电。 */
  private fun observeIncomingScreenOff(generation: Number?) {
    incomingScreenReceiver?.let { appContext.unregisterReceiver(it) }
    incomingScreenReceiver = null
    if (generation == null) return

    // 仅监听系统保护广播，切换应用或收到已锁屏的来电不会主动触发。
    val receiver = object : BroadcastReceiver() {
      override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_SCREEN_OFF) {
          channel.invokeMethod("androidIncomingScreenOff", generation)
        }
      }
    }
    appContext.registerReceiver(receiver, IntentFilter(Intent.ACTION_SCREEN_OFF))
    incomingScreenReceiver = receiver
  }

  private fun isScreenLocked(result: MethodChannel.Result) {
    val keyguardManager = appContext.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
    result.success(keyguardManager?.isKeyguardLocked ?: false)
  }

  /** 先转发初始化事件，再为新荣耀和 OPPO 准备来电类别，方便首通来电前设置横幅。 */
  private fun imSDKInitSuccess() {
    TUICore.notifyEvent(TUIConstants.TUILogin.EVENT_IMSDK_INIT_STATE_CHANGED, TUIConstants.TUILogin.EVENT_SUB_KEY_INIT_SUCCESS, null)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      NotificationView.prepareIncomingChannel(appContext, Build.BRAND, Build.MANUFACTURER)
    }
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

/** 设备设置和锁屏窗口均按真实前后朝向判断是否可翻转。 */
internal fun callCameraFacingCount(context: Context): Int {
  val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
  return manager.cameraIdList.mapNotNull {
    manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING)
  }.filter {
    it == CameraCharacteristics.LENS_FACING_FRONT || it == CameraCharacteristics.LENS_FACING_BACK
  }.toSet().size
}

/** 复用腾讯媒体服务的通知，为系统横幅和折叠屏外屏提供标准标题和正文。 */
internal class CallForegroundNotification(private val context: Context) {
  /** 只调度当前场次的刷新，挂断、换场或引擎解绑时撤销。 */
  private val handler = Handler(Looper.getMainLooper())

  /** 服务类型由权限决定，通知按接通后的媒体类型展示，不携带联系人信息。 */
  fun start(cameraService: Boolean, connectedVideo: Boolean?) {
    val title = if (connectedVideo == null) "" else context.getString(R.string.tuicallkit_ongoing_title)
    val text = content(connectedVideo)
    val icon = icon(connectedVideo ?: cameraService)
    if (cameraService) {
      VideoForegroundService.start(context, title, text, icon)
    } else {
      AudioForegroundService.start(context, title, text, icon)
    }
  }

  private fun content(video: Boolean?) = context.getString(when (video) {
    true -> R.string.tuicallkit_ongoing_video
    false -> R.string.tuicallkit_ongoing_voice
    null -> R.string.tuicallkit_locked_call_connecting
  })

  private fun icon(video: Boolean) = if (video) R.drawable.tuicallkit_oa_call_video
    else R.drawable.tuicallkit_oa_call_voice

  /** SDK 已运行时会忽略重复启动，接通后原位刷新，保留点击行为和服务归属。 */
  fun update(video: Boolean) {
    cancelUpdate()
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
    val manager = context.getSystemService(NotificationManager::class.java) ?: return
    val title = context.getString(R.string.tuicallkit_ongoing_title)
    val text = content(video)
    fun refresh(remaining: Int) {
      try {
        // 腾讯 common 的音视频服务共用 1001，只更新它已发布的无标签前台通知。
        val active = manager.activeNotifications.firstOrNull {
          it.id == 1001 && it.tag == null &&
            (it.notification.flags and Notification.FLAG_FOREGROUND_SERVICE) != 0 &&
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
              it.notification.channelId == "rtc_uikit_foreground_service")
        }
        if (active == null) {
          // Android 12 起可能延迟约十秒展示。最多等待十五秒，不单独创建通知。
          if (remaining > 0) handler.postDelayed({ refresh(remaining - 1) }, 500L)
          return
        }
        val notification = active.notification
        // 部分系统横幅只读取标题，正文已正确时也要补齐缺失的标题。
        if (notification.extras.getCharSequence(Notification.EXTRA_TITLE) == title &&
          notification.extras.getCharSequence(Notification.EXTRA_TEXT) == text
        ) return
        val updated = Notification.Builder.recoverBuilder(context, notification)
          .setContentTitle(title)
          .setContentText(text)
          .setSmallIcon(icon(video))
          .setOnlyAlertOnce(true)
          .build()
        manager.notify(active.id, updated)
      } catch (error: RuntimeException) {
        android.util.Log.w("OACall", "刷新通话通知失败：${error.javaClass.simpleName}")
      }
    }
    refresh(30)
  }

  /** 仅取消本实例的刷新，不影响系统电话监听等其他任务。 */
  fun cancelUpdate() {
    handler.removeCallbacksAndMessages(null)
  }

  /** 先取消延迟刷新，避免挂断后影响下次呼叫。 */
  fun stop() {
    cancelUpdate()
    VideoForegroundService.stop(context)
    AudioForegroundService.stop(context)
  }
}
