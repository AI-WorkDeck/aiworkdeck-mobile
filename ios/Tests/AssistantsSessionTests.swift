// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import Workdeck

/// Who holds the assistants area: the app model, for one session.
@MainActor
final class AssistantsSessionTests: XCTestCase {
    func testTheAreaLivesAsLongAsTheSession() {
        let language = L10n.locale
        defer { L10n.locale = language }
        let app = AppModel()
        let area = app.assistants
        area.path = [.personal]
        XCTAssertTrue(app.assistants === area, "Drawing the workspace again does not start it over")
        XCTAssertNotNil(area.signedOut)
        app.switchRegion(to: .current)
        XCTAssertFalse(app.assistants === area)
        XCTAssertNil(area.signedOut, "A late reply cannot sign the next account out")
    }
}
