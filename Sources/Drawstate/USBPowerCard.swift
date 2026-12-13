import SwiftUI
import DrawstateCore

#if !APP_STORE
struct USBPowerCard: View {
    let snapshot: USBPowerSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("To USB-C devices", systemImage: "cable.connector")
                    .font(.headline)
                Spacer()
                Text(PowerFormatting.watts(snapshot.totalWatts))
                    .font(.headline.monospacedDigit())
            }

            if snapshot.ports.isEmpty {
                Text(snapshot.isAvailable ? "No output ports reported by macOS." : "Output measurement unavailable on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if snapshot.ports.count > 4 {
                ScrollView {
                    portGrid
                }
                .frame(height: 116)
                .transformAnchorPreference(key: USBPortCutouts.self, value: .bounds) { cutouts, viewport in
                    cutouts.viewport = viewport
                }
            } else {
                portGrid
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
        .help("Mac-reported USB-C output. Port numbers come from firmware. Missing or stale readings appear as a dash.")
    }

    private var portGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: min(snapshot.ports.count, 2))
        return LazyVGrid(columns: columns, spacing: 8) {
            ForEach(snapshot.ports) { port in
                portCard(port)
            }
        }
    }

    private func portCard(_ port: USBPortPower) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Port \(port.id)")
                    .font(.caption.weight(.medium))
                Spacer(minLength: 4)
                Text(port.isStale ? "—" : PowerFormatting.watts(port.watts))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            Text(port.isStale ? "Last \(PowerFormatting.watts(port.watts)) · stale" : electricalDetails(port))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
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

    private func electricalDetails(_ port: USBPortPower) -> String {
        let voltage = port.voltage.map { String(format: "%.2f V", $0) } ?? "— V"
        let current = port.current.map { String(format: "%.2f A", $0) } ?? "— A"
        return "\(voltage) · \(current)"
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
