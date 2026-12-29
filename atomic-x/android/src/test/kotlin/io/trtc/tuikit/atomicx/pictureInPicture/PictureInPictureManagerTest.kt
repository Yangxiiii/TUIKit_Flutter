package io.trtc.tuikit.atomicx

import android.app.Activity
import android.app.KeyguardManager
import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.mockito.Mockito
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** 从通话开关到主窗口最后一次返回，核对系统请求、回调和失败时的窗口保留。 */
internal class PictureInPictureManagerTest {
    private abstract class Host : Activity(), AtomicXPlugin.PipHost

    @Test
    fun backRequestsPipOnlyForActiveCallAndWaitsForSystemEvent() = withWindow {
        assertFalse(manager.onHostBack(host))
        enable(true)
        Mockito.verify(host).onCallPipBackChanged(true)
        // 自动配置与用户实际提交返回是两步，进入系统窗口前不能提前切换布局。
        manager.onHostLeaving(host)
        Mockito.verify(host).setPictureInPictureParams(params)
        Mockito.verify(host, Mockito.never()).enterPictureInPictureMode(params)
        assertTrue(manager.onHostBack(host))
        Mockito.verify(host).enterPictureInPictureMode(params)
        Mockito.verify(host, Mockito.never()).moveTaskToBack(false)
        Mockito.verifyNoInteractions(events)

        manager.onModeChanged(host, true)
        manager.onModeChanged(host, true)
        manager.onModeChanged(host, false)
        Mockito.verify(events).success("state_enter_pip")
        Mockito.verify(events).success("state_leave_pip")
        enable(false)
        assertFalse(manager.onHostBack(host))
        Mockito.verify(host, Mockito.never()).finish()
    }

    @Test
    fun rejectedRequestKeepsTheActivityEvenWhenBackgroundingFails() = withWindow {
        enable(true)
        Mockito.`when`(host.enterPictureInPictureMode(params))
            .thenReturn(false).thenThrow(IllegalStateException())
        Mockito.`when`(host.moveTaskToBack(false)).thenReturn(false).thenThrow(SecurityException())
        repeat(2) { assertTrue(manager.onHostBack(host)) }
        Mockito.verify(host, Mockito.times(2)).moveTaskToBack(false)
        Mockito.verify(host, Mockito.never()).finish()
        Mockito.verifyNoInteractions(events)
    }

    @Test
    fun noChatPreviewWhenConfigurationFailsOrListenerIsGone() = withWindow {
        Mockito.doThrow(IllegalArgumentException()).`when`(host).setPictureInPictureParams(params)
        enable(true)
        assertTrue(manager.onHostBack(host))
        Mockito.doNothing().`when`(host).setPictureInPictureParams(params)
        enable(true)
        manager.onCancel(null)
        assertTrue(manager.onHostBack(host))
        Mockito.verify(host, Mockito.never()).enterPictureInPictureMode(params)
        Mockito.verify(host, Mockito.times(2)).moveTaskToBack(false)
    }

    @Test
    fun lockedAndChangingWindowsDoNotRequestPip() = withWindow {
        enable(true)
        val keyguard = Mockito.mock(KeyguardManager::class.java)
        Mockito.`when`(host.getSystemService(KeyguardManager::class.java)).thenReturn(keyguard)
        Mockito.`when`(keyguard.isKeyguardLocked).thenReturn(true)
        assertTrue(manager.onHostBack(host))
        Mockito.`when`(host.isChangingConfigurations).thenReturn(true)
        assertTrue(manager.onHostBack(host))
        Mockito.verify(host, Mockito.never()).enterPictureInPictureMode(params)
        Mockito.verify(host).moveTaskToBack(false)
    }

    @Test
    fun onlyTheReattachedWindowCanHandleBack() = withWindow {
        enable(true)
        manager.updateActivity(null)
        assertFalse(manager.onHostBack(host))
        val current = newHost()
        manager.updateActivity(current)
        Mockito.verify(current).onCallPipBackChanged(true)
        assertFalse(manager.onHostBack(host))
        assertTrue(manager.onHostBack(current))
        Mockito.verify(current).enterPictureInPictureMode(params)
        manager.detachFromActivity()
        Mockito.verify(current).onCallPipBackChanged(false)
        assertFalse(manager.onHostBack(current))
    }

    @Test
    fun oldAndroidKeepsTheUserLeaveHintAndBackEntryPoints() = withWindow(30) {
        enable(true)
        manager.onHostLeaving(host)
        Mockito.verify(host).enterPictureInPictureMode(params)
        assertTrue(manager.onHostBack(host))
        Mockito.verify(host, Mockito.times(2)).enterPictureInPictureMode(params)
    }

    @Test
    fun unsupportedAndroidKeepsTheCallInBackground() = withWindow(24) {
        enable(true)
        assertTrue(manager.onHostBack(host))
        Mockito.verify(host, Mockito.never()).enterPictureInPictureMode(params)
        Mockito.verify(host).moveTaskToBack(false)
    }

    /** 隔离系统窗口与 Flutter 通道，方法参数沿用现有通话插件协议。 */
    private class Window(val manager: PictureInPictureManager, val params: PictureInPictureParams) {
        val host = newHost()
        val events = Mockito.mock(EventChannel.EventSink::class.java)

        fun newHost(): Host {
            val host = Mockito.mock(Host::class.java)
            val packages = Mockito.mock(PackageManager::class.java)
            Mockito.`when`(host.packageManager).thenReturn(packages)
            Mockito.`when`(packages.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE))
                .thenReturn(true)
            Mockito.`when`(host.enterPictureInPictureMode(params)).thenReturn(true)
            return host
        }

        fun enable(value: Boolean) {
            val call = MethodCall("enablePictureInPicture", mapOf("params" to mapOf("enable" to value)))
            manager.onMethodCall(call, Mockito.mock(MethodChannel.Result::class.java))
        }
    }

    /** 使用真实通道处理入口，仅替换本地 JVM 不提供实现的系统参数与日志。 */
    private fun withWindow(api: Int = 37, block: Window.() -> Unit) {
        val engine = Mockito.mock(FlutterPlugin.FlutterPluginBinding::class.java)
        Mockito.`when`(engine.binaryMessenger).thenReturn(Mockito.mock(BinaryMessenger::class.java))
        val params = Mockito.mock(PictureInPictureParams::class.java)
        val settings = Mockito.withSettings().defaultAnswer(Mockito.RETURNS_SELF)
        Mockito.mockStatic(Log::class.java).use {
            Mockito.mockConstruction(PictureInPictureParams.Builder::class.java, settings) { builder, _ ->
                Mockito.`when`(builder.build()).thenReturn(params)
            }.use {
                val manager = PictureInPictureManager(engine, api)
                val window = Window(manager, params)
                try {
                    manager.attachToActivity(window.host)
                    manager.onListen(null, window.events)
                    window.block()
                } finally {
                    manager.dispose()
                }
            }
        }
    }
}
