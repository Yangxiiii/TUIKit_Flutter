package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import kotlin.test.Test
import kotlin.test.assertEquals

class IncomingPreviewTransformTest {
    @Test
    fun portraitPreviewKeepsAnAlreadyUprightFrontCameraTexture() {
        val transform = IncomingPreviewTransform.calculate(900f, 2000f, 1280, 720, 270, 0)

        assertEquals(0, transform.rotationDegrees)
        assertEquals(1.25f, transform.scaleX, 0.0001f)
        assertEquals(1f, transform.scaleY, 0.0001f)
    }

    @Test
    fun landscapePreviewFillsTheViewAfterEitherQuarterTurn() {
        for (displayRotation in listOf(90, 270)) {
            val transform = IncomingPreviewTransform.calculate(2100f, 1080f, 1280, 720, 270, displayRotation)

            assertEquals(-displayRotation, transform.rotationDegrees)
            // 转屏后两个纹理轴互换，画面横向铺满并在纵向等比裁切。
            assertEquals(2100f, 1080f * transform.scaleY, 0.01f)
            assertEquals(1181.25f, 2100f * transform.scaleX, 0.01f)
        }
    }

    @Test
    fun reversePortraitUsesTheSameCropAndCompensatesTheDisplayRotation() {
        val transform = IncomingPreviewTransform.calculate(900f, 2000f, 1280, 720, 90, 180)

        assertEquals(-180, transform.rotationDegrees)
        assertEquals(1.25f, transform.scaleX, 0.0001f)
        assertEquals(1f, transform.scaleY, 0.0001f)
    }

    @Test
    fun sensorInTheNaturalLandscapeOrientationKeepsTheBufferDimensions() {
        val transform = IncomingPreviewTransform.calculate(1280f, 720f, 1280, 720, 0, 0)

        assertEquals(IncomingPreviewTransform(1f, 1f, 0), transform)
    }
}
