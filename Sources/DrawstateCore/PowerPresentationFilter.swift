import Foundation

/// A time-weighted display-only average. Raw samples remain separate for the runtime
/// estimator, source/availability detection, and charge controls.
public struct PowerPresentationFilter {
    private var previous: PowerSample?
    private var settlingStartedAt: Date?
    private var settlingSamples: [PowerSample] = []
    public var isSettlingPowerSource: Bool { settlingStartedAt != nil }
    private var load = ReadingWindow<PowerSample>()
    private var adapter = ReadingWindow<PowerSample>()
    private var wall = ReadingWindow<PowerSample>()
    private var battery = ReadingWindow<PowerSample>()
#if !APP_STORE
    private var inputs: [PowerPortIdentity: ReadingWindow<PortInputPower>] = [:]
    private var outputs: [Int: ReadingWindow<USBPortPower>] = [:]
    private var selectedInputID: PowerPortIdentity?
#endif

    public init() {}

    public mutating func reset() {
        previous = nil
        settlingStartedAt = nil
        settlingSamples.removeAll(keepingCapacity: true)
        load.reset()
        adapter.reset()
        wall.reset()
        battery.reset()
#if !APP_STORE
        inputs.removeAll(keepingCapacity: true)
        outputs.removeAll(keepingCapacity: true)
        selectedInputID = nil
#endif
    }

    public mutating func presentation(for sample: PowerSample, smoothing: Bool) -> PowerSample {
        guard smoothing else {
            reset()
            var result = sample
            reconcileDisplayedLoad(&result)
            return result
        }
        let prior = previous
        if let previous, sample.timestamp < previous.timestamp ||
            sample.timestamp.timeIntervalSince(previous.timestamp) >= 3 ||
            (previous.state == .unavailable) != (sample.state == .unavailable) { reset() }
        if let prior, prior.state != .unavailable, sample.state != .unavailable,
           prior.externalConnected != sample.externalConnected {
            // Mac load is independent of the supply. The electrical history of the
            // former source cannot seed the new source, including the battery sign.
            beginSettling(at: sample.timestamp)
            battery.reset()
#if !APP_STORE
            selectedInputID = nil
            inputs.removeAll(keepingCapacity: true)
#endif
        }
#if !APP_STORE
        if let selected = sample.usbPower.inputs.first(where: \.isSelected) {
            if let selectedInputID, selectedInputID != selected.id {
                // Repeated port-attribution changes during the same negotiating
                // transition must not postpone the settling deadline.
                let deadlineStart = settlingStartedAt ?? sample.timestamp
                beginSettling(at: deadlineStart)
            }
            selectedInputID = selected.id
        }
        if let previous, let old = sinkPorts(previous), let new = sinkPorts(sample), old != new {
            // Output indices are firmware labels. Keep their histories when only
            // the charger changes; reset if the attached sinks themselves change.
            outputs.removeAll(keepingCapacity: true)
        }
#endif
        let sourceSample = settle(sample)
        previous = sample
        var result = sample

        let loadReadings = load.add(sample, at: sample.timestamp, metric: \.systemLoadWatts, compatible: {
            $0.systemLoadIsLastMeasured == $1.systemLoadIsLastMeasured
        })
        result.systemLoadWatts = average(loadReadings, \.systemLoadWatts)

        let adapterReadings = adapter.add(sourceSample, at: sample.timestamp, metric: \.adapterContributionWatts)
        let wallReadings = wall.add(sourceSample, at: sample.timestamp, metric: \.wallInputWatts)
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

        let batteryReadings = battery.add(sourceSample, at: sample.timestamp, metric: \.batteryFlowWatts, compatible: batteryCompatible)
        result.batteryFlowWatts = average(batteryReadings, \.batteryFlowWatts)
        // A coherent tuple uses only currently available fields. Voltage is
        // independent of a brief missing current reading or source transition.
        result.voltageVolts = finite(sample.voltageVolts) ? (average(batteryReadings, \.voltageVolts, allowMissing: true) ?? sample.voltageVolts) : nil
        result.currentAmps = finite(sample.currentAmps) && finite(sourceSample.currentAmps) ? average(batteryReadings, \.currentAmps, allowMissing: true) : nil
        if result.batteryFlowWatts != nil, result.voltageVolts != nil, result.currentAmps != nil,
           needsRepresentative(batteryReadings, mean: (result.batteryFlowWatts, result.voltageVolts, result.currentAmps), tuple: {
            ($0.batteryFlowWatts, $0.voltageVolts, $0.currentAmps)
        }), let measured = closest(batteryReadings, to: result.batteryFlowWatts, value: \.batteryFlowWatts) {
            result.batteryFlowWatts = measured.batteryFlowWatts
            result.voltageVolts = measured.voltageVolts
            result.currentAmps = measured.currentAmps
        }
        if let watts = result.batteryFlowWatts, let volts = result.voltageVolts, let amps = result.currentAmps,
           abs(watts - volts * amps) > max(0.5, abs(watts) * 0.05) {
            result.currentAmps = nil
        }
        if result.batteryFlowWatts == nil, !isSettlingPowerSource, sample.batteryFlowWatts == nil {
            result.currentAmps = sample.currentAmps
        }

#if !APP_STORE
        let currentSelected = meteredAdapterInput(sample)
        let selectedReadings = adapterReadings.compactMap { reading -> WeightedReading<PortInputPower>? in
            guard let selected = meteredAdapterInput(reading.value), selected.id == currentSelected?.id else { return nil }
            // Keep averaged watts across USB-PD renegotiation. Electrical details
            // must use the new voltage regime; don't mix different PD contracts.
            if let voltage = selected.voltage, let currentVoltage = currentSelected?.voltage,
               !sameVoltageRange(voltage, currentVoltage) { return nil }
            return WeightedReading(value: selected, duration: reading.duration)
        }
        let displayedVoltage = finite(currentSelected?.voltage) && !isSettlingPowerSource
            ? (average(selectedReadings, \.voltage, allowMissing: true) ?? currentSelected?.voltage) : nil
        var selectedCurrent = finite(currentSelected?.current) && !isSettlingPowerSource
            ? average(selectedReadings, \.current, allowMissing: true) : nil
        if let watts = result.adapterContributionWatts, let volts = displayedVoltage, let amps = selectedCurrent,
           abs(watts - volts * amps) > max(0.5, abs(watts) * 0.05) {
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
            if isSettlingPowerSource && input.isSelected {
                return input.withDisplayedMeasurements(watts: nil, voltage: nil, current: nil)
            }
            let readings = inputs[input.id, default: ReadingWindow()].add(input, at: sample.timestamp, metric: \.watts, deadband: 0.1, compatible: inputCompatible)
            let watts = average(readings, \.watts)
            let volts = finite(input.voltage) ? (average(readings, \.voltage, allowMissing: true) ?? input.voltage) : nil
            var amps = finite(input.current) ? average(readings, \.current, allowMissing: true) : nil
            if watts != nil, volts != nil, amps != nil,
               needsRepresentative(readings, mean: (watts, volts, amps), tuple: { ($0.watts, $0.voltage, $0.current) }),
               let measured = closest(readings, to: watts, value: \.watts) {
                return input.withDisplayedMeasurements(watts: measured.watts, voltage: measured.voltage, current: measured.current)
            }
            if let watts, let volts, let current = amps, abs(watts - volts * current) > max(0.5, abs(watts) * 0.05) { amps = nil }
            return input.withDisplayedMeasurements(watts: watts, voltage: volts, current: amps)
        }
        result.usbPower.ports = sample.usbPower.ports.map { port in
            let readings = outputs[port.id, default: ReadingWindow()].add(port, at: sample.timestamp, metric: \.watts, deadband: 0.05, compatible: outputCompatible)
            var watts = port.isStale ? nil : average(readings, \.watts)
            var volts = !port.isStale && finite(port.voltage) ? (average(readings, \.voltage, allowMissing: true) ?? port.voltage) : nil
            var amps = !port.isStale && finite(port.current) ? average(readings, \.current, allowMissing: true) : nil
            if !port.isStale, watts != nil, volts != nil, amps != nil, needsRepresentative(readings, mean: (watts, volts, amps), tuple: { ($0.watts, $0.voltage, $0.current) }),
               let measured = closest(readings, to: watts, value: \.watts) {
                watts = measured.watts
                volts = measured.voltage
                amps = measured.current
            }
            if let watts, let volts, let current = amps, abs(watts - volts * current) > max(0.5, abs(watts) * 0.05) { amps = nil }
            return USBPortPower(id: port.id, watts: watts, voltage: volts, current: amps,
                                accumulatorCount: port.accumulatorCount, isStale: port.isStale)
        }
#endif
        reconcileDisplayedLoad(&result)
        return result
    }

    private mutating func beginSettling(at time: Date) {
        settlingStartedAt = time
        settlingSamples.removeAll(keepingCapacity: true)
        adapter.reset()
        wall.reset()
    }

    private mutating func settle(_ sample: PowerSample) -> PowerSample {
        guard let began = settlingStartedAt else { return sample }
        let elapsed = sample.timestamp.timeIntervalSince(began)
        let power = sourcePower(sample)
        let negotiating = sourceIsNegotiating(sample)
        // USB-C may report external power before the adapter is actually supplying
        // the Mac. Do not initialize the averaging history with the brief low-voltage,
        // near-zero reading. Once the hardware offers a credible measurement, the
        // ordinary settling deadline still applies. A weak charger is allowed to
        // present its real input after the absolute deadline.
        if negotiating && elapsed < 2.5 {
            settlingSamples.removeAll(keepingCapacity: true)
            return pendingMeasurements(sample)
        }
        if finite(power) {
            if let last = settlingSamples.last, sample.timestamp.timeIntervalSince(last.timestamp) < 0.1 {
                settlingSamples[settlingSamples.count - 1] = sample
            } else {
                settlingSamples.append(sample)
                if settlingSamples.count > 3 { settlingSamples.removeFirst() }
            }
        }
        let stable = settlingSamples.suffix(2).compactMap(sourcePower)
        let agreed = stable.count == 2 && abs(stable[0] - stable[1]) <= max(2, abs(stable[1]) * 0.15)
        if elapsed >= 0.8 || (elapsed >= 0.45 && finite(power) && agreed) {
            settlingStartedAt = nil
            defer { settlingSamples.removeAll(keepingCapacity: true) }
            // Use a real recent sample, never an invented zero or former source
            // wattage. If the newest reading is missing, leave it missing.
            guard finite(power), settlingSamples.count >= 3 else { return sample }
            let recent = settlingSamples.sorted { (sourcePower($0) ?? 0) < (sourcePower($1) ?? 0) }
            let representative = recent[recent.count / 2]
            // Once stable, prefer the newest sample, even if the first reading
            // in the settling period was from a brief negotiation transient.
            guard !agreed else { return sample }
            var seed = representative
            // A representative is only useful for fields also available now.
            if seed.voltageIsLastMeasured != sample.voltageIsLastMeasured {
                seed.batteryFlowWatts = sample.batteryFlowWatts
                seed.voltageVolts = sample.voltageVolts
                seed.currentAmps = sample.currentAmps
                seed.voltageIsLastMeasured = sample.voltageIsLastMeasured
            }
            if !finite(sample.adapterContributionWatts) { seed.adapterContributionWatts = nil }
            if !finite(sample.wallInputWatts) { seed.wallInputWatts = nil }
            if !finite(sample.batteryFlowWatts) { seed.batteryFlowWatts = nil }
            if !finite(sample.voltageVolts) { seed.voltageVolts = nil }
            if !finite(sample.currentAmps) { seed.currentAmps = nil }
            return seed
        }
        return pendingMeasurements(sample)
    }
}

/// Present total draw from the same source values shown by the header and power
/// cards. The independent system sensor can publish on a different cadence. On
/// battery, its reading must not imply more power than the supply. On AC, DC
/// input minus signed battery flow accounts for charging and battery assistance.
/// The estimate includes connected loads; port output is a separate breakdown.
private func reconcileDisplayedLoad(_ sample: inout PowerSample) {
    sample.systemLoadIsPowerBalanceEstimate = false
    if let load = sample.systemLoadWatts, !load.isFinite || load < 0 {
        sample.systemLoadWatts = nil
    }

    let estimate: Double
    if !sample.externalConnected {
        guard let discharge = sample.batteryFlowWatts, discharge.isFinite, discharge < 0 else { return }
        estimate = -discharge
    } else {
        guard let input = sample.adapterContributionWatts, input.isFinite, input >= 0 else { return }
        guard let battery = sample.batteryFlowWatts, battery.isFinite else {
            // A missing battery measurement does not mean zero battery flow. If
            // charging and even the entire measured input cannot cover the system
            // sensor reading, keep the current load unavailable until coherent data.
            if sample.isCharging, let load = sample.systemLoadWatts, load > input {
                sample.systemLoadWatts = nil
                sample.systemLoadIsLastMeasured = false
            }
            return
        }
        let balance = input - battery
        guard balance.isFinite, balance >= 0 else {
            // More measured charging power than adapter input is temporally
            // inconsistent. Never manufacture a zero by clamping the balance.
            // Retain only an independent load reading within the input budget.
            if let load = sample.systemLoadWatts, load > input {
                sample.systemLoadWatts = nil
                sample.systemLoadIsLastMeasured = false
            }
            return
        }
        estimate = balance
    }

    sample.systemLoadWatts = estimate
    sample.systemLoadIsPowerBalanceEstimate = true
    sample.systemLoadIsLastMeasured = sample.electricalReadingState == .lastMeasured
}

private func pendingMeasurements(_ sample: PowerSample) -> PowerSample {
    var pending = sample
    pending.adapterContributionWatts = nil
    pending.wallInputWatts = nil
    pending.batteryFlowWatts = nil
    pending.currentAmps = nil
    return pending
}

private func sourceIsNegotiating(_ sample: PowerSample) -> Bool {
    guard sample.externalConnected else { return false }
    let batterySupplying = (sample.batteryFlowWatts ?? 0) < -2 || (sample.currentAmps ?? 0) < -0.15
    let load = sample.systemLoadWatts ?? 0
    let nearZeroInput = (sourcePower(sample) ?? 0) < max(0.5, load * 0.05)
#if !APP_STORE
    if let input = sample.usbPower.inputs.first(where: \.isSelected), let voltage = input.voltage,
       voltage.isFinite, voltage < 4.5, nearZeroInput || batterySupplying { return true }
#endif
    return nearZeroInput && batterySupplying && load > 3
}

private func sourcePower(_ sample: PowerSample) -> Double? {
    sample.externalConnected
        ? (sample.adapterContributionWatts ?? sample.wallInputWatts)
        : sample.batteryFlowWatts
}

private func batteryCompatible(_ previous: PowerSample, _ next: PowerSample) -> Bool {
    // Entering a confirmed full/paused state with measured zero is a semantic
    // boundary. A single flow-sign reversal or charging flag update is not.
    previous.voltageIsLastMeasured == next.voltageIsLastMeasured &&
    !((next.fullyCharged || next.state == .paused) && abs(next.batteryFlowWatts ?? .infinity) <= 0.5 &&
      abs(previous.batteryFlowWatts ?? 0) > 0.5)
}

private func finite(_ value: Double?) -> Bool { value?.isFinite == true }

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
private func sinkPorts(_ sample: PowerSample) -> Set<PowerPortIdentity>? {
    sample.usbPower.connectedPorts?.subtracting(sample.usbPower.inputs.map(\.id))
}

private func meteredAdapterInput(_ sample: PowerSample) -> PortInputPower? {
    guard let watts = sample.adapterContributionWatts else { return nil }
    return sample.usbPower.inputs.first { $0.isSelected && $0.watts == watts }
}

private func sameVoltageRange(_ previous: Double?, _ next: Double?) -> Bool {
    guard let previous, let next else { return true }
    // A PD voltage renegotiation is a genuinely new measurement regime.
    return abs(previous - next) <= max(0.5, abs(previous) * 0.1)
}

private func inputCompatible(_ previous: PortInputPower, _ next: PortInputPower) -> Bool {
    previous.id == next.id && previous.isSelected == next.isSelected &&
        sameVoltageRange(previous.voltage, next.voltage)
}

private func outputCompatible(_ previous: USBPortPower, _ next: USBPortPower) -> Bool {
    previous.isStale == next.isStale && sameVoltageRange(previous.voltage, next.voltage)
}
#endif

/// Three recent distinct observation slots reject isolated spikes. Accepted
/// measurements enter a time-weighted display window, shortened while a real
/// change persists. A small deadband keeps the displayed tuple from jumping
/// around rounding boundaries. All histories are bounded; raw telemetry is
/// never modified by this presentation filter.
private struct ReadingWindow<Reading> {
    private struct Observation {
        let value: Reading
        let timestamp: Date
    }

    private var readings: [Observation] = []
    private var recent: [Observation] = []
    private var slotStartedAt: Date?
    private var adaptiveUntil: Date?
    private var presented: [WeightedReading<Reading>] = []
    private var presentedAt: Date?

    mutating func reset() {
        readings.removeAll(keepingCapacity: true)
        recent.removeAll(keepingCapacity: true)
        presented.removeAll(keepingCapacity: true)
        slotStartedAt = nil
        adaptiveUntil = nil
        presentedAt = nil
    }

    mutating func add(_ reading: Reading, at timestamp: Date, metric: KeyPath<Reading, Double?>,
                      deadband: Double = 0.5,
                      compatible: (Reading, Reading) -> Bool = { _, _ in true }) -> [WeightedReading<Reading>] {
        if let last = recent.last {
            let gap = timestamp.timeIntervalSince(last.timestamp)
            if gap < 0 || gap >= 3 || !compatible(last.value, reading) { reset() }
        }
        guard finite(reading[keyPath: metric]) else {
            // A short interruption cannot erase a valid same-channel history,
            // but a missing reading remains unavailable on screen.
            if let last = recent.last, timestamp.timeIntervalSince(last.timestamp) >= 2 { reset() }
            return [WeightedReading(value: reading, duration: 1)]
        }

        let observation = Observation(value: reading, timestamp: timestamp)
        let replacesSlot = !recent.isEmpty && slotStartedAt.map { timestamp.timeIntervalSince($0) < 0.9 } == true
        if replacesSlot {
            recent[recent.count - 1] = observation
        } else {
            slotStartedAt = timestamp
            recent.append(observation)
            if recent.count > 3 { recent.removeFirst() }
        }
        let currentValue = reading[keyPath: metric]!
        let baseline = average(presented, metric)
        let ordered = recent.sorted { $0.value[keyPath: metric]! < $1.value[keyPath: metric]! }
        let priorValue = recent.count >= 2 ? recent[recent.count - 2].value[keyPath: metric] : nil
        let confirmed = priorValue.map { abs($0 - currentValue) <= max(deadband * 3, abs(currentValue) * 0.15) } ?? false
        let reference = recent.count == 3 ? ordered[1].value : (readings.last?.value ?? reading)
        let referenceValue = reference[keyPath: metric] ?? currentValue
        let threshold = max(deadband * 4, abs(referenceValue) * 0.25)
        let accepted = !confirmed && abs(currentValue - referenceValue) > threshold ? reference : reading

        // Three distinct agreeing samples support a sustained step. Requiring
        // the third prevents a brief double spike from shortening the history.
        // Rapid retries replace a slot and cannot create another observation.
        let sustained = recent.count == 3 &&
            timestamp.timeIntervalSince(recent[0].timestamp) >= 1.8 && recent.allSatisfy { observation in
            abs(observation.value[keyPath: metric]! - currentValue) <= max(deadband * 3, abs(currentValue) * 0.15)
        }
        if let baseline, sustained, abs(currentValue - baseline) > max(deadband * 4, abs(baseline) * 0.25) {
            adaptiveUntil = timestamp.addingTimeInterval(8)
        }
        let acceptedObservation = Observation(value: accepted, timestamp: timestamp)
        if replacesSlot {
            // The first actual observation represents the initial full window.
            // A retry during its slot must not replace all of that weight with
            // another raw reading. Later slots may safely coalesce their weight.
            if readings.count > 1 { readings[readings.count - 1] = acceptedObservation }
        } else {
            readings.append(acceptedObservation)
        }
        let horizon: TimeInterval = adaptiveUntil.map { timestamp < $0 } == true ? 8 : 11
        let cutoff = timestamp.addingTimeInterval(-horizon)
        readings.removeAll { $0.timestamp <= cutoff }
        var previousTime = cutoff
        let weighted = readings.compactMap { observation in
            let duration = observation.timestamp.timeIntervalSince(previousTime)
            previousTime = observation.timestamp
            return duration > 0 ? WeightedReading(value: observation.value, duration: duration) : nil
        }
        if let baseline, let next = average(weighted, metric), let presentedAt,
           abs(next - baseline) < deadband, timestamp.timeIntervalSince(presentedAt) < 2 {
            return presented
        }
        presented = weighted
        presentedAt = timestamp
        return weighted
    }
}
