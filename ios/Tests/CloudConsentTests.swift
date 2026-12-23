// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// dev-board#2650: the separate consent for AI in the cloud.
final class CloudConsentTests: XCTestCase {
    private func api(_ status: Int, _ body: String) -> API {
        ConsentStub.reply = (status, Data(body.utf8)); ConsentStub.methods = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ConsentStub.self]
        return API(session: URLSession(configuration: configuration))
    }

    func testAnswersAreReadAndSent() async throws {
        let first = try await api(200, #"{"code":0,"data":{"state":"ask","answer":""}}"#).cloudConsent()
        XCTAssertEqual(first, API.CloudConsent(state: .ask, answer: .none))
        let no = try await api(200, #"{"code":0,"data":{"state":"blocked","answer":"no"}}"#).setCloudConsent(false)
        XCTAssertEqual(no, API.CloudConsent(state: .blocked, answer: .no))
        XCTAssertEqual(ConsentStub.methods, ["DELETE"])
        _ = try await api(200, #"{"code":0,"data":{"state":"ok","answer":"yes"}}"#).setCloudConsent(true)
        XCTAssertEqual(ConsentStub.methods, ["POST"])
    }

    func testAnOldServerHasNoQuestionButAnAnswerIsNeverSilentlyLost() async throws {
        let old = try await api(404, #"{"code":1}"#).cloudConsent()
        XCTAssertEqual(old.state, .ok)
        do { _ = try await api(404, #"{"code":1}"#).setCloudConsent(false); XCTFail("a refusal that was not stored must be reported") } catch {}
        do { _ = try await api(200, #"{"code":4010}"#).cloudConsent(); XCTFail("signed out") } catch {}
    }
}

private final class ConsentStub: URLProtocol {
    nonisolated(unsafe) static var reply = (200, Data())
    nonisolated(unsafe) static var methods: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.path == "/api/mobile/ai-consent" { Self.methods.append(request.httpMethod ?? "") }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.reply.0, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.reply.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
