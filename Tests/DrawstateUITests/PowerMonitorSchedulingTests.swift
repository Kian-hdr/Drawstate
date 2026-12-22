import Combine
import Foundation
import XCTest
import DrawstateCore
@testable import Drawstate

final class PowerMonitorSchedulingTests: XCTestCase {
    @MainActor
    func testSlowReadIsNonblockingAndRefreshRequestsCoalesce() async throws {
        let reader = BlockingSampleReader()
        defer { reader.release(); reader.release() }
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)

        monitor.refresh()
        try await waitUntil { reader.calls == 1 }
        XCTAssertTrue(monitor.showsPowerProgress)
        XCTAssertTrue(monitor.showsRuntimeProgress)
        // The main actor remains responsive while the worker is deliberately blocked.
        for _ in 0..<50 { monitor.refresh() }
        XCTAssertEqual(reader.calls, 1)
        reader.release()
        try await waitUntil { reader.calls == 2 }
        reader.release()
        try await waitUntil { monitor.sample.batteryPercent == 52 }
        XCTAssertEqual(reader.calls, 2)
        XCTAssertFalse(monitor.showsPowerProgress)
        XCTAssertFalse(monitor.showsRuntimeProgress)
    }

    @MainActor
    func testPowerNotificationDiscardsInFlightPreTransitionReading() async throws {
        let reader = BlockingSampleReader()
        defer { reader.release(); reader.release() }
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)

        monitor.refresh()
        try await waitUntil { reader.calls == 1 }
        monitor.powerSourceChanged()
        reader.release()
        try await waitUntil { reader.calls == 2 }
        // The pre-notification sample must not reach the visible state during the follow-up.
        XCTAssertNil(monitor.sample.batteryPercent)
        reader.release()
        try await waitUntil { monitor.sample.batteryPercent == 52 }
    }

    @MainActor
    func testStalledReadAfterPowerNotificationExpiresPreviousValues() async throws {
        let reader = BlockingSampleReader()
        defer { reader.release(); reader.release(); reader.release() }
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)

        monitor.refresh()
        reader.release()
        try await waitUntil { monitor.displayWatts == 10 }
        monitor.refresh()
        try await waitUntil { reader.calls == 2 }
        monitor.powerSourceChanged()
        try await waitUntil { monitor.sample.state == .unavailable }
        XCTAssertNil(monitor.displayWatts)
        XCTAssertNil(monitor.runtime)
        XCTAssertTrue(monitor.showsPowerProgress)
        XCTAssertTrue(monitor.showsRuntimeProgress)
        reader.release()
        try await waitUntil { reader.calls == 3 }
        reader.release()
        try await waitUntil { monitor.sample.batteryPercent == 53 }
    }

    @MainActor
    func testUnchangedSampleDoesNotNotifyAndMissingWattsClearSmoother() async throws {
        let reader = SequenceSampleReader()
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        var notifications = 0
        let observation = monitor.objectWillChange.sink { notifications += 1 }
        defer { observation.cancel() }

        monitor.refresh()
        try await waitUntil { monitor.displayWatts == 10 }
        XCTAssertEqual(notifications, 2, "One update for initial progress, one for the available reading")
        let firstTimestamp = monitor.sample.timestamp
        monitor.refresh()
        try await waitUntil { monitor.sample.timestamp > firstTimestamp }
        XCTAssertEqual(notifications, 2, "Acquisition and hardware timestamps alone must not redraw the app")
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == nil }
        XCTAssertNil(monitor.runtime)
        XCTAssertEqual(notifications, 3)
        XCTAssertFalse(monitor.showsTelemetryProgress, "An unsupported reading must not pretend to be loading")
        XCTAssertFalse(monitor.showsPowerProgress)
        XCTAssertFalse(monitor.showsRuntimeProgress)
    }

    @MainActor
    func testPendingChargingDriverKeepsLoaderAndAutomaticallyRefreshesWhenReady() async throws {
        let reader = ControlledSampleReader(testSample())
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == 10 }

        var pending = PowerSample()
        pending.state = .charging
        pending.externalConnected = true
        pending.isCharging = true
        pending.batteryPercent = 93
        pending.adapterRatedWatts = 100
        pending.systemLoadWatts = 11 // Last measured Mac load, not adapter input.
        pending.voltageVolts = 12.9
        pending.electricalReadingState = .awaitingDriver
        reader.set(pending)
        monitor.powerSourceChanged()
        try await waitUntil { monitor.sample.state == .charging }
        XCTAssertNil(monitor.displayWatts, "Last measured Mac load cannot stand in for new adapter watts")
        XCTAssertNil(monitor.runtime)
        XCTAssertTrue(monitor.showsTelemetryProgress)
        XCTAssertTrue(monitor.showsPowerProgress)
        XCTAssertTrue(monitor.showsRuntimeProgress)

        // Reproduce the old 4-second cutoff without exaggerating hardware freshness.
        try await Task.sleep(for: .milliseconds(4200))
        XCTAssertTrue(monitor.showsTelemetryProgress)
        XCTAssertTrue(monitor.showsPowerProgress)
        XCTAssertTrue(monitor.showsRuntimeProgress)

        var measured = pending
        measured.electricalReadingState = .measured
        measured.wallInputWatts = 41
        measured.adapterContributionWatts = 40
        measured.batteryFlowWatts = 29
        measured.currentAmps = 2.233
        measured.systemTimeToFullMinutes = 33
        reader.set(measured)
        // No manual refresh; the transition retry should publish new credible values.
        try await waitUntil { monitor.displayWatts == 40 && monitor.runtime != nil }
        XCTAssertEqual(monitor.primaryRuntimeValue, "33m")
        XCTAssertFalse(monitor.showsTelemetryProgress)
        XCTAssertFalse(monitor.showsPowerProgress)
        XCTAssertFalse(monitor.showsRuntimeProgress)
    }

    @MainActor
    func testConnectedSystemLoadIsNotAnAdapterMeasurement() async throws {
        var sample = PowerSample()
        sample.state = .external
        sample.externalConnected = true
        sample.systemLoadWatts = 11
        sample.adapterRatedWatts = 100
        sample.electricalReadingState = .unavailable
        let reader = ControlledSampleReader(sample)
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        monitor.refresh()
        try await waitUntil { monitor.sample.state == .external }
        XCTAssertEqual(monitor.sample.systemLoadWatts, 11)
        XCTAssertNil(monitor.displayWatts)
        XCTAssertFalse(monitor.showsPowerProgress)
    }

    @MainActor
    func testPresentationUsesSameFilteredAdapterValueAsHeaderAndPreservesRawTelemetry() async throws {
        var initial = testSample()
        initial.state = .charging
        initial.externalConnected = true
        initial.isCharging = true
        initial.batteryFlowWatts = 8
        initial.adapterContributionWatts = 20
        initial.wallInputWatts = 22
        initial.systemLoadWatts = 12
        let reader = ControlledSampleReader(initial)
        var smoothing = true
        let monitor = PowerMonitor(readSample: { reader.read() }, smoothReadings: { smoothing }, startMonitoring: false)
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == 20 }

        try await Task.sleep(for: .milliseconds(800))
        var spike = initial
        spike.adapterContributionWatts = 40
        spike.wallInputWatts = 42
        spike.systemLoadWatts = 32
        reader.set(spike)
        monitor.refresh()
        try await waitUntil { monitor.sample.adapterContributionWatts == 40 }
        XCTAssertEqual(monitor.sample.wallInputWatts, 42)
        let displayedAdapter = try XCTUnwrap(monitor.presentationSample.adapterContributionWatts)
        let displayedWall = try XCTUnwrap(monitor.presentationSample.wallInputWatts)
        let displayedLoad = try XCTUnwrap(monitor.presentationSample.systemLoadWatts)
        XCTAssertGreaterThanOrEqual(displayedAdapter, 20)
        XCTAssertLessThan(displayedAdapter, 26, "An isolated power spike should not immediately dominate the display")
        XCTAssertEqual(displayedWall, displayedAdapter + 2, accuracy: 0.1)
        XCTAssertEqual(displayedLoad, displayedAdapter - 8, accuracy: 0.1)
        XCTAssertEqual(monitor.displayWatts, monitor.presentationSample.adapterContributionWatts)

        smoothing = false
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == 40 }
        XCTAssertEqual(monitor.presentationSample.adapterContributionWatts, monitor.sample.adapterContributionWatts)
        XCTAssertEqual(monitor.presentationSample.wallInputWatts, monitor.sample.wallInputWatts)
        XCTAssertEqual(monitor.presentationSample.batteryFlowWatts, monitor.sample.batteryFlowWatts)
        XCTAssertEqual(monitor.presentationSample.systemLoadWatts, 32)

        smoothing = true
        var unplugged = testSample()
        unplugged.batteryFlowWatts = -18
        unplugged.systemLoadWatts = 18
        reader.set(unplugged)
        monitor.powerSourceChanged()
        try await waitUntil { monitor.sample.state == .battery }
        XCTAssertNil(monitor.presentationSample.adapterContributionWatts)
        XCTAssertEqual(monitor.presentationSample.batteryFlowWatts, -18)
        XCTAssertEqual(monitor.displayWatts, 18)
    }

    @MainActor
    func testBatteryHeaderAndMacDrawReconcileWhenIndependentSystemSensorLags() async throws {
        var sample = testSample()
        sample.systemLoadWatts = 23
        sample.voltageVolts = 12.96
        sample.currentAmps = -1.36
        sample.batteryFlowWatts = 12.96 * -1.36
        let reader = ControlledSampleReader(sample)
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        monitor.refresh()
        try await waitUntil { monitor.displayWatts != nil }
        XCTAssertEqual(monitor.sample.systemLoadWatts, 23, "The underlying system sensor must remain available as raw telemetry")
        XCTAssertEqual(try XCTUnwrap(monitor.displayWatts), 17.6256, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(monitor.presentationSample.systemLoadWatts), 17.6256, accuracy: 0.0001)
        XCTAssertTrue(monitor.presentationSample.systemLoadIsPowerBalanceEstimate)
        XCTAssertFalse(monitor.sample.systemLoadIsPowerBalanceEstimate)
        XCTAssertEqual(monitor.presentationSample.batteryFlowWatts, monitor.sample.batteryFlowWatts)
    }

    @MainActor
    func testConnectedBatterySupplementExplainsMacDrawAboveAdapterInput() async throws {
        var sample = testSample()
        sample.state = .external
        sample.externalConnected = true
        sample.adapterContributionWatts = 20
        sample.wallInputWatts = 22
        sample.batteryFlowWatts = -5
        sample.systemLoadWatts = 40
        let reader = ControlledSampleReader(sample)
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == 20 }
        XCTAssertEqual(monitor.sample.systemLoadWatts, 40)
        XCTAssertEqual(monitor.presentationSample.systemLoadWatts, 25)
        XCTAssertEqual(monitor.presentationSample.batteryFlowWatts, -5)
    }

    @MainActor
    func testSourceChangesImmediatelyWhilePowerSettlesAndAutomaticallyRecovers() async throws {
        let reader = ControlledSampleReader(testSample())
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == 10 }

        var connected = testSample()
        connected.state = .external
        connected.externalConnected = true
        connected.adapterContributionWatts = 40
        connected.wallInputWatts = 45
        connected.batteryFlowWatts = 0
        reader.set(connected)
        monitor.powerSourceChanged()
        let began = Date()
        try await waitUntil { monitor.sample.externalConnected }
        XCTAssertEqual(monitor.presentationSample.state, .external)
        XCTAssertTrue(monitor.showsPowerProgress)
        XCTAssertNil(monitor.displayWatts, "The pre-transition value or first negotiating spike must not be presented")

        connected.adapterContributionWatts = 12
        connected.wallInputWatts = 14
        reader.set(connected)
        try await waitUntil { monitor.displayWatts != nil }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.1)
        XCTAssertEqual(monitor.displayWatts, monitor.presentationSample.adapterContributionWatts)
        XCTAssertLessThan(try XCTUnwrap(monitor.displayWatts), 25)
        XCTAssertFalse(monitor.showsPowerProgress)

        var unplugged = testSample()
        unplugged.batteryFlowWatts = -18
        unplugged.systemLoadWatts = 18
        reader.set(unplugged)
        monitor.powerSourceChanged()
        try await waitUntil { !monitor.sample.externalConnected }
        XCTAssertNil(monitor.presentationSample.adapterContributionWatts)
        XCTAssertNil(monitor.displayWatts)
        XCTAssertTrue(monitor.showsPowerProgress)
        try await waitUntil { monitor.displayWatts != nil }
        XCTAssertEqual(monitor.displayWatts, 18)
        XCTAssertFalse(monitor.showsPowerProgress)
    }

    @MainActor
    func testWatchdogDoesNotSkipSettlingAfterDelayedSourceRead() async throws {
        let reader = BlockingSampleReader { call in
            var sample = testSample()
            if call > 1 {
                sample.state = .external
                sample.externalConnected = true
                sample.adapterContributionWatts = call == 2 ? 40 : 12
                sample.batteryFlowWatts = 0
            }
            return sample
        }
        defer { for _ in 0..<12 { reader.release() } }
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        monitor.refresh()
        reader.release()
        try await waitUntil { monitor.displayWatts == 10 }

        monitor.powerSourceChanged()
        try await waitUntil { reader.calls == 2 }
        try await waitUntil { monitor.sample.state == .unavailable }
        reader.release()
        try await waitUntil { monitor.sample.externalConnected }
        XCTAssertTrue(monitor.showsPowerProgress)
        XCTAssertNil(monitor.displayWatts)
        for _ in 0..<12 { reader.release() }
        try await waitUntil { monitor.displayWatts != nil }
        XCTAssertLessThan(try XCTUnwrap(monitor.displayWatts), 25)
        XCTAssertFalse(monitor.showsPowerProgress)
    }

    @MainActor
    func testWallEstimateAvailabilityDoesNotSwitchHeaderBetweenACAndDC() async throws {
        var connected = testSample()
        connected.state = .external
        connected.externalConnected = true
        connected.batteryFlowWatts = 0
        connected.adapterContributionWatts = 12
        connected.wallInputWatts = 21
        let reader = ControlledSampleReader(connected)
        let monitor = PowerMonitor(readSample: { reader.read() }, startMonitoring: false)
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == 12 }

        connected.wallInputWatts = nil
        reader.set(connected)
        monitor.refresh()
        try await waitUntil { monitor.sample.wallInputWatts == nil }
        XCTAssertEqual(monitor.displayWatts, 12)

        connected.wallInputWatts = 22
        reader.set(connected)
        monitor.refresh()
        try await waitUntil { monitor.sample.wallInputWatts == 22 }
        XCTAssertEqual(monitor.displayWatts, 12)
        XCTAssertEqual(monitor.presentationSample.adapterContributionWatts, 12)
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(predicate(), "Timed out waiting for asynchronous telemetry")
    }
}

private func testSample(percent: Double = 50) -> PowerSample {
    var sample = PowerSample()
    sample.state = .battery
    sample.electricalReadingState = .measured
    sample.batteryPercent = percent
    sample.batteryFlowWatts = -10
    sample.systemLoadWatts = 10
    sample.voltageVolts = 10
    sample.currentAmps = -1
    sample.rawCurrentCapacityMAh = 2_000
    sample.rawMaxCapacityMAh = 4_000
    sample.systemTimeToEmptyMinutes = 120
    return sample
}

private final class BlockingSampleReader: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private let sampleProvider: @Sendable (Int) -> PowerSample
    private var count = 0

    init(sampleProvider: @escaping @Sendable (Int) -> PowerSample = { testSample(percent: 50 + Double($0)) }) {
        self.sampleProvider = sampleProvider
    }

    var calls: Int { lock.withLock { count } }

    func release() { gate.signal() }

    func read() -> PowerSample {
        let call = lock.withLock {
            count += 1
            return count
        }
        _ = gate.wait(timeout: .now() + 3)
        return sampleProvider(call)
    }
}

private final class SequenceSampleReader: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func read() -> PowerSample {
        let call = lock.withLock {
            calls += 1
            return calls
        }
        var sample = testSample()
        sample.batteryReadingTimestamp = Date()
        if call >= 3 {
            sample.batteryFlowWatts = nil
            sample.systemLoadWatts = nil
            sample.currentAmps = nil
            sample.systemTimeToEmptyMinutes = nil
            sample.electricalReadingState = .unavailable
        }
        return sample
    }
}

private final class ControlledSampleReader: @unchecked Sendable {
    private let lock = NSLock()
    private var current: PowerSample

    init(_ sample: PowerSample) { current = sample }

    func set(_ sample: PowerSample) { lock.withLock { current = sample } }

    func read() -> PowerSample {
        lock.withLock {
            var next = current
            next.timestamp = Date()
            return next
        }
    }
}
