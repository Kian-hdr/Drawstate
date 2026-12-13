import AppKit
import XCTest
@testable import Drawstate

final class DrawstateMenuRuntimeTypographyTests: XCTestCase {
    func testOnlyDurationUnitsBecomeSmallAndRaised() throws {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        for time in ["1h35m", "3h05m", "30m", "3h 05m"] {
            let prefix = "−27W 36% "
            let title = NSAttributedString(string: prefix + time, attributes: [.font: font])
            let styled = DrawstateMenuRuntimeTypography.style(title, runtime: time, font: font)
            XCTAssertEqual(styled.string, title.string)
            for (index, character) in styled.string.enumerated() {
                let unit = index >= prefix.count && (character == "h" || character == "m")
                let displayFont = try XCTUnwrap(styled.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
                XCTAssertEqual(displayFont.pointSize, unit ? 9.75 : 13, accuracy: 0.1)
                let offset = styled.attribute(.baselineOffset, at: index, effectiveRange: nil) as? Double ?? 0
                XCTAssertEqual(offset, unit ? 1.43 : 0, accuracy: 0.1)
            }
        }
    }

    func testStatusWordsAndNonRuntimeTextArePreserved() {
        let font = NSFont.systemFont(ofSize: 13)
        let title = NSAttributedString(string: "3m 27W Full", attributes: [.font: font])
        XCTAssertEqual(DrawstateMenuRuntimeTypography.style(title, runtime: "Full", font: font), title)
        XCTAssertEqual(DrawstateMenuRuntimeTypography.style(title, runtime: "3m", font: font), title)
    }
}
