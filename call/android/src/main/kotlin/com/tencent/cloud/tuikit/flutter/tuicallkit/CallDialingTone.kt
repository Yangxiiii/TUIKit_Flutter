package com.tencent.cloud.tuikit.flutter.tuicallkit

import android.media.AudioAttributes
import android.media.MediaPlayer
import java.io.File

/** 通过通信音轨播放主叫拨号音，等待接听时也随系统选中的设备出音。 */
internal class CallDialingTone {
  /** 当前播放器同时用于作废挂断后迟到的准备及完成回调。 */
  private var player: MediaPlayer? = null

  /** 播放已由 Flutter 解析的本地铃声，重试时先释放上一场。 */
  fun start(path: String, loopCount: Int) {
    require(File(path).isFile)
    stop()
    val next = MediaPlayer()
    player = next
    var repeats = loopCount
    try {
      // 必须在准备前设置用途，普通媒体音轨不会遵循通话设备选择。
      next.setAudioAttributes(AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build())
      next.setDataSource(path)
      next.setOnPreparedListener { if (player === next) next.start() }
      next.setOnCompletionListener {
        if (player === next) {
          if (repeats-- > 0) next.start() else stop()
        }
      }
      next.setOnErrorListener { _, _, _ ->
        if (player === next) stop()
        true
      }
      next.prepareAsync()
    } catch (error: Exception) {
      stop()
      throw error
    }
  }

  /** 先使回调失效再释放播放器，接通后旧拨号音不能恢复。 */
  fun stop() {
    val active = player
    player = null
    active?.release()
  }
}
