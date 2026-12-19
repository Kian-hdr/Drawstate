import Foundation
import CoreFoundation

/// Read-only Mac-side output telemetry. Port indices are firmware labels, not physical
/// left/right positions or USB device identities. USB power budgets are never measurements.
public struct USBPortPower: Equatable, Sendable, Identifiable {
    public let id: Int
    public let watts: Double?
    public let voltage: Double?
    public let current: Double?
    public let accumulatorCount: UInt64?
    public var isStale = false
}

public struct USBPowerSnapshot: Equatable, Sendable {
    public var ports: [USBPortPower] = []
    public var isAvailable = false
    public var hasInvalidEntries = false

    public init() {}

#if !APP_STORE
    public var inputs: [PortInputPower] = []
    public var connectedPorts: Set<PowerPortIdentity>?
    public var externalPowerConnected = false

    /// The signed sum is available only when all connected power flows are accounted for.
    public var netWatts: Double? {
        guard !hasIdleMagSafe, !hasInvalidEntries,
              !externalPowerConnected || !inputs.isEmpty,
              inputs.allSatisfy({ $0.watts.map { $0.isFinite && $0 >= 0 } == true }),
              ports.allSatisfy({ !$0.isStale && $0.watts.map { $0.isFinite && $0 >= 0 } == true })
        else { return nil }

        if let connectedPorts {
            let inputIDs = Set(inputs.map(\.id))
            let sinkCount = connectedPorts.filter { $0.connector == .usbC && !inputIDs.contains($0) }.count
            if sinkCount == 0 {
                guard ports.allSatisfy({ $0.watts == 0 }) else { return nil }
            } else {
                guard isAvailable, ports.count == sinkCount else { return nil }
            }
        } else {
            guard isAvailable else { return nil }
        }

        guard !inputs.isEmpty || !ports.isEmpty else { return nil }
        return inputs.compactMap(\.watts).reduce(0, +) - ports.compactMap(\.watts).reduce(0, +)
    }

    public var visibleOutputs: [USBPortPower] {
        let measured = ports.filter { !$0.isStale && ($0.watts ?? 0) >= 0.05 }
        guard let connectedPorts else { return measured }
        let inputIDs = Set(inputs.map(\.id))
        let otherUSBPorts = connectedPorts.filter { $0.connector == .usbC && !inputIDs.contains($0) }
        // Firmware output indices are a different namespace from connector numbers.
        // If the registry still lists more outputs than attached sinks, wait for it to settle.
        return measured.count <= otherUSBPorts.count ? measured : []
    }

    public var connectedUSBWithoutPower: Int {
        guard let connectedPorts else { return 0 }
        let inputIDs = Set(inputs.map(\.id))
        let otherUSBPorts = connectedPorts.filter { $0.connector == .usbC && !inputIDs.contains($0) }
        return max(0, otherUSBPorts.count - visibleOutputs.count)
    }

    public var hasIdleMagSafe: Bool {
        connectedPorts?.contains { $0.connector == .magSafe } == true && !inputs.contains { $0.id.connector == .magSafe }
    }

    public var hasVisiblePorts: Bool {
        !inputs.isEmpty || !visibleOutputs.isEmpty || connectedUSBWithoutPower > 0 || hasIdleMagSafe
    }
#endif

    /// A partial or stale set must not masquerade as a complete live total.
    public var totalWatts: Double? {
        guard isAvailable, !hasInvalidEntries, !ports.isEmpty,
              ports.allSatisfy({ $0.watts != nil && !$0.isStale }) else { return nil }
        return ports.compactMap(\.watts).reduce(0, +)
    }
}

public enum USBPowerParser {
    public static func parse(_ raw: Any?) -> USBPowerSnapshot {
        var result = USBPowerSnapshot()
        guard let entries = raw as? [[String: Any]] else { return result }
        result.isAvailable = true
        var seen = Set<Int>()
        for entry in entries {
            guard let port = number(entry["PortIndex"], maximum: 255),
                  port.rounded() == port else {
                result.hasInvalidEntries = true
                continue
            }
            guard seen.insert(Int(port)).inserted else { continue }
            // Despite its name, firmware's Watts field is in milliwatts. Current
            // and AdapterVoltage are mA and mV. Configured* and PDPowermW are limits.
            let voltage = number(entry["AdapterVoltage"], maximum: 55_000).flatMap { $0 > 0 ? $0 / 1000 : nil }
            let current = number(entry["Current"], maximum: 10_000).map { $0 / 1000 }
            var watts = number(entry["Watts"], maximum: 500_000).map { $0 / 1000 }
            if let reported = watts, let voltage, let current,
               abs(reported - voltage * current) > max(0.5, reported * 0.2) {
                watts = nil // Reject an inconsistent/changed firmware schema.
            }
            result.ports.append(USBPortPower(
                id: Int(port), watts: watts, voltage: voltage, current: current,
                accumulatorCount: number(entry["AccumulatorCount"], maximum: Double(UInt32.max)).map(UInt64.init)
            ))
        }
        result.ports.sort { $0.id < $1.id }
        return result
    }

    private static func number(_ raw: Any?, maximum: Double) -> Double? {
        guard let value = raw as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        let number = value.doubleValue
        return number.isFinite && number >= 0 && number <= maximum ? number : nil
    }
}

/// Poll time does not prove firmware freshness. Expire an unchanged per-port
/// reading after 90 seconds; clear history across gaps, disconnects and wake.
public struct USBPowerFreshnessTracker {
    private var previous: [Int: USBPortPower] = [:]
    private var changedAt: [Int: Date] = [:]
    private var lastPoll: Date?
    public init() {}

    public mutating func reset() {
        previous = [:]
        changedAt = [:]
        lastPoll = nil
    }

    public mutating func update(_ raw: USBPowerSnapshot, now: Date) -> USBPowerSnapshot {
        if let lastPoll, now.timeIntervalSince(lastPoll) > 10 || now < lastPoll { reset() }
        lastPoll = now
        let ids = Set(raw.ports.map(\.id))
        previous = previous.filter { ids.contains($0.key) }
        changedAt = changedAt.filter { ids.contains($0.key) }
        var result = raw
        for index in result.ports.indices {
            let port = raw.ports[index]
            if previous[port.id] != port {
                changedAt[port.id] = now
                previous[port.id] = port
            }
            result.ports[index].isStale = now.timeIntervalSince(changedAt[port.id] ?? now) >= 90
        }
        return result
    }
}
