import SwiftUI
import DrawstateCore

#if !APP_STORE
struct USBPowerCard: View {
    let snapshot: USBPowerSnapshot

    var body: some View {
        let tiles = tiles
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Ports", systemImage: "cable.connector")
                    .font(.headline)
                Spacer(minLength: 4)
                Text("Net \(PowerFormatting.netPortWatts(snapshot.netWatts))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .accessibilityLabel(snapshot.netWatts.map { "Net port power, \(PowerFormatting.netPortWatts($0))" } ?? "Net port power unavailable")
            }

            if tiles.count > 4 {
                ScrollView { portGrid(tiles) }
                    .frame(height: 116)
                    .transformAnchorPreference(key: USBPortCutouts.self, value: .bounds) { cutouts, viewport in
                        cutouts.viewport = viewport
                    }
            } else {
                portGrid(tiles)
            }
        }
        .padding(12)
        .backgroundPreferenceValue(USBPortCutouts.self) { cutouts in
            GeometryReader { geometry in
                cardFill(cutouts, in: geometry)
                    .fill(.quaternary.opacity(0.45), style: FillStyle(eoFill: true))
            }
            .allowsHitTesting(false)
        }
        .help("Live macOS readings for connected USB-C and MagSafe ports. Output numbers use firmware labels. Input watts are shown when macOS identifies a single active adapter. Net power is input minus output and is unavailable if a connected port is unmetered.")
    }

    private struct Tile: Identifiable {
        let id: String
        let label: String
        let watts: Double?
        let direction: Direction?
        var status: String? = nil
        var details = USBPowerCard.electricalDetails(voltage: nil, current: nil)
    }

    private var tiles: [Tile] {
        let inputs = snapshot.inputs.map { input in
            Tile(
                id: "input-\(input.id.connector.rawValue)-\(input.id.number)",
                label: input.id.label,
                watts: input.watts,
                direction: .input,
                status: "Connected",
                details: Self.electricalDetails(voltage: input.voltage, current: input.current)
            )
        }
        let outputs = snapshot.visibleOutputs.map { port in
            Tile(id: "output-\(port.id)", label: "USB-C \(port.id)", watts: port.watts, direction: .output,
                 details: Self.electricalDetails(voltage: port.voltage, current: port.current))
        }
        let unmeteredUSB = (0..<snapshot.connectedUSBWithoutPower).map { index in
            Tile(id: "usb-connected-\(index)", label: "USB-C", watts: nil, direction: nil, status: "Connected")
        }
        let idleMagSafe = snapshot.hasIdleMagSafe
            ? [Tile(id: "magsafe-connected", label: "MagSafe", watts: nil, direction: nil, status: "Connected")]
            : []
        return inputs + outputs + unmeteredUSB + idleMagSafe
    }

    private enum Direction {
        case input, output
    }

    private func directionalWatts(_ watts: Double, direction: Direction) -> some View {
        let input = direction == .input
        return Text(PowerFormatting.directionalWatts(watts, receiving: input, compact: false))
            .font(.caption.weight(.semibold).monospacedDigit())
            .accessibilityLabel(input ? "Power in, \(PowerFormatting.watts(watts))" : "Power out, \(PowerFormatting.watts(watts))")
    }

    private func portGrid(_ tiles: [Tile]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: tiles.count > 1 ? 2 : 1)
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(tiles) { tile in
                portCard(tile)
            }
        }
    }

    private func portCard(_ tile: Tile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(tile.label)
                    .font(.caption.weight(.medium))
                Spacer(minLength: 4)
                if let watts = tile.watts, let direction = tile.direction {
                    directionalWatts(watts, direction: direction)
                } else if let status = tile.status {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Text(tile.details)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(8)
        .anchorPreference(key: USBPortCutouts.self, value: .bounds) { bounds in
            USBPortCutouts(tiles: [bounds])
        }
        .accessibilityElement(children: .combine)
    }

    private func cardFill(_ cutouts: USBPortCutouts, in geometry: GeometryProxy) -> Path {
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let viewport = cutouts.viewport.map { Path(geometry[$0]) }
        var fill = Path(roundedRect: bounds, cornerRadius: 12)
        for tile in cutouts.tiles {
            let hole = Path(roundedRect: geometry[tile], cornerRadius: 8)
            fill.addPath(viewport.map { hole.intersection($0) } ?? hole)
        }
        return fill
    }

    nonisolated static func electricalDetails(voltage: Double?, current: Double?) -> String {
        let voltageText = voltage.flatMap { $0.isFinite ? String(format: "%.2f V", $0) : nil } ?? "— V"
        let currentText = current.flatMap { $0.isFinite ? String(format: "%.2f A", $0) : nil } ?? "— A"
        return "\(voltageText) · \(currentText)"
    }
}
private struct USBPortCutouts: PreferenceKey {
    var tiles: [Anchor<CGRect>] = []
    var viewport: Anchor<CGRect>?

    static let defaultValue = Self()

    static func reduce(value: inout Self, nextValue: () -> Self) {
        let next = nextValue()
        value.tiles.append(contentsOf: next.tiles)
        value.viewport = next.viewport ?? value.viewport
    }
}
#endif
