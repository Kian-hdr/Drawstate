import AppKit
import SwiftUI
import XCTest
@testable import Drawstate

final class DrawstatePopoverSizingTests: XCTestCase {
    @MainActor
    func testClosedPopoverCanReleaseDashboardHost() async throws {
        let layout = DrawstatePopoverLayout()
        let monitor = PowerMonitor(startMonitoring: false)
        weak var releasedHost: NSHostingController<DrawstatePanel>?
        weak var releasedPopover: NSPopover?
        autoreleasepool {
            let popover = NSPopover()
            releasedPopover = popover
            let host = NSHostingController(rootView: DrawstatePanel(monitor: monitor, layout: layout, openSettings: {}))
            releasedHost = host
            popover.contentViewController = host
            DrawstatePopoverSizing.prepare(popover, host: host, width: layout.width)
            XCTAssertNotNil(releasedHost)
            popover.contentViewController = nil
        }
        for _ in 0..<10 {
            if releasedHost == nil && releasedPopover == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(releasedHost, "A closed popover must not retain the dashboard hosting controller")
        XCTAssertNil(releasedPopover, "A closed dashboard must release its native popover container")
    }

    func testNativePopoverKnowsDashboardWidthBeforeOpening() async {
        await MainActor.run {
            let layout = DrawstatePopoverLayout()
            layout.update(for: NSScreen.main)
            let host = NSHostingController(rootView: DrawstatePanel(monitor: PowerMonitor(), layout: layout, openSettings: {}))
            let popover = NSPopover()
            popover.contentViewController = host
            DrawstatePopoverSizing.prepare(popover, host: host, width: layout.width)
            XCTAssertEqual(popover.contentSize.width, layout.width, accuracy: 0.5,
                           "AppKit must know the full width before it chooses a screen-edge position")
            XCTAssertGreaterThan(popover.contentSize.height, 100)
            XCTAssertEqual(host.preferredContentSize.width, layout.width, accuracy: 0.5)
            XCTAssertEqual(host.view.frame.size, popover.contentSize)

            // Reopening after replacing the content must measure again.
            host.rootView = DrawstatePanel(monitor: PowerMonitor(), layout: layout, openSettings: {})
            DrawstatePopoverSizing.prepare(popover, host: host, width: layout.width)
            XCTAssertEqual(popover.contentSize.width, layout.width, accuracy: 0.5)
        }
    }
    func testNativeWindowFitsAtBothScreenEdges() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let screen = try XCTUnwrap(NSScreen.main)
            let visible = screen.visibleFrame
            let layout = DrawstatePopoverLayout()
            layout.update(for: screen)
            for x in [visible.minX + 2, visible.maxX - 42] {
                let anchorWindow = NSPanel(
                    contentRect: NSRect(x: x, y: visible.maxY - 30, width: 40, height: 24),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
                )
                anchorWindow.isReleasedWhenClosed = false
                let button = NSButton(frame: NSRect(x: 0, y: 0, width: 40, height: 24))
                button.image = NSImage(systemSymbolName: "battery.100percent", accessibilityDescription: nil)
                anchorWindow.contentView = button
                anchorWindow.orderBack(nil)
                let host = NSHostingController(rootView: DrawstatePanel(monitor: PowerMonitor(), layout: layout, openSettings: {}))
                host.sizingOptions.insert(.preferredContentSize)
                let popover = NSPopover()
                popover.animates = false
                popover.contentViewController = host
                defer { popover.close(); anchorWindow.close() }
                DrawstatePopoverSizing.prepare(popover, host: host, width: layout.width)
                popover.show(relativeTo: DrawstatePopoverAnchor.rect(for: button), of: button, preferredEdge: .minY)
                let window = try XCTUnwrap(host.view.window)
                let frame = window.frame
                XCTAssertGreaterThanOrEqual(frame.minX, visible.minX)
                XCTAssertLessThanOrEqual(frame.maxX, visible.maxX)
                XCTAssertGreaterThanOrEqual(frame.minY, visible.minY)
                XCTAssertEqual(popover.contentSize.width, layout.width, accuracy: 0.5)
                XCTAssertEqual(popover.positioningRect, DrawstatePopoverAnchor.rect(for: button))
            }
        }
    }

}
