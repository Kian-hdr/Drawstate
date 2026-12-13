import XCTest
@testable import DrawstateCore

final class USBPowerTelemetryTests: XCTestCase {
    private func raw(_ watts: Any = 6548, count: Int = 531, id: Int = 3) -> [String: Any] {
        ["PortIndex": id, "Watts": watts, "Current": 1256, "AdapterVoltage": 5212,
         "PDPowermW": 15000, "ConfiguredCurrent": 3000, "AccumulatorCount": count]
    }

    func testMeasuredMilliwattsAreNotPowerBudget() throws {
        let sample = USBPowerParser.parse([raw()])
        XCTAssertEqual(try XCTUnwrap(sample.totalWatts), 6.548, accuracy: 0.001)
        XCTAssertEqual(sample.ports[0].voltage, 5.212)
        XCTAssertEqual(sample.ports[0].current, 1.256)
        XCTAssertEqual(sample.ports[0].id, 3)
    }

    func testMissingMalformedSentinelAndInconsistentValuesStayUnavailable() {
        XCTAssertFalse(USBPowerParser.parse(nil).isAvailable)
        XCTAssertNil(USBPowerParser.parse([] as [[String: Any]]).totalWatts)
        for invalid: Any in ["6548", true, -1, Double.nan, Double.infinity, UInt64.max, 15000] {
            XCTAssertNil(USBPowerParser.parse([raw(invalid)]).totalWatts)
        }
        var budgetOnly = raw(); budgetOnly.removeValue(forKey: "Watts")
        XCTAssertNil(USBPowerParser.parse([budgetOnly]).totalWatts)
    }

    func testZeroIsValidOnlyWhenExplicitlyMeasuredAndConsistent() {
        let zero: [String: Any] = ["PortIndex": 1, "Watts": 0, "Current": 0, "AdapterVoltage": 5000]
        XCTAssertEqual(USBPowerParser.parse([zero]).totalWatts, 0)
        XCTAssertNil(USBPowerParser.parse([["PortIndex": 1]]).totalWatts)
    }

    func testPortsSortedDeduplicatedAndPartialTotalUnavailable() {
        let sample = USBPowerParser.parse([raw(id: 3), raw(id: 1), raw(id: 3)])
        XCTAssertEqual(sample.ports.map(\.id), [1, 3])
        XCTAssertEqual(sample.totalWatts, 13.096)
        XCTAssertNil(USBPowerParser.parse([raw(), ["PortIndex": 1]]).totalWatts)
    }

    func testUnchangedFirmwareExpiresAndCounterAdvanceRestoresReading() {
        var tracker = USBPowerFreshnessTracker()
        let start = Date(timeIntervalSince1970: 0)
        for second in 0...90 {
            let result = tracker.update(USBPowerParser.parse([raw()]), now: start.addingTimeInterval(Double(second)))
            XCTAssertEqual(result.ports[0].isStale, second == 90)
            XCTAssertEqual(result.totalWatts == nil, second == 90)
        }
        let advanced = tracker.update(USBPowerParser.parse([raw(count: 532)]), now: start.addingTimeInterval(91))
        XCTAssertNotNil(advanced.totalWatts)
    }

    func testDisconnectAndWakeDoNotRetainOldPortHistory() {
        var tracker = USBPowerFreshnessTracker()
        let start = Date(timeIntervalSince1970: 0)
        _ = tracker.update(USBPowerParser.parse([raw()]), now: start)
        let disconnected = tracker.update(USBPowerParser.parse([] as [[String: Any]]), now: start.addingTimeInterval(1))
        XCTAssertTrue(disconnected.ports.isEmpty)
        XCTAssertNil(disconnected.totalWatts)
        XCTAssertNotNil(tracker.update(USBPowerParser.parse([raw()]), now: start.addingTimeInterval(100)).totalWatts)
        tracker.reset()
        XCTAssertFalse(tracker.update(USBPowerParser.parse(nil), now: start).isAvailable)
    }
}
