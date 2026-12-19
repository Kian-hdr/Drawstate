import AppKit
import Combine
import Foundation
import IOKit.ps
import DrawstateCore

@MainActor
final class PowerMonitor: ObservableObject {
    @Published private(set) var sample = PowerSample()
    @Published private(set) var displayWatts: Double?
    @Published private(set) var runtime: RuntimeEstimate?
    @Published private(set) var batterySettings = SystemBatterySettingsSnapshot()
    @Published private(set) var powerBanks: [PowerBankSample] = []

    private var usbPowerFreshness = USBPowerFreshnessTracker()
    private let reader = PowerTelemetryReader()
    private let powerBankReader = PowerBankTelemetryReader()
    private var wattSmoother = RollingMedian(capacity: 5)
    private var runtimeSmoother = RollingMedian(capacity: 7)
    private var powerBankWattSmoother = RollingMedian(capacity: 5)
    private var powerBankRuntimeSmoother = RollingMedian(capacity: 7)
    private var powerBankRuntimeEstimator = PowerBankRuntimeEstimator()
    private var estimator = RuntimeEstimator()
    private var timer: Timer?
    private var batterySettingsTimer: Timer?
    private var runtimeRetryTimer: Timer?
    private var powerTransitionAt: Date?
    private var previousExternalState: Bool?
    private var missingRuntimeSince: Date?
    private var previousPowerBankID: String?
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var batterySettingsRefreshInFlight = false
#if !APP_STORE
    let chargeLimits = ChargeLimitSettings()
    private var chargeLimitRevision = 0
#endif

    init() {
#if !APP_STORE
        chargeLimits.didVerifyLimit = { [weak self] limit in
            guard let self else { return }
            self.chargeLimitRevision += 1
            self.batterySettings.chargeLimitPercent = limit
        }
#endif
        refresh()
        refreshBatterySettings()
        installPowerSourceNotifications()
        timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        if let timer {
            timer.tolerance = 0.12
            RunLoop.main.add(timer, forMode: .common)
        }
        batterySettingsTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshBatterySettings()
#if !APP_STORE
                if let self { self.chargeLimits.scanIfNeeded(onPower: self.sample.externalConnected) }
#endif
            }
        }
        batterySettingsTimer?.tolerance = 1
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshBatterySettings() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resetAndRefresh() }
        }
    }

    deinit {
        timer?.invalidate()
        batterySettingsTimer?.invalidate()
        runtimeRetryTimer?.invalidate()
        if let powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSourceRunLoopSource, .commonModes)
            CFRunLoopSourceInvalidate(powerSourceRunLoopSource)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    var menuTitle: String {
        let watts = PowerFormatting.watts(displayWatts)
        let time: String
        switch sample.state {
        case .full: time = "Full"
        case .paused: time = "Paused"
        case .external where !sample.isCharging: time = "Connected"
        case .unavailable: time = "Unavailable"
        default: time = runtime.map { PowerFormatting.runtime($0) } ?? "—"
        }
        return "\(watts) · \(time)"
    }

    var menuIcon: String {
        switch sample.state {
        case .charging: return "bolt.fill"
        case .battery: return "battery.75percent"
        case .full: return "battery.100percent"
        case .paused, .external: return "powerplug.fill"
        case .unavailable: return "exclamationmark.triangle"
        }
    }

    var primaryRuntimeLabel: String {
        switch sample.state {
        case .charging: return "Until full"
        case .battery: return "Until empty"
        case .full: return "Battery"
        case .paused: return "Charging"
        default: return "Runtime"
        }
    }

    var primaryRuntimeValue: String {
        switch sample.state {
        case .full: return "Full"
        case .paused: return "Paused"
        default: return runtime.map { PowerFormatting.runtime($0) } ?? "—"
        }
    }

    var runtimeSource: String? {
        runtime?.source.rawValue
    }

    var isRuntimePending: Bool {
        runtime == nil && (sample.state == .battery || sample.state == .charging)
    }

    var showsRuntimeProgress: Bool {
        guard isRuntimePending, let missingRuntimeSince else { return false }
        return PowerFormatting.temporaryStatusIsVisible(since: missingRuntimeSince, now: sample.timestamp)
    }

    var primaryPowerBank: PowerBankSample? {
        PowerBankParser.preferred(powerBanks)
    }

    func refresh() {
        var newSample = reader.read()
        newSample.usbPower = usbPowerFreshness.update(newSample.usbPower, now: newSample.timestamp)
        if let previousExternalState, previousExternalState != newSample.externalConnected {
            powerTransitionAt = newSample.timestamp
            runtimeRetryTimer?.invalidate()
            runtimeRetryTimer = nil
            wattSmoother.reset()
            runtimeSmoother.reset()
            estimator.reset()
#if !APP_STORE
            chargeLimits.powerChanged()
#endif
        }
#if !APP_STORE
        if previousExternalState != newSample.externalConnected {
            chargeLimits.scanIfNeeded(onPower: newSample.externalConnected)
        }
#endif
        previousExternalState = newSample.externalConnected

        let menuPower: Double? = newSample.externalConnected
            ? (newSample.wallInputWatts ?? newSample.adapterContributionWatts ?? newSample.systemLoadWatts)
            : newSample.batteryFlowWatts.map(abs) ?? newSample.systemLoadWatts
        let useSmoothing = UserDefaults.standard.object(forKey: "smoothReadings") as? Bool ?? true
        displayWatts = useSmoothing ? wattSmoother.add(menuPower) : menuPower

        updateRuntime(for: newSample, smoothing: useSmoothing)

        updatePowerBanks(for: newSample, macRuntime: runtime, smoothing: useSmoothing)
        sample = newSample
        scheduleRuntimeRetry()
    }

    private func scheduleRuntimeRetry() {
        let retrySince = powerTransitionAt ?? missingRuntimeSince
        guard (runtime == nil || missingRuntimeSince != nil),
              let retrySince,
              let interval = RuntimeRetryPolicy.interval(
                elapsed: sample.timestamp.timeIntervalSince(retrySince),
                isPowerTransition: powerTransitionAt != nil
              ),
              sample.state != .full
        else {
            runtimeRetryTimer?.invalidate()
            runtimeRetryTimer = nil
            powerTransitionAt = nil
            return
        }
        guard runtimeRetryTimer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.runtimeRetryTimer === timer else { return }
                self.runtimeRetryTimer = nil
                self.refresh()
            }
        }
        runtimeRetryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateRuntime(for sample: PowerSample, smoothing: Bool) {
        if let estimate = estimator.estimate(for: sample, allowEarlyEstimate: true),
           sample.state == .battery || sample.state == .charging {
            if runtime?.source != estimate.source { runtimeSmoother.reset() }
            let seconds = smoothing ? (runtimeSmoother.add(estimate.seconds) ?? estimate.seconds) : estimate.seconds
            runtime = RuntimeEstimate(seconds: seconds, source: estimate.source)
            missingRuntimeSince = nil
            return
        }

        guard sample.state == .battery || sample.state == .charging else {
            runtime = nil
            missingRuntimeSince = nil
            return
        }

        let samePowerMode = self.sample.state == sample.state
            && self.sample.externalConnected == sample.externalConnected
        let missingSince = samePowerMode ? (missingRuntimeSince ?? sample.timestamp) : sample.timestamp
        missingRuntimeSince = missingSince
        // Ride through a dropped reading within one power mode. Switching mode clears the estimate immediately.
        if !samePowerMode || sample.timestamp.timeIntervalSince(missingSince) >= 0.5 {
            runtime = nil
        }
    }

    func refreshBatterySettings() {
        guard !batterySettingsRefreshInFlight else { return }
        batterySettingsRefreshInFlight = true
#if !APP_STORE
        let revision = chargeLimitRevision
#endif
        Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                SystemBatterySettingsReader.read()
            }.value
            guard let self else { return }
            self.batterySettingsRefreshInFlight = false
#if !APP_STORE
            guard revision == self.chargeLimitRevision else {
                self.refreshBatterySettings()
                return
            }
#endif
            self.batterySettings = snapshot
        }
    }

    private func resetAndRefresh() {
#if !APP_STORE
        chargeLimits.powerChanged()
#endif
        refreshBatterySettings()
        usbPowerFreshness.reset()
        wattSmoother.reset()
        runtimeSmoother.reset()
        powerBankWattSmoother.reset()
        powerBankRuntimeSmoother.reset()
        powerBankRuntimeEstimator.reset()
        previousPowerBankID = nil
        runtime = nil
        missingRuntimeSince = nil
        powerTransitionAt = nil
        estimator.reset()
        refresh()
#if !APP_STORE
        chargeLimits.scanIfNeeded(onPower: sample.externalConnected)
#endif
    }

    private func updatePowerBanks(
        for macSample: PowerSample,
        macRuntime: RuntimeEstimate?,
        smoothing: Bool
    ) {
        var candidates = powerBankReader.read()
        guard var primary = PowerBankParser.preferred(candidates) else {
            if previousPowerBankID != nil {
                powerBankWattSmoother.reset()
                powerBankRuntimeSmoother.reset()
                powerBankRuntimeEstimator.reset()
            }
            previousPowerBankID = nil
            powerBanks = []
            return
        }

        if previousPowerBankID != primary.id {
            powerBankWattSmoother.reset()
            powerBankRuntimeSmoother.reset()
            powerBankRuntimeEstimator.reset()
        }
        previousPowerBankID = primary.id
        if primary.timeToEmpty == nil {
            primary.timeToEmpty = powerBankRuntimeEstimator.estimate(for: primary)
        } else {
            powerBankRuntimeEstimator.reset()
        }
        if smoothing {
            primary.outputWatts = powerBankWattSmoother.add(primary.outputWatts)
            if let rawRuntime = primary.timeToEmpty {
                let seconds = powerBankRuntimeSmoother.add(rawRuntime.seconds) ?? rawRuntime.seconds
                primary.timeToEmpty = RuntimeEstimate(seconds: seconds, source: rawRuntime.source)
            }
        }
        primary.estimatedPercentAtMacTarget = macSample.externalConnected && macSample.isCharging
            ? PowerBankEstimator.percentAtMacTarget(
                currentPercent: primary.remainingPercent,
                powerBankRuntime: primary.timeToEmpty,
                macRuntime: macRuntime
            )
            : nil

        if let index = candidates.firstIndex(where: { $0.id == primary.id }) {
            candidates[index] = primary
        }
        powerBanks = candidates
    }

    private func installPowerSourceNotifications() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let unmanagedSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            // This source is registered on the main run loop. Sample before enqueuing more UI work.
            MainActor.assumeIsolated { monitor.refresh() }
        }, context) else { return }

        let source = unmanagedSource.takeRetainedValue()
        powerSourceRunLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
}

enum SystemBatterySettingsReader {
    static func read() -> SystemBatterySettingsSnapshot {
#if APP_STORE
        return SystemBatterySettingsSnapshot(
            energyMode: ProcessInfo.processInfo.isLowPowerModeEnabled ? .lowPower : .automatic
        )
#else
        SystemBatterySettingsParser.snapshot(
            activePowerSettings: runPMSet(arguments: ["-g"]),
            batteryLimitSettings: runPMSet(arguments: ["-g", "battlimit"]),
            lowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
#endif
    }

#if !APP_STORE
    static func readChargeLimit() -> Int? {
        SystemBatterySettingsParser.chargeLimit(in: runPMSet(arguments: ["-g", "battlimit"]))
    }

    private static func runPMSet(arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return "" }
            return String(
                data: pipe.fileHandleForReading.readDataToEndOfFile(),
                encoding: .utf8
            ) ?? ""
        } catch {
            return ""
        }
    }
#endif
}
