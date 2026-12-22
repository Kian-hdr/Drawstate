import Foundation
import XCTest
@testable import DrawstateCore

final class PowerPresentationFilterTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    func testAlternatingMeasurementsAreDampedAndStableStepConverges() {
        var filter = PowerPresentationFilter()
        let first = filter.presentation(for: charging(12, at: 0), smoothing: true)
        XCTAssertEqual(first.adapterContributionWatts, 12)
        let second = filter.presentation(for: charging(40, at: 1), smoothing: true)
        XCTAssertEqual(second.adapterContributionWatts, 12, "An isolated spike must be rejected")
        var last = second.adapterContributionWatts!
        for second in 2...20 {
            let watts = second.isMultiple(of: 2) ? 12.0 : 40.0
            let sample = filter.presentation(for: charging(watts, at: Double(second)), smoothing: true)
            XCTAssertLessThanOrEqual(abs(sample.adapterContributionWatts! - last), 3)
            XCTAssertEqual(sample.wallInputWatts!, sample.adapterContributionWatts! + 2, accuracy: 0.001)
            if second >= 12 {
                XCTAssertEqual(sample.adapterContributionWatts!, 26, accuracy: 1.5)
            }
            last = sample.adapterContributionWatts!
        }
        for second in 21...28 {
            let sample = filter.presentation(for: charging(40, at: Double(second)), smoothing: true)
            if second == 24 { XCTAssertGreaterThan(sample.adapterContributionWatts!, 30) }
            if second == 28 {
                XCTAssertEqual(sample.adapterContributionWatts!, 40, accuracy: 0.5)
                XCTAssertEqual(sample.wallInputWatts!, 42, accuracy: 0.5)
            }
        }
    }

    func testRetryDuringInitialSlotDoesNotReplaceEntireSeedHistory() {
        var filter = PowerPresentationFilter()
        var battery = PowerSample()
        battery.timestamp = start
        battery.state = .battery
        battery.batteryFlowWatts = -24
        XCTAssertEqual(filter.presentation(for: battery, smoothing: true).batteryFlowWatts, -24)
        battery.timestamp = start.addingTimeInterval(0.76)
        battery.batteryFlowWatts = -18.8
        XCTAssertEqual(filter.presentation(for: battery, smoothing: true).batteryFlowWatts, -24)
        battery.timestamp = start.addingTimeInterval(1.02)
        let next = filter.presentation(for: battery, smoothing: true)
        XCTAssertLessThan(abs(next.batteryFlowWatts! + 24), 1)
    }

    func testUpdatesWithinOneSlotDoNotConfirmRapidRetries() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(10, at: 0), smoothing: true)
        _ = filter.presentation(for: charging(20, at: 1), smoothing: true)
        for time in [1.1, 1.2, 1.3, 1.4] {
            let reading = filter.presentation(for: charging(40, at: time), smoothing: true)
            XCTAssertEqual(reading.adapterContributionWatts, 10)
        }
        let third = filter.presentation(for: charging(10, at: 2), smoothing: true)
        XCTAssertEqual(third.adapterContributionWatts, 10)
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
        XCTAssertEqual(filtered.adapterContributionWatts, 12)
        XCTAssertEqual(filtered.systemLoadWatts, 0)
        XCTAssertEqual(filtered.batteryFlowWatts, 0)
        XCTAssertNil(filtered.wallInputWatts)

        full.timestamp = start.addingTimeInterval(2)
        full.wallInputWatts = 42
        full.electricalReadingState = .measured
        let restored = filter.presentation(for: full, smoothing: true)
        XCTAssertGreaterThan(restored.adapterContributionWatts!, 12)
        XCTAssertLessThan(restored.adapterContributionWatts!, 25)
        XCTAssertGreaterThan(restored.systemLoadWatts!, 0)
        XCTAssertLessThan(restored.systemLoadWatts!, 28)
        XCTAssertEqual(restored.wallInputWatts!, restored.adapterContributionWatts! + 2, accuracy: 0.001)
    }

    func testGapAndClockDiscontinuityStartFreshWithoutDelayedValues() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(12, at: 0), smoothing: true)
        let afterGap = filter.presentation(for: charging(40, at: 3), smoothing: true)
        XCTAssertEqual(afterGap.adapterContributionWatts, 40)
        let afterClockChange = filter.presentation(for: charging(18, at: 2), smoothing: true)
        XCTAssertEqual(afterClockChange.adapterContributionWatts, 18)
    }

    func testMissingInputPreservesBriefHistoryAndNeverFabricatesMeasurements() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(42, at: 0), smoothing: true)
        var missing = charging(42, at: 1)
        missing.adapterContributionWatts = nil
        missing.wallInputWatts = nil
        let unavailable = filter.presentation(for: missing, smoothing: true)
        XCTAssertNil(unavailable.adapterContributionWatts)
        XCTAssertNil(unavailable.wallInputWatts)
        let restored = filter.presentation(for: charging(15, at: 1.1), smoothing: true)
        XCTAssertEqual(restored.adapterContributionWatts, 42, "A transient missing reading must not erase history")
        missing.timestamp = start.addingTimeInterval(3.2)
        _ = filter.presentation(for: missing, smoothing: true)
        XCTAssertEqual(filter.presentation(for: charging(15, at: 3.3), smoothing: true).adapterContributionWatts, 15)
    }

    func testSourceTransitionPublishesModeImmediatelyAndRejectsNegotiationSpike() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(42, at: 0), smoothing: true)
        var unplugged = charging(42, at: 1)
        unplugged.state = .battery
        unplugged.externalConnected = false
        unplugged.isCharging = false
        unplugged.wallInputWatts = nil
        unplugged.adapterContributionWatts = nil
        unplugged.batteryFlowWatts = -18
        unplugged.systemLoadWatts = 18
        unplugged.currentAmps = -1.5
        let battery = filter.presentation(for: unplugged, smoothing: true)
        XCTAssertTrue(filter.isSettlingPowerSource)
        XCTAssertEqual(battery.state, .battery)
        XCTAssertNil(battery.adapterContributionWatts)
        XCTAssertNil(battery.wallInputWatts)
        XCTAssertNil(battery.batteryFlowWatts)
        XCTAssertNil(battery.currentAmps)
        XCTAssertNotNil(battery.systemLoadWatts, "System load is useful across supply changes")
        unplugged.timestamp = start.addingTimeInterval(1.5)
        let confirmed = filter.presentation(for: unplugged, smoothing: true)
        XCTAssertFalse(filter.isSettlingPowerSource)
        XCTAssertEqual(confirmed.batteryFlowWatts, -18)
        XCTAssertEqual(confirmed.currentAmps, -1.5)

        let plugged = filter.presentation(for: charging(40, at: 2), smoothing: true)
        XCTAssertEqual(plugged.state, .charging)
        XCTAssertTrue(filter.isSettlingPowerSource)
        XCTAssertNil(plugged.adapterContributionWatts)
        XCTAssertNil(plugged.batteryFlowWatts)
        XCTAssertNil(filter.presentation(for: charging(12, at: 2.25), smoothing: true).adapterContributionWatts)
        let settled = filter.presentation(for: charging(12, at: 2.5), smoothing: true)
        XCTAssertFalse(filter.isSettlingPowerSource)
        XCTAssertEqual(settled.adapterContributionWatts, 12)
        XCTAssertEqual(settled.wallInputWatts, 14)
    }

    func testNegotiationReplayDoesNotSeedHistoryWithNearZeroAdapterReading() {
        var filter = PowerPresentationFilter()
        var battery = PowerSample()
        battery.timestamp = start
        battery.state = .battery
        battery.batteryFlowWatts = -20
        battery.currentAmps = -1.5
        battery.voltageVolts = 13
        battery.systemLoadWatts = 20
        _ = filter.presentation(for: battery, smoothing: true)

        var negotiating = charging(0.0076, at: 1)
        negotiating.batteryFlowWatts = -20
        negotiating.currentAmps = -1.5
        negotiating.systemLoadWatts = 20
#if !APP_STORE
        let id = PowerPortIdentity(.usbC, number: 2)
        negotiating.usbPower.inputs = [PortInputPower(id: id, watts: 0.0076, voltage: 3.85, current: 0.002, isSelected: true)]
#endif
        let connected = filter.presentation(for: negotiating, smoothing: true)
        XCTAssertTrue(connected.externalConnected, "Show the source state immediately")
        XCTAssertTrue(filter.isSettlingPowerSource)
        XCTAssertNil(connected.adapterContributionWatts)
        for time in [1.25, 1.5, 1.8, 2.0, 2.25] {
            negotiating.timestamp = start.addingTimeInterval(time)
            negotiating.adapterContributionWatts = 0.09
            let pending = filter.presentation(for: negotiating, smoothing: true)
            XCTAssertTrue(filter.isSettlingPowerSource)
            XCTAssertNil(pending.adapterContributionWatts, "Do not seed the window with the transitional input")
        }
        var genuine = charging(11.25, at: 2.3)
        genuine.systemLoadWatts = 20
        genuine.batteryFlowWatts = -18.66
        genuine.currentAmps = -1.43
#if !APP_STORE
        genuine.usbPower.inputs = [PortInputPower(id: id, watts: 11.25, voltage: 19.78, current: 0.5688, isSelected: true)]
#endif
        let first = filter.presentation(for: genuine, smoothing: true)
        XCTAssertFalse(filter.isSettlingPowerSource)
        XCTAssertEqual(first.adapterContributionWatts, 11.25, "Seed the first genuine input immediately after negotiation")
        var stable = charging(21.98, at: 3.28)
        stable.systemLoadWatts = 20
        stable.batteryFlowWatts = 0
        stable.currentAmps = 0
#if !APP_STORE
        stable.usbPower.inputs = [PortInputPower(id: id, watts: 21.98, voltage: 19.78, current: 1.1112, isSelected: true)]
#endif
        let second = filter.presentation(for: stable, smoothing: true)
        XCTAssertGreaterThanOrEqual(second.adapterContributionWatts!, 11.25)
        XCTAssertLessThanOrEqual(second.adapterContributionWatts!, 21.98)
    }

    func testWeakChargerIsDisplayedAfterBoundedNegotiationDeadline() {
        var filter = PowerPresentationFilter()
        var battery = PowerSample()
        battery.timestamp = start
        battery.state = .battery
        battery.batteryFlowWatts = -20
        battery.systemLoadWatts = 20
        _ = filter.presentation(for: battery, smoothing: true)
        var weak = charging(0.2, at: 1)
        weak.batteryFlowWatts = -20
        weak.systemLoadWatts = 20
        XCTAssertNil(filter.presentation(for: weak, smoothing: true).adapterContributionWatts)
        weak.timestamp = start.addingTimeInterval(3.4)
        XCTAssertNil(filter.presentation(for: weak, smoothing: true).adapterContributionWatts)
        weak.timestamp = start.addingTimeInterval(3.5)
        XCTAssertEqual(filter.presentation(for: weak, smoothing: true).adapterContributionWatts, 0.2)
        XCTAssertFalse(filter.isSettlingPowerSource)
    }

    func testSettlingDeadlineLeavesUnavailableMeasurementsMissing() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(12, at: 0), smoothing: true)
        var unavailable = PowerSample()
        unavailable.timestamp = start.addingTimeInterval(1)
        unavailable.state = .battery
        let pending = filter.presentation(for: unavailable, smoothing: true)
        XCTAssertNil(pending.batteryFlowWatts)
        XCTAssertTrue(filter.isSettlingPowerSource)
        unavailable.timestamp = start.addingTimeInterval(1.85)
        XCTAssertNil(filter.presentation(for: unavailable, smoothing: true).batteryFlowWatts)
        XCTAssertFalse(filter.isSettlingPowerSource)
    }

    func testLongGapStillRecognizesDifferentPowerSourceAndDoesNotUseOldWattage() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(12, at: 0), smoothing: true)
        var battery = PowerSample()
        battery.timestamp = start.addingTimeInterval(4)
        battery.state = .battery
        battery.batteryFlowWatts = -16
        let pending = filter.presentation(for: battery, smoothing: true)
        XCTAssertTrue(filter.isSettlingPowerSource)
        XCTAssertNil(pending.batteryFlowWatts)
        battery.timestamp = start.addingTimeInterval(4.5)
        XCTAssertEqual(filter.presentation(for: battery, smoothing: true).batteryFlowWatts, -16)
        XCTAssertFalse(filter.isSettlingPowerSource)
    }

    func testMissingBatteryCurrentRemainsUnavailableEvenWhenHistoryHasCoherentTuples() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(12, at: 0), smoothing: true)
        var partial = charging(12, at: 1)
        partial.currentAmps = nil
        let display = filter.presentation(for: partial, smoothing: true)
        XCTAssertEqual(display.batteryFlowWatts, 12)
        XCTAssertNil(display.currentAmps)
        XCTAssertEqual(display.voltageVolts, 12)
    }

    func testSmallFluctuationsUseDisplayDeadband() {
        var filter = PowerPresentationFilter()
        XCTAssertEqual(filter.presentation(for: charging(12, at: 0), smoothing: true).adapterContributionWatts, 12)
        for index in 1...3 {
            let sample = filter.presentation(for: charging(12.4, at: Double(index) * 0.5), smoothing: true)
            XCTAssertEqual(sample.adapterContributionWatts, 12)
        }
    }

    func testDisablingSmoothingShowsRawSampleAndReenablingStartsFresh() {
        var filter = PowerPresentationFilter()
        _ = filter.presentation(for: charging(20, at: 0), smoothing: true)
        let average = filter.presentation(for: charging(40, at: 1), smoothing: true)
        XCTAssertEqual(average.adapterContributionWatts, 20)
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
        let transient = filter.presentation(for: second, smoothing: true)
        XCTAssertEqual(transient.batteryFlowWatts, 24)
        second.timestamp = start.addingTimeInterval(2)
        let filtered = filter.presentation(for: second, smoothing: true)
        XCTAssertLessThan(filtered.batteryFlowWatts!, 24)
        XCTAssertGreaterThan(filtered.batteryFlowWatts!, 12.1)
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
        let transient = filter.presentation(for: second, smoothing: true)
        XCTAssertEqual(transient.adapterContributionWatts, 20)
        second.timestamp = start.addingTimeInterval(2)
        let filtered = filter.presentation(for: second, smoothing: true)
        XCTAssertGreaterThan(filtered.adapterContributionWatts!, 20)
        XCTAssertLessThan(filtered.adapterContributionWatts!, 40)
        XCTAssertEqual(filtered.wallInputWatts!, filtered.adapterContributionWatts! + 2, accuracy: 0.001)
        let input = filtered.usbPower.inputs[0]
        XCTAssertEqual(input.watts, filtered.adapterContributionWatts)
        XCTAssertEqual(input.voltage, 20)
        XCTAssertEqual(input.watts!, input.current! * input.voltage!, accuracy: 0.001)
        XCTAssertEqual(filtered.usbPower.netWatts!, input.watts! - filtered.usbPower.ports[0].watts!, accuracy: 0.001)

        var disconnected = second
        disconnected.timestamp = start.addingTimeInterval(2.1)
        disconnected.usbPower.connectedPorts = [inputID]
        disconnected.usbPower.ports = []
        let changed = filter.presentation(for: disconnected, smoothing: true)
        XCTAssertLessThan(changed.adapterContributionWatts!, 40)
        XCTAssertGreaterThanOrEqual(changed.adapterContributionWatts!, filtered.adapterContributionWatts!)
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
        XCTAssertEqual(partial.adapterContributionWatts, 12)
        XCTAssertEqual(partial.usbPower.inputs[0].watts, 12)
        XCTAssertNil(partial.usbPower.inputs[0].voltage)
        XCTAssertNil(partial.usbPower.inputs[0].current)

        var next = charging(18, at: 2)
        next.usbPower.inputs = [PortInputPower(id: firstID, watts: 18, voltage: 20, current: 0.9, isSelected: true)]
        let restored = filter.presentation(for: next, smoothing: true)
        XCTAssertGreaterThanOrEqual(restored.adapterContributionWatts!, 12)
        XCTAssertLessThan(restored.adapterContributionWatts!, 18)
        XCTAssertEqual(restored.usbPower.inputs[0].watts, restored.adapterContributionWatts)
        XCTAssertEqual(restored.usbPower.inputs[0].voltage, 20)

        next.timestamp = start.addingTimeInterval(2.1)
        let secondID = PowerPortIdentity(.usbC, number: 1)
        next.usbPower.inputs = [PortInputPower(id: secondID, watts: 18, voltage: 20, current: 0.9, isSelected: true)]
        let changed = filter.presentation(for: next, smoothing: true)
        XCTAssertTrue(filter.isSettlingPowerSource)
        XCTAssertNil(changed.adapterContributionWatts)
        XCTAssertNil(changed.usbPower.inputs[0].current)
        next.timestamp = start.addingTimeInterval(2.6)
        let newInput = filter.presentation(for: next, smoothing: true)
        XCTAssertFalse(filter.isSettlingPowerSource)
        XCTAssertEqual(newInput.adapterContributionWatts, 18)
        XCTAssertEqual(newInput.usbPower.inputs[0].current, 0.9)
    }

    func testVoltageRenegotiationRetainsWattageHistoryButDoesNotMixPortVoltageRegimes() {
        var filter = PowerPresentationFilter()
        let id = PowerPortIdentity(.usbC, number: 2)
        var first = charging(12, at: 0)
        first.usbPower.inputs = [PortInputPower(id: id, watts: 12, voltage: 20, current: 0.6, isSelected: true)]
        _ = filter.presentation(for: first, smoothing: true)
        var negotiating = charging(40, at: 1)
        negotiating.usbPower.inputs = [PortInputPower(id: id, watts: 40, voltage: 10, current: 4, isSelected: true)]
        let filtered = filter.presentation(for: negotiating, smoothing: true)
        XCTAssertFalse(filter.isSettlingPowerSource)
        XCTAssertEqual(filtered.adapterContributionWatts, 12)
        XCTAssertEqual(filtered.usbPower.inputs[0].watts, 12)
        XCTAssertEqual(filtered.usbPower.inputs[0].voltage, 10)
        XCTAssertNil(filtered.usbPower.inputs[0].current, "Current is unavailable until its tuple agrees with smoothed watts")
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
