import Foundation
import XCTest
@testable import DrawstateCore

final class PowerPresentationFilterTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    func testAlternatingMeasurementsAreDampedAndStableStepConverges() {
        var filter = PowerPresentationFilter()
        let first = filter.presentation(for: charging(12, at: 0), smoothing: true)
        XCTAssertEqual(first.adapterContributionWatts, 12)
        XCTAssertEqual(first.wallInputWatts, 14)
        let second = filter.presentation(for: charging(40, at: 1), smoothing: true)
        XCTAssertEqual(second.adapterContributionWatts, 15.5)
        for second in 2...16 {
            let watts = second.isMultiple(of: 2) ? 12.0 : 40.0
            let sample = filter.presentation(for: charging(watts, at: Double(second)), smoothing: true)
            if second >= 8 {
                XCTAssertEqual(sample.adapterContributionWatts, 26)
                XCTAssertEqual(sample.wallInputWatts, 28)
            }
        }
        for second in 17...24 {
            let sample = filter.presentation(for: charging(40, at: Double(second)), smoothing: true)
            if second == 20 { XCTAssertGreaterThan(sample.adapterContributionWatts!, 30) }
            if second == 24 {
                XCTAssertEqual(sample.adapterContributionWatts, 40, "A genuine sustained step replaces the complete window")
                XCTAssertEqual(sample.wallInputWatts, 42)
            }
        }
    }

    func testUpdatesWithinOneSlotDoNotOverweightRapidRetries() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(10, at: 0), smoothing: true)
        _ = filter.presentation(for: charging(20, at: 1), smoothing: true)
        for time in [1.1, 1.2, 1.3, 1.4] {
            let reading = filter.presentation(for: charging(40, at: time), smoothing: true)
            XCTAssertEqual(reading.adapterContributionWatts!, 10 + 30 * time / 8, accuracy: 0.001)
        }
        let third = filter.presentation(for: charging(10, at: 2), smoothing: true)
        XCTAssertEqual(third.adapterContributionWatts!, 15.25, accuracy: 0.001)
    }

    func testChargingStateAndUnrelatedAvailabilityDoNotResetMeasuredInputOrLoad() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(12, at: 0), smoothing: true)
        var full = charging(40, at: 1)
        full.state = .full
        full.isCharging = false
        full.fullyCharged = true
        full.batteryFlowWatts = 0
        full.currentAmps = 0
        full.wallInputWatts = nil
        full.electricalReadingState = .awaitingDriver
        let filtered = filter.presentation(for: full, smoothing: true)
        XCTAssertEqual(filtered.adapterContributionWatts, 15.5)
        XCTAssertEqual(filtered.systemLoadWatts, 3.5)
        XCTAssertEqual(filtered.batteryFlowWatts, 0)
        XCTAssertNil(filtered.wallInputWatts)

        full.timestamp = start.addingTimeInterval(2)
        full.wallInputWatts = 42
        full.electricalReadingState = .measured
        let restored = filter.presentation(for: full, smoothing: true)
        XCTAssertEqual(restored.adapterContributionWatts, 19)
        XCTAssertEqual(restored.systemLoadWatts, 7)
        XCTAssertGreaterThan(restored.wallInputWatts!, 19)
        XCTAssertLessThan(restored.wallInputWatts!, 22)
    }

    func testGapAndClockDiscontinuityStartFreshWithoutDelayedValues() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(12, at: 0), smoothing: true)
        let afterGap = filter.presentation(for: charging(40, at: 3), smoothing: true)
        XCTAssertEqual(afterGap.adapterContributionWatts, 40)
        let afterClockChange = filter.presentation(for: charging(18, at: 2), smoothing: true)
        XCTAssertEqual(afterClockChange.adapterContributionWatts, 18)
    }

    func testMissingAndSourceChangesImmediatelyResetPresentation() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(42, at: 0), smoothing: true)
        var missing = charging(42, at: 1)
        missing.adapterContributionWatts = nil
        missing.wallInputWatts = nil
        let unavailable = filter.presentation(for: missing, smoothing: true)
        XCTAssertNil(unavailable.adapterContributionWatts)
        XCTAssertNil(unavailable.wallInputWatts)
        let restored = filter.presentation(for: charging(15, at: 1.1), smoothing: true)
        XCTAssertEqual(restored.adapterContributionWatts, 15)

        var unplugged = charging(42, at: 1.2)
        unplugged.state = .battery
        unplugged.externalConnected = false
        unplugged.isCharging = false
        unplugged.wallInputWatts = nil
        unplugged.adapterContributionWatts = nil
        unplugged.batteryFlowWatts = -18
        unplugged.systemLoadWatts = 18
        unplugged.currentAmps = -1.5
        let battery = filter.presentation(for: unplugged, smoothing: true)
        XCTAssertNil(battery.adapterContributionWatts)
        XCTAssertNil(battery.wallInputWatts)
        XCTAssertEqual(battery.batteryFlowWatts, -18)
        XCTAssertEqual(battery.currentAmps, -1.5)
        XCTAssertEqual(battery.systemLoadWatts, 18)
        let plugged = filter.presentation(for: charging(38, at: 1.3), smoothing: true)
        XCTAssertEqual(plugged.adapterContributionWatts, 38)
        XCTAssertEqual(plugged.wallInputWatts, 40)
    }

    func testDisablingSmoothingShowsRawSampleAndReenablingStartsFresh() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(20, at: 0), smoothing: true)
        let average = filter.presentation(for: charging(40, at: 1), smoothing: true)
        XCTAssertEqual(average.adapterContributionWatts, 22.5)
        let raw = charging(19, at: 1.1)
        XCTAssertEqual(filter.presentation(for: raw, smoothing: false), raw)
        let next = charging(35, at: 1.2)
        XCTAssertEqual(filter.presentation(for: next, smoothing: true), next)
    }

    func testBatteryElectricalTupleAveragesTogetherAndRawMetadataStaysCurrent() {
        var filter = PowerPresentationFilter()
        var first = charging(30, at: 0)
        first.voltageVolts = 12
        first.currentAmps = 2
        first.batteryFlowWatts = 24
        first.batteryPercent = 90
        _ = filter.presentation(for: first, smoothing: true)
        var second = charging(36, at: 1)
        second.voltageVolts = 12.1
        second.currentAmps = 1
        second.batteryFlowWatts = 12.1
        second.batteryPercent = 91
        second.systemTimeToFullMinutes = 10
        let filtered = filter.presentation(for: second, smoothing: true)
        XCTAssertEqual(filtered.batteryFlowWatts!, 22.5125, accuracy: 0.001)
        XCTAssertEqual(filtered.voltageVolts!, 12.0125, accuracy: 0.001)
        XCTAssertEqual(filtered.currentAmps!, 1.875, accuracy: 0.001)
        XCTAssertEqual(filtered.batteryFlowWatts!, filtered.voltageVolts! * filtered.currentAmps!, accuracy: 0.1)
        XCTAssertEqual(filtered.batteryPercent, 91)
        XCTAssertEqual(filtered.systemTimeToFullMinutes, 10)
        XCTAssertEqual(filtered.timestamp, second.timestamp)
    }

#if !APP_STORE
    func testAdapterPortAndNetUseSameDisplayedMeasuredTuple() {
        var filter = PowerPresentationFilter()
        let inputID = PowerPortIdentity(.usbC, number: 2)
        var first = charging(20, at: 0)
        first.usbPower.connectedPorts = [inputID, PowerPortIdentity(.usbC, number: 1)]
        first.usbPower.externalPowerConnected = true
        first.usbPower.isAvailable = true
        first.usbPower.inputs = [PortInputPower(id: inputID, watts: 20, voltage: 20, current: 1, isSelected: true)]
        first.usbPower.ports = [USBPortPower(id: 1, watts: 2, voltage: 5, current: 0.4, accumulatorCount: 2)]
        _ = filter.presentation(for: first, smoothing: true)
        var second = first
        second.timestamp = start.addingTimeInterval(1)
        second.adapterContributionWatts = 40
        second.wallInputWatts = 42
        second.usbPower.inputs = [PortInputPower(id: inputID, watts: 40, voltage: 20, current: 2, isSelected: true)]
        second.usbPower.ports = [USBPortPower(id: 1, watts: 4, voltage: 5, current: 0.8, accumulatorCount: 3)]
        let filtered = filter.presentation(for: second, smoothing: true)
        XCTAssertEqual(filtered.adapterContributionWatts, 22.5)
        XCTAssertEqual(filtered.wallInputWatts, 24.5)
        let input = filtered.usbPower.inputs[0]
        XCTAssertEqual(input.watts, 22.5)
        XCTAssertEqual(input.current, 1.125)
        XCTAssertEqual(input.voltage, 20)
        XCTAssertEqual(input.watts!, input.current! * input.voltage!, accuracy: 0.001)
        XCTAssertEqual(filtered.usbPower.ports[0].watts, 2.25)
        XCTAssertEqual(filtered.usbPower.netWatts, 20.25)

        var disconnected = second
        disconnected.timestamp = start.addingTimeInterval(1.1)
        disconnected.usbPower.connectedPorts = [inputID]
        disconnected.usbPower.ports = []
        let changed = filter.presentation(for: disconnected, smoothing: true)
        XCTAssertEqual(changed.adapterContributionWatts!, 22.75, accuracy: 0.001)
        XCTAssertEqual(changed.usbPower.inputs[0].watts, changed.adapterContributionWatts)
    }

    func testMissingPortDetailsDoNotResetAdapterAndKnownConnectorChangeDoes() {
        var filter = PowerPresentationFilter()
        let firstID = PowerPortIdentity(.usbC, number: 2)
        var first = charging(12, at: 0)
        first.usbPower.inputs = [PortInputPower(id: firstID, watts: 12, voltage: 20, current: 0.6, isSelected: true)]
        _ = filter.presentation(for: first, smoothing: true)

        var spike = charging(40, at: 1)
        spike.usbPower.inputs = [PortInputPower(id: firstID, watts: 40, voltage: nil, current: nil, isSelected: true)]
        let partial = filter.presentation(for: spike, smoothing: true)
        XCTAssertEqual(partial.adapterContributionWatts, 15.5)
        XCTAssertEqual(partial.usbPower.inputs[0].watts, 15.5)
        XCTAssertNil(partial.usbPower.inputs[0].voltage)
        XCTAssertNil(partial.usbPower.inputs[0].current)

        var next = charging(18, at: 2)
        next.usbPower.inputs = [PortInputPower(id: firstID, watts: 18, voltage: 20, current: 0.9, isSelected: true)]
        let restored = filter.presentation(for: next, smoothing: true)
        XCTAssertEqual(restored.adapterContributionWatts, 16.25)
        XCTAssertEqual(restored.usbPower.inputs[0].watts, 16.25)
        XCTAssertEqual(restored.usbPower.inputs[0].voltage, 20)

        next.timestamp = start.addingTimeInterval(2.1)
        let secondID = PowerPortIdentity(.usbC, number: 1)
        next.usbPower.inputs = [PortInputPower(id: secondID, watts: 18, voltage: 20, current: 0.9, isSelected: true)]
        let changed = filter.presentation(for: next, smoothing: true)
        XCTAssertEqual(changed.adapterContributionWatts, 18)
        XCTAssertEqual(changed.usbPower.inputs[0].current, 0.9)
    }
#endif

    private func charging(_ watts: Double, at seconds: TimeInterval) -> PowerSample {
        var sample = PowerSample()
        sample.timestamp = start.addingTimeInterval(seconds)
        sample.state = .charging
        sample.electricalReadingState = .measured
        sample.externalConnected = true
        sample.isCharging = true
        sample.wallInputWatts = watts + 2
        sample.adapterContributionWatts = watts
        sample.batteryFlowWatts = 12
        sample.systemLoadWatts = watts - 12
        sample.voltageVolts = 12
        sample.currentAmps = 1
        return sample
    }
}
