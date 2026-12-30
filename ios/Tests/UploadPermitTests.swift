// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#484: the server is asked before a capture is sent, and a refused one stays on the phone.
final class UploadPermitTests: XCTestCase {
    private let desk = RelayProject(deviceId: "dev-1", deviceName: nil, key: "p1", name: "Matter")
    private let device = DeviceFacts(model: "test", osVersion: "test", appVersion: "test")
    private let account = UploadAccount(binding: "account-a", session: "session-a")
    private var root: URL!

    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    // MARK: - The queue

    private actor Cloud {
        var refusals: [UUID: String] = [:]
        var asked: [UUID] = []
        func refuse(_ id: UUID, _ kind: String?) { refusals[id] = kind }
        func take(_ id: UUID) throws {
            asked.append(id)
            if let kind = refusals[id] { throw APIError(message: "refused by the server", kind: kind) }
        }
    }

    private func queue(_ store: EvidenceStore, _ cloud: Cloud) async -> UploadQueue {
        let queue = UploadQueue(store: store, send: { item, _, _, _ in try await cloud.take(item.id) })
        let account = account
        await queue.configure(account: { account })
        await queue.configure(scratchWritable: { .yes })
        return queue
    }

    private func photo(_ store: EvidenceStore, at seconds: TimeInterval) async throws -> CaptureItem {
        try await store.save(data: Data([1]), kind: .photo, capturedAt: Date(timeIntervalSince1970: seconds), location: nil,
                             device: device, project: desk,
                             stamp: CaptureStamp(accountScope: account.binding, captureSession: account.session))
    }

    private func item(_ store: EvidenceStore, _ id: UUID) async throws -> CaptureItem {
        let items = try await store.loadAll()
        return try XCTUnwrap(items.first { $0.id == id })
    }

    func testARefusedCaptureWaitsForTheUserAndHoldsUpNothing() async throws {
        for kind in ["UPLOAD_RESTRICTED", "UPLOAD_POLICY_UNKNOWN"] {
            let folder = root.appendingPathComponent(kind)
            let store = EvidenceStore(root: folder), cloud = Cloud()
            let first = try await photo(store, at: 100), second = try await photo(store, at: 200)
            await cloud.refuse(first.id, kind)
            await cloud.refuse(second.id, kind)
            let queue = await queue(store, cloud)
            await queue.kick()

            let asked = await cloud.asked
            XCTAssertEqual(Set(asked), [first.id, second.id], "\(kind): a refusal stopped the captures behind it")
            for id in [first.id, second.id] {
                let refused = try await item(store, id)
                XCTAssertEqual(refused.state, .failed)
                XCTAssertTrue(refused.retryByHand)
                XCTAssertEqual(refused.lastError, "refused by the server")
                XCTAssertTrue(FileManager.default.fileExists(atPath: refused.localURL.path), "the original left the phone")
            }

            // Also after a restart: a new queue over the same files.
            let restartedStore = EvidenceStore(root: folder)
            let restarted = await self.queue(restartedStore, cloud)
            await restarted.autoKick()
            let afterRestart = await cloud.asked.count
            XCTAssertEqual(afterRestart, 2, "\(kind): sent again without the user")

            await cloud.refuse(first.id, nil)
            let plan = try await restarted.retryPlan([first.id])
            try await restarted.retry(plan, confirmed: true)
            let sent = try await item(restartedStore, first.id)
            XCTAssertEqual(sent.state, .uploaded)
            XCTAssertFalse(sent.retryByHand)
        }
    }

    func testAnyOtherRefusalIsRetriedAutomatically() async throws {
        let store = EvidenceStore(root: root), cloud = Cloud()
        let photo = try await photo(store, at: 100)
        await cloud.refuse(photo.id, "UPLOAD_PERMIT_REQUIRED")
        await queue(store, cloud).kick()
        let failed = try await item(store, photo.id)
        XCTAssertEqual(failed.state, .failed)
        XCTAssertFalse(failed.retryByHand)

        await cloud.refuse(photo.id, nil)
        await queue(store, cloud).autoKick()
        let sent = try await item(store, photo.id)
        XCTAssertEqual(sent.state, .uploaded)
    }

    // MARK: - The requests

    private func upload(permit status: Int, _ body: String) async throws -> Error? {
        PermitStub.reset(status: status, body: body)
        let binding = "cloudEpoch.v1.https://addin.aiworkdeck.com:41"
        let saved = UserDefaults.standard.object(forKey: binding)
        UserDefaults.standard.removeObject(forKey: binding)
        await CloudEpoch.shared.invalidate()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PermitStub.self]
        let api = API(session: URLSession(configuration: configuration))
        let capture = try await photo(EvidenceStore(root: root), at: 100)
        var failure: Error?
        do {
            try await api.upload(item: capture, project: desk, fileName: "photo.jpg",
                                 account: ArchiveMoveAccount(binding: "account-a", baseURL: URL(string: "https://addin.aiworkdeck.com")!,
                                                             sessionID: "synthetic")) { _ in }
        } catch { failure = error }
        await CloudEpoch.shared.invalidate()
        if let saved { UserDefaults.standard.set(saved, forKey: binding) } else { UserDefaults.standard.removeObject(forKey: binding) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.localURL.path))
        return failure
    }

    func testTheFileGoesWithThePermitItWasGiven() async throws {
        let failure = try await upload(permit: 200, #"{"code":0,"permit":"permit-1"}"#)
        XCTAssertNil(failure)
        XCTAssertEqual(PermitStub.paths, ["/api/mobile/media/permits", "/api/mobile/media"])
        XCTAssertEqual(PermitStub.sentPermit, "permit-1")
        XCTAssertEqual(PermitStub.asked, ["deviceId": "dev-1", "projectKey": "p1", "mediaType": "image"])
    }

    func testNoFileIsSentWithoutAPermit() async throws {
        for (status, body) in [(200, #"{"code":1,"kind":"UPLOAD_RESTRICTED","message":"stays here"}"#),
                               (200, #"{"code":0}"#), (200, "<html>"), (500, "")] {
            let failure = try await upload(permit: status, body)
            XCTAssertNotNil(failure, body)
            XCTAssertEqual(PermitStub.paths, ["/api/mobile/media/permits"], body)
        }
        let refused = try await upload(permit: 200, #"{"code":1,"kind":"UPLOAD_RESTRICTED","message":"stays here"}"#)
        XCTAssertEqual((refused as? APIError)?.kind, "UPLOAD_RESTRICTED")
        XCTAssertEqual(refused?.localizedDescription, "stays here")
    }

    func testAServerWithoutPermitsGetsTheFileAsBefore() async throws {
        let failure = try await upload(permit: 404, "")
        XCTAssertNil(failure)
        XCTAssertEqual(PermitStub.paths, ["/api/mobile/media/permits", "/api/mobile/media"])
        XCTAssertNil(PermitStub.sentPermit)
    }
}

private final class PermitStub: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = ""
    /// The uploads and the permit requests, in order.
    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var sentPermit: String?
    nonisolated(unsafe) static var asked: [String: String]?

    static func reset(status: Int, body: String) {
        self.status = status; self.body = body
        paths = []; sentPermit = nil; asked = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var status = 200
        var body = #"{"code":0}"#
        let path = request.url!.path
        switch path {
        case "/api/auth/me":
            body = #"{"code":0,"data":{"id":41,"username":"test","displayName":"test","avatarUrl":"","role":"USER"}}"#
        case "/api/mobile/billing/cloud-state": body = #"{"cloudAccess":{"epoch":3}}"#
        case "/api/mobile/media/permits":
            Self.paths.append(path)
            Self.asked = Self.read(request).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
            (status, body) = (Self.status, Self.body)
        case "/api/mobile/media":
            Self.paths.append(path)
            Self.sentPermit = request.value(forHTTPHeaderField: "X-Upload-Permit")
        default: break
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    /// A session hands a body to a protocol as a stream.
    private static func read(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { return data }
            data.append(contentsOf: buffer[0..<count])
        }
    }
}
