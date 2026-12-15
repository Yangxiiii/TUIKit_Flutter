package com.tencent.cloud.tuikit.flutter.tuicallkit

import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Trace
import android.util.Log
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** 在串行后台线程读取、选择及释放安卓出音设备，主线程只分发事件。 */
internal class CallAudioOutput(private val audio: AudioManager) : EventChannel.StreamHandler {
  /** 音频服务的 Binder 调用可能等待系统，统一离开 Flutter 和 Android 界面线程。 */
  private val audioThread = HandlerThread("CallAudioOutput").apply { start() }
  private val worker = Handler(audioThread.looper)
  /** 事件回包回到 Flutter 平台线程，并核对当前订阅。 */
  private val main = Handler(Looper.getMainLooper())

  /** 标记本次通话菜单是否持有设备选择，清理时不干预未使用菜单的通话。 */
  private var ownsRoute = false

  /** 仅恢复本类从普通模式切入的通信模式，已有的 RTC 模式归 SDK 管理。 */
  private var ownsMode = false

  /** 旧版蓝牙 SCO 连接只有发起方负责停止。 */
  private var startedSco = false

  /** 旧版暂时接管扬声器时记住原值，离开通话后恢复。 */
  private var previousSpeaker = false

  /** 只在通话操作区可见时监听，拔插和系统切换都回报实际设备。 */
  @Volatile
  private var events: EventChannel.EventSink? = null
  /** 回调的注册状态由后台线程持有，与查询和设备选择按顺序执行。 */
  private var observing = false
  /** 设备可用性变化单独监听，列表更新不依赖当前输出一定发生变化。 */
  private val devicesChanged = object : AudioDeviceCallback() {
    override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = publish()
    override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = publish()
  }

  /** Android 12 的回调在实际通信设备切换后触发。 */
  private var communicationChanged: AudioManager.OnCommunicationDeviceChangedListener? = null

  override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
    events = sink
    worker.post {
      if (events !== sink) return@post
      startObserving()
      publish()
    }
  }

  override fun onCancel(arguments: Any?) {
    events = null
    worker.post { stopObserving() }
  }

  /** 原生设备回调也在后台线程读取快照，避免回执抵达时卡住按压反馈。 */
  private fun startObserving() {
    if (observing) return
    observing = true
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      updateObservation { audio.registerAudioDeviceCallback(devicesChanged, worker) }
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      val listener = AudioManager.OnCommunicationDeviceChangedListener { publish() }
      updateObservation {
        audio.addOnCommunicationDeviceChangedListener({ worker.post(it) }, listener)
        communicationChanged = listener
      }
    }
  }

  /** 监听结束后解除系统订阅，和后续重新监听保持先后顺序。 */
  private fun stopObserving() {
    if (!observing) return
    observing = false
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      updateObservation { audio.unregisterAudioDeviceCallback(devicesChanged) }
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      val listener = communicationChanged
      communicationChanged = null
      if (listener != null) {
        updateObservation { audio.removeOnCommunicationDeviceChangedListener(listener) }
      }
    }
  }

  /** 订阅失败时记录系统异常，后台仍能响应主动回读和设备切换。 */
  private fun updateObservation(action: () -> Unit) {
    try {
      action()
    } catch (error: RuntimeException) {
      Log.w("CallAudioOutput", "更新通话音频设备监听失败", error)
    }
  }

  /** 系统设备服务异常时保持上一次已确认状态，下次回调再尝试读取。 */
  private fun publish() {
    val sink = events ?: return
    val output = runCatching { snapshot() }.getOrNull() ?: return
    main.post {
      // 已退出的通话可能有最后一次设备回执，禁止发给新订阅。
      if (events === sink) sink.success(output)
    }
  }

  /** 同步系统设备操作由后台处理，保留 Flutter 原来的方法和异常契约。 */
  fun handle(call: MethodCall, result: MethodChannel.Result) {
    worker.post {
      Trace.beginSection("CallAudioOutput.${call.method}")
      try {
        when (call.method) {
          "getCallAudioOutputs" -> result.success(snapshot())
          "selectCallAudioOutput" -> {
            val id = call.arguments as? String ?: throw IllegalArgumentException()
            select(id)
            result.success(null)
          }
          "releaseCallAudioOutput" -> {
            release()
            result.success(null)
          }
          else -> result.notImplemented()
        }
      } catch (error: Exception) {
        result.error("CALL_AUDIO_OUTPUT_FAILED", "无法操作通话音频设备", null)
      } finally {
        Trace.endSection()
      }
    }
  }

  /** 插件解绑后停止发回事件，后台依次撤销监听、归还设备并退出。 */
  fun close() {
    events = null
    worker.post {
      runCatching { stopObserving() }
      runCatching { release() }
      audioThread.quitSafely()
    }
  }

  /** 菜单从当前通信设备勾选，连接但未使用的设备只列为候选。 */
  @Suppress("DEPRECATION")
  private fun snapshot(): Map<String, Any?> {
    val devices = availableDevices()
    val current = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      audio.communicationDevice?.let(::routeId)
    } else {
      when {
        audio.isSpeakerphoneOn -> "speaker"
        audio.isBluetoothScoOn -> devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }?.let(::routeId)
        else -> devices.firstOrNull { isWired(it.type) }?.let(::routeId) ?: "earpiece"
      }
    }
    val external = devices.mapNotNull { device ->
      val id = routeId(device)
      if (id == "speaker" || id == "earpiece") null
      else mapOf("id" to id, "label" to device.productName.toString())
    }
    return mapOf("current" to current, "devices" to external)
  }

  /** 通过系统通信路由切换；等待阶段若 RTC 尚未进入通信模式，临时为拨号音建立路由。 */
  @Suppress("DEPRECATION")
  private fun select(id: String) {
    val target = availableDevices().firstOrNull { routeId(it) == id }
    val modern = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
    require(target != null || (!modern && (id == "speaker" || id == "earpiece")))
    check(audio.mode == AudioManager.MODE_NORMAL || audio.mode == AudioManager.MODE_IN_COMMUNICATION)
    // SDK 可能在 Flutter 最后一次回读后才切换成功。已有通信设备时无需再次接管。
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
      audio.mode == AudioManager.MODE_IN_COMMUNICATION &&
      audio.communicationDevice?.let(::routeId) == id
    ) return
    val alreadyOwned = ownsRoute
    if (!alreadyOwned && !modern) previousSpeaker = audio.isSpeakerphoneOn
    try {
      if (audio.mode == AudioManager.MODE_NORMAL) {
        audio.mode = AudioManager.MODE_IN_COMMUNICATION
        ownsMode = true
      }
      ownsRoute = true
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        check(target != null && audio.setCommunicationDevice(target))
      } else {
        // Android 12 之前只有扬声器开关和 SCO；有线耳机由系统随默认路由接管。
        val bluetooth = target?.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
        if (bluetooth && !audio.isBluetoothScoOn) {
          audio.startBluetoothSco()
          startedSco = true
          audio.isBluetoothScoOn = true
        } else if (!bluetooth && (startedSco || audio.isBluetoothScoOn)) {
          audio.stopBluetoothSco()
          audio.isBluetoothScoOn = false
          startedSco = false
        }
        audio.isSpeakerphoneOn = id == "speaker"
      }
    } catch (error: Exception) {
      if (!alreadyOwned) release()
      throw error
    }
  }

  /** 通话结束后归还设备选择，并只恢复此处改变过的音频模式。 */
  @Suppress("DEPRECATION")
  private fun release() {
    val restoreMode = ownsMode
    ownsMode = false
    try {
      if (ownsRoute) {
        ownsRoute = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
          audio.clearCommunicationDevice()
        } else {
          if (startedSco) {
            audio.stopBluetoothSco()
            audio.isBluetoothScoOn = false
            startedSco = false
          }
          if (audio.mode == AudioManager.MODE_IN_COMMUNICATION) audio.isSpeakerphoneOn = previousSpeaker
        }
      }
    } finally {
      if (restoreMode && audio.mode == AudioManager.MODE_IN_COMMUNICATION) audio.mode = AudioManager.MODE_NORMAL
    }
  }

  /** 现代系统枚举可通信设备；旧系统只呈现确实有路由能力的耳机。 */
  private fun availableDevices(): List<AudioDeviceInfo> = when {
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> audio.availableCommunicationDevices
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.M -> audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
      .filter { isWired(it.type) || it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
      .distinctBy { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
    else -> emptyList()
  }

  private fun isWired(type: Int) = type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
    type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES || type == AudioDeviceInfo.TYPE_USB_HEADSET

  private fun routeId(device: AudioDeviceInfo): String = when (device.type) {
    AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker"
    AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "earpiece"
    else -> "device_${device.id}"
  }
}
