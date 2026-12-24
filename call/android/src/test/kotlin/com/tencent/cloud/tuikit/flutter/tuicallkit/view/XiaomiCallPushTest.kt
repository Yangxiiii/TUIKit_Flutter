package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import java.nio.ByteBuffer
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** 以脱敏的厂商扩展格式覆盖同场匹配和不能安全撤销的边界。 */
class XiaomiCallPushTest {
    /** 复原实机 ext 键值的字节长度，前后保留其他模拟字段。 */
    private fun metadata(json: String): ByteArray {
        val bytes = json.toByteArray()
        val ext = ByteBuffer.allocate(11 + bytes.size)
            .putInt(3).put("ext".toByteArray()).putInt(bytes.size).put(bytes).array()
        return "摘要".toByteArray() + ext + "其他字段".toByteArray()
    }

    @Test
    fun onlySystemPushOnExpectedPackageChannelIsEligible() {
        val pkg = "com.example.app"
        val channel = "mipush|$pkg|171592"
        assertTrue(XiaomiCallPush.isCandidate(pkg, "com.xiaomi.xmsf", channel))
        assertFalse(XiaomiCallPush.isCandidate(pkg, pkg, channel))
        assertFalse(XiaomiCallPush.isCandidate(pkg, "com.xiaomi.xmsf", "mipush|other|171592"))
        assertFalse(XiaomiCallPush.isCandidate(pkg, "com.xiaomi.xmsf", "mipush|$pkg|171594"))
        assertFalse(XiaomiCallPush.isCandidate(pkg, null, null))
    }

    @Test
    fun requiresExactCallIdentityForAudioAndVideo() {
        for (media in listOf("audio", "video")) {
            val meta = metadata(
                """{"entity":{"action":2},"voip_ext":{"voip_media_type":"$media","voip_type":"call","caller":""},"call_id":"test-10"}"""
            )
            assertTrue(XiaomiCallPush.matches(meta, "test-10"))
            assertFalse(XiaomiCallPush.matches(meta, "test-1"))
            assertFalse(XiaomiCallPush.matches(meta, ""))
        }
    }

    @Test
    fun ignoresChatTextAndMissingOrNonCallFields() {
        for (json in listOf(
            """{"text":"you have a new call","call_id":"123"}""",
            """{"voip_ext":{"voip_type":"cancel"},"call_id":"123"}""",
            """{"voip_ext":{"voip_type":"call"},"call_id":123}""",
            """{"voip_ext":{"voip_type":"call"}}""",
            """{"nested":{"voip_ext":{"voip_type":"call"},"call_id":"123"}}""",
            "{",
        )) {
            assertFalse(XiaomiCallPush.matches(metadata(json), "123"))
        }
    }

    @Test
    fun malformedLengthsTruncatedAndAmbiguousPayloadsAreKept() {
        val valid = metadata("""{"call_id":"a","voip_ext":{"voip_type":"call"}}""")
        val corrupt = valid.copyOf()
        ByteBuffer.wrap(corrupt).putInt("摘要".toByteArray().size + 7, Int.MAX_VALUE)
        for (meta in listOf(null, byteArrayOf(), corrupt, valid.copyOf(20), valid + valid, valid.copyOf(65537))) {
            assertFalse(XiaomiCallPush.matches(meta, "a"))
        }
    }
}
