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
        // The main actor remains responsive while the worker is deliberately blocked.
        for _ in 0..<50 { monitor.refresh() }
        XCTAssertEqual(reader.calls, 1)
        reader.release()
        try await waitUntil { reader.calls == 2 }
        reader.release()
        try await waitUntil { monitor.sample.batteryPercent == 52 }
        XCTAssertEqual(reader.calls, 2)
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
        XCTAssertEqual(notifications, 1)
        let firstTimestamp = monitor.sample.timestamp
        monitor.refresh()
        try await waitUntil { monitor.sample.timestamp > firstTimestamp }
        XCTAssertEqual(notifications, 1, "Acquisition timestamps alone must not redraw the app")
        monitor.refresh()
        try await waitUntil { monitor.displayWatts == nil }
        XCTAssertNil(monitor.runtime)
        XCTAssertEqual(notifications, 2)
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
    private var count = 0

    var calls: Int { lock.withLock { count } }

    func release() { gate.signal() }

    func read() -> PowerSample {
        let call = lock.withLock {
            count += 1
            return count
        }
        _ = gate.wait(timeout: .now() + 3)
        return testSample(percent: 50 + Double(call))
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
        if call >= 3 {
            sample.batteryFlowWatts = nil
            sample.systemLoadWatts = nil
            sample.currentAmps = nil
            sample.systemTimeToEmptyMinutes = nil
        }
        return sample
    }
}
