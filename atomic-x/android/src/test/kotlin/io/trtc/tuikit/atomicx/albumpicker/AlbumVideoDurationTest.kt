package io.trtc.tuikit.atomicx.albumpicker

import android.content.Context
import android.net.Uri
import io.trtc.tuikit.albumpickercore.api.AlbumMediaModel
import io.trtc.tuikit.albumpickercore.api.AlbumPickerMediaType
import io.trtc.tuikit.albumpickercore.api.AlbumPickerStore
import io.trtc.tuikit.albumpickercore.api.SelectedMediaItem
import org.mockito.Mockito
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertSame

/// 使用相册 SDK 的真实选集和预览状态，验证新录像的时长不会写入其他媒体。
internal class AlbumVideoDurationTest {
    private val photo = AlbumMediaModel(id = "photo", uri = Mockito.mock(Uri::class.java))
    private val video = AlbumMediaModel(
        id = "capture", uri = Mockito.mock(Uri::class.java), type = AlbumPickerMediaType.VIDEO,
    )

    @Test
    fun restoresOnlyTheNewVideoInMixedSelection() {
        val store = captureStore()
        val original = store.state.selectedMedias.value
        store.restoreCapturedVideoDuration(video.uri, 3_248)

        // 选集、当前页和翻页列表需要同时更新，旧快照保持不变才能通知缩略条刷新。
        val selected = store.state.selectedMedias.value
        assertEquals(0, original.last().media.duration)
        assertSame(original.first(), selected.first())
        assertEquals(listOf(photo.id, video.id), selected.map { it.media.id })
        val updated = video.copy(duration = 3_248)
        assertEquals(original.last().copy(media = updated), selected.last())
        assertEquals(updated, store.state.currentPreviewMedia.value)
        assertEquals(listOf(photo, updated), store.state.previewMedias.value)
    }

    @Test
    fun ignoresUnknownDurationsStaleResultsAndPhotos() {
        val store = captureStore()
        val original = store.state.selectedMedias.value
        store.restoreCapturedVideoDuration(video.uri, 0)
        store.restoreCapturedVideoDuration(video.uri, -1)
        store.restoreCapturedVideoDuration(Mockito.mock(Uri::class.java), 9_000)
        store.updateCurrentPreviewMedia(photo)
        store.restoreCapturedVideoDuration(photo.uri, 9_000)
        store.restoreCapturedVideoDuration(video.uri, 9_000)
        assertSame(original, store.state.selectedMedias.value)
        assertSame(photo, store.state.currentPreviewMedia.value)
        assertEquals(listOf(photo, video), store.state.previewMedias.value)
    }

    @Test
    fun preservesKnownMillisecondsAndDoesNotReselectRemovedVideo() {
        val store = captureStore()
        store.restoreCapturedVideoDuration(video.uri, 825)
        store.restoreCapturedVideoDuration(video.uri, 10_000)
        assertEquals(825, store.state.selectedMedias.value.last().media.duration)

        val removed = captureStore()
        removed.updateSelectedMedias(listOf(SelectedMediaItem(photo)))
        removed.restoreCapturedVideoDuration(video.uri, 10_000)
        assertEquals(listOf(photo), removed.state.selectedMedias.value.map { it.media })
        assertSame(video, removed.state.currentPreviewMedia.value)
    }

    /// 模拟相册接收新录像后自动打开预览的顺序，不加载设备媒体库。
    private fun captureStore(): AlbumPickerStore {
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.applicationContext).thenReturn(context)
        return AlbumPickerStore(context).apply {
            updateSelectedMedias(listOf(SelectedMediaItem(photo), SelectedMediaItem(video)))
            updateCurrentPreviewMedia(video)
            updatePreviewMedias(listOf(photo, video))
        }
    }
}
