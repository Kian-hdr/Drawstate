import Foundation

public struct RollingMedian {
    private var values: [Double] = []
    private let capacity: Int

    public init(capacity: Int = 5) {
        self.capacity = max(1, capacity)
    }

    public mutating func add(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return median }
        values.append(value)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
        return median
    }

    public mutating func reset() { values.removeAll(keepingCapacity: true) }

    public var median: Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }
}

public struct RuntimeEstimator {
    private var batteryPowerSamples: [Double] = []
    private var previousExternalState: Bool?
    private var previousReadingTimestamp: Date?
    private var previousSampleTimestamp: Date?
    private let minimumSamples: Int
    private let forcedEstimateSamples: Int
    private let maximumSamples: Int
    private let stabilityTolerance: Double

    public init(
        minimumSamples: Int = 4,
        maximumSamples: Int = 60,
        forcedEstimateSamples: Int = 8,
        stabilityTolerance: Double = 0.35
    ) {
        self.minimumSamples = max(1, minimumSamples)
        self.maximumSamples = max(self.minimumSamples, maximumSamples)
        self.forcedEstimateSamples = min(
            self.maximumSamples,
            max(self.minimumSamples, forcedEstimateSamples)
        )
        self.stabilityTolerance = max(0, stabilityTolerance)
    }

    public mutating func reset() {
        batteryPowerSamples.removeAll(keepingCapacity: true)
        previousExternalState = nil
        previousReadingTimestamp = nil
        previousSampleTimestamp = nil
    }

    public mutating func estimate(for sample: PowerSample) -> RuntimeEstimate? {
        estimate(for: sample, allowEarlyEstimate: false)
    }

    public mutating func estimate(for sample: PowerSample, allowEarlyEstimate: Bool) -> RuntimeEstimate? {
        let sourceChanged = previousExternalState != nil && previousExternalState != sample.externalConnected
        let gap = previousSampleTimestamp.map { sample.timestamp.timeIntervalSince($0) } ?? 0
        if sourceChanged || gap < 0 || gap > 10 { reset() }
        previousExternalState = sample.externalConnected
        previousSampleTimestamp = sample.timestamp

        // Last measured electrical values may remain useful to the dashboard after
        // driver publication stalls, but cannot validate a new calculated runtime.
        let power = sample.electricalReadingState == .lastMeasured && sample.batteryReadingTimestamp != nil
            ? nil : directionalPower(in: sample)
        append(power, readingTimestamp: sample.batteryReadingTimestamp)
        let energyWh = batteryEnergyWh(in: sample)
        let systemMinutes = sample.externalConnected ? sample.systemTimeToFullMinutes : sample.systemTimeToEmptyMinutes
        if let systemMinutes,
           let estimate = credibleSystemEstimate(minutes: systemMinutes, energyWh: energyWh,
                                                  directionalPower: power, charging: sample.externalConnected) {
            return estimate
        }

        guard power != nil, let energyWh, energyWh > 0 else { return nil }
        // Only the latest bounded window matters. The median and stability checks
        // operate on distinct hardware readings when the driver supplies timestamps.
        let recentWindow = Array(batteryPowerSamples.suffix(forcedEstimateSamples))
        guard !recentWindow.isEmpty else { return nil }
        let usablePower = median(of: recentWindow)
        let largestRelativeDeviation = recentWindow.reduce(0.0) { result, value in
            max(result, abs(value - usablePower) / usablePower)
        }
        let confirmed = recentWindow.count >= minimumSamples
            && (largestRelativeDeviation <= stabilityTolerance || recentWindow.count >= forcedEstimateSamples)
        guard allowEarlyEstimate || confirmed else { return nil }

        let seconds = energyWh / usablePower * 3_600
        guard seconds.isFinite, seconds >= 60, seconds < 60 * 60 * 24 * 30 else { return nil }
        let source: EstimateSource = confirmed ? .calculated : .early
        return RuntimeEstimate(seconds: seconds, source: source)
    }

    private func batteryEnergyWh(in sample: PowerSample) -> Double? {
        guard let current = sample.rawCurrentCapacityMAh, current.isFinite, current >= 0,
              let voltage = sample.voltageVolts, voltage.isFinite, voltage > 0 else { return nil }
        let capacityMAh: Double
        if sample.externalConnected {
            guard let maximum = sample.rawMaxCapacityMAh, maximum.isFinite, maximum > current else { return nil }
            capacityMAh = maximum - current
        } else {
            capacityMAh = current
        }
        return capacityMAh * voltage / 1_000
    }

    private func credibleSystemEstimate(minutes: Double, energyWh: Double?,
                                        directionalPower: Double?, charging: Bool) -> RuntimeEstimate? {
        // System times can briefly be syntactically valid but physically implausible:
        // observed after unplugging, 40,440 minutes at a reported 0.1 W discharge.
        // Give genuine macOS estimates wide latitude because they account for history
        // and charging taper. Reject estimates impossible for an active battery and
        // fall straight through to the first usable electrical reading.
        guard minutes.isFinite, minutes >= 1, minutes <= 10 * 24 * 60 else { return nil }
        if !charging, let energyWh, energyWh > 0 {
            let impliedWatts = energyWh * 60 / minutes
            guard impliedWatts >= TelemetryValue.minimumActiveBatteryWatts else { return nil }
            if let directionalPower, impliedWatts < directionalPower / 8 { return nil }
        }
        return RuntimeEstimate(seconds: minutes * 60, source: .system)
    }

    private func directionalPower(in sample: PowerSample) -> Double? {
        let direction = sample.externalConnected ? 1.0 : -1.0
        if let watts = sample.batteryFlowWatts, watts.isFinite,
           watts * direction >= TelemetryValue.minimumActiveBatteryWatts {
            return watts * direction
        }
        if let current = sample.currentAmps, let voltage = sample.voltageVolts, voltage > 0 {
            let watts = current * voltage * direction
            if watts.isFinite, watts >= TelemetryValue.minimumActiveBatteryWatts { return watts }
        }
        return nil
    }

    private mutating func append(_ power: Double?, readingTimestamp: Date?) {
        guard let power, power.isFinite else { return }
        if let readingTimestamp, let previous = batteryPowerSamples.last {
            if previousReadingTimestamp == readingTimestamp && power == previous {
                return // Fast polling cannot manufacture a second firmware sample.
            }
            if abs(power - previous) / previous > stabilityTolerance {
                // Hardware may only publish once per minute. Do not spend several
                // minutes blending an obsolete workload into an immediate estimate.
                batteryPowerSamples.removeAll(keepingCapacity: true)
            }
        }
        previousReadingTimestamp = readingTimestamp
        batteryPowerSamples.append(power)
        if batteryPowerSamples.count > maximumSamples {
            batteryPowerSamples.removeFirst(batteryPowerSamples.count - maximumSamples)
        }
    }

    private func median(of values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }
}

/// Power changes briefly need faster sampling while the battery driver catches up.
public enum RuntimeRetryPolicy {
    public static func interval(elapsed: TimeInterval, isPowerTransition: Bool) -> TimeInterval? {
        guard elapsed >= 0 else { return nil }
        if isPowerTransition {
            if elapsed < 2 { return 0.10 }
            if elapsed < 12 { return 0.25 }
            return nil
        }
        return elapsed < 4 ? 0.25 : nil
    }
}
