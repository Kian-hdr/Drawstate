#if !APP_STORE
import DrawstateCore
import SwiftUI

struct ChargeLimitControls: View {
    @ObservedObject var settings: ChargeLimitSettings
    let systemLimit: Int?
    let onPower: Bool
    @State private var edit = ChargeLimitSliderEdit()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Charge Limit").foregroundStyle(.secondary)
                Spacer()
                Text(displayedLimit.map { "\($0)%" } ?? "—")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }

            Slider(value: sliderValue, in: 80...100, step: 5) { editing in
                edit.isDragging = editing
                if !editing { commitSliderEdit() }
            }
            .accessibilityLabel("Charge limit")
            .accessibilityValue(displayedLimit.map { "\($0) percent" } ?? "Unavailable")

            HStack {
                ForEach(SystemBatterySettingsParser.allowedChargeLimits, id: \.self) { limit in
                    Text("\(limit)%")
                        .font(.system(size: 9, weight: limit == displayedLimit ? .semibold : .regular))
                        .foregroundStyle(limit == displayedLimit ? .primary : .tertiary)
                    if limit != 100 { Spacer() }
                }
            }
            .accessibilityHidden(true)

            Divider().padding(.top, 2)

            HStack {
                Text("Limit only on Thunderbolt Dock")
                    .accessibilityHidden(true)
                Spacer()
                Toggle("Limit only on Thunderbolt Dock", isOn: Binding(
                    get: { settings.dockOnly },
                    set: { settings.setDockOnly($0, systemLimit: systemLimit, onPower: onPower) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            if let error = settings.error {
                status(error)
                if settings.dockOnly {
                    Button("Retry") { settings.retryDockScan(onPower: onPower) }.controlSize(.small)
                }
            }
        }
    }

    private var selectedLimit: Int? { settings.pendingLimit ?? settings.savedLimit ?? systemLimit }

    private var displayedLimit: Int? { edit.draft ?? selectedLimit }

    private var sliderValue: Binding<Double> {
        Binding(
            get: { Double(displayedLimit ?? 100) },
            set: { value in
                guard edit.move(to: Int(value.rounded()), current: selectedLimit) else { return }
                // Keyboard and VoiceOver adjustments can arrive without a drag callback.
                Task { @MainActor in
                    await Task.yield()
                    commitSliderEdit()
                }
            }
        )
    }

    private func commitSliderEdit() {
        guard let limit = edit.takeSelection(current: selectedLimit) else { return }
        settings.chooseLimit(limit, onPower: onPower)
    }

    private func status(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(.secondary)
    }
}

struct ChargeLimitSliderEdit {
    var isDragging = false
    private(set) var draft: Int?
    private var startingValue: Int?

    mutating func move(to value: Int, current: Int?) -> Bool {
        guard value != (draft ?? current ?? 100) else { return false }
        if draft == nil { startingValue = current ?? 100 }
        draft = value
        return !isDragging
    }

    mutating func takeSelection(current: Int?) -> Int? {
        guard !isDragging, let draft else { return nil }
        defer {
            self.draft = nil
            startingValue = nil
        }
        guard draft != startingValue, draft != current else { return nil }
        return draft
    }
}
#endif
