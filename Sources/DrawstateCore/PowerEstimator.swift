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
    }

    public mutating func estimate(for sample: PowerSample) -> RuntimeEstimate? {
        estimate(for: sample, allowEarlyEstimate: false)
    }

    public mutating func estimate(for sample: PowerSample, allowEarlyEstimate: Bool) -> RuntimeEstimate? {
        if previousExternalState != nil, previousExternalState != sample.externalConnected {
            batteryPowerSamples.removeAll(keepingCapacity: true)
        }
        previousExternalState = sample.externalConnected

        let power = directionalPower(in: sample)
        append(power)
        let systemMinutes = sample.externalConnected ? sample.systemTimeToFullMinutes : sample.systemTimeToEmptyMinutes
        if let systemMinutes, systemMinutes.isFinite, systemMinutes >= 1 {
            return RuntimeEstimate(seconds: systemMinutes * 60, source: .system)
        }

        guard power != nil,
              let current = sample.rawCurrentCapacityMAh, current.isFinite, current >= 0,
              let voltage = sample.voltageVolts, voltage.isFinite, voltage > 0
        else { return nil }

        let recentWindow = Array(batteryPowerSamples.suffix(forcedEstimateSamples))
        let usablePower = median(of: recentWindow)
        let largestRelativeDeviation = recentWindow
            .map { abs($0 - usablePower) / usablePower }
            .max() ?? 0
        let confirmed = recentWindow.count >= minimumSamples
            && (largestRelativeDeviation <= stabilityTolerance || recentWindow.count >= forcedEstimateSamples)
        guard allowEarlyEstimate || confirmed else { return nil }

        let capacityMAh: Double
        if sample.externalConnected {
            guard let maximum = sample.rawMaxCapacityMAh, maximum.isFinite, maximum > current else { return nil }
            capacityMAh = maximum - current
        } else {
            capacityMAh = current
        }

        let energyWh = capacityMAh * voltage / 1_000.0
        let seconds = energyWh / usablePower * 3_600
        guard seconds.isFinite, seconds >= 60, seconds < 60 * 60 * 24 * 30 else { return nil }
        let source: EstimateSource = confirmed ? .calculated : .early
        return RuntimeEstimate(seconds: seconds, source: source)
    }

    private func directionalPower(in sample: PowerSample) -> Double? {
        let direction = sample.externalConnected ? 1.0 : -1.0
        if let watts = sample.batteryFlowWatts, watts.isFinite, watts * direction >= 0.5 {
            return watts * direction
        }
        if let current = sample.currentAmps, let voltage = sample.voltageVolts, voltage > 0 {
            let watts = current * voltage * direction
            if watts.isFinite, watts >= 0.5 { return watts }
        }
        return nil
    }

    private mutating func append(_ power: Double?) {
        guard let power, power.isFinite else { return }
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
