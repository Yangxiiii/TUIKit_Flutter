package com.tencent.cloud.tuikit.flutter.tuicallkit.view

import com.google.gson.JsonParseException
import com.google.gson.JsonParser
import java.nio.ByteBuffer

/** 识别小米系统代发的同场通话通知，普通聊天和无法核实的旧格式一律保留。 */
internal object XiaomiCallPush {
    /** 小米通知元数据以四字节大端长度标记键和值，仅读取完整的 ext 字段。 */
    private val extKey = byteArrayOf(0, 0, 0, 3, 101, 120, 116)

    /** 仅识别实机验证过的代发渠道。独立通话渠道和其他厂商仍走各自的离线策略。 */
    fun isCandidate(packageName: String, publisher: String?, channel: String?): Boolean =
        publisher == "com.xiaomi.xmsf" && channel == "mipush|$packageName|171592"

    /** 通知标题和正文可以与聊天内容相同，必须同时核对通话类型与完整场次标识。 */
    fun matches(meta: ByteArray?, callId: String): Boolean {
        if (callId.isBlank() || meta == null || meta.size > 64 * 1024) return false
        val ext = readExtension(meta) ?: return false
        return try {
            val json = JsonParser.parseString(ext).takeIf { it.isJsonObject }?.asJsonObject ?: return false
            val voip = json.get("voip_ext")?.takeIf { it.isJsonObject }?.asJsonObject ?: return false
            val id = json.get("call_id")?.takeIf { it.isJsonPrimitive }?.asJsonPrimitive ?: return false
            val type = voip.get("voip_type")?.takeIf { it.isJsonPrimitive } ?: return false
            id.isString && id.asString == callId && type.asString == "call"
        } catch (_: JsonParseException) {
            false
        }
    }

    /** 限制扫描范围，长度越界、字段重复或结构变化时不猜测消息归属。 */
    private fun readExtension(meta: ByteArray): String? {
        var result: String? = null
        for (index in 0..meta.size - extKey.size - Int.SIZE_BYTES) {
            if (meta[index] != 0.toByte() || !extKey.indices.all { meta[index + it] == extKey[it] }) continue
            val lengthOffset = index + extKey.size
            val start = lengthOffset + Int.SIZE_BYTES
            val length = ByteBuffer.wrap(meta).getInt(lengthOffset)
            if (result != null || length !in 1..(meta.size - start)) return null
            result = String(meta, start, length, Charsets.UTF_8)
        }
        return result
    }
}
