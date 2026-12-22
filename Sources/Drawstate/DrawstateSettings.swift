import SwiftUI

struct DrawstateSettings: View {
    @AppStorage("showMenuIcon") private var showMenuIcon = true
    @AppStorage("showMenuPercentage") private var showMenuPercentage = true
    @AppStorage("showMenuWattage") private var showMenuWattage = true
    @AppStorage("showMenuRuntime") private var showMenuRuntime = true
    @AppStorage("showPowerDirectionSign") private var showPowerDirectionSign = true
    @AppStorage("percentageInsideBatteryIcon") private var percentageInsideBatteryIcon = true
    @AppStorage("compactMenuText") private var compactMenuText = true
    @AppStorage("hideTemporaryMenuStates") private var hideTemporaryMenuStates = true
    @AppStorage("smoothReadings") private var smoothReadings = true

    @AppStorage("showFlowDiagram") private var showFlowDiagram = true
    @AppStorage("showMacDrawCard") private var showMacDrawCard = true
    @AppStorage("showWallDrawCard") private var showWallDrawCard = true
    @AppStorage("showPowerPlugCard") private var showPowerPlugCard = true
    @AppStorage("showBatteryFlowCard") private var showBatteryFlowCard = true
    @AppStorage("showRuntimeCard") private var showRuntimeCard = true
    @AppStorage("showBatteryCard") private var showBatteryCard = true
    @AppStorage("showElectricalDetails") private var showElectricalDetails = true
    @AppStorage("showUSBPowerCard") private var showUSBPowerCard = true
    @AppStorage("showBatterySettingsCard") private var showBatterySettingsCard = true
#if !APP_STORE
    @AppStorage("experimentalChargeLimitControl") private var experimentalChargeLimitControl = false
    @ObservedObject private var updater = DrawstateUpdater.shared
#endif

    private enum Pane {
        case menuBar, details, general, about
    }

    @State private var pane = Pane.menuBar
    @State private var launchAtLogin = LaunchAtLoginManager.isEnabled
    @State private var startupError: String?

    var body: some View {
        TabView(selection: $pane) {
            menuBarSettings
                .tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
                .tag(Pane.menuBar)
            detailsSettings
                .tabItem { Label("Details", systemImage: "rectangle.grid.2x2") }
                .tag(Pane.details)
            generalSettings
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(Pane.general)
            aboutSettings
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(Pane.about)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var menuBarSettings: some View {
        Form {
            Section("Menu Bar") {
                Toggle("Battery icon", isOn: $showMenuIcon)
                Toggle("Battery percentage", isOn: $showMenuPercentage)
                Toggle("Live wattage", isOn: $showMenuWattage)
                Toggle("Time remaining", isOn: $showMenuRuntime)
                Toggle("Hide temporary status text after 4 seconds", isOn: $hideTemporaryMenuStates)
                Toggle("Smooth changing values", isOn: $smoothReadings)
                    .help("Use a short-term average for displayed power. Connecting or disconnecting power resets the average immediately.")
                Text("If all menu elements are off, a minimal status icon remains so Drawstate can still be opened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Hold Command and drag Drawstate to place it anywhere among your menu-bar items.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Appearance") {
                Picker("Battery icon style", selection: $percentageInsideBatteryIcon) {
                    Text("Percentage Inside").tag(true)
                    Text("Original").tag(false)
                }
                .pickerStyle(.segmented)
                .disabled(!showMenuIcon || !showMenuPercentage)
                Toggle("Compact menu text", isOn: $compactMenuText)
                Toggle("Power direction sign (+/−)", isOn: $showPowerDirectionSign)
                Text("The percentage-inside style replaces the separate percentage text when both the battery icon and percentage are enabled.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var detailsSettings: some View {
        Form {
            Section("Details Panel") {
#if APP_STORE
                Toggle("Energy mode and Battery Settings", isOn: $showBatterySettingsCard)
#else
                Toggle("Energy mode and charge limit", isOn: $showBatterySettingsCard)
#endif
#if !APP_STORE
                Toggle("Port power (experimental)", isOn: $showUSBPowerCard)
#endif
                Toggle("Power-flow diagram", isOn: $showFlowDiagram)
                Toggle("Mac draw", isOn: $showMacDrawCard)
                Toggle("Estimated wall draw", isOn: $showWallDrawCard)
                Toggle("Power-plug contribution", isOn: $showPowerPlugCard)
                Toggle("Battery charge or supply", isOn: $showBatteryFlowCard)
                Toggle("Runtime estimate", isOn: $showRuntimeCard)
                Toggle("Battery percentage and health", isOn: $showBatteryCard)
                Toggle("Power Details", isOn: $showElectricalDetails)
            }
        }
        .formStyle(.grouped)
    }

    private var generalSettings: some View {
        Form {
            Section("Startup & Privacy") {
                Toggle("Start automatically at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            try LaunchAtLoginManager.setEnabled(enabled)
                            startupError = nil
                        } catch {
                            startupError = error.localizedDescription
                            launchAtLogin = LaunchAtLoginManager.isEnabled
                        }
                    }
                if let startupError {
                    Text(startupError).font(.caption).foregroundStyle(.red)
                }
                if LaunchAtLoginManager.requiresApproval {
                    Button("Open Login Items Settings…") {
                        LaunchAtLoginManager.openSystemSettings()
                    }
                }
                Text("Drawstate reads local power telemetry only. It does not use administrator access, analytics, or powermetrics.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("Privacy Policy", destination: URL(string: "https://github.com/Kian-hdr/Drawstate/blob/main/PRIVACY.md")!)
            }

#if !APP_STORE
            if updater.isAvailable {
                Section("Software Updates") {
                    Toggle("Automatically check for updates", isOn: Binding(
                        get: { updater.automaticallyChecksForUpdates },
                        set: { updater.setAutomaticChecks($0) }
                    ))
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }

            Section("Drawstate Direct") {
                Toggle("Allow charge-limit changes", isOn: $experimentalChargeLimitControl)
                Text("This optional control uses an undocumented macOS Smart Charge service. It may stop working after a macOS update. Drawstate always verifies a requested change and remains usable if macOS rejects it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
#endif
        }
        .formStyle(.grouped)
    }

    private var aboutSettings: some View {
        Form {
            Section("About") {
                DrawstateAboutHeader()
                LabeledContent("Edition", value: editionName)
                LabeledContent("Creator", value: DrawstateCredits.creator)
                LabeledContent("License", value: "MIT License")
#if !APP_STORE
                if updater.isAvailable {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
#endif
                Button("Show Welcome Window…") {
                    NotificationCenter.default.post(name: .drawstateShowWelcome, object: nil)
                }
                Text("Drawstate is open-source software.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Acknowledgments") {
                Text(DrawstateCredits.acknowledgment)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var editionName: String {
#if APP_STORE
        "Mac App Store"
#else
        "Drawstate Direct"
#endif
    }
}
