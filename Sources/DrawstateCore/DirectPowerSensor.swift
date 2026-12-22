#if !APP_STORE
import Foundation
#if arch(arm64)
import IOKit
#endif

/// Independent electrical measurements, in watts/volts/amps. Missing sensors
/// remain nil; positive battery current is charging.
public struct DirectPowerSample: Sendable {
    public let adapterWatts: Double?
    public let systemWatts: Double?
    public let batteryVolts: Double?
    public let batteryAmps: Double?

    public init(adapterWatts: Double?, systemWatts: Double?, batteryVolts: Double?, batteryAmps: Double?) {
        self.adapterWatts = adapterWatts
        self.systemWatts = systemWatts
        self.batteryVolts = batteryVolts
        self.batteryAmps = batteryAmps
    }

    public var batteryWatts: Double? {
        guard let batteryVolts, let batteryAmps else { return nil }
        return batteryVolts * batteryAmps
    }
}

/// Direct edition only. Read the four specific Apple Silicon power sensors
/// without writing or enumerating SMC keys. Unsupported or failed reads fall
/// back to the ordinary power-source reader.
///
/// AppleSMC read protocol layout adapted from PowerFlowKit/SMCReader.swift,
/// copyright (c) 2026 Dylan, MIT license, revision 83af44c3f7ea0fd2f198cf80919fd7a56bf692a9.
/// See Resources/PowerFlow-LICENSE.txt.
public final class DirectPowerSensor: @unchecked Sendable {
    public static let shared = DirectPowerSensor()
    private init() {}

#if arch(arm64)
    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var metadata: [Key: KeyInfo] = [:]
    private var unsupported: Set<Key> = []
    private var retryAt: TimeInterval = 0
    private var consecutiveFailures = 0

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    public func read() -> DirectPowerSample? {
        lock.withLock {
            guard openIfNeeded() else { return nil }
            let adapter = read(.adapter).flatMap { $0 >= 0 && $0 < 500 ? $0 : nil }
            let system = read(.system).flatMap { $0 >= 0 && $0 < 500 ? $0 : nil }
            let current = read(.batteryCurrent).flatMap { abs($0) < 20_000 ? $0 / 1_000 : nil }
            let voltage = read(.batteryVoltage).flatMap { $0 > 1_000 && $0 < 30_000 ? $0 / 1_000 : nil }
            guard connection != 0 else { return nil }
            if adapter != nil || system != nil || (current != nil && voltage != nil) {
                consecutiveFailures = 0
                return DirectPowerSample(adapterWatts: adapter, systemWatts: system, batteryVolts: voltage, batteryAmps: current)
            }
            consecutiveFailures += 1
            if consecutiveFailures >= 3 { close(retryDelay: 30) }
            return nil
        }
    }

    private func openIfNeeded() -> Bool {
        if connection != 0 { return true }
        guard ProcessInfo.processInfo.systemUptime >= retryAt else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else {
            retryAt = ProcessInfo.processInfo.systemUptime + 60
            return false
        }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &handle) == kIOReturnSuccess, handle != 0 else {
            retryAt = ProcessInfo.processInfo.systemUptime + 60
            return false
        }
        connection = handle
        return true
    }

    private func close(retryDelay: TimeInterval) {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        metadata.removeAll(keepingCapacity: true)
        unsupported.removeAll(keepingCapacity: true)
        retryAt = ProcessInfo.processInfo.systemUptime + retryDelay
    }

    private enum Key: UInt32, Hashable {
        case adapter = 0x50445452        // PDTR, measured adapter input power
        case system = 0x50535452         // PSTR, measured system power
        case batteryCurrent = 0x42304143 // B0AC, signed milliamps
        case batteryVoltage = 0x42304156 // B0AV, millivolts

        var size: UInt32 {
            switch self {
            case .adapter, .system: return 4
            case .batteryCurrent, .batteryVoltage: return 2
            }
        }

        var type: UInt32 {
            switch self {
            case .adapter, .system: return 0x666c7420 // "flt "
            case .batteryCurrent: return 0x73693136   // "si16"
            case .batteryVoltage: return 0x75693136   // "ui16"
            }
        }
    }

    private func read(_ key: Key) -> Double? {
        guard connection != 0, !unsupported.contains(key) else { return nil }
        let info: KeyInfo
        if let cached = metadata[key] {
            info = cached
        } else {
            var request = Parameters()
            request.key = key.rawValue
            request.data8 = 9 // read key information only
            guard let reply = call(request) else { return nil }
            guard reply.result == 0, reply.keyInfo.dataType == key.type, reply.keyInfo.dataSize == key.size else {
                unsupported.insert(key)
                return nil
            }
            info = reply.keyInfo
            metadata[key] = info
        }
        var request = Parameters()
        request.key = key.rawValue
        request.keyInfo.dataSize = info.dataSize
        request.data8 = 5 // read key bytes only
        guard var reply = call(request), reply.result == 0 else { return nil }
        let value = withUnsafeBytes(of: &reply.bytes) { bytes -> Double in
            // The expected types/lengths above have been checked before reading.
            let low = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
            switch key {
            case .adapter, .system:
                let bits = UInt32(low) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
                return Double(Float(bitPattern: bits))
            case .batteryCurrent:
                return Double(Int16(bitPattern: low))
            case .batteryVoltage:
                return Double(low)
            }
        }
        return value.isFinite ? value : nil
    }

    private func call(_ request: Parameters) -> Parameters? {
        var input = request
        var output = Parameters()
        let size = MemoryLayout<Parameters>.stride
        var outputSize = size
        let result = IOConnectCallStructMethod(connection, 2, &input, size, &output, &outputSize)
        guard result == kIOReturnSuccess, outputSize == size else {
            consecutiveFailures += 1
            close(retryDelay: consecutiveFailures >= 3 ? 30 : 1)
            return nil
        }
        return output
    }

    private struct Version {
        var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct PLimitData {
        var version: UInt16 = 0, length: UInt16 = 0
        var cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0
    }

    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    private struct Parameters {
        var key: UInt32 = 0
        var vers = Version()
        var pLimitData = PLimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
             0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }
#else
    public func read() -> DirectPowerSample? { nil }
#endif
}
#endif
