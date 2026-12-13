#if !APP_STORE
import Foundation

struct ThunderboltDock: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    var vendor: String? = nil

    static func detectedDock(in devices: [Self], previouslySelectedID: String?) -> Self? {
        devices.first { $0.id == previouslySelectedID } ?? devices.first(where: \.isDock)
    }

    private var isDock: Bool {
        let model = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.range(of: #"\b(?:dock|docking|hub)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }

        // Some docks report just their model in System Information.
        let vendor = vendor?.lowercased() ?? ""
        if vendor.contains("caldigit") {
            return ["TS3", "TS3 PLUS", "TS4", "TS5", "TS5 PLUS", "THUNDERBOLT STATION 2"].contains(model.uppercased())
        }
        if vendor.contains("dell") {
            return ["WD19TB", "WD19TBS", "WD22TB4", "WD25TB4", "SD25TB4"].contains(model.uppercased())
        }
        return false
    }

    static func connectedDevices() -> [Self]? {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        task.arguments = ["-json", "-timeout", "4", "SPThunderboltDataType"]
        task.standardOutput = output
        task.standardError = output
        do {
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return nil }
            return devices(in: data)
        } catch {
            return nil
        }
    }

    static func devices(in data: Data) -> [Self]? {
        guard let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let buses = report["SPThunderboltDataType"] as? [[String: Any]],
              !buses.isEmpty else { return nil }

        var devices: [Self] = []
        for bus in buses {
            // Every supported report must identify actual buses. An empty or partial
            // report cannot establish that a dock has been disconnected.
            guard bus["route_string_key"] as? String == "0",
                  collectChildren(of: bus, into: &devices) else { return nil }
        }
        guard Set(devices.map(\.id)).count == devices.count else { return nil }
        return devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func collectChildren(of node: [String: Any], into devices: inout [Self]) -> Bool {
        let root = node["route_string_key"] as? String == "0"
        if node["_items"] == nil || (node["_items"] as? [[String: Any]])?.isEmpty == true {
            guard root else { return true }
            let portStates = node.values.compactMap { value in
                (value as? [String: Any])?["receptacle_status_key"] as? String
            }
            return !portStates.isEmpty && portStates.allSatisfy { $0 == "receptacle_no_devices_connected" }
        }
        guard let children = node["_items"] as? [[String: Any]] else { return false }
        for child in children {
            guard let route = child["route_string_key"] as? String, !route.isEmpty, route != "0",
                  let rawID = child["switch_uid_key"] as? String,
                  rawID.lowercased().hasPrefix("0x"),
                  let id = UInt64(rawID.dropFirst(2), radix: 16), id != 0, id != UInt64.max,
                  let name = (child["device_name_key"] ?? child["_name"]) as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return false }
            devices.append(Self(
                id: String(id, radix: 16),
                name: name,
                vendor: child["vendor_name_key"] as? String
            ))
            guard collectChildren(of: child, into: &devices) else { return false }
        }
        return true
    }
}
#endif
