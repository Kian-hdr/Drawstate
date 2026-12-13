#if !APP_STORE
import AppKit
import SwiftUI
import XCTest
@testable import Drawstate
import DrawstateCore

final class USBPowerCardTests: XCTestCase {
    func testUSBCardFitsWithinDashboardWidth() async {
        await MainActor.run {
            let sample = USBPowerParser.parse([
                ["PortIndex": 1, "Watts": 305, "Current": 58, "AdapterVoltage": 5210],
                ["PortIndex": 3, "Watts": 6548, "Current": 1256, "AdapterVoltage": 5212]
            ])
            let view = USBPowerCard(snapshot: sample).padding(16).frame(width: 370)
            let host = NSHostingController(rootView: view)
            let size = host.sizeThatFits(in: NSSize(width: 370, height: 1000))
            XCTAssertEqual(size.width, 370, accuracy: 0.5)
            XCTAssertGreaterThan(size.height, 60)
            XCTAssertLessThan(size.height, 200)
        }
    }

    func testManyPortsKeepTheCardCompact() async {
        await MainActor.run {
            let sample = USBPowerParser.parse((1...6).map { port in
                ["PortIndex": port, "Watts": 305, "Current": 58, "AdapterVoltage": 5210]
            })
            XCTAssertEqual(sample.ports.count, 6)
            let view = USBPowerCard(snapshot: sample).padding(16).frame(width: 330)
            let host = NSHostingController(rootView: view)
            let size = host.sizeThatFits(in: NSSize(width: 330, height: 1000))
            XCTAssertEqual(size.width, 330, accuracy: 0.5)
            XCTAssertLessThan(size.height, 220)
        }
    }
}
#endif
