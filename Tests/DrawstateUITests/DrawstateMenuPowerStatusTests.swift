import AppKit
import QuartzCore
import XCTest
import DrawstateCore
@testable import Drawstate

final class DrawstateMenuPowerStatusTests: XCTestCase {
    func testConnectionSurvivesPausedFullAndBatteryDischarge() {
        var sample = PowerSample()
        sample.externalConnected = true
        sample.state = .paused
        XCTAssertEqual(DrawstateMenuPowerStatus(sample: sample), .paused)
        sample.state = .full
        sample.fullyCharged = true
        XCTAssertEqual(DrawstateMenuPowerStatus(sample: sample), .full)
        sample.fullyCharged = false
        sample.state = .battery
        sample.batteryFlowWatts = -15 // A weak adapter can coexist with discharge.
        XCTAssertEqual(DrawstateMenuPowerStatus(sample: sample), .pluggedIn)
        sample.isCharging = true
        XCTAssertEqual(DrawstateMenuPowerStatus(sample: sample), .charging)
        sample.externalConnected = false
        sample.isCharging = false
        XCTAssertEqual(DrawstateMenuPowerStatus(sample: sample), .battery)
        sample.state = .unavailable
        XCTAssertEqual(DrawstateMenuPowerStatus(sample: sample), .unavailable)
        sample.externalConnected = true
        XCTAssertEqual(DrawstateMenuPowerStatus(sample: sample), .pluggedIn)
    }

    func testAccessibleDescriptionsExplainConnectionAndChargingSeparately() {
        XCTAssertEqual(DrawstateMenuPowerStatus.charging.description, "Plugged in, charging")
        XCTAssertEqual(DrawstateMenuPowerStatus.paused.description, "Plugged in, charging paused")
        XCTAssertEqual(DrawstateMenuPowerStatus.paused.symbolName, "pause.fill")
        XCTAssertEqual(DrawstateMenuPowerStatus.pluggedIn.symbolName, "powerplug.fill")
        XCTAssertEqual(DrawstateMenuPowerStatus.full.description, "Plugged in, fully charged")
        XCTAssertEqual(DrawstateMenuPowerStatus.pluggedIn.description, "Plugged in, not charging")
        XCTAssertNil(DrawstateMenuPowerStatus.battery.symbolName)
        XCTAssertNil(DrawstateMenuPowerStatus.unavailable.symbolName)
    }

    func testRuntimeLoadingLineReservesACompactSlotInTheNativeStatusButton() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            defer { NSStatusBar.system.removeStatusItem(item) }
            let button = try XCTUnwrap(item.button)
            let cell = try XCTUnwrap(button.cell)
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            for title in ["", "+43W"] {
                button.title = title
                let baseWidth = cell.cellSize.width
                button.attributedTitle = RuntimeLoadingLine.reservingSpace(in: button.attributedTitle)
                let slotWidth = cell.cellSize.width - baseWidth
                XCTAssertGreaterThanOrEqual(slotWidth, RuntimeLoadingLine.size.width)
                XCTAssertLessThanOrEqual(slotWidth, 30)
            }

            let line = RuntimeLoadingLine()
            line.install(in: button)
            line.setLoading(true, reduceMotion: false)
            button.setFrameSize(NSSize(width: cell.cellSize.width, height: 24))
            button.layoutSubtreeIfNeeded()
            XCTAssertTrue(button.bounds.contains(line.frame))
            XCTAssertEqual(line.frame.width, 18)
            XCTAssertEqual(line.frame.midY, button.bounds.midY)
            XCTAssertNil(line.hitTest(NSPoint(x: 7, y: 4)))
        }
    }

    func testRuntimeLoadingLineKeepsItsAnimationPhaseAcrossRefreshes() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let line = RuntimeLoadingLine()
            line.setLoading(true, reduceMotion: false)
            let track = try XCTUnwrap(line.layer?.sublayers?.first)
            let segment = try XCTUnwrap(track.sublayers?.first)
            let animation = try XCTUnwrap(segment.animation(forKey: "slide") as? CABasicAnimation)
            XCTAssertEqual(track.bounds.size, CGSize(width: 18, height: 2))
            XCTAssertEqual(animation.duration, 0.72)
            XCTAssertEqual(animation.fromValue as? CGFloat, 3)
            XCTAssertEqual(animation.toValue as? CGFloat, 15)
            XCTAssertTrue(animation.autoreverses)

            for _ in 0..<12 { line.setLoading(true, reduceMotion: false) }
            XCTAssertEqual(segment.animation(forKey: "slide")?.beginTime, animation.beginTime)

            line.setLoading(true, reduceMotion: true)
            XCTAssertNil(segment.animation(forKey: "slide"))
            XCTAssertFalse(line.isHidden)
            XCTAssertEqual(segment.position.x, 9)

            line.setLoading(true, reduceMotion: false)
            line.setLoading(false, reduceMotion: false)
            XCTAssertTrue(line.isHidden)
            XCTAssertNil(segment.animation(forKey: "slide"))
        }
    }

    func testBadgesPreserveBatteryPixelsAndRenderInBothAppearances() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let originalAppearance = NSApp.appearance
            defer { NSApp.appearance = originalAppearance }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                for percent in [0, 20, 43, 80, 100] {
                    let battery = DrawstateMenuIconFactory.batteryPercentageImage(percent)
                    XCTAssertTrue(DrawstateMenuIconFactory.addingPowerStatus(.battery, to: battery) === battery)
                    let charging = DrawstateMenuIconFactory.addingPowerStatus(.charging, to: battery)
                    let plugged = DrawstateMenuIconFactory.addingPowerStatus(.pluggedIn, to: battery)
                    let paused = DrawstateMenuIconFactory.addingPowerStatus(.paused, to: battery)
                    XCTAssertEqual(charging.size.width, battery.size.width + 14)
                    XCTAssertEqual(plugged.size, charging.size)
                    XCTAssertEqual(paused.size, charging.size)
                    XCTAssertFalse(charging.isTemplate)
                    let batteryPixels = try raster(battery)
                    let chargingPixels = try raster(charging)
                    let pluggedPixels = try raster(plugged)
                    for x in 0..<batteryPixels.pixelsWide {
                        for y in 0..<batteryPixels.pixelsHigh {
                            XCTAssertEqual(batteryPixels.colorAt(x: x, y: y), chargingPixels.colorAt(x: x, y: y))
                        }
                    }
                    XCTAssertNotEqual(chargingPixels.representation(using: .png, properties: [:]),
                                      pluggedPixels.representation(using: .png, properties: [:]))
                    let pausedPixels = try raster(paused)
                    XCTAssertNotEqual(pausedPixels.representation(using: .png, properties: [:]),
                                      pluggedPixels.representation(using: .png, properties: [:]))
                    XCTAssertTrue((32..<44).contains { x in
                        (0..<16).contains { y in (pausedPixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 }
                    })
                    XCTAssertTrue((32..<44).contains { x in
                        (0..<16).contains { y in (pluggedPixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 }
                    })
                    if let path = ProcessInfo.processInfo.environment["DRAWSTATE_ICON_QA_DIR"] {
                        let data = try XCTUnwrap(pluggedPixels.representation(using: .png, properties: [:]))
                        try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(appearance.rawValue)_\(percent)_plug.png"))
                        let chargeData = try XCTUnwrap(chargingPixels.representation(using: .png, properties: [:]))
                        try chargeData.write(to: URL(fileURLWithPath: path).appendingPathComponent("\(appearance.rawValue)_\(percent)_charging.png"))
                    }
                }
                let fallback = try XCTUnwrap(NSImage(systemSymbolName: "battery.50percent", accessibilityDescription: nil))
                let image = DrawstateMenuIconFactory.addingPowerStatus(.pluggedIn, to: fallback)
                XCTAssertNotNil(try raster(image).representation(using: .png, properties: [:]))
            }
        }
    }

    @MainActor private func raster(_ image: NSImage) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(image.size.width), pixelsHigh: Int(image.size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }
}
