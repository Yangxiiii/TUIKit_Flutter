package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import android.view.ViewGroup
import com.tencent.cloud.tuikit.engine.common.TUIVideoView
import com.tencent.cloud.tuikit.engine.impl.utils.JObjectHelper

/** 为锁屏窗口持有同一 RTC 引擎的本地及远端渲染控件，退出时释放原生引用。 */
internal class LockedCallVideo(local: ViewGroup, remote: ViewGroup) {
    /** 与 RTC Flutter 平台视图使用同一种原生引用，由当前窗口独占。 */
    data class Addresses(val local: Long, val remote: Long)

    private val localView = TUIVideoView(local.context)
    private val remoteView = TUIVideoView(remote.context)
    private val addresses = Addresses(
        JObjectHelper.getJObjectAddress(localView),
        JObjectHelper.getJObjectAddress(remoteView),
    )

    /** 通道尚未回执时延长原生引用的寿命，避免窗口销毁后引擎读取无效地址。 */
    private var awaitingBinding = false

    /** 窗口退出时先移除控件，已发送给 Flutter 的引用在回执后归还。 */
    private var released = false

    init {
        local.addView(localView, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        remote.addView(remoteView, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    /** 每个窗口只提交一次绑定，换窗口时使用新控件的引用。 */
    fun bind(submit: (Addresses, () -> Unit) -> Unit) {
        awaitingBinding = true
        submit(addresses) {
            awaitingBinding = false
            if (released) freeAddresses()
        }
    }

    /** 由 Activity 在销毁或接听失败时调用，回收本窗口媒体资源。 */
    fun release() {
        if (released) return
        released = true
        (localView.parent as? ViewGroup)?.removeView(localView)
        (remoteView.parent as? ViewGroup)?.removeView(remoteView)
        if (!awaitingBinding) freeAddresses()
    }

    private fun freeAddresses() {
        JObjectHelper.freeJObjectByAddress(addresses.local)
        JObjectHelper.freeJObjectByAddress(addresses.remote)
    }
}
