import Foundation
import IOKit
import IOKit.ps

public enum TelemetryValue {
    // Below this level an awake Mac's active battery draw is not a usable runtime signal.
    // A connected, idle battery may legitimately report zero or trickle current.
    static let minimumActiveBatteryWatts = 0.5
    static let maximumDriverReadingAge: TimeInterval = 130

    /// IORegistry occasionally exposes negative signed counters as wrapped UInt64 values.
    public static func signedInt64(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber else { return nil }
        return Int64(bitPattern: number.uint64Value)
    }

    public static func positiveDouble(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        let result = number.doubleValue
        return result.isFinite && result > 0 ? result : nil
    }

    public static func telemetryWatts(_ dictionary: [String: Any], key: String) -> Double? {
        guard let raw = signedInt64(dictionary[key]) else { return nil }
        // INT64_MIN and common firmware sentinels must never appear as measurements.
        guard raw != Int64.min, abs(Double(raw)) < 1_000_000 else { return nil }
        return Double(raw) / 1_000.0
    }

    /// Estimates wall-side draw from adapter output plus the adapter efficiency loss reported
    /// by the power controller. `WallEnergyEstimate` is intentionally not used: on current
    /// Apple Silicon hardware it is an energy-estimation signal, not instantaneous wall watts.
    public static func estimatedWallWatts(_ dictionary: [String: Any]) -> Double? {
        guard let adapterOutput = telemetryWatts(dictionary, key: "SystemPowerIn"), adapterOutput >= 0 else {
            return nil
        }
        let efficiencyLoss = telemetryWatts(dictionary, key: "AdapterEfficiencyLoss") ?? 0
        return adapterOutput + max(0, efficiencyLoss)
    }

    /// Reads the documented IOPowerSources voltage key, expressed in millivolts.
    public static func publicVoltageVolts(_ dictionary: [String: Any]) -> Double? {
        positiveDouble(dictionary["Voltage"]).map { $0 / 1_000.0 }
    }

    /// Reads the documented signed IOPowerSources current key, expressed in milliamps.
    public static func publicCurrentAmps(_ dictionary: [String: Any]) -> Double? {
        currentAmps(dictionary["Current"])
    }

    private static func currentAmps(_ value: Any?) -> Double? {
        guard let milliamps = signedInt64(value), abs(Double(milliamps)) < 100_000 else { return nil }
        return Double(milliamps) / 1_000.0
    }

    static func capacityPercent(current: Any?, maximum: Any?) -> Double? {
        guard let current = signedInt64(current), current >= 0,
              let maximum = positiveDouble(maximum) else { return nil }
        return min(100, Double(current) / maximum * 100)
    }

    static func batteryReadingTimestamp(_ properties: [String: Any], now: Date) -> Date? {
        // This hardware field is optional. Ignore non-epoch counters/sentinels, rather
        // than interpreting them as ancient measurements on another driver.
        for key in ["UserVisiblePathUpdated", "UpdateTime"] {
            guard let seconds = positiveDouble(properties[key]), seconds > 946_684_800,
                  seconds <= now.timeIntervalSince1970 + 5 else { continue }
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    static func applyBatteryElectricalMeasurements(
        _ properties: [String: Any], to sample: inout PowerSample
    ) {
        let telemetry = properties["PowerTelemetryData"] as? [String: Any] ?? [:]
        let batteryData = properties["BatteryData"] as? [String: Any] ?? [:]
        let publicCurrent = sample.currentAmps
        let publicPower = sample.batteryFlowWatts
        let voltageMV = positiveDouble(properties["Voltage"])
            ?? positiveDouble(properties["AppleRawBatteryVoltage"])
        sample.voltageVolts = voltageMV.map { $0 / 1_000 } ?? sample.voltageVolts

        // Validate each source before falling back. A present but unusable instant
        // current must not prevent us from checking the driver's other measurements.
        let currents = [currentAmps(properties["InstantAmperage"]),
                        currentAmps(properties["Amperage"]), publicCurrent].compactMap { $0 }
        let voltage = sample.voltageVolts
        let direction = sample.externalConnected ? 1.0 : -1.0
        let activeMode = !sample.externalConnected || sample.isCharging
        let directionalCurrent = currents.first { current in
            if let voltage { return current * voltage * direction >= minimumActiveBatteryWatts }
            return current * direction >= 0.04
        }
        // On battery, sign-inconsistent or tiny active currents are often stale just
        // after unplugging. A measured zero can still be meaningful on external power.
        sample.currentAmps = activeMode ? directionalCurrent : currents.first
        if sample.externalConnected, sample.currentAmps == nil {
            sample.currentAmps = currents.first
        }

        let instantaneousPower = voltage.flatMap { v in sample.currentAmps.map { $0 * v } }
        let controllerPower = telemetryWatts(telemetry, key: "BatteryPower")
        let alternatePower = [instantaneousPower, telemetryWatts(batteryData, key: "BatteryPower"), publicPower]
        let usableAlternate = alternatePower.compactMap { $0 }.first {
            $0 * direction >= minimumActiveBatteryWatts
        }
        let usableController = controllerPower.flatMap {
            $0 * direction >= minimumActiveBatteryWatts ? $0 : nil
        }
        if activeMode, let usableController, let usableAlternate {
            // Keep the power controller's measurement when consistent. On an abrupt
            // change, direction-matched battery electrical data recovers sooner than
            // an older controller average (observed during source changes).
            let ratio = abs(usableController / usableAlternate)
            sample.batteryFlowWatts = (0.5...2).contains(ratio) ? usableController : usableAlternate
        } else if activeMode {
            sample.batteryFlowWatts = usableController ?? usableAlternate
        }
        if !activeMode || (sample.externalConnected && sample.batteryFlowWatts == nil) {
            // While connected, a weak adapter can coexist with battery discharge; do
            // not force a positive battery sign or discard legitimate explicit zero.
            sample.batteryFlowWatts = controllerPower ?? alternatePower.compactMap { $0 }.first
        }

        if let load = telemetryWatts(telemetry, key: "SystemLoad"), load >= 0 {
            sample.systemLoadWatts = load
        }
        if sample.externalConnected {
            sample.adapterContributionWatts = telemetryWatts(telemetry, key: "SystemPowerIn")
                .flatMap { $0 >= 0 ? $0 : nil }
            sample.wallInputWatts = estimatedWallWatts(telemetry)
        } else {
            sample.adapterContributionWatts = nil
            sample.wallInputWatts = nil
            sample.adapterRatedWatts = nil
            if (sample.systemLoadWatts ?? 0) < minimumActiveBatteryWatts {
                // The current battery flow is a fallback for unavailable system load,
                // as no external adapter is supplying the Mac in this power mode.
                sample.systemLoadWatts = sample.batteryFlowWatts.map(abs)
            }
        }
    }

    public static func publicBatteryWatts(_ dictionary: [String: Any]) -> Double? {
        guard let voltage = publicVoltageVolts(dictionary),
              let current = publicCurrentAmps(dictionary) else {
            return nil
        }
        return voltage * current
    }

    static func batteryTimeMinutes(_ value: Any?) -> Double? {
        guard let minutes = positiveDouble(value), minutes < Double(UInt16.max) else { return nil }
        return minutes
    }

    static func applyBatteryCapacity(_ properties: [String: Any], to sample: inout PowerSample) {
        // Some AppleSmartBattery drivers expose raw mAh values only in BatteryData.
        let batteryData = properties["BatteryData"] as? [String: Any] ?? [:]
        func currentCapacity(_ value: Any?) -> Double? {
            guard let value = signedInt64(value), value >= 0 else { return nil }
            return Double(value)
        }
        sample.rawCurrentCapacityMAh = currentCapacity(properties["AppleRawCurrentCapacity"])
            ?? currentCapacity(batteryData["AppleRawCurrentCapacity"])
        sample.rawMaxCapacityMAh = positiveDouble(properties["AppleRawMaxCapacity"])
            ?? positiveDouble(batteryData["AppleRawMaxCapacity"])
        if let maximum = sample.rawMaxCapacityMAh,
           let design = positiveDouble(properties["DesignCapacity"])
                ?? positiveDouble(batteryData["DesignCapacity"]) {
            sample.healthPercent = min(100, max(0, maximum / design * 100))
        }
    }

    static func applyBatteryTimes(
        _ properties: [String: Any], publicExternalState: Bool, to sample: inout PowerSample
    ) {
        // A plug event can update the battery driver ahead of the public power-source snapshot.
        if publicExternalState != sample.externalConnected {
            sample.systemTimeToFullMinutes = nil
            sample.systemTimeToEmptyMinutes = nil
        }
        let batteryData = properties["BatteryData"] as? [String: Any] ?? [:]
        let watts = sample.batteryFlowWatts ?? 0
        let instantaneousWatts = sample.voltageVolts.flatMap { v in sample.currentAmps.map { $0 * v } } ?? 0
        if sample.externalConnected, sample.isCharging,
           (watts >= minimumActiveBatteryWatts || instantaneousWatts >= minimumActiveBatteryWatts) {
            sample.systemTimeToFullMinutes = sample.systemTimeToFullMinutes
                ?? batteryTimeMinutes(properties["AvgTimeToFull"])
                ?? batteryTimeMinutes(batteryData["AvgTimeToFull"])
        } else if !sample.externalConnected,
                  (watts <= -minimumActiveBatteryWatts || instantaneousWatts <= -minimumActiveBatteryWatts) {
            sample.systemTimeToEmptyMinutes = sample.systemTimeToEmptyMinutes
                ?? batteryTimeMinutes(properties["AvgTimeToEmpty"])
                ?? batteryTimeMinutes(batteryData["AvgTimeToEmpty"])
        }
    }

    public static func publicHealthPercent(_ dictionary: [String: Any]) -> Double? {
        guard let maximum = positiveDouble(dictionary["Max Capacity"]),
              let design = positiveDouble(dictionary["DesignCapacity"]) else {
            return nil
        }
        let ratio = maximum / design
        guard ratio >= 0.3, ratio <= 1.2 else { return nil }
        return min(100, ratio * 100)
    }
}

public struct PowerTelemetryReader {
    public init() {}

    public func read() -> PowerSample {
        var sample = PowerSample()
        let hasPublicBattery = applyPowerSource(to: &sample)
        if !applySmartBattery(to: &sample, hasPublicBattery: hasPublicBattery) {
            TelemetryValue.applyBatteryElectricalMeasurements([:], to: &sample)
        }
        sample.state = state(for: sample)
        return sample
    }

    private func applyPowerSource(to sample: inout PowerSample) -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }

        var hasPublicBattery = false
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue()
                    as? [String: Any],
                  (description["Type"] as? String) == "InternalBattery"
            else { continue }

            hasPublicBattery = true
            let sourceState = description["Power Source State"] as? String
            sample.externalConnected = sourceState == "AC Power"
            sample.isCharging = (description["Is Charging"] as? NSNumber)?.boolValue ?? false
            sample.fullyCharged = (description["Is Charged"] as? NSNumber)?.boolValue ?? false

            sample.batteryPercent = TelemetryValue.capacityPercent(
                current: description["Current Capacity"], maximum: description["Max Capacity"]
            )
            sample.voltageVolts = TelemetryValue.publicVoltageVolts(description)
            sample.currentAmps = TelemetryValue.publicCurrentAmps(description)
            sample.batteryFlowWatts = TelemetryValue.publicBatteryWatts(description)
            sample.healthPercent = TelemetryValue.publicHealthPercent(description)
            sample.systemTimeToFullMinutes = TelemetryValue.batteryTimeMinutes(description["Time to Full Charge"])
            sample.systemTimeToEmptyMinutes = TelemetryValue.batteryTimeMinutes(description["Time to Empty"])
            break
        }

        if sample.systemLoadWatts == nil, !sample.externalConnected,
           let batteryFlow = sample.batteryFlowWatts, batteryFlow < 0 {
            sample.systemLoadWatts = abs(batteryFlow)
        }
        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue()
            as? [String: Any] {
            sample.adapterRatedWatts = TelemetryValue.positiveDouble(adapter["Watts"])
        }
        return hasPublicBattery
    }

    private func applySmartBattery(to sample: inout PowerSample, hasPublicBattery: Bool) -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }

        var unmanagedProperties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanagedProperties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanagedProperties?.takeRetainedValue() as? [String: Any]
        else { return false }

#if !APP_STORE
        sample.usbPower = USBPowerParser.parse(properties["PowerOutDetails"])
#endif

        let publicExternalState = sample.externalConnected
        let readingTimestamp = TelemetryValue.batteryReadingTimestamp(properties, now: sample.timestamp)
        let driverIsStale = readingTimestamp.map {
            sample.timestamp.timeIntervalSince($0) > TelemetryValue.maximumDriverReadingAge
        } ?? false
        let driverExternal = bool(properties["ExternalConnected"])
        // Either API can briefly lead the other. An older driver snapshot must not
        // override a current IOPS source transition. Preserve driver-first behavior
        // when its timestamp is unavailable or it was freshly published.
        let olderConflictingDriver = hasPublicBattery && driverExternal != nil
            && driverExternal != publicExternalState
            && (readingTimestamp.map { sample.timestamp.timeIntervalSince($0) > 2 } ?? false)
        let useDriver = !driverIsStale && !olderConflictingDriver
        if useDriver || !hasPublicBattery {
            sample.externalConnected = driverExternal ?? sample.externalConnected
            sample.isCharging = bool(properties["IsCharging"]) ?? sample.isCharging
            sample.fullyCharged = bool(properties["FullyCharged"]) ?? sample.fullyCharged
        }
        if useDriver || sample.batteryPercent == nil {
            if let percent = TelemetryValue.capacityPercent(current: properties["CurrentCapacity"],
                                                           maximum: properties["MaxCapacity"]) {
                sample.batteryPercent = percent
            } else if sample.batteryPercent == nil,
                      let percent = TelemetryValue.signedInt64(properties["CurrentCapacity"]),
                      (0...100).contains(percent) {
                sample.batteryPercent = Double(percent)
            }
        }
        TelemetryValue.applyBatteryCapacity(properties, to: &sample)
        sample.cycleCount = TelemetryValue.signedInt64(properties["CycleCount"]).map(Int.init)

        if useDriver {
            if hasPublicBattery && publicExternalState != sample.externalConnected {
                sample.currentAmps = nil
                sample.batteryFlowWatts = nil
                sample.systemLoadWatts = nil
                sample.adapterRatedWatts = nil
            }
            sample.batteryReadingTimestamp = readingTimestamp
            TelemetryValue.applyBatteryElectricalMeasurements(properties, to: &sample)
            TelemetryValue.applyBatteryTimes(properties, publicExternalState: publicExternalState, to: &sample)
        } else {
            // Do not restore stale driver current, power or time estimates. IOPS may
            // still supply its independent public estimate and electrical data.
            TelemetryValue.applyBatteryElectricalMeasurements([:], to: &sample)
            if sample.externalConnected != publicExternalState {
                sample.systemTimeToEmptyMinutes = nil
                sample.systemTimeToFullMinutes = nil
            }
        }

#if !APP_STORE
        let portConnections = PowerPortConnections.read()
        sample.usbPower.connectedPorts = portConnections.connected
        sample.usbPower.externalPowerConnected = sample.externalConnected
        sample.usbPower.inputs = portConnections.inputPower(
            external: sample.externalConnected,
            telemetry: useDriver ? (properties["PowerTelemetryData"] as? [String: Any] ?? [:]) : [:]
        )
#endif

        if sample.externalConnected, useDriver {
            sample.adapterRatedWatts = adapterWatts(in: properties) ?? sample.adapterRatedWatts
        }
        return true
    }

    private func state(for sample: PowerSample) -> PowerState {
        if sample.externalConnected {
            if sample.fullyCharged { return .full }
            if sample.isCharging { return .charging }
            if sample.wallInputWatts != nil || sample.adapterContributionWatts != nil { return .paused }
            return .external
        }
        return sample.batteryPercent == nil ? .unavailable : .battery
    }

    private func bool(_ value: Any?) -> Bool? {
        (value as? NSNumber)?.boolValue
    }

    private func adapterWatts(in properties: [String: Any]) -> Double? {
        let candidates: [Any?] = {
            var values: [Any?] = []
            if let details = properties["AdapterDetails"] as? [String: Any] {
                values += [details["Watts"], details["Wattage"], details["AdapterPower"]]
            }
            if let raw = properties["AppleRawAdapterDetails"] as? [[String: Any]] {
                for details in raw {
                    values += [details["Watts"], details["Wattage"], details["AdapterPower"]]
                }
            }
            return values
        }()
        return candidates.compactMap(TelemetryValue.positiveDouble).first
    }
}
