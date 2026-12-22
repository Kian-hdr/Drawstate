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
        guard let adapterOutput = adapterInputWatts(dictionary) else { return nil }
        let efficiencyLoss = telemetryWatts(dictionary, key: "AdapterEfficiencyLoss") ?? 0
        return adapterOutput + max(0, efficiencyLoss)
    }

    /// Controller input watts or the product of its independently measured voltage and current.
    /// AdapterDetails describes the negotiated adapter rating, not instantaneous power.
    static func adapterInputWatts(_ telemetry: [String: Any]) -> Double? {
        let power = telemetryWatts(telemetry, key: "SystemPowerIn").flatMap { $0 >= 0 ? $0 : nil }
        if let power, power > 0 { return power }
        if let voltage = positiveDouble(telemetry["SystemVoltageIn"]), voltage <= 55_000,
           let current = positiveDouble(telemetry["SystemCurrentIn"]), current <= 10_000 {
            return voltage / 1_000 * current / 1_000
        }
        return power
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
        var latest: Date?
        for key in ["UserVisiblePathUpdated", "UpdateTime"] {
            guard let seconds = positiveDouble(properties[key]), seconds > 946_684_800,
                  seconds <= now.timeIntervalSince1970 + 5 else { continue }
            let timestamp = Date(timeIntervalSince1970: seconds)
            if let latest, latest >= timestamp { continue }
            latest = timestamp
        }
        return latest
    }

    static func applyBatteryElectricalMeasurements(
        _ properties: [String: Any], to sample: inout PowerSample
    ) {
        let telemetry = properties["PowerTelemetryData"] as? [String: Any] ?? [:]
        let batteryData = properties["BatteryData"] as? [String: Any] ?? [:]
        // IOPS on some Apple Silicon systems publishes Current=0 without Voltage
        // even while charging at several amps. That is not a measured zero.
        let publicCurrent = sample.currentAmps == 0 && sample.voltageVolts == nil ? nil : sample.currentAmps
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
            sample.adapterContributionWatts = adapterInputWatts(telemetry)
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

    /// Reconcile current IOPS source state with the independently sampled electrical
    /// measurements. Driver publication may trail a source-change notification by a
    /// whole hardware sampling interval. Age alone should not hide a coherent reading.
    /// Returns whether the controller input can be attributed as a current port reading.
    static func reconcileSmartBattery(
        _ properties: [String: Any], hasPublicSource: Bool, to sample: inout PowerSample
    ) -> Bool {
        let publicExternalState = sample.externalConnected
        let driverExternal = (properties["ExternalConnected"] as? NSNumber)?.boolValue
        let driverCharging = (properties["IsCharging"] as? NSNumber)?.boolValue
        let readingTimestamp = batteryReadingTimestamp(properties, now: sample.timestamp)
        let isOld = readingTimestamp.map {
            sample.timestamp.timeIntervalSince($0) > maximumDriverReadingAge
        } ?? false
        sample.batteryReadingTimestamp = readingTimestamp

        // A current, recognized IOPS source state remains authoritative through
        // plug/unplug. The driver's source metadata may still describe the old mode.
        if !hasPublicSource {
            sample.externalConnected = driverExternal ?? sample.externalConnected
            sample.isCharging = driverCharging ?? sample.isCharging
            sample.fullyCharged = (properties["FullyCharged"] as? NSNumber)?.boolValue ?? sample.fullyCharged
        }
        if sample.batteryPercent == nil {
            sample.batteryPercent = capacityPercent(current: properties["CurrentCapacity"], maximum: properties["MaxCapacity"])
            if sample.batteryPercent == nil, let percent = signedInt64(properties["CurrentCapacity"]),
               (0...100).contains(percent) {
                sample.batteryPercent = Double(percent)
            }
        }
        applyBatteryCapacity(properties, to: &sample)
        sample.cycleCount = signedInt64(properties["CycleCount"]).map(Int.init)

        let sourceMatches = driverExternal == nil || driverExternal == sample.externalConnected
        let chargeMatches = !sample.externalConnected || driverCharging == nil || driverCharging == sample.isCharging
        let modeMatches = sourceMatches && chargeMatches
        if modeMatches, !isOld, !sample.isCharging,
           let driverFull = (properties["FullyCharged"] as? NSNumber)?.boolValue {
            // Some public IOPS descriptions omit Is Charged; preserve the driver's
            // full-state information on a current, compatible source snapshot.
            sample.fullyCharged = sample.fullyCharged || driverFull
        }
        let telemetry = properties["PowerTelemetryData"] as? [String: Any] ?? [:]
        var electrical = sample
        applyBatteryElectricalMeasurements(properties, to: &electrical)
        let measuredInput = adapterInputWatts(telemetry)
        let batteryPower = electrical.batteryFlowWatts
        let corroboratedMode: Bool
        if sample.externalConnected {
            // A positive measured input and suitable battery flow independently
            // corroborate external power even if driver source flags lag behind.
            let chargeCorroborated = batteryPower.map {
                sample.isCharging ? $0 >= minimumActiveBatteryWatts : $0 < minimumActiveBatteryWatts
            } ?? false
            corroboratedMode = (measuredInput ?? 0) >= minimumActiveBatteryWatts && chargeCorroborated
        } else {
            corroboratedMode = measuredInput.map { $0 < 0.05 } == true
                && batteryPower.map { $0 <= -minimumActiveBatteryWatts } == true
        }

        if modeMatches || corroboratedMode {
            sample = electrical
            if isOld {
                sample.voltageIsLastMeasured = sample.voltageVolts != nil &&
                    (positiveDouble(properties["Voltage"]) != nil || positiveDouble(properties["AppleRawBatteryVoltage"]) != nil)
                sample.systemLoadIsLastMeasured = sample.systemLoadWatts != nil
            }
            // IOPS supplies its own estimate. Use it immediately even when electrical
            // telemetry is still awaiting publication; only fill missing time from a
            // matching, current driver snapshot.
            if modeMatches && !isOld {
                applyBatteryTimes(properties, publicExternalState: publicExternalState, to: &sample)
            }
            // The controller can report a pre-plug zero input while IOPS already
            // reports charging. Retain the independent battery/load measurements,
            // but do not present zero adapter draw as a live charging input.
            if sample.externalConnected, sample.isCharging, sample.adapterContributionWatts == 0 {
                sample.adapterContributionWatts = nil
                sample.wallInputWatts = nil
                sample.systemLoadIsLastMeasured = sample.systemLoadWatts != nil
                if sample.batteryFlowWatts.map({ $0 <= 0 }) == true {
                    sample.batteryFlowWatts = nil
                    sample.currentAmps = nil
                }
            }
            if !sample.externalConnected, let measuredInput, measuredInput >= minimumActiveBatteryWatts {
                // Driver source flags can change before the controller's adapter/load
                // measurement. Prefer usable battery flow as the on-battery load
                // approximation over a controller snapshot still showing adapter input.
                sample.systemLoadWatts = sample.batteryFlowWatts.map(abs)
            }
            let hasPower = sample.externalConnected
                ? sample.adapterContributionWatts != nil && (!sample.isCharging || sample.batteryFlowWatts != nil)
                : sample.batteryFlowWatts != nil || (sample.systemLoadWatts ?? 0) >= minimumActiveBatteryWatts
            if hasPower {
                sample.electricalReadingState = isOld ? .lastMeasured : .measured
            } else {
                let batteryData = properties["BatteryData"] as? [String: Any] ?? [:]
                let supportsInput = telemetry["SystemPowerIn"] != nil
                    || (telemetry["SystemVoltageIn"] != nil && telemetry["SystemCurrentIn"] != nil)
                let supportsBattery = telemetry["BatteryPower"] != nil || batteryData["BatteryPower"] != nil
                    || properties["Amperage"] != nil || properties["InstantAmperage"] != nil
                let awaitingInput = sample.externalConnected && sample.adapterContributionWatts == nil && supportsInput
                let awaitingBattery = (!sample.externalConnected || sample.isCharging)
                    && sample.batteryFlowWatts == nil && supportsBattery
                sample.electricalReadingState = awaitingInput || awaitingBattery ? .awaitingDriver : .unavailable
            }
            if sample.externalConnected, sample.adapterRatedWatts == nil {
                sample.adapterRatedWatts = adapterWatts(in: properties)
            }
            return !isOld && hasPower
        }

        // Previous-mode battery power/current or adapter input cannot be attributed
        // to the new mode. Keep independent public time/percentage, and only retain
        // mode-independent driver voltage/load as explicitly last measured values.
        applyBatteryElectricalMeasurements([:], to: &sample)
        let direction = sample.externalConnected ? 1.0 : -1.0
        if sample.currentAmps.map({ $0 * direction <= 0 }) == true {
            sample.currentAmps = nil
            sample.batteryFlowWatts = nil
        }
        sample.adapterContributionWatts = nil
        sample.wallInputWatts = nil
        sample.voltageVolts = electrical.voltageVolts
        sample.voltageIsLastMeasured = sample.voltageVolts != nil &&
            (positiveDouble(properties["Voltage"]) != nil || positiveDouble(properties["AppleRawBatteryVoltage"]) != nil)
        let lastLoad = telemetryWatts(telemetry, key: "SystemLoad").flatMap {
            $0 >= minimumActiveBatteryWatts ? $0 : nil
        }
        sample.systemLoadWatts = lastLoad ?? sample.batteryFlowWatts.map { abs($0) }
        sample.systemLoadIsLastMeasured = lastLoad != nil
        sample.electricalReadingState = .awaitingDriver
        return false
    }

    private static func adapterWatts(in properties: [String: Any]) -> Double? {
        if let details = properties["AdapterDetails"] as? [String: Any],
           let watts = adapterWatts(inDetails: details) { return watts }
        if let raw = properties["AppleRawAdapterDetails"] as? [[String: Any]] {
            for details in raw {
                if let watts = adapterWatts(inDetails: details) { return watts }
            }
        }
        return nil
    }

    private static func adapterWatts(inDetails details: [String: Any]) -> Double? {
        positiveDouble(details["Watts"]) ?? positiveDouble(details["Wattage"]) ?? positiveDouble(details["AdapterPower"])
    }

#if !APP_STORE
    /// Merge current, measured Direct sensor values into the independently resolved
    /// IOPS source/runtime and controller reference. Returns the accepted fast adapter
    /// input, if any, for consistent attribution to a selected USB-C port.
    static func applyDirectElectricalMeasurements(
        adapterWatts: Double?, systemWatts: Double?, batteryVolts: Double?, batteryAmps: Double?,
        controllerTelemetry: [String: Any], to sample: inout PowerSample
    ) -> Double? {
        let measuredAdapter = adapterWatts.flatMap { $0.isFinite && (0..<1_000).contains($0) ? $0 : nil }
        let measuredSystem = systemWatts.flatMap {
            $0.isFinite && (minimumActiveBatteryWatts..<1_000).contains($0) ? $0 : nil
        }
        let voltage = batteryVolts.flatMap { $0.isFinite && $0 > 0 && $0 <= 30 ? $0 : nil }
        let amps = batteryAmps.flatMap { $0.isFinite && abs($0) < 100 ? $0 : nil }
        let batteryWatts = voltage.flatMap { v in amps.map { v * $0 } }.flatMap {
            $0.isFinite && abs($0) < 1_000 ? $0 : nil
        }
        let positiveInput = measuredAdapter.map { $0 >= 0.05 } == true
        let adapterUsed: Double?
        if sample.externalConnected, let measuredAdapter,
           positiveInput || (!sample.isCharging && (batteryWatts ?? 0) <= 0) {
            adapterUsed = measuredAdapter
            sample.adapterContributionWatts = measuredAdapter
            sample.wallInputWatts = nil
            // Adapter DC draw is measured immediately. A wall-side estimate additionally
            // needs efficiency loss from compatible controller telemetry, scaled by the
            // measured input rather than treating stale/rated watts as consumption.
            if let referenceInput = adapterInputWatts(controllerTelemetry), referenceInput >= 0.05,
               let loss = telemetryWatts(controllerTelemetry, key: "AdapterEfficiencyLoss"), loss >= 0,
               loss <= referenceInput {
                sample.wallInputWatts = measuredAdapter * (1 + loss / referenceInput)
            }
        } else {
            adapterUsed = nil
        }

        let batteryUsed: Double?
        if let batteryWatts {
            let oppositeDirectionCorroborated: Bool = {
                // Connected systems can still discharge from a weak adapter. Trust an
                // opposite-mode/zero reading only with independently measured input and
                // load consistent with the direction, rather than a transient sign error.
                guard sample.externalConnected, positiveInput, let input = measuredAdapter,
                      let load = measuredSystem else { return false }
                return abs(input - batteryWatts - load) <= max(3, load * 0.3)
            }()
            let directionAccepted: Bool
            if !sample.externalConnected {
                directionAccepted = batteryWatts <= -minimumActiveBatteryWatts
            } else if sample.isCharging {
                directionAccepted = batteryWatts >= minimumActiveBatteryWatts || oppositeDirectionCorroborated
            } else {
                directionAccepted = batteryWatts < minimumActiveBatteryWatts || oppositeDirectionCorroborated
            }
            batteryUsed = directionAccepted ? batteryWatts : nil
        } else {
            batteryUsed = nil
        }
        if let voltage {
            sample.voltageVolts = voltage
            sample.voltageIsLastMeasured = false
        }
        if let batteryUsed {
            sample.currentAmps = amps
            sample.batteryFlowWatts = batteryUsed
            // SMC exposes current readings rather than an epoch timestamp for its samples.
            sample.batteryReadingTimestamp = nil
        }
        if let measuredSystem {
            sample.systemLoadWatts = measuredSystem
            sample.systemLoadIsLastMeasured = false
        } else if let batteryUsed, !sample.externalConnected {
            sample.systemLoadWatts = abs(batteryUsed)
            sample.systemLoadIsLastMeasured = false
        } else if let adapterUsed, let batteryUsed, adapterUsed - batteryUsed >= minimumActiveBatteryWatts {
            sample.systemLoadWatts = adapterUsed - batteryUsed
            sample.systemLoadIsLastMeasured = false
        }

        let systemCorroboratesBattery = measuredSystem != nil && !positiveInput
            && batteryWatts.map { $0 <= 0 } != false
        if !sample.externalConnected, systemCorroboratesBattery, batteryUsed == nil,
           sample.electricalReadingState == .lastMeasured {
            // Prefer the new system-load approximation for the header, rather than
            // allowing older retained battery-flow watts to shadow it.
            sample.batteryFlowWatts = nil
            sample.currentAmps = nil
        }
        let complete = sample.externalConnected
            ? adapterUsed != nil && (!sample.isCharging || batteryUsed != nil)
            : batteryUsed != nil || systemCorroboratesBattery
        if complete {
            sample.electricalReadingState = .measured
        } else if sample.electricalReadingState == .unavailable &&
                    (adapterUsed != nil || batteryUsed != nil || measuredSystem != nil) {
            // A Direct sensor delivered some of this mode's measurements. Continue
            // waiting for the missing active fields without withholding those available.
            sample.electricalReadingState = .awaitingDriver
        }
        return adapterUsed
    }
#endif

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
        let hasPublicSource = applyPowerSource(to: &sample)
#if !APP_STORE
        let direct = DirectPowerSensor.shared.read()
#endif
        let properties = readSmartBatteryProperties()
        let usePortInput: Bool
        if let properties {
            usePortInput = TelemetryValue.reconcileSmartBattery(properties, hasPublicSource: hasPublicSource, to: &sample)
        } else {
            usePortInput = false
            TelemetryValue.applyBatteryElectricalMeasurements([:], to: &sample)
            if sample.batteryFlowWatts != nil { sample.electricalReadingState = .measured }
        }
#if !APP_STORE
        let controllerTelemetry = usePortInput ? (properties?["PowerTelemetryData"] as? [String: Any] ?? [:]) : [:]
        let measuredInput: Double?
        if let direct {
            measuredInput = TelemetryValue.applyDirectElectricalMeasurements(
                adapterWatts: direct.adapterWatts, systemWatts: direct.systemWatts,
                batteryVolts: direct.batteryVolts, batteryAmps: direct.batteryAmps,
                controllerTelemetry: controllerTelemetry, to: &sample
            )
        } else {
            measuredInput = nil
        }
        if properties != nil || measuredInput != nil {
            sample.usbPower = USBPowerParser.parse(properties?["PowerOutDetails"])
            let portConnections = PowerPortConnections.read()
            sample.usbPower.connectedPorts = portConnections.connected
            sample.usbPower.externalPowerConnected = sample.externalConnected
            sample.usbPower.inputs = portConnections.inputPower(
                external: sample.externalConnected, telemetry: controllerTelemetry,
                measuredInputWatts: measuredInput,
                measuredInputVoltage: direct?.adapterVolts,
                measuredInputCurrent: direct?.adapterAmps
            )
        }
#else
        _ = usePortInput
#endif
        sample.state = state(for: sample)
        return sample
    }

    private func applyPowerSource(to sample: inout PowerSample) -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }

        var hasPublicSource = false
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue()
                    as? [String: Any],
                  (description["Type"] as? String) == "InternalBattery"
            else { continue }

            let describedSource = description["Power Source State"] as? String
            let sourceState: String?
            if describedSource == "AC Power" || describedSource == "Battery Power" {
                sourceState = describedSource
            } else if let providingSource = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() {
                sourceState = providingSource as String
            } else {
                sourceState = nil
            }
            hasPublicSource = sourceState == "AC Power" || sourceState == "Battery Power"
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
        return hasPublicSource
    }

    private func readSmartBatteryProperties() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var unmanagedProperties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanagedProperties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanagedProperties?.takeRetainedValue() as? [String: Any]
        else { return nil }
        return properties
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

}
