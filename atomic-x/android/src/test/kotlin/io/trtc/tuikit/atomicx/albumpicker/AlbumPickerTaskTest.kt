package io.trtc.tuikit.atomicx.albumpicker

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.mockito.Mockito
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertSame

/// 从插件入口核对相册的启动宿主、任务标记和重建期间的选图会话。
internal class AlbumPickerTaskTest {
    @Test
    fun pickFromCurrentActivityAfterReattach() = withPicker { plugin ->
        val old = Mockito.mock(Activity::class.java)
        val current = Mockito.mock(Activity::class.java)
        plugin.attachActivity(binding(old))
        plugin.detachActivity()
        plugin.attachActivity(binding(current))

        // 记录真实构造参数，防止回退到应用上下文或在启动前追加新任务标记。
        var args: List<*> = emptyList<Any>()
        Mockito.mockConstruction(Intent::class.java) { _, context ->
            args = context.arguments()
        }.use { intents ->
            plugin.onMethodCall(MethodCall("pickMedia", null), Mockito.mock(MethodChannel.Result::class.java))
            val intent = intents.constructed().single()
            assertEquals(listOf(current, AlbumPickerHostActivity::class.java), args)
            Mockito.verify(current).startActivity(intent)
            Mockito.verifyNoInteractions(intent, old)
        }
    }

    @Test
    fun unavailableActivityPreservesPreviousSession() = withPicker { plugin ->
        val previous = Mockito.mock(MethodChannel.Result::class.java)
        val call = MethodCall("pickMedia", null)
        plugin.attachActivity(binding(Mockito.mock(Activity::class.java)))
        Mockito.mockConstruction(Intent::class.java).use { intents ->
            plugin.onMethodCall(call, previous)
            val listener = assertNotNull(AlbumPickerHandler.pendingListener)

            // 无效请求只能结束本次调用，不能覆盖上一批媒体的导出监听。
            plugin.detachActivity()
            val finishing = Mockito.mock(Activity::class.java)
            val destroyed = Mockito.mock(Activity::class.java)
            Mockito.`when`(finishing.isFinishing).thenReturn(true)
            Mockito.`when`(destroyed.isDestroyed).thenReturn(true)
            for (host in listOf(null, finishing, destroyed)) {
                if (host != null) plugin.attachActivity(binding(host))
                val result = Mockito.mock(MethodChannel.Result::class.java)
                plugin.onMethodCall(call, result)
                Mockito.verify(result).error("ALBUM_PICKER_ERROR", "当前无法打开相册", null)
                assertSame(listener, AlbumPickerHandler.pendingListener)
            }
            Mockito.verifyNoInteractions(previous)
            assertEquals(1, intents.constructed().size)
        }
    }

    private fun binding(host: Activity) = Mockito.mock(ActivityPluginBinding::class.java).also {
        Mockito.`when`(it.activity).thenReturn(host)
    }

    /// 隔离主线程和 Flutter 通道，测试结束后释放插件绑定与进程共享的相册状态。
    private fun withPicker(block: (AtomicAlbumPickerPlugin) -> Unit) {
        val engine = Mockito.mock(FlutterPlugin.FlutterPluginBinding::class.java)
        Mockito.`when`(engine.binaryMessenger).thenReturn(Mockito.mock(BinaryMessenger::class.java))
        Mockito.mockStatic(Log::class.java).use {
            Mockito.mockStatic(Looper::class.java).use {
                Mockito.mockConstruction(Handler::class.java).use {
                    val plugin = AtomicAlbumPickerPlugin(engine)
                    try {
                        block(plugin)
                    } finally {
                        plugin.dispose()
                        AlbumPickerHandler.cleanup()
                    }
                }
            }
        }
    }
}
