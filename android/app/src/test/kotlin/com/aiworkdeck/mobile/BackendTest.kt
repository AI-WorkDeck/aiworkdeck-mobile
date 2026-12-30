package com.aiworkdeck.mobile

import com.aiworkdeck.mobile.model.RelayProject
import com.aiworkdeck.mobile.services.ApiError
import com.aiworkdeck.mobile.services.Backend
import com.aiworkdeck.mobile.services.EnvelopeKind
import com.aiworkdeck.mobile.services.MemorySessionStore
import com.aiworkdeck.mobile.services.Unauthorized
import kotlinx.coroutines.test.runTest
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.File

class BackendTest {
    private lateinit var server: MockWebServer
    private lateinit var session: MemorySessionStore
    private lateinit var backend: Backend

    @Before fun setUp() {
        server = MockWebServer()
        server.start()
        session = MemorySessionStore()
        backend = Backend(server.url("/").toString().trimEnd('/'), session)
    }

    @After fun tearDown() { server.shutdown() }

    @Test fun cloudCapabilitiesOverrideSubscriptionWithoutMutatingIdentity() = runTest {
        session.save("account-a")
        server.enqueue(MockResponse().setBody("""{"enabled":true,"decided":true,"subscriptionActive":false,"cloudAccess":{"canUse":true,"canWrite":true,"canRead":true,"reason":"ready","epoch":1,"includedStorageBytes":0,"cleanupEligible":false,"notificationStatus":"none","frozen":false,"cleanupState":"none"}}"""))
        val granted = backend.backupConsent()
        assertFalse(granted.subscriptionActive)
        assertTrue(granted.canWriteCloud)
        assertTrue(granted.canReadCloud)
        server.enqueue(MockResponse().setBody("""{"enabled":true,"decided":true,"subscriptionActive":true,"cloudAccess":{"canUse":false,"canWrite":false,"canRead":false,"reason":"cleared","epoch":2,"includedStorageBytes":0,"cleanupEligible":false,"notificationStatus":"delivered","frozen":true,"cleanupState":"complete"}}"""))
        val denied = backend.backupConsent()
        assertFalse(denied.canWriteCloud)
        assertFalse(denied.canReadCloud)
    }

    @Test fun defaultProjectUsesAuthenticatedPostAndPreservesIdentity() = runTest {
        session.save("test-account")
        server.enqueue(MockResponse().setBody(
            """{"code":0,"data":{"projectUid":"default-uid","name":"Temporary project","isDefault":true,"locations":[{"kind":"cloud","deviceId":"cloud","key":"11","online":true}]}}"""
        ))
        val project = backend.defaultProject()
        assertEquals("default-uid", project.projectUid)
        assertEquals("cloud", project.deviceId)
        assertEquals("11", project.key)
        val request = server.takeRequest()
        assertEquals("POST", request.method)
        assertEquals("/api/mobile/catalog/default", request.path)
        assertEquals("test-account", request.getHeader("X-Session-Id"))
    }

    @Test fun rejectedDefaultProjectNeverBecomesASelection() = runTest {
        server.enqueue(MockResponse().setBody("""{"code":403,"message":"Denied"}"""))
        assertTrue(runCatching { backend.defaultProject() }.isFailure)
    }

    @Test fun consentGateBlocksNetworkUntilAccepted() = runTest {
        var accepted = false
        val gated = Backend(
            baseUrlProvider = { server.url("/").toString().trimEnd('/') },
            session = session,
            accountActive = { accepted },
        )
        val result = runCatching { gated.accountLogin("synthetic@example.invalid", "synthetic") }
        assertTrue(result.exceptionOrNull() is IllegalStateException)
        assertEquals(0, server.requestCount)
        accepted = true
        server.enqueue(MockResponse().setBody(
            """{"code":0,"data":{"sessionId":"device-token","user":{"id":71,"username":"existing-user","displayName":"Test"}}}"""
        ))
        assertEquals(71L, gated.accountLogin("synthetic@example.invalid", "synthetic").user.id)
        assertEquals(1, server.requestCount)
    }

    @Test fun passwordLoginPreservesIdentityAndExactPassword() = runTest {
        server.enqueue(MockResponse().setBody(
            """{"code":0,"data":{"sessionId":"device-token","user":{"id":71,"username":"existing-user","displayName":"Test"}}}"""
        ))
        val result = backend.accountLogin("synthetic@example.invalid", "  synthetic password  ")
        assertEquals(71L, result.user.id)
        assertEquals("device-token", session.current())
        val request = server.takeRequest()
        assertEquals("/api/auth/account-login", request.path)
        assertTrue(request.body.readUtf8().contains("\"password\":\"  synthetic password  \""))
    }

    @Test fun setupChallengeNeverBecomesAMobileSession() = runTest {
        server.enqueue(MockResponse().setBody(
            """{"code":0,"data":{"passwordSetupRequired":true,"setupToken":"synthetic-setup"}}"""
        ))
        var rejected = false
        try { backend.accountLogin("synthetic@example.invalid", "synthetic") }
        catch (_: Exception) { rejected = true }
        assertTrue(rejected)
        assertNull(session.current())
    }

    @Test fun loginDecodesEnvelopeAndSavesSession() = runTest {
        server.enqueue(MockResponse().setBody(
            """{"code":0,"data":{"sessionId":"sess-1","isNewUser":true,"user":{"id":1,"username":"u","displayName":"U"}}}"""
        ))

        val result = backend.accountLogin("13800000000", "synthetic")

        assertEquals("sess-1", result.sessionId)
        assertEquals(true, result.isNewUser)
        assertEquals("U", result.user.displayName)
        assertEquals("sess-1", session.current())
    }

    @Test fun subscriptionAllowanceIsSeparateFromZeroCashAndUnknownStorageQuota() = runTest {
        server.enqueue(MockResponse().setBody("""{"balanceCents":0,"currency":"CNY","plan":"paid","subscription":{"active":true,"availableCents":2500,"monthlyLimitCents":14900,"monthlyUsedCents":2000,"weeklyLimitCents":4500,"weeklyUsedCents":2000}}"""))
        val balance = backend.billingBalance()
        assertEquals(0L, balance.balanceCents)
        assertEquals(2500L, balance.subscription?.availableCents)
        assertEquals(14900L, balance.subscription?.monthlyLimitCents)
        server.enqueue(MockResponse().setBody("""{"usedBytes":9,"quotaBytes":209715200,"persistentUsedBytes":42,"persistentQuotaBytes":null,"persistentQuotaAvailable":false}"""))
        val usage = backend.mediaUsage()
        assertEquals(9L, usage.usedBytes)
        assertEquals(42L, usage.persistentUsedBytes)
        assertNull(usage.persistentQuotaBytes)
        assertEquals(false, usage.persistentQuotaAvailable)
    }

    @Test fun myProjectsDecodesBareArray() = runTest {
        server.enqueue(MockResponse().setBody("""[{"projectUid":"uid","name":"n1","locations":[{"kind":"desktop","deviceId":"d1","key":"k1","online":true}]}]"""))

        val projects = backend.myProjects()

        assertEquals("uid", projects.single().id)
        assertEquals("d1", projects.single().deviceId)
        assertEquals("/api/mobile/catalog", server.takeRequest().path)
    }

    @Test fun unauthorizedEnvelopeThrowsAndClearsSession() = runTest {
        session.save("stale-session")
        server.enqueue(MockResponse().setBody("""{"code":4010}"""))

        try {
            backend.myProjects()
            fail("expected Unauthorized")
        } catch (expected: Unauthorized) {
            // expected
        }
        assertNull(session.current())
    }

    @Test fun uploadSendsMultipartFieldsAndSessionHeader() = runTest {
        session.save("sess-2")
        server.enqueue(MockResponse().setBody("""{"code":0,"permit":"synthetic-permit"}"""))
        server.enqueue(MockResponse().setBody("""{"code":0,"id":9,"clientMediaId":"c1","delivered":false}"""))
        val file = File.createTempFile("upload", ".jpg").apply { writeBytes(byteArrayOf(1, 2, 3)) }

        val result = backend.upload(file, "d1", "k1", "c1", "photo.jpg", "image", "2026-09-02T00:00:00+08:00") {}

        assertEquals(9L, result.id)
        assertEquals("c1", result.clientMediaId)
        assertFalse(result.delivered)

        val asked = server.takeRequest()
        assertEquals("/api/mobile/media/permits", asked.path)
        assertEquals("sess-2", asked.getHeader("X-Session-Id"))
        assertEquals("""{"deviceId":"d1","projectKey":"k1","mediaType":"image"}""", asked.body.readUtf8())
        val request = server.takeRequest()
        assertEquals("/api/mobile/media", request.path)
        assertEquals("synthetic-permit", request.getHeader("X-Upload-Permit"))
        assertEquals("sess-2", request.getHeader("X-Session-Id"))
        val body = request.body.readUtf8()
        for (field in listOf("deviceId", "projectKey", "clientMediaId", "fileName", "mediaType", "capturedAt", "file")) {
            assertTrue("missing multipart field $field", body.contains("name=\"$field\""))
        }
    }

    /** dev-board#484: whatever is not a permit is not a yes, and then no file leaves the phone. */
    @Test fun noFileIsSentWithoutAPermit() = runTest {
        val file = File.createTempFile("upload", ".m4a").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        suspend fun refused(answer: MockResponse): ApiError {
            server.enqueue(answer)
            val before = server.requestCount
            val error = runCatching { backend.upload(file, "d1", "k1", "c1", "a.m4a", "audio", "2026-09-02T00:00:00+08:00") {} }.exceptionOrNull()
            assertEquals("only the question went out", before + 1, server.requestCount)
            assertEquals("/api/mobile/media/permits", server.takeRequest().path)
            return error as ApiError
        }
        val restricted = refused(MockResponse().setBody("""{"code":1,"kind":"UPLOAD_RESTRICTED","message":"synthetic reason"}"""))
        assertEquals(EnvelopeKind.UPLOAD_RESTRICTED, restricted.kind)
        assertEquals("synthetic reason", restricted.message)
        assertEquals(EnvelopeKind.UPLOAD_POLICY_UNKNOWN,
            refused(MockResponse().setBody("""{"code":1,"kind":"UPLOAD_POLICY_UNKNOWN","message":"m"}""")).kind)
        assertNull(refused(MockResponse().setResponseCode(500)).kind)
        assertNull(refused(MockResponse().setBody("""{"code":0}""")).kind)
        assertArrayEquals(byteArrayOf(1, 2, 3), file.readBytes())
        file.delete()
    }

    @Test fun aServerWithoutPermitsGetsTheFileAsBefore() = runTest {
        server.enqueue(MockResponse().setResponseCode(404))
        server.enqueue(MockResponse().setBody("""{"code":0,"id":9,"clientMediaId":"c1","delivered":false}"""))
        val file = File.createTempFile("upload", ".jpg").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        assertEquals(9L, backend.upload(file, "d1", "k1", "c1", "a.jpg", "image", "2026-09-02T00:00:00+08:00") {}.id)
        server.takeRequest()
        assertNull(server.takeRequest().getHeader("X-Upload-Permit"))
        file.delete()
    }

    @Test fun businessErrorThrowsApiErrorWithMessage() = runTest {
        server.enqueue(MockResponse().setBody("""{"code":1,"message":"boom"}"""))

        try {
            backend.sendLoginCode("13800000000")
            fail("expected ApiError")
        } catch (e: ApiError) {
            assertEquals(1, e.code)
            assertEquals("boom", e.message)
        }
    }

    @Test fun mediaStatusJoinsClientMediaIdsIntoQuery() = runTest {
        server.enqueue(MockResponse().setBody(
            """[{"clientMediaId":"a","delivered":true,"waitingSeconds":0},{"clientMediaId":"b","delivered":false,"waitingSeconds":5}]"""
        ))

        val result = backend.mediaStatus(listOf("a", "b"))

        assertEquals(2, result.size)
        val request = server.takeRequest()
        assertEquals("/api/mobile/media/status?clientMediaIds=a,b", request.path)
    }
    @Test fun audioOrganizationConsentAndResultKeepOriginalBytes() = runTest {
        session.save("synthetic-organize-session")
        val original = byteArrayOf(5, 8, 13)
        val file = File.createTempFile("capture-organize", ".m4a").apply { writeBytes(original) }
        try {
            for (state in listOf("ready", "needs_review", "failed")) {
                server.enqueue(MockResponse().setBody("""{"code":0,"permit":"synthetic-permit"}"""))
                server.enqueue(MockResponse().setBody("""{"code":0,"id":9,"clientMediaId":"audio-id","delivered":false,"organization":{"state":"$state","originalName":"audio.m4a","fileName":"Interview.m4a","archiveName":"Interview-audio-id.m4a","tags":["Interview"]}}"""))
                val result = backend.upload(file, "desktop", "project", "audio-id", "audio.m4a", "audio", "2026-10-30T10:00:00+08:00", organize = true) {}
                assertEquals(state, result.organization?.state)
                assertEquals("Interview-audio-id.m4a", result.organization?.archiveName)
                assertArrayEquals(original, file.readBytes())
                server.takeRequest() // the permit
                val body = server.takeRequest().body.readUtf8()
                assertTrue(body.contains("name=\"organize\"\r\n\r\ntrue"))
                assertTrue(body.contains("name=\"clientMediaId\"\r\n\r\naudio-id"))
            }
        } finally { file.delete() }
    }


    /** dev-board#2650: the separate consent for AI in the cloud. */
    @Test fun cloudConsentReadsAnswersAndAnOldServerHasNoQuestion() = runTest {
        server.enqueue(MockResponse().setBody("""{"code":0,"data":{"state":"ask","answer":""}}"""))
        assertEquals("ask", backend.cloudConsent().state)
        assertEquals("GET", server.takeRequest().method)
        server.enqueue(MockResponse().setBody("""{"code":0,"data":{"state":"blocked","answer":"no"}}"""))
        assertEquals("no", backend.setCloudConsent(false).answer)
        server.takeRequest().let { assertEquals("DELETE", it.method); assertEquals("/api/mobile/ai-consent", it.path) }
        server.enqueue(MockResponse().setBody("""{"code":0,"data":{"state":"ok","answer":"yes"}}"""))
        assertEquals("yes", backend.setCloudConsent(true).answer)
        assertEquals("POST", server.takeRequest().method)
        server.enqueue(MockResponse().setResponseCode(404).setBody("""{"code":1}"""))
        assertEquals("ok", backend.cloudConsent().state)
        server.enqueue(MockResponse().setResponseCode(404).setBody("""{"code":1}"""))
        assertTrue(runCatching { backend.setCloudConsent(false) }.exceptionOrNull() is ApiError)
    }
}
