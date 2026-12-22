import XCTest
@testable import DrawstateCore

final class BatteryTelemetryRegressionTests: XCTestCase {
    func testChargingRetainsCoherentLastMeasuredValuesWhenDriverTimestampIsOld() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sample = chargingSample(now: now)
        let driver = chargingDriver(now: now, age: 180)

        XCTAssertFalse(TelemetryValue.reconcileSmartBattery(driver, hasPublicSource: true, to: &sample),
                       "Old electrical input must not be presented as a current USB meter reading")
        XCTAssertEqual(sample.electricalReadingState, .lastMeasured)
        XCTAssertTrue(sample.systemLoadIsLastMeasured)
        XCTAssertTrue(sample.voltageIsLastMeasured)
        XCTAssertEqual(sample.adapterContributionWatts, 39.831)
        XCTAssertEqual(sample.wallInputWatts!, 40.914, accuracy: 0.001)
        XCTAssertEqual(sample.systemLoadWatts, 10.907)
        XCTAssertEqual(sample.batteryFlowWatts, 28.924)
        XCTAssertEqual(sample.currentAmps, 2.233)
        XCTAssertEqual(sample.systemTimeToFullMinutes, 33)
        var estimator = RuntimeEstimator()
        XCTAssertEqual(estimator.estimate(for: sample, allowEarlyEstimate: true), RuntimeEstimate(seconds: 1_980, source: .system))
        sample.systemTimeToFullMinutes = nil
        XCTAssertNil(estimator.estimate(for: sample, allowEarlyEstimate: true), "Do not calculate a fresh runtime from explicitly old current")
    }

    func testPlugEventKeepsPublicChargingStatusAndIndependentRuntimeWhenDriverStillDischarges() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sample = chargingSample(now: now)
        let driver: [String: Any] = [
            "UpdateTime": now.timeIntervalSince1970 - 30,
            "ExternalConnected": false, "IsCharging": false,
            "Voltage": 12_760, "Amperage": -127, "InstantAmperage": -127,
            "PowerTelemetryData": ["SystemLoad": 1_620, "BatteryPower": -1_620, "SystemPowerIn": 0],
            "AvgTimeToEmpty": 340
        ]

        XCTAssertFalse(TelemetryValue.reconcileSmartBattery(driver, hasPublicSource: true, to: &sample))
        XCTAssertTrue(sample.externalConnected)
        XCTAssertTrue(sample.isCharging)
        XCTAssertEqual(sample.electricalReadingState, .awaitingDriver)
        XCTAssertEqual(sample.voltageVolts, 12.76)
        XCTAssertEqual(sample.systemLoadWatts, 1.62, "Mode-independent load remains available as last measured")
        XCTAssertTrue(sample.systemLoadIsLastMeasured)
        XCTAssertTrue(sample.voltageIsLastMeasured)
        XCTAssertNil(sample.batteryFlowWatts)
        XCTAssertNil(sample.currentAmps, "IOPS placeholder Current=0 must not be presented as measured charging current")
        XCTAssertNil(sample.adapterContributionWatts)
        XCTAssertNil(sample.wallInputWatts)
        var estimator = RuntimeEstimator()
        XCTAssertEqual(estimator.estimate(for: sample, allowEarlyEstimate: true), RuntimeEstimate(seconds: 1_980, source: .system))
    }

    func testPlugEventUsesIndependentlyCorroboratedMeasuredInputEvenWhenDriverFlagsLag() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sample = chargingSample(now: now)
        var driver = chargingDriver(now: now, age: 24)
        driver["ExternalConnected"] = false
        driver["IsCharging"] = false

        XCTAssertTrue(TelemetryValue.reconcileSmartBattery(driver, hasPublicSource: true, to: &sample))
        XCTAssertTrue(sample.externalConnected)
        XCTAssertTrue(sample.isCharging)
        XCTAssertEqual(sample.electricalReadingState, .measured)
        XCTAssertEqual(sample.adapterContributionWatts, 39.831)
        XCTAssertEqual(sample.batteryFlowWatts, 28.924)
        XCTAssertEqual(sample.currentAmps, 2.233)
    }

    func testUnplugEventDoesNotCarryOldAdapterPowerOrChargingCurrentIntoBatteryMode() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sample = PowerSample()
        sample.timestamp = now
        sample.externalConnected = false
        sample.isCharging = false
        sample.state = .battery
        sample.currentAmps = 0
        sample.systemTimeToEmptyMinutes = 360
        let driver = chargingDriver(now: now, age: 30)

        XCTAssertFalse(TelemetryValue.reconcileSmartBattery(driver, hasPublicSource: true, to: &sample))
        XCTAssertFalse(sample.externalConnected)
        XCTAssertEqual(sample.electricalReadingState, .awaitingDriver)
        XCTAssertEqual(sample.voltageVolts, 12.953)
        XCTAssertEqual(sample.systemLoadWatts, 10.907)
        XCTAssertNil(sample.adapterContributionWatts)
        XCTAssertNil(sample.wallInputWatts)
        XCTAssertNil(sample.batteryFlowWatts)
        XCTAssertNil(sample.currentAmps)
        XCTAssertEqual(sample.systemTimeToEmptyMinutes, 360)
    }

    func testAdapterInputFallbackUsesMeasuredControllerVoltageAndCurrentOnly() {
        XCTAssertEqual(TelemetryValue.adapterInputWatts(["SystemVoltageIn": 19_554, "SystemCurrentIn": 1_998])!,
                       39.068892, accuracy: 0.001)
        XCTAssertEqual(TelemetryValue.adapterInputWatts(["SystemPowerIn": 39_073, "SystemVoltageIn": 19_554, "SystemCurrentIn": 1_998]), 39.073)
        XCTAssertEqual(TelemetryValue.adapterInputWatts(["SystemPowerIn": 0, "SystemVoltageIn": 19_554, "SystemCurrentIn": 1_998])!,
                       39.068892, accuracy: 0.001)
        XCTAssertNil(TelemetryValue.adapterInputWatts(["AdapterVoltage": 20_000, "Current": 5_000, "Watts": 100]))
        XCTAssertNil(TelemetryValue.adapterInputWatts(["SystemVoltageIn": 20_000, "SystemCurrentIn": 50_000]))
    }

    func testUnsupportedAdapterMeterDoesNotKeepDashboardWaitingIndefinitely() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sample = chargingSample(now: now)
        let driver: [String: Any] = [
            "UpdateTime": now.timeIntervalSince1970, "ExternalConnected": true,
            "IsCharging": true, "Voltage": 12_000, "Amperage": 2_000
        ]
        XCTAssertFalse(TelemetryValue.reconcileSmartBattery(driver, hasPublicSource: true, to: &sample))
        XCTAssertEqual(sample.electricalReadingState, .unavailable)
        XCTAssertEqual(sample.batteryFlowWatts, 24)
        XCTAssertNil(sample.adapterContributionWatts)
        XCTAssertEqual(sample.systemTimeToFullMinutes, 33)
    }

#if !APP_STORE
    func testFastDirectChargingMeasurementReplacesPendingOldModeValues() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var sample = chargingSample(now: now)
        sample.electricalReadingState = .awaitingDriver
        sample.systemLoadWatts = 2
        sample.voltageVolts = 12.76
        sample.systemLoadIsLastMeasured = true
        sample.voltageIsLastMeasured = true
        let measuredInput = TelemetryValue.applyDirectElectricalMeasurements(
            adapterWatts: 26.828, systemWatts: 4.746, batteryVolts: 13.129, batteryAmps: 1.685,
            controllerTelemetry: [:], to: &sample
        )
        XCTAssertEqual(measuredInput, 26.828)
        XCTAssertEqual(sample.electricalReadingState, .measured)
        XCTAssertEqual(sample.adapterContributionWatts, 26.828)
        XCTAssertEqual(sample.systemLoadWatts, 4.746)
        XCTAssertEqual(sample.batteryFlowWatts!, 22.122365, accuracy: 0.001)
        XCTAssertEqual(sample.currentAmps, 1.685)
        XCTAssertEqual(sample.voltageVolts, 13.129)
        XCTAssertFalse(sample.systemLoadIsLastMeasured)
        XCTAssertFalse(sample.voltageIsLastMeasured)
        XCTAssertNil(sample.wallInputWatts, "No current efficiency-loss measurement; DC input isn't wall power")
        XCTAssertEqual(sample.systemTimeToFullMinutes, 33)
    }

    func testFastDirectAdapterEstimatesWallPowerFromCompatibleMeasuredLoss() {
        var sample = chargingSample(now: Date())
        let input = TelemetryValue.applyDirectElectricalMeasurements(
            adapterWatts: 50, systemWatts: 15, batteryVolts: 13, batteryAmps: 2.5,
            controllerTelemetry: ["SystemPowerIn": 40_000, "AdapterEfficiencyLoss": 1_000], to: &sample
        )
        XCTAssertEqual(input, 50)
        XCTAssertEqual(sample.wallInputWatts!, 51.25, accuracy: 0.001)
        XCTAssertEqual(sample.systemLoadWatts, 15)
        XCTAssertEqual(sample.batteryFlowWatts, 32.5)
    }

    func testFastDirectUnplugRejectsPreviousChargingFrameUntilBatteryDirectionChanges() {
        var sample = PowerSample()
        sample.state = .battery
        sample.electricalReadingState = .awaitingDriver
        let priorInput = TelemetryValue.applyDirectElectricalMeasurements(
            adapterWatts: 26.8, systemWatts: 4.7, batteryVolts: 13.1, batteryAmps: 1.68,
            controllerTelemetry: [:], to: &sample
        )
        XCTAssertNil(priorInput)
        XCTAssertNil(sample.adapterContributionWatts)
        XCTAssertNil(sample.batteryFlowWatts)
        XCTAssertNil(sample.currentAmps)
        XCTAssertEqual(sample.electricalReadingState, .awaitingDriver)

        _ = TelemetryValue.applyDirectElectricalMeasurements(
            adapterWatts: 0, systemWatts: 4.7, batteryVolts: 13.1, batteryAmps: -0.4,
            controllerTelemetry: [:], to: &sample
        )
        XCTAssertEqual(sample.electricalReadingState, .measured)
        XCTAssertEqual(sample.batteryFlowWatts!, -5.24, accuracy: 0.001)
        XCTAssertEqual(sample.currentAmps, -0.4)
        XCTAssertEqual(sample.systemLoadWatts, 4.7)
    }
#endif

    private func chargingSample(now: Date) -> PowerSample {
        var sample = PowerSample()
        sample.timestamp = now
        sample.externalConnected = true
        sample.isCharging = true
        sample.state = .charging
        sample.batteryPercent = 93
        sample.currentAmps = 0
        sample.adapterRatedWatts = 100
        sample.systemTimeToFullMinutes = 33
        return sample
    }

    private func chargingDriver(now: Date, age: TimeInterval) -> [String: Any] {
        ["UpdateTime": now.timeIntervalSince1970 - age, "ExternalConnected": true, "IsCharging": true,
         "Voltage": 12_953, "InstantAmperage": 2_233, "Amperage": 2_233,
         "AppleRawCurrentCapacity": 4_959, "AppleRawMaxCapacity": 5_559, "AvgTimeToFull": 33,
         "PowerTelemetryData": ["BatteryPower": 28_924, "SystemLoad": 10_907,
                                "SystemPowerIn": 39_831, "AdapterEfficiencyLoss": 1_083]]
    }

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
        XCTAssertEqual(TelemetryValue.batteryReadingTimestamp(["UserVisiblePathUpdated": 1_799_999_800,
                                                               "UpdateTime": 1_799_999_950], now: now),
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
