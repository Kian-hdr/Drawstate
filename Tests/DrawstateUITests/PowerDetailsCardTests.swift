import AppKit
import SwiftUI
import XCTest
@testable import Drawstate
import DrawstateCore

final class PowerDetailsCardTests: XCTestCase {
    @MainActor
    func testPowerDetailsFitsNormalAndNarrowWidths() throws {
        var sample = PowerSample()
        sample.voltageVolts = 13.03
        sample.currentAmps = 0
        sample.adapterRatedWatts = 100
        sample.cycleCount = 226

        let regularSize = try renderCard(sample: sample, width: 370, scheme: .dark, name: "Regular_Dark")
        XCTAssertEqual(regularSize.width, 740)
        XCTAssertLessThan(regularSize.height - 64, 195, "Normal width should use two compact rows")

        let narrowSize = try renderCard(sample: sample, width: 280, scheme: .dark, name: "Narrow_Dark")
        XCTAssertEqual(narrowSize.width, 560)
        XCTAssertGreaterThan(narrowSize.height, regularSize.height + 50, "Narrow width should show four complete readings")

        _ = try renderCard(sample: sample, width: 370, scheme: .light, name: "Regular_Light")
        _ = try renderCard(sample: PowerSample(), width: 370, scheme: .dark, name: "Unavailable_Dark")
    }

    @MainActor
    private func renderCard(sample: PowerSample, width: CGFloat, scheme: ColorScheme, name: String) throws -> CGSize {
        let renderer = ImageRenderer(content: PowerDetailsCard(sample: sample)
            .padding(16)
            .frame(width: width)
            .background(.background)
            .environment(\.colorScheme, scheme))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        if let directory = ProcessInfo.processInfo.environment["DRAWSTATE_POWER_DETAILS_QA_DIR"] {
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("Power_Details_\(name).png"))
        }
        return CGSize(width: image.width, height: image.height)
    }
}
