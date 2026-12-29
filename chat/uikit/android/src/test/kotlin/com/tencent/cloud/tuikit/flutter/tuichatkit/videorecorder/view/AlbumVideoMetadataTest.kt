package com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.view

import android.media.MediaMetadataRetriever
import org.mockito.Mockito
import kotlin.test.Test
import kotlin.test.assertEquals

/// 验证成片时长按毫秒读取，元数据损坏时仍可交接录像文件。
internal class AlbumVideoMetadataTest {
    @Test
    fun readsMillisecondsAndReleasesRetriever() {
        Mockito.mockConstruction(MediaMetadataRetriever::class.java) { reader, _ ->
            Mockito.`when`(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION))
                .thenReturn("10321")
        }.use { readers ->
            assertEquals(10_321, readAlbumVideoDurationMs("capture.mp4"))
            val reader = readers.constructed().single()
            Mockito.verify(reader).setDataSource("capture.mp4")
            Mockito.verify(reader).release()
        }
    }

    @Test
    fun treatsInvalidOrMissingMetadataAsUnknown() {
        for (raw in listOf(null, "", "-1", "0", "invalid", "2147483648")) {
            Mockito.mockConstruction(MediaMetadataRetriever::class.java) { reader, _ ->
                Mockito.`when`(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION))
                    .thenReturn(raw)
            }.use { readers ->
                assertEquals(0, readAlbumVideoDurationMs("capture.mp4"))
                Mockito.verify(readers.constructed().single()).release()
            }
        }
    }

    @Test
    fun toleratesDeviceMetadataFailure() {
        Mockito.mockConstruction(MediaMetadataRetriever::class.java) { reader, _ ->
            Mockito.doThrow(IllegalArgumentException()).`when`(reader).setDataSource("capture.mp4")
        }.use { readers ->
            assertEquals(0, readAlbumVideoDurationMs("capture.mp4"))
            Mockito.verify(readers.constructed().single()).release()
        }
    }
}
