import Foundation

/// A short display-only average. Raw samples remain separate for the runtime
/// estimator, source/availability detection, and charge controls.
public struct PowerPresentationFilter {
    private var previous: PowerSample?
    private var load = ReadingWindow<PowerSample>()
    private var adapter = ReadingWindow<PowerSample>()
    private var battery = ReadingWindow<PowerSample>()
#if !APP_STORE
    private var inputs: [PowerPortIdentity: ReadingWindow<PortInputPower>] = [:]
    private var outputs: [Int: ReadingWindow<USBPortPower>] = [:]
#endif

    public init() {}

    public mutating func reset() {
        previous = nil
        load.reset()
        adapter.reset()
        battery.reset()
#if !APP_STORE
        inputs.removeAll(keepingCapacity: true)
        outputs.removeAll(keepingCapacity: true)
#endif
    }

    public mutating func presentation(for sample: PowerSample, smoothing: Bool) -> PowerSample {
        guard smoothing else {
            reset()
            return sample
        }
        if let previous, !samePowerMode(previous, sample) { reset() }
        previous = sample
        var result = sample

        let loadReadings = load.add(sample, at: sample.timestamp, available: finite(sample.systemLoadWatts), compatible: {
            $0.systemLoadIsLastMeasured == $1.systemLoadIsLastMeasured
        })
        result.systemLoadWatts = average(loadReadings, \.systemLoadWatts)

        let adapterReadings = adapter.add(sample, at: sample.timestamp, available: finite(sample.adapterContributionWatts ?? sample.wallInputWatts), compatible: adapterCompatible)
        result.adapterContributionWatts = average(adapterReadings, \.adapterContributionWatts)
        result.wallInputWatts = average(adapterReadings, \.wallInputWatts)

        let batteryReadings = battery.add(sample, at: sample.timestamp, available: finite(sample.batteryFlowWatts ?? sample.currentAmps ?? sample.voltageVolts), compatible: batteryCompatible)
        result.batteryFlowWatts = average(batteryReadings, \.batteryFlowWatts)
        result.voltageVolts = average(batteryReadings, \.voltageVolts)
        result.currentAmps = average(batteryReadings, \.currentAmps)
        if needsRepresentative(batteryReadings, mean: (result.batteryFlowWatts, result.voltageVolts, result.currentAmps), tuple: {
            ($0.batteryFlowWatts, $0.voltageVolts, $0.currentAmps)
        }), let measured = closest(batteryReadings, to: result.batteryFlowWatts, value: \.batteryFlowWatts) {
            result.batteryFlowWatts = measured.batteryFlowWatts
            result.voltageVolts = measured.voltageVolts
            result.currentAmps = measured.currentAmps
        }

#if !APP_STORE
        let currentSelected = meteredAdapterInput(sample)
        let selectedReadings = adapterReadings.compactMap(meteredAdapterInput)
        // The selected connector is attributed exactly the system-wide input
        // reading. Smooth the whole measured tuple in that same window.
        var selectedVoltage = average(selectedReadings, \.voltage)
        var selectedCurrent = average(selectedReadings, \.current)
        if needsRepresentative(selectedReadings, mean: (result.adapterContributionWatts, selectedVoltage, selectedCurrent), tuple: {
            ($0.watts, $0.voltage, $0.current)
        }), let measured = closest(adapterReadings, to: result.adapterContributionWatts, value: \.adapterContributionWatts),
           let selected = meteredAdapterInput(measured) {
            result.adapterContributionWatts = measured.adapterContributionWatts
            result.wallInputWatts = measured.wallInputWatts
            selectedVoltage = selected.voltage
            selectedCurrent = selected.current
        }
        result.usbPower.inputs = sample.usbPower.inputs.map { input in
            if input.id == currentSelected?.id {
                inputs[input.id] = nil
                return input.withDisplayedMeasurements(watts: result.adapterContributionWatts, voltage: selectedVoltage, current: selectedCurrent)
            }
            let readings = inputs[input.id, default: ReadingWindow()].add(input, at: sample.timestamp, available: finite(input.watts), compatible: inputCompatible)
            let watts = average(readings, \.watts)
            let volts = average(readings, \.voltage)
            let amps = average(readings, \.current)
            if needsRepresentative(readings, mean: (watts, volts, amps), tuple: { ($0.watts, $0.voltage, $0.current) }),
               let measured = closest(readings, to: watts, value: \.watts) {
                return input.withDisplayedMeasurements(watts: measured.watts, voltage: measured.voltage, current: measured.current)
            }
            return input.withDisplayedMeasurements(watts: watts, voltage: volts, current: amps)
        }
        result.usbPower.ports = sample.usbPower.ports.map { port in
            let readings = outputs[port.id, default: ReadingWindow()].add(port, at: sample.timestamp, available: !port.isStale && finite(port.watts), compatible: outputCompatible)
            var watts = average(readings, \.watts)
            var volts = average(readings, \.voltage)
            var amps = average(readings, \.current)
            if needsRepresentative(readings, mean: (watts, volts, amps), tuple: { ($0.watts, $0.voltage, $0.current) }),
               let measured = closest(readings, to: watts, value: \.watts) {
                watts = measured.watts
                volts = measured.voltage
                amps = measured.current
            }
            return USBPortPower(id: port.id, watts: watts, voltage: volts, current: amps,
                                accumulatorCount: port.accumulatorCount, isStale: port.isStale)
        }
#endif
        return result
    }
}

private func samePowerMode(_ previous: PowerSample, _ next: PowerSample) -> Bool {
    guard previous.externalConnected == next.externalConnected,
          previous.state == next.state,
          previous.isCharging == next.isCharging,
          previous.electricalReadingState == next.electricalReadingState else { return false }
#if !APP_STORE
    guard previous.usbPower.connectedPorts == next.usbPower.connectedPorts,
          previous.usbPower.externalPowerConnected == next.usbPower.externalPowerConnected,
          previous.usbPower.ports.map(\.id) == next.usbPower.ports.map(\.id),
          previous.usbPower.inputs.count == next.usbPower.inputs.count,
          zip(previous.usbPower.inputs, next.usbPower.inputs).allSatisfy({ old, new in
              old.id == new.id && old.isSelected == new.isSelected
          }) else { return false }
#endif
    return true
}

private func adapterCompatible(_ previous: PowerSample, _ next: PowerSample) -> Bool {
    guard sameAvailability(previous.adapterContributionWatts, next.adapterContributionWatts),
          sameAvailability(previous.wallInputWatts, next.wallInputWatts) else { return false }
#if !APP_STORE
    switch (meteredAdapterInput(previous), meteredAdapterInput(next)) {
    case (nil, nil): break
    case let (old?, new?): guard inputCompatible(old, new) else { return false }
    default: return false
    }
#endif
    return true
}

private func batteryCompatible(_ previous: PowerSample, _ next: PowerSample) -> Bool {
    guard previous.voltageIsLastMeasured == next.voltageIsLastMeasured,
          sameAvailability(previous.batteryFlowWatts, next.batteryFlowWatts),
          sameAvailability(previous.voltageVolts, next.voltageVolts),
          sameAvailability(previous.currentAmps, next.currentAmps) else { return false }
    if let old = previous.batteryFlowWatts ?? previous.currentAmps,
       let new = next.batteryFlowWatts ?? next.currentAmps {
        return (old < 0) == (new < 0)
    }
    return true
}

private func finite(_ value: Double?) -> Bool { value?.isFinite == true }
private func sameAvailability(_ a: Double?, _ b: Double?) -> Bool { finite(a) == finite(b) }

private func average<Reading>(_ readings: [Reading], _ keyPath: KeyPath<Reading, Double?>) -> Double? {
    let values = readings.compactMap { $0[keyPath: keyPath] }
    guard !values.isEmpty, values.count == readings.count, values.allSatisfy(\.isFinite) else { return nil }
    return values.reduce(0, +) / Double(values.count)
}

/// Most voltage/current averages remain coherent with averaged watts (the
/// voltage varies little). If averaging creates a material discrepancy from
/// coherent measured pairs, show the actual tuple nearest to the mean instead.
private typealias ElectricalTuple = (Double?, Double?, Double?)
private func needsRepresentative<Reading>(_ readings: [Reading], mean: ElectricalTuple, tuple: (Reading) -> ElectricalTuple) -> Bool {
    func coherent(_ values: ElectricalTuple) -> Bool {
        guard let watts = values.0, let voltage = values.1, let amps = values.2 else { return false }
        return abs(watts - voltage * amps) <= max(0.1, abs(watts) * 0.03)
    }
    return !readings.isEmpty && readings.allSatisfy { coherent(tuple($0)) } && !coherent(mean)
}

private func closest<Reading>(_ readings: [Reading], to mean: Double?, value: KeyPath<Reading, Double?>) -> Reading? {
    guard let mean else { return nil }
    return readings.reversed().min {
        abs(($0[keyPath: value] ?? mean) - mean) < abs(($1[keyPath: value] ?? mean) - mean)
    }
}

#if !APP_STORE
private func meteredAdapterInput(_ sample: PowerSample) -> PortInputPower? {
    guard let watts = sample.adapterContributionWatts else { return nil }
    return sample.usbPower.inputs.first { $0.isSelected && $0.watts == watts }
}

private func sameVoltageRange(_ previous: Double?, _ next: Double?) -> Bool {
    guard let previous, let next else { return sameAvailability(previous, next) }
    // A PD voltage renegotiation is a genuinely new measurement regime.
    return abs(previous - next) <= max(0.5, abs(previous) * 0.1)
}

private func inputCompatible(_ previous: PortInputPower, _ next: PortInputPower) -> Bool {
    previous.id == next.id && previous.isSelected == next.isSelected &&
        sameAvailability(previous.watts, next.watts) &&
        sameVoltageRange(previous.voltage, next.voltage) &&
        sameAvailability(previous.current, next.current)
}

private func outputCompatible(_ previous: USBPortPower, _ next: USBPortPower) -> Bool {
    previous.isStale == next.isStale &&
        ((previous.watts ?? 0) >= 0.05) == ((next.watts ?? 0) >= 0.05) &&
        sameAvailability(previous.watts, next.watts) &&
        sameVoltageRange(previous.voltage, next.voltage) &&
        sameAvailability(previous.current, next.current)
}
#endif

/// A bounded moving average of three observation slots. Rapid retry reads
/// replace their current slot rather than overweighting one publication.
private struct ReadingWindow<Reading> {
    private var readings: [Reading] = []
    private var intervalStartedAt: Date?
    private var lastReadAt: Date?

    mutating func reset() {
        readings.removeAll(keepingCapacity: true)
        intervalStartedAt = nil
        lastReadAt = nil
    }

    mutating func add(_ reading: Reading, at timestamp: Date, available: Bool, compatible: (Reading, Reading) -> Bool) -> [Reading] {
        guard available else {
            reset()
            return [reading]
        }
        if let last = readings.last, !compatible(last, reading) { reset() }
        if let lastReadAt {
            let gap = timestamp.timeIntervalSince(lastReadAt)
            if gap < 0 || gap >= 3 { reset() }
        }
        lastReadAt = timestamp
        if let intervalStartedAt, timestamp.timeIntervalSince(intervalStartedAt) < 0.75 {
            readings[readings.count - 1] = reading
        } else {
            intervalStartedAt = timestamp
            readings.append(reading)
            if readings.count > 3 { readings.removeFirst() }
        }
        return readings
    }
}
