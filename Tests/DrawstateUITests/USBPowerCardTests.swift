#if !APP_STORE
import AppKit
import SwiftUI
import XCTest
@testable import Drawstate
@testable import DrawstateCore

final class USBPowerCardTests: XCTestCase {
    @MainActor
    func testElectricalDetailsRetainAvailableValuesAndShowMissingUnits() {
        XCTAssertEqual(USBPowerCard.electricalDetails(voltage: 19.70, current: 1.83), "19.70 V · 1.83 A")
        XCTAssertEqual(USBPowerCard.electricalDetails(voltage: 19.70, current: nil), "19.70 V · — A")
        XCTAssertEqual(USBPowerCard.electricalDetails(voltage: nil, current: 0.06), "— V · 0.06 A")
        XCTAssertEqual(USBPowerCard.electricalDetails(voltage: nil, current: nil), "— V · — A")
        XCTAssertEqual(USBPowerCard.electricalDetails(voltage: .infinity, current: .nan), "— V · — A")
    }

    func testMissingElectricalDetailsReserveTheSameRowHeight() async {
        await MainActor.run {
            func snapshot(inputDetails: Bool, outputDetails: Bool) -> USBPowerSnapshot {
                let output: [String: Any] = outputDetails
                    ? ["PortIndex": 1, "Watts": 305, "Current": 58, "AdapterVoltage": 5210]
                    : ["PortIndex": 1, "Watts": 305]
                var sample = USBPowerParser.parse([output])
                sample.externalPowerConnected = true
                sample.connectedPorts = [PowerPortIdentity(.usbC, number: 1), PowerPortIdentity(.usbC, number: 2)]
                sample.inputs = [PortInputPower(
                    id: PowerPortIdentity(.usbC, number: 2),
                    watts: 36,
                    voltage: inputDetails ? 20 : nil,
                    current: inputDetails ? 1.8 : nil,
                    isSelected: true
                )]
                XCTAssertEqual(sample.visibleOutputs.count, 1)
                XCTAssertEqual(sample.inputs.count, 1)
                return sample
            }
            let snapshots = [
                snapshot(inputDetails: true, outputDetails: true),
                snapshot(inputDetails: false, outputDetails: true),
                snapshot(inputDetails: true, outputDetails: false),
                snapshot(inputDetails: false, outputDetails: false)
            ]
            for width in [CGFloat(280), 330, 370] {
                let heights = snapshots.map { snapshot in
                    let view = USBPowerCard(snapshot: snapshot).padding(16).frame(width: width)
                    let host = NSHostingController(rootView: view)
                    return host.sizeThatFits(in: NSSize(width: width, height: 1000)).height
                }
                XCTAssertEqual(heights[0], heights[1], accuracy: 0.5)
                XCTAssertEqual(heights[0], heights[2], accuracy: 0.5)
                XCTAssertEqual(heights[0], heights[3], accuracy: 0.5)
            }
        }
    }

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
