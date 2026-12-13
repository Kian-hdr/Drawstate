#if !APP_STORE
import XCTest
@testable import DrawstateCore

final class PowerPortInputsTests: XCTestCase {
    private func port(_ number: Int, kind: Int = 2, active: Bool = true) -> [String: Any] {
        ["ParentBuiltInPortNumber": number, "ParentBuiltInPortType": kind, "Active": active]
    }

    private func selected(_ port: [String: Any]) -> [String: Any] {
        var source = port
        source["WinningPowerSourceOption"] = ["Max Power (mW)": 100_000]
        return source
    }

    private let systemInput = ["SystemPowerIn": 81_527, "SystemCurrentIn": 4_343, "SystemVoltageIn": 18_771]

    func testThreeConnectionsDisplayOneInputAndTwoOutputs() throws {
        let ports = PowerPortConnections(
            transports: [port(1), port(2), port(4), port(1, kind: 17, active: false)],
            sources: [selected(port(1))]
        )
        var snapshot = USBPowerParser.parse([
            ["PortIndex": 2, "Watts": 476, "AdapterVoltage": 5208, "Current": 91],
            ["PortIndex": 3, "Watts": 410, "AdapterVoltage": 5214, "Current": 78]
        ])
        snapshot.connectedPorts = ports.connected
        snapshot.inputs = ports.inputPower(external: true, telemetry: systemInput)
        XCTAssertEqual(snapshot.visibleOutputs.map(\.id), [2, 3])
        XCTAssertEqual(snapshot.inputs.first?.id, PowerPortIdentity(.usbC, number: 1))
        XCTAssertEqual(try XCTUnwrap(snapshot.inputs.first?.watts), 81.527, accuracy: 0.001)
        XCTAssertEqual(snapshot.connectedUSBWithoutPower, 0)
        XCTAssertFalse(snapshot.hasIdleMagSafe)
    }

    func testSelectedMagSafeGetsMeasuredInputAndUSBIsStandby() throws {
        let ports = PowerPortConnections(
            transports: [port(1), port(1, kind: 17)],
            sources: [port(1), selected(port(1, kind: 17))]
        )
        let inputs = ports.inputPower(external: true, telemetry: systemInput)
        XCTAssertEqual(inputs.count, 2)
        XCTAssertFalse(inputs[0].isSelected)
        XCTAssertNil(inputs[0].watts)
        XCTAssertEqual(inputs[1].id.label, "MagSafe")
        XCTAssertTrue(inputs[1].isSelected)
        XCTAssertEqual(try XCTUnwrap(inputs[1].watts), 81.527, accuracy: 0.001)
        XCTAssertTrue(ports.inputPower(external: false, telemetry: systemInput).isEmpty)
    }

    func testAmbiguousWinnersDoNotShareSystemReading() {
        let ports = PowerPortConnections(
            transports: [port(1), port(2)],
            sources: [selected(port(1)), selected(port(2))]
        )
        let inputs = ports.inputPower(external: true, telemetry: systemInput)
        XCTAssertEqual(inputs.count, 2)
        XCTAssertTrue(inputs.allSatisfy { $0.watts == nil })
    }

    func testNoGhostOutputsAndNoRowsForDisconnectedJacks() {
        let ports = PowerPortConnections(transports: [port(2, active: false)], sources: [])
        var snapshot = USBPowerParser.parse([["PortIndex": 2, "Watts": 476]])
        snapshot.connectedPorts = ports.connected
        XCTAssertFalse(snapshot.hasVisiblePorts)

        snapshot.connectedPorts = [PowerPortIdentity(.usbC, number: 2)]
        XCTAssertTrue(snapshot.hasVisiblePorts)
        XCTAssertEqual(snapshot.visibleOutputs.count, 1)

        snapshot.ports[0].isStale = true
        XCTAssertTrue(snapshot.visibleOutputs.isEmpty)
        XCTAssertEqual(snapshot.connectedUSBWithoutPower, 1)
    }
}
#endif
