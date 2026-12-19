// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.services.AccountUser
import com.aiworkdeck.mobile.services.Backend
import com.aiworkdeck.mobile.services.MemorySessionStore
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Spec 4 / code-map 5.3: a restored session reads its account from /api/auth/me; failures never surface. */
class AccountRestoreTest {
    @Test fun restoredSessionReadsNameUsernameAndPhoto() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val session = MemorySessionStore().also { it.save("synthetic") }
            val backend = Backend(server.url("/").toString().trimEnd('/'), session)
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"id":7,"username":"13800007301","displayName":"林嘉禾","avatarUrl":"/a/7.png","role":"USER","extra":1}}"""))
            assertEquals(AccountUser(7, "13800007301", "林嘉禾", "/a/7.png", "USER"), restoredAccount(backend.accountSnapshot()))
            val request = server.takeRequest()
            assertEquals("/api/auth/me", request.path); assertEquals("synthetic", request.getHeader("X-Session-Id"))
            // Missing fields read as empty, not as a failure.
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"id":7,"displayName":null}}"""))
            assertEquals(AccountUser(7, "", "", null, null), restoredAccount(backend.accountSnapshot()))
        } finally { server.shutdown() }
    }

    @Test fun failuresAndAccountChangesGiveNull() = runTest {
        val server = MockWebServer(); server.start()
        try {
            val session = MemorySessionStore().also { it.save("synthetic") }
            val backend = Backend(server.url("/").toString().trimEnd('/'), session)
            server.enqueue(MockResponse().setResponseCode(500))
            assertNull(restoredAccount(backend.accountSnapshot()))
            server.enqueue(MockResponse().setBody("""{"code":4010,"message":"x"}"""))
            assertNull(restoredAccount(backend.accountSnapshot()))
            server.enqueue(MockResponse().setBody("""{"code":0,"data":{"id":0}}"""))
            assertNull(restoredAccount(backend.accountSnapshot()))
            // The session changed while the request was in flight: the answer belongs to the old account.
            val snapshot = backend.accountSnapshot()
            server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
                override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                    session.save("other")
                    return MockResponse().setBody("""{"code":0,"data":{"id":7,"username":"a","displayName":"A"}}""")
                }
            }
            assertNull(restoredAccount(snapshot))
        } finally { server.shutdown() }
    }
}
