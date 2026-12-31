package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.model.TransferState
import com.aiworkdeck.mobile.services.Loc
import com.aiworkdeck.mobile.services.RecordingState
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class RecordingStateTest {
    // 进程级单例：每个用例结束都要归零，否则用例之间会互相看见对方的状态
    @After fun reset() {
        RecordingState.finish()
        RecordingState.takeRequest()
        RecordingState.isSaving = false
        RecordingState.videosInProgress = 0
    }

    private fun leaves(): Boolean {
        var left = false
        var told = false
        RecordingState.leaveAccount({ told = true }) { left = true }
        assertTrue("Either it goes on or it says why", left != told)
        return left
    }

    @Test fun theAccountCannotBeLeftWhileSomethingIsRecordedOrStored() {
        assertTrue(leaves())
        RecordingState.begin(1L)
        assertFalse("audio is running", leaves())
        RecordingState.applyPaused(true)
        assertFalse("a paused recording is still a recording", leaves())
        RecordingState.isSaving = true
        RecordingState.finish()
        assertFalse("the recording is being stored", leaves())
        RecordingState.isSaving = false
        assertTrue(leaves())
        RecordingState.videosInProgress++
        assertFalse("a video is being filmed or stored", leaves())
        RecordingState.videosInProgress--
        assertTrue(leaves())
    }

    @Test fun idleByDefault() {
        assertFalse(RecordingState.isRecording)
        assertNull(RecordingState.startedAt)
        assertNull(RecordingState.takeRequest())
    }

    @Test fun beginMarksRecordingWithStartedAt() {
        RecordingState.begin(1_700_000_000_000L)
        assertTrue(RecordingState.isRecording)
        assertEquals(1_700_000_000_000L, RecordingState.startedAt)
    }

    @Test fun finishClearsRecordingAndStartedAt() {
        RecordingState.begin(42L)
        RecordingState.finish()
        assertFalse(RecordingState.isRecording)
        assertNull(RecordingState.startedAt)
    }

    @Test fun takeRequestHandsOverOnceThenNull() {
        val project = RelayProject(deviceId = "dev-1", deviceName = null, key = "p", name = "现场")
        val loc = Loc(lat = 31.2, lon = 121.5, accuracy = 8.0)
        RecordingState.request = RecordingState.StartRequest(project, loc)

        val taken = RecordingState.takeRequest()
        assertEquals(RecordingState.StartRequest(project, loc), taken)
        // 服务启动时取走一次就清空：再来一次 onStartCommand 不能拿着旧参数重复开录
        assertNull(RecordingState.takeRequest())
    }

    @Test fun storedDeliversItemToCollector() = runTest {
        val item = TestItems.make(TransferState.waiting)
        val received = async { RecordingState.stored.first() }
        runCurrent()
        RecordingState.stored.emit(item)
        assertEquals(item, received.await())
    }
}
