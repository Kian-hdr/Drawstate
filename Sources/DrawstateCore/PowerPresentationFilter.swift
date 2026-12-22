import Foundation

/// A time-weighted display-only average. Raw samples remain separate for the runtime
/// estimator, source/availability detection, and charge controls.
public struct PowerPresentationFilter {
    private var previous: PowerSample?
    private var load = ReadingWindow<PowerSample>()
    private var adapter = ReadingWindow<PowerSample>()
    private var wall = ReadingWindow<PowerSample>()
    private var battery = ReadingWindow<PowerSample>()
#if !APP_STORE
    private var inputs: [PowerPortIdentity: ReadingWindow<PortInputPower>] = [:]
    private var outputs: [Int: ReadingWindow<USBPortPower>] = [:]
    private var selectedInputID: PowerPortIdentity?
    private var selectedVoltage: Double?
#endif

    public init() {}

    public mutating func reset() {
        previous = nil
        load.reset()
        adapter.reset()
        wall.reset()
        battery.reset()
#if !APP_STORE
        inputs.removeAll(keepingCapacity: true)
        outputs.removeAll(keepingCapacity: true)
        selectedInputID = nil
        selectedVoltage = nil
#endif
    }

    public mutating func presentation(for sample: PowerSample, smoothing: Bool) -> PowerSample {
        guard smoothing else {
            reset()
            return sample
        }
        if let previous, previous.externalConnected != sample.externalConnected ||
            (previous.state == .unavailable) != (sample.state == .unavailable) { reset() }
#if !APP_STORE
        if let selected = sample.usbPower.inputs.first(where: \.isSelected) {
            // A confirmed connector or PD voltage change represents a new input.
            // Missing attribution or an independently timed voltage/current pair
            // must not erase otherwise valid adapter power history.
            if let selectedInputID, selectedInputID != selected.id {
                adapter.reset()
                wall.reset()
                selectedVoltage = nil
            } else if let selectedVoltage, let voltage = selected.voltage,
                      !sameVoltageRange(selectedVoltage, voltage) {
                adapter.reset()
                wall.reset()
            }
            selectedInputID = selected.id
            if let voltage = selected.voltage { selectedVoltage = voltage }
        }
        if let old = previous?.usbPower.connectedPorts, let new = sample.usbPower.connectedPorts,
           old != new {
            // Output indices are firmware labels, so a changed USB topology may
            // invalidate an output's identity even if its index is reused.
            outputs.removeAll(keepingCapacity: true)
        }
#endif
        previous = sample
        var result = sample

        let loadReadings = load.add(sample, at: sample.timestamp, available: finite(sample.systemLoadWatts), compatible: {
            $0.systemLoadIsLastMeasured == $1.systemLoadIsLastMeasured
        })
        result.systemLoadWatts = average(loadReadings, \.systemLoadWatts)

        let adapterReadings = adapter.add(sample, at: sample.timestamp, available: finite(sample.adapterContributionWatts))
        let wallReadings = wall.add(sample, at: sample.timestamp, available: finite(sample.wallInputWatts))
        result.adapterContributionWatts = average(adapterReadings, \.adapterContributionWatts)
        result.wallInputWatts = average(wallReadings, \.wallInputWatts)
        if finite(sample.wallInputWatts), let input = result.adapterContributionWatts {
            // The wall value is itself an estimate from adapter input and loss.
            // Average the measured loss ratio where both fields were available,
            // then apply it to the displayed input. Restoration of a missing AC
            // estimate cannot introduce an unsmoothed DC power spike.
            let pairs = adapterReadings.filter { reading in
                guard let dc = reading.value.adapterContributionWatts, dc > 0,
                      let ac = reading.value.wallInputWatts else { return false }
                return ac.isFinite && (1...2).contains(ac / dc)
            }
            if let dc = average(pairs, \.adapterContributionWatts), dc > 0,
               let ac = average(pairs, \.wallInputWatts) {
                result.wallInputWatts = ac + (input - dc) * (ac / dc)
            }
        }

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
        let selectedReadings = adapterReadings.compactMap { reading -> WeightedReading<PortInputPower>? in
            guard let selected = meteredAdapterInput(reading.value), selected.id == currentSelected?.id else { return nil }
            return WeightedReading(value: selected, duration: reading.duration)
        }
        // Attribute the same averaged input watts to the selected connector. Use
        // currently available measured details only, tolerating intermittent
        // missing pairs without resetting either power average.
        let displayedVoltage = finite(currentSelected?.voltage) ? average(selectedReadings, \.voltage, allowMissing: true) : nil
        var selectedCurrent = finite(currentSelected?.current) ? average(selectedReadings, \.current, allowMissing: true) : nil
        if let watts = result.adapterContributionWatts, let volts = displayedVoltage, let amps = selectedCurrent,
           abs(watts - volts * amps) > max(0.5, abs(watts) * 0.05) {
            // Partial sampling may give a voltage/current average from a different
            // subset of observations. Don't present that as a coherent power tuple.
            selectedCurrent = nil
        }
        let inputIDs = Set(sample.usbPower.inputs.map(\.id))
        inputs = inputs.filter { inputIDs.contains($0.key) }
        let outputIDs = Set(sample.usbPower.ports.map(\.id))
        outputs = outputs.filter { outputIDs.contains($0.key) }
        result.usbPower.inputs = sample.usbPower.inputs.map { input in
            if input.id == currentSelected?.id {
                inputs[input.id] = nil
                return input.withDisplayedMeasurements(watts: result.adapterContributionWatts, voltage: displayedVoltage, current: selectedCurrent)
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

private func batteryCompatible(_ previous: PowerSample, _ next: PowerSample) -> Bool {
    guard previous.isCharging == next.isCharging,
          previous.voltageIsLastMeasured == next.voltageIsLastMeasured,
          sameAvailability(previous.batteryFlowWatts, next.batteryFlowWatts),
          sameAvailability(previous.voltageVolts, next.voltageVolts),
          sameAvailability(previous.currentAmps, next.currentAmps) else { return false }
    if let old = previous.batteryFlowWatts, let new = next.batteryFlowWatts {
        return flowDirection(old, threshold: 0.5) == flowDirection(new, threshold: 0.5)
    }
    if let old = previous.currentAmps, let new = next.currentAmps {
        return flowDirection(old, threshold: 0.05) == flowDirection(new, threshold: 0.05)
    }
    return true
}

private func flowDirection(_ value: Double, threshold: Double) -> Int {
    if value >= threshold { return 1 }
    if value <= -threshold { return -1 }
    return 0
}

private func finite(_ value: Double?) -> Bool { value?.isFinite == true }
private func sameAvailability(_ a: Double?, _ b: Double?) -> Bool { finite(a) == finite(b) }

private struct WeightedReading<Reading> {
    let value: Reading
    let duration: TimeInterval
}

private func average<Reading>(_ readings: [WeightedReading<Reading>], _ keyPath: KeyPath<Reading, Double?>, allowMissing: Bool = false) -> Double? {
    var total = 0.0
    var duration = 0.0
    for reading in readings {
        guard let value = reading.value[keyPath: keyPath], value.isFinite else {
            if allowMissing { continue }
            return nil
        }
        total += value * reading.duration
        duration += reading.duration
    }
    return duration > 0 ? total / duration : nil
}

/// Most voltage/current averages remain coherent with averaged watts (the
/// voltage varies little). If averaging creates a material discrepancy from
/// coherent measured pairs, show the actual tuple nearest to the mean instead.
private typealias ElectricalTuple = (Double?, Double?, Double?)
private func needsRepresentative<Reading>(_ readings: [WeightedReading<Reading>], mean: ElectricalTuple, tuple: (Reading) -> ElectricalTuple) -> Bool {
    func coherent(_ values: ElectricalTuple) -> Bool {
        guard let watts = values.0, let voltage = values.1, let amps = values.2 else { return false }
        return abs(watts - voltage * amps) <= max(0.1, abs(watts) * 0.03)
    }
    return !readings.isEmpty && readings.allSatisfy { coherent(tuple($0.value)) } && !coherent(mean)
}

private func closest<Reading>(_ readings: [WeightedReading<Reading>], to mean: Double?, value: KeyPath<Reading, Double?>) -> Reading? {
    guard let mean else { return nil }
    return readings.reversed().min {
        abs(($0.value[keyPath: value] ?? mean) - mean) < abs(($1.value[keyPath: value] ?? mean) - mean)
    }?.value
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

/// An eight-second time-weighted moving average. The first real observation
/// initializes the mean immediately; new readings replace that initial weight
/// as time elapses. Rapid retries replace their current slot, so they cannot
/// overweight one publication or grow history beyond twelve observations.
private struct ReadingWindow<Reading> {
    private struct Observation {
        let value: Reading
        let timestamp: Date
    }

    private var readings: [Observation] = []
    private var intervalStartedAt: Date?

    mutating func reset() {
        readings.removeAll(keepingCapacity: true)
        intervalStartedAt = nil
    }

    mutating func add(_ reading: Reading, at timestamp: Date, available: Bool,
                      compatible: (Reading, Reading) -> Bool = { _, _ in true }) -> [WeightedReading<Reading>] {
        guard available else {
            reset()
            return [WeightedReading(value: reading, duration: 1)]
        }
        if let last = readings.last {
            let gap = timestamp.timeIntervalSince(last.timestamp)
            if gap < 0 || gap >= 3 || !compatible(last.value, reading) { reset() }
        }
        let observation = Observation(value: reading, timestamp: timestamp)
        if readings.count > 1, let intervalStartedAt, timestamp.timeIntervalSince(intervalStartedAt) < 0.75 {
            readings[readings.count - 1] = observation
        } else {
            intervalStartedAt = timestamp
            readings.append(observation)
        }
        let cutoff = timestamp.addingTimeInterval(-8)
        readings.removeAll { $0.timestamp <= cutoff }
        var previousTime = cutoff
        return readings.compactMap { observation in
            let duration = observation.timestamp.timeIntervalSince(previousTime)
            previousTime = observation.timestamp
            return duration > 0 ? WeightedReading(value: observation.value, duration: duration) : nil
        }
    }
}
