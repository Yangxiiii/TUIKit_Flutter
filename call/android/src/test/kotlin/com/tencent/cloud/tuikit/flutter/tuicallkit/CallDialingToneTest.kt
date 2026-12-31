package com.tencent.cloud.tuikit.flutter.tuicallkit

import android.media.AudioAttributes
import android.media.MediaPlayer
import java.io.File
import kotlin.test.Test
import org.mockito.ArgumentCaptor
import org.mockito.Mockito

/** 验证主叫拨号音由系统循环，停铃后迟到的准备事件不能恢复声音。 */
class CallDialingToneTest {
  @Test
  fun loopsUntilStoppedAndIgnoresLatePreparation() {
    val file = File.createTempFile("dialing", ".mp3")
    try {
      // 只替换平台音轨，实际调用播放器的准备、重拨和释放逻辑。
      Mockito.mockConstruction(
        AudioAttributes.Builder::class.java,
        Mockito.withSettings().defaultAnswer(Mockito.RETURNS_SELF)
      ).use {
        Mockito.mockConstruction(MediaPlayer::class.java).use { players ->
          val tone = CallDialingTone()
          tone.start(file.path, null)
          val first = players.constructed().single()
          Mockito.verify(first).isLooping = true
          val prepared = ArgumentCaptor.forClass(MediaPlayer.OnPreparedListener::class.java)
          Mockito.verify(first).setOnPreparedListener(prepared.capture())
          prepared.value.onPrepared(first)
          Mockito.verify(first).start()

          // 新呼叫替换旧播放器，旧准备回调即使迟到也不能再次启动。
          tone.start(file.path, null)
          Mockito.verify(first).release()
          prepared.value.onPrepared(first)
          Mockito.verify(first, Mockito.times(1)).start()
          val next = players.constructed().last()
          Mockito.verify(next).isLooping = true
          tone.stop()
          tone.stop()
          Mockito.verify(next).release()

          // 旧客户端仍按指定次数重复，次数耗尽后释放音轨。
          tone.start(file.path, 1)
          val legacy = players.constructed().last()
          Mockito.verify(legacy).setOnPreparedListener(prepared.capture())
          prepared.value.onPrepared(legacy)
          val completed = ArgumentCaptor.forClass(MediaPlayer.OnCompletionListener::class.java)
          Mockito.verify(legacy).setOnCompletionListener(completed.capture())
          completed.value.onCompletion(legacy)
          completed.value.onCompletion(legacy)
          Mockito.verify(legacy, Mockito.times(2)).start()
          Mockito.verify(legacy).release()
        }
      }
    } finally {
      file.delete()
    }
  }
}
