// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

final class CaptureOrganizationTests: XCTestCase {
    func testConsentIsOffByDefaultAndIsolatedBySessionAndSite() throws {
        let nonce = UUID().uuidString
        let a = CaptureOrganizationStore.scope(baseURL: URL(string: "https://a.invalid")!, sessionID: nonce)!
        let b = CaptureOrganizationStore.scope(baseURL: URL(string: "https://b.invalid")!, sessionID: nonce)!
        let c = CaptureOrganizationStore.scope(baseURL: URL(string: "https://a.invalid")!, sessionID: nonce + "-new")!
        defer { CaptureOrganizationStore.setEnabled(false, scope: a) }
        XCTAssertFalse(CaptureOrganizationStore.enabled(scope: a))
        CaptureOrganizationStore.setEnabled(true, scope: a)
        XCTAssertTrue(CaptureOrganizationStore.enabled(scope: a))
        XCTAssertFalse(CaptureOrganizationStore.enabled(scope: b))
        XCTAssertFalse(CaptureOrganizationStore.enabled(scope: c))
        XCTAssertFalse(CaptureOrganizationStore.enabled(scope: nil))
        XCTAssertFalse(a.contains(nonce))
    }
    func testResultRoundTripPreservesOriginalAndArchiveNamesAndScope() throws {
        let scope = UUID().uuidString, id = UUID()
        let json = #"{"state":"ready","originalName":"original.jpg","fileName":"certificate.jpg","archiveName":"certificate-uuid.jpg","tags":["Certificate"],"fields":{"identifier":"TEST-1"}}"#
        let result = try JSONDecoder().decode(CaptureOrganization.self, from: Data(json.utf8))
        CaptureOrganizationStore.save(result, id: id, scope: scope)
        defer { UserDefaults.standard.removeObject(forKey: "captureOrganize.result." + scope + "." + id.uuidString.lowercased()) }
        let stored = try XCTUnwrap(CaptureOrganizationStore.result(id: id, scope: scope))
        XCTAssertEqual(stored.originalName, "original.jpg")
        XCTAssertEqual(stored.archiveName, "certificate-uuid.jpg")
        XCTAssertEqual(stored.tags, ["Certificate"])
        XCTAssertNil(CaptureOrganizationStore.result(id: id, scope: scope + "other"))
        CaptureOrganizationStore.removeResults(ids: [id])
        XCTAssertNil(CaptureOrganizationStore.result(id: id, scope: scope))
    }

    /// dev-board#2377: a refusal under the zero-retention default model carries organization.notice; the phone shows it as is.
    func testFailedNoticeReplacesGenericTextOnlyWhenPresent() throws {
        let sentence = "Photo sorting is off because the Default Model keeps no data. Choose another model in Settings."
        let withNotice = try JSONDecoder().decode(CaptureOrganization.self, from: Data(#"{"state":"failed","tags":[],"notice":"\#(sentence)"}"#.utf8))
        XCTAssertEqual(withNotice.caption, sentence)
        let without = try JSONDecoder().decode(CaptureOrganization.self, from: Data(#"{"state":"failed","tags":[]}"#.utf8))
        XCTAssertNil(without.notice)
        XCTAssertEqual(without.caption, tr("organize.notApplied"))
        XCTAssertEqual(CaptureOrganization(state: "failed", notice: "  ").caption, tr("organize.notApplied"))
        XCTAssertEqual(CaptureOrganization(state: "ready", notice: sentence).caption, tr("organize.ready"))
        XCTAssertEqual(CaptureOrganization(state: "unknown", notice: sentence).caption, tr("organize.unknown"))
        let scope = UUID().uuidString, id = UUID()
        CaptureOrganizationStore.save(withNotice, id: id, scope: scope)
        defer { CaptureOrganizationStore.removeResults(ids: [id]) }
        XCTAssertEqual(try XCTUnwrap(CaptureOrganizationStore.result(id: id, scope: scope)).caption, sentence)
    }
}
