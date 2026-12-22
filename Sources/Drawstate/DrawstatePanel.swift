import AppKit
import SwiftUI
import DrawstateCore

struct DrawstatePanel: View {
    @ObservedObject var monitor: PowerMonitor
    @ObservedObject var layout: DrawstatePopoverLayout
    let openSettings: () -> Void
    @AppStorage("showUSBPowerCard") private var showUSBPowerCard = true
    @AppStorage("showPowerDirectionSign") private var showPowerDirectionSign = true
    @AppStorage("showFlowDiagram") private var showFlowDiagram = true
    @AppStorage("showMacDrawCard") private var showMacDrawCard = true
    @AppStorage("showWallDrawCard") private var showWallDrawCard = true
    @AppStorage("showPowerPlugCard") private var showPowerPlugCard = true
    @AppStorage("showBatteryFlowCard") private var showBatteryFlowCard = true
    @AppStorage("showRuntimeCard") private var showRuntimeCard = true
    @AppStorage("showBatteryCard") private var showBatteryCard = true
    @AppStorage("showElectricalDetails") private var showElectricalDetails = true
    @AppStorage("showBatterySettingsCard") private var showBatterySettingsCard = true
#if !APP_STORE
    @AppStorage("experimentalChargeLimitControl") private var experimentalChargeLimitControl = false
#endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if showFlowDiagram {
                PowerFlowView(sample: monitor.presentationSample)
            }

            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 10) {
                if showMacDrawCard {
                    MetricCard(
                        title: "Mac draw",
                        value: PowerFormatting.watts(monitor.presentationSample.systemLoadWatts),
                        subtitle: macDrawSubtitle,
                        icon: "desktopcomputer",
                        showsProgress: monitor.showsPowerProgress && monitor.presentationSample.systemLoadWatts == nil
                    )
                    .help("Total power consumed by the Mac and connected devices. When input and battery flow are available, Drawstate estimates this from the displayed power balance.")
                }
                if showWallDrawCard {
                    MetricCard(
                        title: "Est. wall draw",
                        value: wallDrawText,
                        subtitle: showsWallDrawLowerBound ? "Measured DC minimum" : nil,
                        icon: "powerplug.fill",
                        showsProgress: monitor.showsPowerProgress && monitor.presentationSample.externalConnected &&
                            monitor.presentationSample.wallInputWatts == nil && !showsWallDrawLowerBound
                    )
                }
                if showPowerPlugCard {
                    MetricCard(title: "From power plug", value: PowerFormatting.watts(monitor.presentationSample.adapterContributionWatts),
                               icon: "arrow.right.circle", showsProgress: monitor.showsPowerProgress &&
                                monitor.presentationSample.externalConnected && monitor.presentationSample.adapterContributionWatts == nil)
                }
                if showBatteryFlowCard {
                    MetricCard(title: batteryFlowTitle, value: PowerFormatting.watts(monitor.presentationSample.batteryFlowWatts),
                               icon: batteryFlowIcon, showsProgress: monitor.showsPowerProgress && monitor.presentationSample.batteryFlowWatts == nil)
                }
                if showRuntimeCard {
                    MetricCard(
                        title: monitor.primaryRuntimeLabel,
                        value: monitor.primaryRuntimeValue,
                        subtitle: monitor.runtimeSource,
                        icon: "clock",
                        showsProgress: monitor.showsRuntimeProgress,
                        progressAccessibilityLabel: "Estimating battery runtime",
                        valueSymbol: monitor.presentationSample.state == .paused ? DrawstateMenuPowerStatus.paused.symbolName : nil
                    )
                }
                if showBatteryCard {
                    MetricCard(title: "Battery", value: percentText, subtitle: healthText, icon: "battery.75percent")
                }
            }

#if !APP_STORE
            if showUSBPowerCard && monitor.presentationSample.usbPower.hasVisiblePorts {
                USBPowerCard(snapshot: monitor.presentationSample.usbPower)
            }
#endif

            if let powerBank = monitor.primaryPowerBank {
                PowerBankCard(
                    sample: powerBank,
                    compatibleSourceCount: monitor.powerBanks.count
                )
            }

            if showBatterySettingsCard {
#if APP_STORE
                BatterySettingsCard(monitor: monitor)
#else
                BatterySettingsCard(
                    monitor: monitor,
                    allowsChargeControl: experimentalChargeLimitControl
                )
#endif
            }

            if showElectricalDetails {
                PowerDetailsCard(sample: monitor.presentationSample)
            }

            HStack {
                Button(action: openSettings) {
                    Label("Settings", systemImage: "gearshape")
                }
                Spacer()
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    HStack(spacing: 5) {
                        Text("Quit")
                        Image(systemName: "power")
                    }
                }
                .accessibilityLabel("Quit Drawstate")
            }
            .font(.callout)
            .buttonStyle(PopoverFooterButtonStyle())
        }
        .padding(16)
        .frame(width: layout.width)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Drawstate").font(.title2.bold())
                HStack(spacing: 6) {
                    Text(monitor.presentationSample.state.rawValue).foregroundStyle(statusColor)
                    if monitor.presentationSample.electricalReadingState == .lastMeasured {
                        Text("Last measured")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if monitor.presentationSample.electricalReadingState == .awaitingDriver {
                        Text("Updating")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if monitor.showsPowerProgress {
                RuntimeLoadingDotsRepresentable()
                    .frame(width: RuntimeLoadingDots.size.width, height: 17)
                    .scaleEffect(1.5)
                    .frame(width: 30, height: 30)
                    .accessibilityLabel("Reading power")
            } else {
                Text(showPowerDirectionSign
                    ? PowerFormatting.directionalWatts(
                        monitor.displayWatts,
                        receiving: monitor.presentationSample.externalConnected,
                        compact: false
                    )
                    : PowerFormatting.watts(monitor.displayWatts))
                    .font(.system(size: 25, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        }
    }

    private var macDrawSubtitle: String? {
        let sample = monitor.presentationSample
        guard sample.systemLoadWatts != nil else { return nil }
        if sample.systemLoadIsLastMeasured { return "Last measured" }
        if sample.systemLoadIsPowerBalanceEstimate { return "Est. including ports" }
        return "System reading"
    }

    private var percentText: String {
        PowerFormatting.percent(monitor.presentationSample.batteryPercent)
    }

    private var healthText: String? {
        monitor.presentationSample.healthPercent.map { String(format: "%.0f%% health", $0) }
    }

    private var showsWallDrawLowerBound: Bool {
        monitor.presentationSample.externalConnected && monitor.presentationSample.wallInputWatts == nil &&
            monitor.presentationSample.adapterContributionWatts.map { $0 > 0 } == true &&
            monitor.presentationSample.electricalReadingState == .measured
    }

    private var wallDrawText: String {
        if showsWallDrawLowerBound, let adapter = monitor.presentationSample.adapterContributionWatts {
            let scale = adapter < 10 ? 10.0 : 1.0
            return "≥" + PowerFormatting.watts(floor(adapter * scale) / scale)
        }
        return PowerFormatting.watts(monitor.presentationSample.wallInputWatts)
    }

    private var batteryFlowTitle: String {
        guard let flow = monitor.presentationSample.batteryFlowWatts, abs(flow) >= 0.5 else { return "Battery flow" }
        return flow >= 0 ? "Into battery" : "From battery"
    }

    private var batteryFlowIcon: String {
        guard let flow = monitor.presentationSample.batteryFlowWatts, abs(flow) >= 0.5 else { return "minus" }
        return flow >= 0 ? "arrow.down.to.line" : "arrow.up.to.line"
    }

    private var statusColor: Color {
        switch monitor.presentationSample.state {
        case .charging: return .green
        case .battery: return .orange
        case .full: return .mint
        case .paused, .external: return .blue
        case .unavailable: return .red
        }
    }
}

private struct PopoverFooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FooterLabel(configuration: configuration)
    }

    private struct FooterLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(.primary)
                .opacity(opacity)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        }

        private var opacity: Double {
            if configuration.isPressed { return 0.55 }
            return isHovered ? 1.0 : 0.68
        }
    }
}

private struct PowerBankCard: View {
    let sample: PowerBankSample
    let compatibleSourceCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Label("Power Bank", systemImage: "battery.75percent")
                    .font(.headline)
                Spacer()
                if let percent = PowerFormatting.roundedPercent(sample.remainingPercent) {
                    Text("\(percent)%")
                        .font(.headline.monospacedDigit())
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sample.name).fontWeight(.semibold)
                    if let model = sample.model, model != sample.name {
                        Text(model).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(sample.state.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(stateColor)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                if let watts = sample.outputWatts {
                    row("Output", PowerFormatting.watts(watts))
                }
                if let voltage = sample.voltageVolts {
                    row("Voltage", String(format: "%.2f V", voltage))
                }
                if let current = sample.currentAmps {
                    row("Current", String(format: "%+.2f A", current))
                }
                if let runtime = sample.timeToEmpty {
                    row(
                        runtime.source == .calculated ? "Est. until empty" : "Until empty",
                        PowerFormatting.runtime(runtime)
                    )
                }
                if let percent = PowerFormatting.roundedPercent(sample.estimatedPercentAtMacTarget) {
                    row("Est. at Mac target", "\(percent)%")
                }
            }
            .font(.caption)

            if compatibleSourceCount > 1 {
                Text("Showing the active source from \(compatibleSourceCount) compatible power sources.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }

    private var stateColor: Color {
        switch sample.state {
        case .charging: return .green
        case .discharging: return .orange
        case .full: return .mint
        case .idle: return .blue
        }
    }
}

#if APP_STORE
private struct BatterySettingsCard: View {
    @ObservedObject var monitor: PowerMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Battery Settings", systemImage: "slider.horizontal.3")
                .font(.headline)

            HStack {
                Label("Energy Mode", systemImage: energyModeIcon)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(monitor.batterySettings.energyMode?.rawValue ?? "—")
                    .fontWeight(.medium)
            }

            Button("Open Battery Settings") {
                DrawstateLinks.openBatterySettings()
            }

        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private var energyModeIcon: String {
        monitor.batterySettings.energyMode == .lowPower
            ? "leaf.fill"
            : "gauge.with.dots.needle.50percent"
    }
}

#else
private struct BatterySettingsCard: View {
    @ObservedObject var monitor: PowerMonitor
    let allowsChargeControl: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("Battery Settings", systemImage: "slider.horizontal.3")
                    .font(.headline)
                Spacer()
                Button {
                    monitor.refreshBatterySettings()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .help("Refresh battery settings")
            }

            HStack {
                Label("Energy Mode", systemImage: energyModeIcon)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(monitor.batterySettings.energyMode?.rawValue ?? "—")
                    .fontWeight(.medium)
            }

            if ChargeLimitController.isAvailable && allowsChargeControl {
                ChargeLimitControls(
                    settings: monitor.chargeLimits,
                    systemLimit: monitor.batterySettings.chargeLimitPercent,
                    onPower: monitor.sample.externalConnected
                )
            } else {
                HStack {
                    Text("Charge Limit").foregroundStyle(.secondary)
                    Spacer()
                    Text(monitor.batterySettings.chargeLimitPercent.map { "\($0)%" } ?? "Unavailable")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private var energyModeIcon: String {
        switch monitor.batterySettings.energyMode {
        case .lowPower: return "leaf.fill"
        case .highPower: return "gauge.with.dots.needle.100percent"
        default: return "gauge.with.dots.needle.50percent"
        }
    }

}
#endif

private struct PowerFlowView: View {
    let sample: PowerSample

    var body: some View {
        HStack(spacing: 8) {
            flowNode("Adapter", icon: "powerplug.fill", active: sample.externalConnected)
            Image(systemName: "arrow.right")
                .foregroundStyle(sample.externalConnected ? Color.green : Color.secondary.opacity(0.35))
            flowNode("Mac", icon: "laptopcomputer", active: true)
            Image(systemName: batteryArrow)
                .foregroundStyle(Color.secondary.opacity(batteryFlowIsActive ? 1 : 0.35))
                .accessibilityLabel(batteryFlowIsActive ? (batteryArrow == "arrow.right" ? "Into battery" : "From battery") : "No active battery power flow")
            flowNode("Battery", icon: "battery.75percent", active: sample.batteryPercent != nil)
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private var batteryArrow: String {
        guard let flow = sample.batteryFlowWatts, batteryFlowIsActive else {
            return sample.externalConnected ? "arrow.right" : "arrow.left"
        }
        return flow >= 0 ? "arrow.right" : "arrow.left"
    }

    private var batteryFlowIsActive: Bool {
        sample.batteryFlowWatts.map { abs($0) >= 0.5 } == true
    }

    private func flowNode(_ title: String, icon: String, active: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption2)
        }
        .foregroundStyle(active ? .primary : .tertiary)
        .frame(maxWidth: .infinity)
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    let icon: String
    var showsProgress = false
    var progressAccessibilityLabel = "Reading power"
    var valueSymbol: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: icon)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if showsProgress {
                RuntimeLoadingDotsRepresentable()
                    .frame(width: RuntimeLoadingDots.size.width, height: 17)
                    .accessibilityLabel(progressAccessibilityLabel)
            } else if let valueSymbol {
                Image(systemName: valueSymbol)
                    .font(.headline)
                    .accessibilityLabel(value)
            } else {
                Text(value).font(.headline).monospacedDigit()
            }
            if let subtitle {
                Text(subtitle).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

private enum DrawstateLinks {
    static func openBatterySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.Battery-Settings.extension"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}
