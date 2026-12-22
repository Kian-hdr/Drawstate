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

    func testRuntimeLoadingDotsReservesACompactSlotInTheNativeStatusButton() async throws {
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
                button.attributedTitle = RuntimeLoadingDots.reservingSpace(in: button.attributedTitle)
                let slotWidth = cell.cellSize.width - baseWidth
                XCTAssertGreaterThanOrEqual(slotWidth, RuntimeLoadingDots.size.width)
                XCTAssertLessThanOrEqual(slotWidth, 30)
            }

            let dots = RuntimeLoadingDots()
            dots.install(in: button)
            dots.setLoading(true, reduceMotion: false)
            button.setFrameSize(NSSize(width: cell.cellSize.width, height: 24))
            dots.position(in: button, groupedWithBattery: false)
            XCTAssertTrue(button.bounds.contains(dots.frame))
            XCTAssertEqual(dots.frame.width, 18)
            XCTAssertEqual(dots.frame.midY, button.bounds.midY)
            XCTAssertNil(dots.hitTest(NSPoint(x: 7, y: 4)))
        }
    }

    func testRuntimeLoadingDotsStayBesideThePowerImageAsMenuTextChanges() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            defer { NSStatusBar.system.removeStatusItem(item) }
            let button = try XCTUnwrap(item.button)
            let cell = try XCTUnwrap(button.cell)
            let dots = RuntimeLoadingDots()
            dots.install(in: button)
            let battery = DrawstateMenuIconFactory.batteryPercentageImage(75)
            for status in [DrawstateMenuPowerStatus.battery, .charging] {
                let powerImage = DrawstateMenuIconFactory.addingPowerStatus(status, to: battery)
                button.image = RuntimeLoadingDots.reservingSpace(beside: powerImage)
                for title in ["", "−8W", "+102 W"] {
                    button.title = title
                    button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
                    button.setFrameSize(NSSize(width: cell.cellSize.width + 12, height: 24))
                    dots.position(in: button, groupedWithBattery: true)

                    let imageRect = cell.imageRect(forBounds: button.bounds)
                    let iconScale = imageRect.width / (powerImage.size.width + RuntimeLoadingDots.size.width)
                    XCTAssertEqual(dots.frame.midX, imageRect.minX + (powerImage.size.width + 9) * iconScale,
                                   accuracy: 0.01)
                    XCTAssertEqual(dots.frame.midY, imageRect.midY, accuracy: 0.01)
                    XCTAssertTrue(button.bounds.contains(dots.frame))
                    if !title.isEmpty {
                        XCTAssertLessThanOrEqual(dots.frame.maxX, cell.titleRect(forBounds: button.bounds).minX + 0.5)
                    }

                    let anchor = DrawstatePopoverAnchor.rect(for: button, batteryWidth: battery.size.width)
                    XCTAssertEqual(anchor.width, battery.size.width * iconScale, accuracy: 0.01)
                }
            }
        }
    }

    func testRuntimeLoadingDotsKeepTheirPositionsAndAnimationPhases() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let indicator = RuntimeLoadingDots()
            indicator.setLoading(true, reduceMotion: false)
            let dots = try XCTUnwrap(indicator.layer?.sublayers?.first?.sublayers)
            XCTAssertEqual(dots.map(\.position), [CGPoint(x: 4, y: 4), CGPoint(x: 9, y: 4), CGPoint(x: 14, y: 4)])
            XCTAssertEqual(dots.map { $0.bounds.size }, Array(repeating: CGSize(width: 3, height: 3), count: 3))
            let animations = try dots.map { try XCTUnwrap($0.animation(forKey: "fade") as? CAKeyframeAnimation) }
            for animation in animations {
                XCTAssertEqual(animation.keyPath, "opacity")
                XCTAssertEqual(animation.duration, 1.35)
                XCTAssertEqual(animation.values?.compactMap { ($0 as? NSNumber)?.doubleValue }, [0.3, 1, 0.3])
                XCTAssertEqual(animation.keyTimes?.map(\.doubleValue), [0, 0.45, 1])
            }
            XCTAssertEqual(animations[0].beginTime - animations[1].beginTime, 1.19, accuracy: 0.001)
            XCTAssertEqual(animations[0].beginTime - animations[2].beginTime, 1.03, accuracy: 0.001)

            for _ in 0..<12 { indicator.setLoading(true, reduceMotion: false) }
            XCTAssertEqual(dots.compactMap { $0.animation(forKey: "fade")?.beginTime }, animations.map(\.beginTime))

            indicator.setLoading(true, reduceMotion: true)
            XCTAssertFalse(indicator.isHidden)
            XCTAssertTrue(dots.allSatisfy { $0.animation(forKey: "fade") == nil && $0.opacity == 1 })

            indicator.setLoading(true, reduceMotion: false)
            indicator.setLoading(false, reduceMotion: false)
            XCTAssertTrue(indicator.isHidden)
            XCTAssertTrue(dots.allSatisfy { $0.animation(forKey: "fade") == nil })

            indicator.setLoading(true, reduceMotion: false)
            RuntimeLoadingDotsRepresentable.dismantleNSView(indicator, coordinator: ())
            XCTAssertTrue(indicator.isHidden)
            XCTAssertTrue(dots.allSatisfy { $0.animation(forKey: "fade") == nil })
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
