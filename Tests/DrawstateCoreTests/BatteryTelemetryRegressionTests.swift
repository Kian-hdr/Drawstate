import XCTest
@testable import DrawstateCore

final class BatteryTelemetryRegressionTests: XCTestCase {
    func testImplausibleSystemEstimateDoesNotMaskUnavailableBatteryPower() {
        var sample = PowerSample()
        sample.state = .battery
        sample.voltageVolts = 12.95
        sample.currentAmps = -0.01
        sample.batteryFlowWatts = -0.1
        sample.systemLoadWatts = 0
        sample.rawCurrentCapacityMAh = 5_300
        sample.systemTimeToEmptyMinutes = 40_440 // 28 days, 2 hours after unplugging.
        var estimator = RuntimeEstimator()

        XCTAssertNil(estimator.estimate(for: sample, allowEarlyEstimate: true))
    }

    func testImplausibleSystemEstimateFallsBackToFirstCredibleBatteryReading() {
        var sample = PowerSample()
        sample.state = .battery
        sample.voltageVolts = 12
        sample.currentAmps = -1
        sample.batteryFlowWatts = -12
        sample.rawCurrentCapacityMAh = 3_000
        sample.systemTimeToEmptyMinutes = 40_440
        var estimator = RuntimeEstimator()

        XCTAssertEqual(estimator.estimate(for: sample, allowEarlyEstimate: true),
                       RuntimeEstimate(seconds: 10_800, source: .early))
    }

    func testTinyPostUnplugControllerReadingUsesCredibleBatteryCurrent() {
        var sample = PowerSample()
        sample.state = .battery
        TelemetryValue.applyBatteryElectricalMeasurements([
            "Voltage": 12_000, "InstantAmperage": -10, "Amperage": -900,
            "PowerTelemetryData": ["BatteryPower": -100, "SystemLoad": 0]
        ], to: &sample)

        XCTAssertEqual(sample.currentAmps, -0.9)
        XCTAssertEqual(sample.batteryFlowWatts!, -10.8, accuracy: 0.001)
        XCTAssertEqual(sample.systemLoadWatts!, 10.8, accuracy: 0.001)
    }

    func testPostUnplugWithNoUsableMeasurementRemainsUnavailable() {
        var sample = PowerSample()
        sample.state = .battery
        TelemetryValue.applyBatteryElectricalMeasurements([
            "Voltage": 12_950, "InstantAmperage": -10, "Amperage": -10,
            "PowerTelemetryData": ["BatteryPower": -100, "SystemLoad": 0]
        ], to: &sample)

        XCTAssertNil(sample.currentAmps)
        XCTAssertNil(sample.batteryFlowWatts)
        XCTAssertNil(sample.systemLoadWatts)
        XCTAssertEqual(sample.voltageVolts, 12.95)
    }

    func testInvalidInstantaneousCurrentDoesNotHideAlternateDriverCurrent() {
        var sample = PowerSample()
        TelemetryValue.applyBatteryElectricalMeasurements([
            "Voltage": 12_000, "InstantAmperage": NSNumber(value: Int64.min), "Amperage": -1_000,
            "PowerTelemetryData": ["BatteryPower": -12_000, "SystemLoad": 12_000]
        ], to: &sample)

        XCTAssertEqual(sample.currentAmps, -1.0)
        XCTAssertEqual(sample.batteryFlowWatts, -12)
        XCTAssertEqual(sample.systemLoadWatts, 12)
    }

    func testPausedExternalBatteryRetainsMeasuredZero() {
        var sample = PowerSample()
        sample.externalConnected = true
        sample.state = .paused
        TelemetryValue.applyBatteryElectricalMeasurements([
            "Voltage": 12_000, "InstantAmperage": 0,
            "PowerTelemetryData": ["BatteryPower": 0, "SystemLoad": 15_000, "SystemPowerIn": 15_000]
        ], to: &sample)

        XCTAssertEqual(sample.currentAmps, 0)
        XCTAssertEqual(sample.batteryFlowWatts, 0)
        XCTAssertEqual(sample.systemLoadWatts, 15)
    }

    func testConnectedBatteryCanStillSupplyPower() {
        var sample = PowerSample()
        sample.externalConnected = true
        sample.state = .paused
        TelemetryValue.applyBatteryElectricalMeasurements([
            "Voltage": 12_000, "InstantAmperage": -1_000,
            "PowerTelemetryData": ["BatteryPower": -12_000, "SystemLoad": 30_000, "SystemPowerIn": 18_000]
        ], to: &sample)

        XCTAssertEqual(sample.batteryFlowWatts, -12)
        XCTAssertEqual(sample.systemLoadWatts, 30)
        XCTAssertEqual(sample.adapterContributionWatts, 18)
    }

    func testReadingTimestampMustBeAValidEpochValue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(TelemetryValue.batteryReadingTimestamp(["UpdateTime": 1_799_999_950], now: now),
                       now.addingTimeInterval(-50))
        XCTAssertNil(TelemetryValue.batteryReadingTimestamp(["UpdateTime": 60], now: now))
        XCTAssertNil(TelemetryValue.batteryReadingTimestamp(["UpdateTime": 1_800_100_000], now: now))
        XCTAssertEqual(TelemetryValue.capacityPercent(current: 0, maximum: 100), 0)
    }

    func testRepeatedFirmwareSnapshotDoesNotCreateFalseStableRuntime() {
        var sample = PowerSample()
        sample.state = .battery
        sample.voltageVolts = 12
        sample.batteryFlowWatts = -12
        sample.rawCurrentCapacityMAh = 3_000
        sample.batteryReadingTimestamp = sample.timestamp
        var estimator = RuntimeEstimator()

        for _ in 0..<12 {
            XCTAssertEqual(estimator.estimate(for: sample, allowEarlyEstimate: true)?.source, .early)
            sample.timestamp = sample.timestamp.addingTimeInterval(1)
        }
        for _ in 0..<2 {
            sample.batteryReadingTimestamp = sample.timestamp
            XCTAssertEqual(estimator.estimate(for: sample, allowEarlyEstimate: true)?.source, .early)
            sample.timestamp = sample.timestamp.addingTimeInterval(1)
        }
        sample.batteryReadingTimestamp = sample.timestamp
        XCTAssertEqual(estimator.estimate(for: sample, allowEarlyEstimate: true)?.source, .calculated)
    }

    func testFreshWorkloadChangeUpdatesCalculatedRuntimeImmediately() {
        var sample = PowerSample()
        sample.state = .battery
        sample.voltageVolts = 12
        sample.batteryFlowWatts = -12
        sample.rawCurrentCapacityMAh = 3_000
        var estimator = RuntimeEstimator()
        for _ in 0..<4 {
            sample.batteryReadingTimestamp = sample.timestamp
            _ = estimator.estimate(for: sample, allowEarlyEstimate: true)
            sample.timestamp = sample.timestamp.addingTimeInterval(1)
        }
        sample.batteryFlowWatts = -24
        sample.batteryReadingTimestamp = sample.timestamp
        XCTAssertEqual(estimator.estimate(for: sample, allowEarlyEstimate: true),
                       RuntimeEstimate(seconds: 5_400, source: .early))
    }
}
