import SwiftUI
import DrawstateCore

struct PowerDetailsCard: View {
    let sample: PowerSample

    private var voltage: String {
        sample.voltageVolts.map { String(format: "%.2f V", $0) } ?? "—"
    }

    private var current: String {
        sample.currentAmps.map { String(format: "%+.2f A", $0) } ?? "—"
    }

    private var adapterRating: String {
        PowerFormatting.watts(sample.adapterRatedWatts)
    }

    private var cycleCount: String {
        sample.cycleCount.map(String.init) ?? "—"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("Power Details", systemImage: "info.circle")
                    .font(.headline)
                if sample.voltageIsLastMeasured, sample.voltageVolts != nil {
                    Spacer(minLength: 4)
                    Text("Last measured voltage")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    VStack(spacing: 12) {
                        detailRow("Battery voltage", voltage)
                        detailRow("Adapter rating", adapterRating)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 12) {
                        detailRow("Battery current", current)
                        detailRow("Cycle count", cycleCount)
                    }
                    .frame(maxWidth: .infinity)
                }
                .overlay {
                    Rectangle()
                        .fill(.quaternary)
                        .frame(width: 1)
                        .accessibilityHidden(true)
                }

                VStack(spacing: 8) {
                    detailRow("Battery voltage", voltage)
                    detailRow("Battery current", current)
                    detailRow("Adapter rating", adapterRating)
                    detailRow("Cycle count", cycleCount)
                }
            }
            .font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
                .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
    }
}
