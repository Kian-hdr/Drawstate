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

    func testInputDetailsRejectAnElectricalPairThatDoesNotMatchPower() throws {
        let ports = PowerPortConnections(transports: [port(2)], sources: [selected(port(2))])
        let input = try XCTUnwrap(ports.inputPower(
            external: true, telemetry: systemInput,
            measuredInputWatts: 34, measuredInputVoltage: 20, measuredInputCurrent: 1.4
        ).first)
        XCTAssertEqual(input.watts, 34)
        XCTAssertNil(input.voltage)
        XCTAssertNil(input.current)
    }

    func testFastMeasuredInputDoesNotMixInconsistentCachedElectricalDetails() {
        let input = PowerPortConnections(transports: [port(1)], sources: [selected(port(1))])
        let fastPower = input.inputPower(external: true, telemetry: systemInput, measuredInputWatts: 25)
        XCTAssertEqual(fastPower.first?.watts, 25)
        XCTAssertNil(fastPower.first?.voltage)
        XCTAssertNil(fastPower.first?.current)
        let compatible = input.inputPower(external: true, telemetry: systemInput, measuredInputWatts: 80)
        XCTAssertEqual(compatible.first?.watts, 80)
        XCTAssertEqual(compatible.first?.voltage, 18.771)
        XCTAssertEqual(compatible.first?.current, 4.343)
    }

    func testFastMeasuredInputShowsActualLiveVoltageAndCurrentWhileRegistryLags() throws {
        let ports = PowerPortConnections(transports: [port(2), port(1)], sources: [selected(port(2))])
        let input = ports.inputPower(
            external: true, telemetry: systemInput,
            measuredInputWatts: 34.241, measuredInputVoltage: 19.633, measuredInputCurrent: 1.744
        )
        let charger = try XCTUnwrap(input.first)
        XCTAssertEqual(input.count, 1)
        XCTAssertEqual(charger.id, PowerPortIdentity(.usbC, number: 2))
        XCTAssertEqual(charger.watts, 34.241)
        XCTAssertEqual(charger.voltage, 19.633)
        XCTAssertEqual(charger.current, 1.744)
        XCTAssertTrue(charger.isSelected)
    }

    func testInconsistentLiveElectricalPairFallsBackOnlyToCompatibleMeasurements() throws {
        let ports = PowerPortConnections(transports: [port(2)], sources: [selected(port(2))])
        let compatibleFallback = try XCTUnwrap(ports.inputPower(
            external: true, telemetry: systemInput,
            measuredInputWatts: 80, measuredInputVoltage: 19.6, measuredInputCurrent: 1.5
        ).first)
        XCTAssertEqual(compatibleFallback.voltage, 18.771)
        XCTAssertEqual(compatibleFallback.current, 4.343)

        let incompatible = try XCTUnwrap(ports.inputPower(
            external: true, telemetry: systemInput,
            measuredInputWatts: 25, measuredInputVoltage: 19.6, measuredInputCurrent: 4
        ).first)
        XCTAssertEqual(incompatible.watts, 25)
        XCTAssertNil(incompatible.voltage)
        XCTAssertNil(incompatible.current)
    }

    func testPartialLiveMeasurementNeverUsesStaleCounterpart() throws {
        let ports = PowerPortConnections(transports: [port(2)], sources: [selected(port(2))])
        let input = try XCTUnwrap(ports.inputPower(
            external: true, telemetry: systemInput,
            measuredInputWatts: 25, measuredInputVoltage: 19.6
        ).first)
        XCTAssertEqual(input.voltage, 19.6)
        XCTAssertNil(input.current)
        let displayed = input.withDisplayedMeasurements(watts: 24, voltage: 19.5, current: nil)
        XCTAssertEqual(displayed.watts, 24)
        XCTAssertEqual(displayed.voltage, 19.5)
        XCTAssertNil(displayed.current)
        XCTAssertEqual(displayed.id, input.id)
        XCTAssertEqual(displayed.isSelected, input.isSelected)
    }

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

    func testNetPowerUsesFullMeasurementPrecisionAndBothDirections() throws {
        let input = PowerPortConnections(
            transports: [port(1), port(2)], sources: [selected(port(1))]
        )
        var snapshot = USBPowerParser.parse([["PortIndex": 2, "Watts": 500]])
        snapshot.connectedPorts = input.connected
        snapshot.inputs = input.inputPower(external: true, telemetry: ["SystemPowerIn": 80_000])
        snapshot.externalPowerConnected = true
        XCTAssertEqual(try XCTUnwrap(snapshot.netWatts), 79.5, accuracy: 0.0001)
        XCTAssertEqual(PowerFormatting.netPortWatts(snapshot.netWatts), "+79.5 W")

        snapshot.inputs = []
        XCTAssertNil(snapshot.netWatts, "Unattributed external power is not a known net output")
        snapshot.externalPowerConnected = false
        snapshot.connectedPorts = [PowerPortIdentity(.usbC, number: 2)]
        XCTAssertEqual(try XCTUnwrap(snapshot.netWatts), -0.5, accuracy: 0.0001)
        XCTAssertEqual(PowerFormatting.netPortWatts(snapshot.netWatts), "−0.5 W")
        snapshot.ports = USBPowerParser.parse([["PortIndex": 2, "Watts": 0]]).ports
        XCTAssertEqual(snapshot.netWatts, 0)
        XCTAssertEqual(PowerFormatting.netPortWatts(snapshot.netWatts), "0.0 W")
        XCTAssertEqual(PowerFormatting.netPortWatts(-0.01), "0.0 W")
    }

    func testNetPowerShowsInputOnlyAndRejectsIncompleteOrStaleMeasurements() throws {
        let input = PowerPortConnections(transports: [port(1)], sources: [selected(port(1))])
        var snapshot = USBPowerSnapshot()
        snapshot.connectedPorts = input.connected
        snapshot.inputs = input.inputPower(external: true, telemetry: systemInput)
        snapshot.externalPowerConnected = true
        XCTAssertEqual(try XCTUnwrap(snapshot.netWatts), 81.527, accuracy: 0.0001)

        snapshot.connectedPorts?.insert(PowerPortIdentity(.usbC, number: 2))
        XCTAssertNil(snapshot.netWatts, "Connected unmetered sink")
        snapshot.ports = USBPowerParser.parse([["PortIndex": 4, "Watts": 476]]).ports
        snapshot.isAvailable = true
        XCTAssertEqual(try XCTUnwrap(snapshot.netWatts), 81.051, accuracy: 0.0001)
        snapshot.ports[0].isStale = true
        XCTAssertNil(snapshot.netWatts)
        XCTAssertEqual(PowerFormatting.netPortWatts(snapshot.netWatts), "—")
        snapshot.ports[0].isStale = false
        snapshot.hasInvalidEntries = true
        XCTAssertNil(snapshot.netWatts)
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
