package com.tencent.cloud.tuikit.flutter.tuicallkit

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** 验证任务移除只消费当前引擎已接通的场次。 */
class TaskRemovalSessionTest {
    @Test
    fun onlyMainTaskConsumesTheConnectedCallOnce() {
        val session = TaskRemovalSession()
        val engine = Any()
        assertFalse(session.consume("main"))
        assertTrue(session.connect(engine, "a", "main"))
        assertFalse(session.consume(null))
        assertFalse(session.consume("locked"))
        assertTrue(session.consume("main"))
        assertFalse(session.connect(engine, "a", "main"))
        assertFalse(session.consume("main"))
        assertTrue(session.clear(engine))
        assertTrue(session.connect(engine, "a", "main"))
        assertTrue(session.consume("main"))
    }

    @Test
    fun detachOnlyClearsTheOwningEngine() {
        val session = TaskRemovalSession()
        val old = Any()
        val current = Any()
        session.connect(old, "a", "main")
        session.connect(current, "b", "main")
        assertFalse(session.clear(old))
        assertTrue(session.consume("main"))
        session.connect(current, "c", "main")
        assertTrue(session.clear(current))
        assertFalse(session.consume("main"))
    }
}
