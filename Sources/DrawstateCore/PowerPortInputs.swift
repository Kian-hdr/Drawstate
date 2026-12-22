import Foundation
#if !APP_STORE
import IOKit

public struct PowerPortIdentity: Hashable, Sendable {
    public enum Connector: Int, Sendable {
        case usbC = 2
        case magSafe = 17
    }

    public let connector: Connector
    public let number: Int

    public init(_ connector: Connector, number: Int) {
        self.connector = connector
        self.number = number
    }

    public var label: String {
        switch connector {
        case .usbC: return "USB-C \(number)"
        case .magSafe: return "MagSafe"
        }
    }
}

public struct PortInputPower: Identifiable, Equatable, Sendable {
    public let id: PowerPortIdentity
    public let watts: Double?
    public let voltage: Double?
    public let current: Double?
    public let isSelected: Bool

    /// A presentation copy retains the actual selected connector and leaves the
    /// raw measurement available to telemetry and estimation.
    public func withDisplayedMeasurements(watts: Double?, voltage: Double?, current: Double?) -> PortInputPower {
        PortInputPower(id: id, watts: watts, voltage: voltage, current: current, isSelected: isSelected)
    }
}

struct PowerPortConnections {
    let connected: Set<PowerPortIdentity>?
    let availableInputs: Set<PowerPortIdentity>
    let selectedInputs: Set<PowerPortIdentity>

    init(transports: [[String: Any]], sources: [[String: Any]]) {
        let compatible = transports.compactMap { transport in
            Self.identity(in: transport).map { ($0, (transport["Active"] as? NSNumber)?.boolValue == true) }
        }
        // An unsupported registry cannot prove that no jacks are occupied.
        let topology = compatible.isEmpty ? nil : Set(compatible.filter(\.1).map(\.0))
        connected = topology

        let sourcePorts = sources.compactMap { source in
            Self.identity(in: source).map { ($0, source["WinningPowerSourceOption"] is [String: Any]) }
        }
        selectedInputs = Set(sourcePorts.filter(\.1).map(\.0))
        availableInputs = Set(sourcePorts.filter { $0.1 || topology?.contains($0.0) == true }.map(\.0))
    }

    func inputPower(
        external: Bool, telemetry: [String: Any], measuredInputWatts: Double? = nil,
        measuredInputVoltage: Double? = nil, measuredInputCurrent: Double? = nil
    ) -> [PortInputPower] {
        guard external else { return [] }
        let winner = selectedInputs.count == 1 ? selectedInputs.first : nil
        let power = (measuredInputWatts ?? TelemetryValue.adapterInputWatts(telemetry))
            .flatMap { $0.isFinite && $0 >= 0.05 ? $0 : nil }
        let controllerVoltage = validVoltage(TelemetryValue.positiveDouble(telemetry["SystemVoltageIn"]).map { $0 / 1000 })
        let controllerCurrent = validCurrent(TelemetryValue.positiveDouble(telemetry["SystemCurrentIn"]).map { $0 / 1000 })
        let voltage: Double?
        let current: Double?
        if measuredInputWatts == nil {
            if controllerVoltage != nil, controllerCurrent != nil,
               !compatible(voltage: controllerVoltage, current: controllerCurrent, power: power) {
                voltage = nil
                current = nil
            } else {
                voltage = controllerVoltage
                current = controllerCurrent
            }
        } else {
            let liveVoltage = validVoltage(measuredInputVoltage)
            let liveCurrent = validCurrent(measuredInputCurrent)
            if compatible(voltage: liveVoltage, current: liveCurrent, power: power) {
                // Prefer the independently measured Direct voltage/current from
                // this polling interval over the slower controller snapshot.
                voltage = liveVoltage
                current = liveCurrent
            } else if compatible(voltage: controllerVoltage, current: controllerCurrent, power: power) {
                voltage = controllerVoltage
                current = controllerCurrent
            } else if (liveVoltage == nil) != (liveCurrent == nil) {
                // A single real measurement is still useful; never infer its
                // counterpart or pair it with an old sample.
                voltage = liveVoltage
                current = liveCurrent
            } else {
                voltage = nil
                current = nil
            }
        }

        return availableInputs
            .sorted { ($0.connector.rawValue, $0.number) < ($1.connector.rawValue, $1.number) }
            .map { id in
                // The meter is system-wide. Only attribute it to a single selected connector.
                let selected = id == winner
                return PortInputPower(
                    id: id,
                    watts: selected ? power : nil,
                    voltage: selected && power != nil ? voltage : nil,
                    current: selected && power != nil ? current : nil,
                    isSelected: selected
                )
            }
    }

    private func validVoltage(_ value: Double?) -> Double? {
        value.flatMap { $0.isFinite && $0 > 0 && $0 <= 55 ? $0 : nil }
    }

    private func validCurrent(_ value: Double?) -> Double? {
        value.flatMap { $0.isFinite && $0 >= 0 && $0 <= 10 ? $0 : nil }
    }

    private func compatible(voltage: Double?, current: Double?, power: Double?) -> Bool {
        guard let voltage, let current, let power else { return false }
        // Independently sampled readings can differ briefly at a source or
        // load transition; an incompatible pair must not masquerade as live.
        return abs(voltage * current - power) <= max(0.5, power * 0.05)
    }

    private static func identity(in properties: [String: Any]) -> PowerPortIdentity? {
        guard let value = properties["ParentBuiltInPortType"] as? NSNumber,
              let connector = PowerPortIdentity.Connector(rawValue: value.intValue),
              let number = (properties["ParentBuiltInPortNumber"] as? NSNumber)?.intValue,
              number > 0, number <= 255 else { return nil }
        return PowerPortIdentity(connector, number: number)
    }

    static func read() -> Self {
        Self(
            transports: properties(
                for: "IOPortTransportStateCC",
                keys: ["ParentBuiltInPortNumber", "ParentBuiltInPortType", "Active"]
            ),
            sources: properties(
                for: "IOPortFeaturePowerSource",
                keys: ["ParentBuiltInPortNumber", "ParentBuiltInPortType", "WinningPowerSourceOption"]
            )
        )
    }

    private static func properties(for service: String, keys: [String]) -> [[String: Any]] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(service), &iterator)
            == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [[String: Any]] = []
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            var properties: [String: Any] = [:]
            for key in keys {
                properties[key] = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()
            }
            result.append(properties)
        }
        return result
    }
}
#endif
