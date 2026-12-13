import AppKit
import XCTest
@testable import Drawstate

final class DrawstatePopoverAnchorTests: XCTestCase {
    func testArrowTargetsIconInsteadOfTelemetryLabelCenter() async {
        await MainActor.run {
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
            button.image = NSImage(size: NSSize(width: 24, height: 14))
            button.title = "100% +42 W 2h 30m"
            button.imagePosition = .imageLeading
            let anchor = DrawstatePopoverAnchor.rect(for: button)
            XCTAssertEqual(anchor, button.cell!.imageRect(forBounds: button.bounds))
            XCTAssertFalse(anchor.isEmpty)
            XCTAssertLessThan(anchor.midX, button.bounds.midX)

            button.title = "-8 W"
            button.setFrameSize(NSSize(width: 90, height: 24))
            XCTAssertEqual(DrawstatePopoverAnchor.rect(for: button), button.cell!.imageRect(forBounds: button.bounds))
        }
    }

    func testTextOnlyControlUsesItsCurrentBounds() async {
        await MainActor.run {
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 90, height: 24))
            button.title = "-8 W"
            XCTAssertEqual(DrawstatePopoverAnchor.rect(for: button), button.bounds)
            button.image = NSImage(size: NSSize(width: 24, height: 14))
            button.imagePosition = .noImage
            XCTAssertEqual(DrawstatePopoverAnchor.rect(for: button), button.bounds)
        }
    }
    func testChargingBadgeDoesNotShiftArrowAwayFromBattery() async {
        await MainActor.run {
            let battery = DrawstateMenuIconFactory.batteryPercentageImage(90)
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 140, height: 24))
            button.image = DrawstateMenuIconFactory.addingPowerStatus(.charging, to: battery)
            button.title = "31m"
            button.imagePosition = .imageLeading
            let imageRect = button.cell!.imageRect(forBounds: button.bounds)
            let anchor = DrawstatePopoverAnchor.rect(for: button, batteryWidth: battery.size.width)
            let displayedBatteryWidth = imageRect.width * battery.size.width / button.image!.size.width
            XCTAssertEqual(anchor.midX, imageRect.minX + displayedBatteryWidth / 2, accuracy: 0.5)
        }
    }

}
