import AppKit
import SwiftUI
import XCTest
@testable import Drawstate

final class DrawstateSettingsWindowTests: XCTestCase {
    @MainActor
    func testAboutHeaderUsesBundleVersionAndAppearanceSpecificIcons() throws {
        _ = NSApplication.shared
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("app")
        let contents = location.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: location) }
        let info = ["CFBundleIdentifier": "com.drawstate.about-test",
                    "CFBundleShortVersionString": "9.8.7", "CFBundleVersion": "42"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let appearanceAssets = root.appendingPathComponent("Resources/AppIconAppearances")
        for appearance in ["Light", "Dark"] {
            try FileManager.default.copyItem(
                at: appearanceAssets.appendingPathComponent("AppIcon-\(appearance)-1024.png"),
                to: resources.appendingPathComponent("AboutIcon-\(appearance).png")
            )
        }

        let header = DrawstateAboutHeader(bundle: try XCTUnwrap(Bundle(url: location)))
        XCTAssertEqual(header.versionLabel, "Version 9.8.7 (42)")
        for (scheme, suffix) in [(ColorScheme.light, "Light"), (.dark, "Dark")] {
            let icon = header.icon(for: scheme)
            let expected = try XCTUnwrap(NSImage(contentsOf: resources.appendingPathComponent("AboutIcon-\(suffix).png")))
            XCTAssertEqual(icon.tiffRepresentation, expected.tiffRepresentation)
            let renderer = ImageRenderer(content: header.padding(12).background(.background)
                .environment(\.colorScheme, scheme))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertGreaterThan(image.width, 128)
            if let directory = ProcessInfo.processInfo.environment["DRAWSTATE_ABOUT_QA_DIR"] {
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("About_\(suffix).png"))
            }
        }
    }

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
