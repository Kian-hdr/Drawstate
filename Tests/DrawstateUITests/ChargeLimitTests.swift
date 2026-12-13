#if !APP_STORE
import XCTest
import DrawstateCore
@testable import Drawstate

final class ChargeLimitTests: XCTestCase {
    func testSliderCommitsOnlyAnActualAdjustment() {
        var edit = ChargeLimitSliderEdit()
        edit.isDragging = true
        XCTAssertNil(edit.takeSelection(current: nil))
        XCTAssertFalse(edit.move(to: 85, current: 85))
        XCTAssertFalse(edit.move(to: 90, current: 85))
        XCTAssertNil(edit.takeSelection(current: 100))
        edit.isDragging = false
        XCTAssertEqual(edit.takeSelection(current: 100), 90)
        XCTAssertNil(edit.takeSelection(current: 100))

        edit.isDragging = true
        XCTAssertFalse(edit.move(to: 95, current: 85))
        XCTAssertFalse(edit.move(to: 85, current: 85))
        edit.isDragging = false
        XCTAssertNil(edit.takeSelection(current: 100))

        XCTAssertTrue(edit.move(to: 95, current: 100))
        XCTAssertEqual(edit.takeSelection(current: 100), 95)
    }

    func testDockDetectionDoesNotRequireEnrollment() {
        let dock = ThunderboltDock(id: "aa", name: "Thunderbolt 4 Dock")
        let hub = ThunderboltDock(id: "bb", name: "USB4 Hub")
        let display = ThunderboltDock(id: "ff", name: "Studio Display")
        let calDigit = ThunderboltDock(id: "cd", name: "TS3 Plus", vendor: "CalDigit, Inc.")
        let dell = ThunderboltDock(id: "dd", name: "WD22TB4", vendor: "Dell Technologies")
        let priorDock = ThunderboltDock(id: "cc", name: "Vendor Model 7")
        XCTAssertEqual(ThunderboltDock.detectedDock(in: [display, dock], previouslySelectedID: nil), dock)
        XCTAssertEqual(ThunderboltDock.detectedDock(in: [hub], previouslySelectedID: nil), hub)
        XCTAssertEqual(ThunderboltDock.detectedDock(in: [calDigit], previouslySelectedID: nil), calDigit)
        XCTAssertEqual(ThunderboltDock.detectedDock(in: [dell], previouslySelectedID: nil), dell)
        XCTAssertNil(ThunderboltDock.detectedDock(in: [display], previouslySelectedID: nil))
        XCTAssertEqual(ThunderboltDock.detectedDock(in: [priorDock], previouslySelectedID: "cc"), priorDock)
    }

    @MainActor
    func testDockOnlyUsesSliderLimitWithDockAndFullChargeWithoutDock() async throws {
        let dock = ThunderboltDock(id: "aa", name: "Thunderbolt Dock")
        let cases: [([ThunderboltDock]?, Int, [Int])] = [
            ([dock], 100, [85]), ([], 85, [100]), (nil, 85, []), ([dock], 85, [])
        ]
        for (devices, current, expected) in cases {
            let domain = "drawstate-dock-limit-test-\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            defer { defaults.removePersistentDomain(forName: domain) }
            defaults.set(true, forKey: ChargeLimitSettings.controlPreference)
            defaults.set(85, forKey: "configuredChargeLimit")
            var writes: [Int] = []
            let settings = ChargeLimitSettings(
                defaults: defaults,
                isAvailable: { true },
                detectDevices: { devices },
                readLimit: { current },
                write: { writes.append($0) }
            )
            settings.setDockOnly(true, systemLimit: current, onPower: true)
            XCTAssertTrue(settings.dockOnly)
            XCTAssertTrue(writes.isEmpty)
            try await waitForScan(settings)
            XCTAssertEqual(writes, expected)
            settings.scanIfNeeded(onPower: true)
            try await waitForScan(settings)
            XCTAssertEqual(writes, expected)
            XCTAssertEqual(settings.savedLimit, 85)
        }
    }

    @MainActor
    func testRapidManualChangesShowImmediatelyAndKeepTheLatestWrite() async throws {
        let domain = "drawstate-fast-limit-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ChargeLimitSettings.controlPreference)
        var writes: [Int] = []
        let settings = ChargeLimitSettings(defaults: defaults, isAvailable: { true }, write: { limit in
            writes.append(limit)
            try await Task.sleep(for: .milliseconds(50))
        })
        settings.chooseLimit(85)
        XCTAssertEqual(settings.pendingLimit, 85)
        XCTAssertNil(settings.savedLimit)
        for _ in 0..<100 {
            if !writes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(writes, [85])
        settings.chooseLimit(90)
        settings.chooseLimit(95)
        XCTAssertEqual(settings.pendingLimit, 95)
        try await waitForScan(settings)
        XCTAssertEqual(writes, [85, 95])
        XCTAssertEqual(settings.savedLimit, 95)
        XCTAssertNil(settings.pendingLimit)
    }

    @MainActor
    func testTurningDockRuleOffRestoresLimitWithoutWaitingForScan() async throws {
        let domain = "drawstate-toggle-limit-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ChargeLimitSettings.controlPreference)
        defaults.set(85, forKey: "configuredChargeLimit")
        var writes: [Int] = []
        let settings = ChargeLimitSettings(
            defaults: defaults,
            isAvailable: { true },
            detectDevices: { [] },
            readLimit: { 85 },
            write: { writes.append($0) }
        )
        settings.setDockOnly(true, systemLimit: 85, onPower: true)
        settings.setDockOnly(false, systemLimit: 100, onPower: true)
        XCTAssertFalse(settings.dockOnly)
        XCTAssertEqual(settings.pendingLimit, 85)
        try await waitForScan(settings)
        XCTAssertEqual(writes, [85])
    }

    @MainActor
    private func waitForScan(_ settings: ChargeLimitSettings) async throws {
        for _ in 0..<100 {
            if !settings.scanning && !settings.applying { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Dock scan did not finish")
    }

    func testTransientAndMissingReadingsNeverWriteAndStableTargetsOnlyWriteOnce() {
        var transition = ChargeLimitTransition()
        XCTAssertNil(transition.observe(100, reported: 85))
        transition.resetObservation()
        XCTAssertNil(transition.observe(100, reported: 85))
        XCTAssertNil(transition.observe(100, reported: nil))
        XCTAssertEqual(transition.observe(100, reported: 85), 100)
        XCTAssertNil(transition.observe(100, reported: 85))
        XCTAssertNil(transition.observe(85, reported: 100))
        XCTAssertEqual(transition.observe(85, reported: 100), 85)
    }

    func testExplicitNoLimitIsDistinctFromMissingReadback() {
        XCTAssertEqual(SystemBatterySettingsParser.chargeLimit(in: "No battery level limits set\n"), 100)
        XCTAssertNil(SystemBatterySettingsParser.chargeLimit(in: ""))
        XCTAssertNil(SystemBatterySettingsParser.chargeLimit(in: "Read failed"))
    }

    func testThunderboltReportDistinguishesUnknownFromAbsent() {
        let offline = #"{"route_string_key":"0","receptacle_1_tag":{"receptacle_status_key":"receptacle_no_devices_connected"}}"#
        let connecting = #"{"route_string_key":"0","receptacle_1_tag":{"receptacle_status_key":"receptacle_connected"}}"#
        let connected = #"{"route_string_key":"0","device_name_key":"MacBook Pro","switch_uid_key":"0x09","_items":[{"route_string_key":"1","device_name_key":"Sample Thunderbolt Dock","switch_uid_key":"0x00AA"}]}"#
        XCTAssertEqual(ThunderboltDock.devices(in: report(offline)), [])
        XCTAssertNil(ThunderboltDock.devices(in: report(connecting)))
        XCTAssertNil(ThunderboltDock.devices(in: report("{}")))
        XCTAssertNil(ThunderboltDock.devices(in: report("")))
        XCTAssertEqual(
            ThunderboltDock.devices(in: report(connected)),
            [ThunderboltDock(id: "aa", name: "Sample Thunderbolt Dock")]
        )
        XCTAssertNil(ThunderboltDock.devices(in: report("\(connected),\(connected)")))
    }

    @MainActor
    func testManualSettingSurvivesReopenAndFailedWrites() async {
        let domain = "drawstate-charge-limit-test-\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ChargeLimitSettings.controlPreference)
        var writes: [Int] = []
        let write: (Int) async throws -> Void = { limit in
            writes.append(limit)
            if limit == 95 { throw CocoaError(.featureUnsupported) }
        }
        let settings = ChargeLimitSettings(defaults: defaults, isAvailable: { true }, write: write)
        XCTAssertNil(settings.savedLimit)
        XCTAssertTrue(writes.isEmpty)
        settings.chooseLimit(85)
        while settings.applying { await Task.yield() }
        XCTAssertEqual(settings.savedLimit, 85)
        settings.chooseLimit(95)
        while settings.applying { await Task.yield() }
        XCTAssertEqual(settings.savedLimit, 85)
        XCTAssertNotNil(settings.error)
        XCTAssertNil(settings.pendingLimit)
        let reopened = ChargeLimitSettings(defaults: defaults, isAvailable: { true }, write: write)
        reopened.scanIfNeeded(onPower: true)
        XCTAssertEqual(reopened.savedLimit, 85)
        XCTAssertEqual(writes, [85, 95])
    }

    private func report(_ buses: String) -> Data {
        Data(#"{"SPThunderboltDataType":["#.utf8) + Data(buses.utf8) + Data("]}".utf8)
    }
}
#endif
