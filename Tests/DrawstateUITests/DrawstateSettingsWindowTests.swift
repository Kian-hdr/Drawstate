import AppKit
import SwiftUI
import XCTest
@testable import Drawstate

final class DrawstateSettingsWindowTests: XCTestCase {
    @MainActor
    func testSettingsOpensASingleStandaloneWindowThatCanCloseAndReopen() throws {
        _ = NSApplication.shared
        let delegate = DrawstateAppDelegate()
        let settingsID = NSUserInterfaceItemIdentifier("Drawstate.Settings")
        defer {
            NSApp.windows.filter { $0.identifier == settingsID }.forEach { $0.close() }
        }

        delegate.showSettings()
        let first = try XCTUnwrap(NSApp.windows.first { $0.identifier == settingsID && $0.isVisible })
        XCTAssertEqual(first.title, "Drawstate Settings")
        XCTAssertTrue(first.styleMask.contains([.closable, .resizable]))
        XCTAssertTrue(first.contentView is NSHostingView<DrawstateSettings>)

        delegate.showSettings()
        XCTAssertEqual(NSApp.windows.filter { $0.identifier == settingsID && $0.isVisible }, [first])

        first.close()
        XCTAssertFalse(first.isVisible)
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        delegate.showSettings()
        let reopened = try XCTUnwrap(NSApp.windows.first { $0.identifier == settingsID && $0.isVisible })
        XCTAssertFalse(reopened === first)
    }
}
