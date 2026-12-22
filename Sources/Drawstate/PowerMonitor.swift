import AppKit
import Combine
import Foundation
import IOKit.ps
import OSLog
import DrawstateCore

private struct TelemetryProgress: Equatable {
    var telemetry = false
    var power = false
    var runtime = false

    static let awaitingSample = Self(telemetry: true, power: true, runtime: true)
}

private struct SourceTransitionTiming {
    let startedAt: Date
    let previousExternalState: Bool?
    var modeRecorded = false
    var powerRecorded = false
    var runtimeRecorded = false
}

@MainActor
final class PowerMonitor: @preconcurrency ObservableObject {
    let objectWillChange = ObservableObjectPublisher()

    private(set) var sample = PowerSample()
    private(set) var presentationSample = PowerSample()
    private(set) var displayWatts: Double?
    private(set) var runtime: RuntimeEstimate?
    private(set) var batterySettings = SystemBatterySettingsSnapshot()
    private(set) var powerBanks: [PowerBankSample] = []
    private var progress = TelemetryProgress()

    private let automaticMonitoring: Bool
    private let readSample: @Sendable () -> PowerSample
    private let readPowerBanks: @Sendable () -> [PowerBankSample]
    private let smoothReadings: () -> Bool
    private let telemetryQueue = DispatchQueue(label: "Drawstate.PowerTelemetry", qos: .userInitiated)
    private let powerBankQueue = DispatchQueue(label: "Drawstate.PowerBanks", qos: .utility)
    private var sampleReadInFlight = false
    private var sampleRefreshRequested = false
    private var sampleGeneration = 0
    private var hasSample = false
    private var powerBankReadInFlight = false
    private var powerBankRefreshRequested = false
    private var powerBankGeneration = 0
    private var lastPowerBankRead: Date?
    private var usbPowerFreshness = USBPowerFreshnessTracker()
    private var presentationFilter = PowerPresentationFilter()
    private var runtimeSmoother = RollingMedian(capacity: 7)
    private var powerBankWattSmoother = RollingMedian(capacity: 5)
    private var powerBankRuntimeSmoother = RollingMedian(capacity: 7)
    private var powerBankRuntimeEstimator = PowerBankRuntimeEstimator()
    private var estimator = RuntimeEstimator()
    private var timer: Timer?
    private var batterySettingsTimer: Timer?
    private var runtimeRetryTimer: Timer?
    private var sourceChangeTimer: Timer?
    private var powerTransitionAt: Date?
    private var transitionTiming: SourceTransitionTiming?
    private var missingTelemetrySince: Date?
    private var previousExternalState: Bool?
    private var missingRuntimeSince: Date?
    private var previousPowerBankID: String?
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var powerInfoRunLoopSource: CFRunLoopSource?
    private var powerStateObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var batterySettingsRefreshInFlight = false
    private var batterySettingsRefreshRequested = false
    private var lastBatterySettingsRead: Date?
    private var dashboardVisible = false
    private let performanceLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Drawstate", category: "Performance")
#if !APP_STORE
    let chargeLimits = ChargeLimitSettings()
    private var chargeLimitRevision = 0
#endif

    init(
        readSample: @escaping @Sendable () -> PowerSample = { PowerTelemetryReader().read() },
        readPowerBanks: @escaping @Sendable () -> [PowerBankSample] = { PowerBankTelemetryReader().read() },
        smoothReadings: @escaping () -> Bool = { UserDefaults.standard.object(forKey: "smoothReadings") as? Bool ?? true },
        startMonitoring: Bool = true
    ) {
        self.automaticMonitoring = startMonitoring
        self.readSample = readSample
        self.readPowerBanks = readPowerBanks
        self.smoothReadings = smoothReadings
#if !APP_STORE
        chargeLimits.didVerifyLimit = { [weak self] limit in
            guard let self else { return }
            self.chargeLimitRevision += 1
            var settings = self.batterySettings
            settings.chargeLimitPercent = limit
            self.publishBatterySettings(settings)
        }
#endif
        guard startMonitoring else { return }
        refresh()
        refreshPowerBanksIfNeeded()
        refreshBatterySettingsIfNeeded(minimumAge: 0)
        installPowerSourceNotifications()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        self.timer = timer
        timer.tolerance = 0.12
        RunLoop.main.add(timer, forMode: .common)

        // Preserve the dock-control check interval while avoiding two pmset processes every
        // 15 seconds when the displayed settings have not needed refreshing.
        let settingsTimer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshBatterySettingsIfNeeded(minimumAge: self.dashboardVisible ? 15 : 60)
#if !APP_STORE
                if self.hasSample { self.chargeLimits.scanIfNeeded(onPower: self.sample.externalConnected) }
#endif
            }
        }
        batterySettingsTimer = settingsTimer
        settingsTimer.tolerance = 1
        RunLoop.main.add(settingsTimer, forMode: .common)

        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshBatterySettingsIfNeeded(minimumAge: 0) }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetAndRefresh() }
        }
    }

    deinit {
        timer?.invalidate()
        batterySettingsTimer?.invalidate()
        runtimeRetryTimer?.invalidate()
        sourceChangeTimer?.invalidate()
        if let powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSourceRunLoopSource, .commonModes)
            CFRunLoopSourceInvalidate(powerSourceRunLoopSource)
        }
        if let powerInfoRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerInfoRunLoopSource, .commonModes)
            CFRunLoopSourceInvalidate(powerInfoRunLoopSource)
        }
        if let powerStateObserver { NotificationCenter.default.removeObserver(powerStateObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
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

    var showsRuntimeProgress: Bool { progress.runtime }
    var showsPowerProgress: Bool { progress.power }
    var showsTelemetryProgress: Bool { progress.telemetry }

    private func readingProgress(for sample: PowerSample, watts: Double?, runtime: RuntimeEstimate?) -> TelemetryProgress {
        // The reader distinguishes an independently unavailable field from a real
        // driver transition. Stay in progress during the latter until usable data
        // arrives, even if that takes longer than the initial fast retry burst.
        let awaitingDriver = sample.electricalReadingState == .awaitingDriver
        let runtimeExpected = sample.state == .battery || sample.state == .charging
        let recoveringRuntime = sample.electricalReadingState == .measured &&
            powerTransitionAt.map {
                RuntimeRetryPolicy.interval(elapsed: sample.timestamp.timeIntervalSince($0), isPowerTransition: true) != nil
            } == true
        return TelemetryProgress(
            telemetry: awaitingDriver,
            power: (awaitingDriver || presentationFilter.isSettlingPowerSource) && watts == nil,
            runtime: runtimeExpected && runtime == nil && (awaitingDriver || recoveringRuntime)
        )
    }

    var primaryPowerBank: PowerBankSample? {
        PowerBankParser.preferred(powerBanks)
    }

    func setDashboardVisible(_ visible: Bool) {
        dashboardVisible = visible
        if visible { refreshIfNeeded() }
    }

    /// Opening the popover never waits for IOKit or pmset. Reuse a current sample, otherwise
    /// request a fresh one without adding another read behind an in-flight poll.
    func refreshIfNeeded() {
        let now = Date()
        expireStaleData(now: now)
        if !hasSample || showsTelemetryProgress || showsPowerProgress || showsRuntimeProgress || now.timeIntervalSince(sample.timestamp) >= 0.75 {
            requestSample()
        }
        if automaticMonitoring {
            refreshPowerBanksIfNeeded()
            refreshBatterySettingsIfNeeded(minimumAge: 15)
        }
    }

    /// Coalesce explicit refresh requests. The periodic poll simply skips a busy worker.
    func refresh() {
        expireStaleData(now: Date())
        requestSample(urgent: true)
    }

    private func poll() {
        expireStaleData(now: Date())
        requestSample()
        refreshPowerBanksIfNeeded()
    }

    private func requestSample(urgent: Bool = false) {
        if sampleReadInFlight {
            sampleRefreshRequested = sampleRefreshRequested || urgent
            return
        }
        sampleReadInFlight = true
        if !hasSample, progress != .awaitingSample {
            objectWillChange.send()
            progress = .awaitingSample
        }
        let generation = sampleGeneration
        telemetryQueue.async { [weak self, readSample] in
            let result = autoreleasepool { readSample() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sampleReadInFlight = false
                let requested = self.sampleRefreshRequested
                self.sampleRefreshRequested = false
                let age = Date().timeIntervalSince(result.timestamp)
                if generation == self.sampleGeneration, age >= 0, age <= 3 {
                    self.apply(result)
                } else {
                    self.expireStaleData(now: Date())
                }
                if requested { self.requestSample() }
            }
        }
    }

    func powerSourceChanged() {
        // A notification may arrive after a read started. Don't publish its potentially
        // contradictory result, and coalesce any additional notifications into one follow-up.
        let began = Date()
        powerTransitionAt = began
        transitionTiming = SourceTransitionTiming(startedAt: began, previousExternalState: previousExternalState)
        performanceLog.notice("Power source change notification received")
        sampleGeneration += 1
        if hasSample, sourceChangeTimer == nil {
            // Normally a replacement read arrives within milliseconds. If the hardware
            // stalls after a notification, quickly stop showing the previous source mode.
            let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.invalidateSample(preserveTransition: true)
                }
            }
            sourceChangeTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        refresh()
        if automaticMonitoring { refreshPowerBanksIfNeeded(minimumAge: 1) }
    }

    private func apply(_ rawSample: PowerSample) {
        sourceChangeTimer?.invalidate()
        sourceChangeTimer = nil
        var newSample = rawSample
        newSample.usbPower = usbPowerFreshness.update(newSample.usbPower, now: newSample.timestamp)
        let needsChargeScan = previousExternalState != newSample.externalConnected
        let changedPowerMode = previousExternalState != nil && needsChargeScan
        if changedPowerMode {
            let awaitingSameChange = transitionTiming.map {
                !$0.modeRecorded && $0.previousExternalState == previousExternalState
            } ?? false
            if !awaitingSameChange {
                transitionTiming = SourceTransitionTiming(startedAt: newSample.timestamp, previousExternalState: previousExternalState)
                performanceLog.notice("Power source change detected by periodic read")
                powerTransitionAt = newSample.timestamp
            }
            runtimeRetryTimer?.invalidate()
            runtimeRetryTimer = nil
            runtimeSmoother.reset()
            estimator.reset()
#if !APP_STORE
            chargeLimits.powerChanged()
#endif
        }
        previousExternalState = newSample.externalConnected
        hasSample = true

        let useSmoothing = smoothReadings()
        let nextPresentation = presentationFilter.presentation(for: newSample, smoothing: useSmoothing)
        // System load is not adapter input. On battery it can be used as the
        // fallback only when the reader accepts a current-mode electrical sample.
        let hasAcceptedMeasurement = newSample.electricalReadingState == .measured ||
            newSample.electricalReadingState == .lastMeasured
        let availableLoad = hasAcceptedMeasurement ? nextPresentation.systemLoadWatts : nil
        // Incoming adapter power is the same measurement shown by the input card
        // and selected port. An independently published wall estimate may appear
        // or disappear between reads, so prefer the adapter reading consistently.
        let menuPower: Double? = newSample.externalConnected
            ? (nextPresentation.adapterContributionWatts ?? nextPresentation.wallInputWatts)
            : nextPresentation.batteryFlowWatts.map(abs) ?? availableLoad
        let nextWatts = presentationFilter.isSettlingPowerSource ? nil : menuPower.flatMap { $0.isFinite ? $0 : nil }

        let nextRuntime = estimateRuntime(for: newSample, smoothing: useSmoothing)
        let nextPowerBanks = powerBanksWithTarget(powerBanks, macSample: newSample, macRuntime: nextRuntime)
        let nextProgress = readingProgress(for: newSample, watts: nextWatts, runtime: nextRuntime)
        missingTelemetrySince = nextProgress.telemetry || nextProgress.power || nextProgress.runtime
            ? (changedPowerMode ? newSample.timestamp : (missingTelemetrySince ?? newSample.timestamp))
            : nil
        publishSample(newSample, presentation: nextPresentation, watts: nextWatts, runtime: nextRuntime, banks: nextPowerBanks,
                      nextProgress: nextProgress)
        recordTransitionReading(sample: newSample, watts: nextWatts, runtime: nextRuntime)
#if !APP_STORE
        if automaticMonitoring, needsChargeScan { chargeLimits.scanIfNeeded(onPower: newSample.externalConnected) }
#endif
        if automaticMonitoring, changedPowerMode {
            powerBankGeneration += 1
            refreshPowerBanksIfNeeded(minimumAge: 0)
            refreshBatterySettingsIfNeeded(minimumAge: 0)
        }
        scheduleRuntimeRetry()
    }

    private func recordTransitionReading(sample: PowerSample, watts: Double?, runtime: RuntimeEstimate?) {
        guard var timing = transitionTiming, sample.state != .unavailable,
              timing.previousExternalState != sample.externalConnected else { return }
        let elapsed = max(0, Int(Date().timeIntervalSince(timing.startedAt) * 1000))
        if !timing.modeRecorded {
            timing.modeRecorded = true
            performanceLog.notice("New power source observed after \(elapsed, privacy: .public) ms")
        }
        if watts != nil, !timing.powerRecorded, sample.electricalReadingState != .lastMeasured {
            timing.powerRecorded = true
            performanceLog.notice("First valid power reading after source change: \(elapsed, privacy: .public) ms")
        }
        if runtime != nil, !timing.runtimeRecorded {
            timing.runtimeRecorded = true
            performanceLog.notice("First valid runtime estimate after source change: \(elapsed, privacy: .public) ms")
        }
        transitionTiming = timing.powerRecorded && (timing.runtimeRecorded || sample.state == .full) ? nil : timing
    }

    private func publishSample(
        _ nextSample: PowerSample, presentation: PowerSample, watts: Double?, runtime: RuntimeEstimate?,
        banks: [PowerBankSample], nextProgress: TelemetryProgress
    ) {
        // Time is useful to freshness and estimation, but a new timestamp alone cannot
        // change the visible power card. Send at most one notification for the whole reading.
        var comparable = presentation
        comparable.timestamp = presentationSample.timestamp
        comparable.batteryReadingTimestamp = presentationSample.batteryReadingTimestamp
        if comparable != presentationSample || displayWatts != watts || self.runtime != runtime ||
            !equivalentPowerBanks(powerBanks, banks) || progress != nextProgress {
            objectWillChange.send()
        }
        sample = nextSample
        presentationSample = presentation
        displayWatts = watts
        self.runtime = runtime
        powerBanks = banks
        progress = nextProgress
    }

    private func scheduleRuntimeRetry() {
        let retrySince = powerTransitionAt ?? missingTelemetrySince
        guard (showsTelemetryProgress || showsPowerProgress || showsRuntimeProgress),
              let retrySince,
              let interval = RuntimeRetryPolicy.interval(
                elapsed: sample.timestamp.timeIntervalSince(retrySince),
                isPowerTransition: powerTransitionAt != nil || showsTelemetryProgress
              )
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
                self.requestSample()
            }
        }
        runtimeRetryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func estimateRuntime(for sample: PowerSample, smoothing: Bool) -> RuntimeEstimate? {
        if let estimate = estimator.estimate(for: sample, allowEarlyEstimate: true),
           sample.state == .battery || sample.state == .charging {
            if runtime?.source != estimate.source { runtimeSmoother.reset() }
            if let runtime, abs(runtime.seconds - estimate.seconds) > max(300, runtime.seconds * 0.20) {
                runtimeSmoother.reset()
            }
            let seconds = smoothing ? (runtimeSmoother.add(estimate.seconds) ?? estimate.seconds) : estimate.seconds
            missingRuntimeSince = nil
            return RuntimeEstimate(seconds: seconds, source: estimate.source)
        }

        guard sample.state == .battery || sample.state == .charging else {
            runtimeSmoother.reset()
            missingRuntimeSince = nil
            return nil
        }

        let samePowerMode = self.sample.state == sample.state
            && self.sample.externalConnected == sample.externalConnected
        let missingSince = samePowerMode ? (missingRuntimeSince ?? sample.timestamp) : sample.timestamp
        missingRuntimeSince = missingSince
        // Ride through one short dropped runtime reading. Never keep a missing power reading
        // or a previous mode's estimate visible.
        if samePowerMode, sample.batteryFlowWatts != nil,
           sample.timestamp.timeIntervalSince(missingSince) < 0.5 {
            return runtime
        }
        runtimeSmoother.reset()
        return nil
    }

    private func expireStaleData(now: Date) {
        let sampleAge = now.timeIntervalSince(sample.timestamp)
        if hasSample, sampleAge < 0 || sampleAge > 3 {
            invalidateSample()
        }
        if !powerBanks.isEmpty, PowerBankParser.visible(powerBanks, now: now).isEmpty {
            resetPowerBankEstimation()
            publishPowerBanks([])
        }
    }

    private func invalidateSample(clearPowerBanks: Bool = false, preserveTransition: Bool = false) {
        sourceChangeTimer?.invalidate()
        sourceChangeTimer = nil
        hasSample = false
        if !preserveTransition { previousExternalState = nil }
#if !APP_STORE
        if automaticMonitoring {
            chargeLimits.powerChanged()
            chargeLimits.scanIfNeeded(onPower: false)
        }
#endif
        usbPowerFreshness.reset()
        // The notification watchdog hides the old presentation while a new read
        // is in flight. Retain its source identity so the next confirmed mode
        // still gets a settling window even if the driver took over 250 ms.
        if !preserveTransition { presentationFilter.reset() }
        runtimeSmoother.reset()
        estimator.reset()
        runtimeRetryTimer?.invalidate()
        runtimeRetryTimer = nil
        missingRuntimeSince = nil
        missingTelemetrySince = nil
        if !preserveTransition { powerTransitionAt = nil }
        let unavailable = PowerSample()
        publishSample(unavailable, presentation: unavailable, watts: nil, runtime: nil,
                      banks: clearPowerBanks ? [] : powerBanksWithTarget(powerBanks, macSample: unavailable, macRuntime: nil),
                      nextProgress: .awaitingSample)
    }

    private func refreshBatterySettingsIfNeeded(minimumAge: TimeInterval) {
        let shown = UserDefaults.standard.object(forKey: "showBatterySettingsCard") as? Bool ?? true
        guard shown else { return }
        if minimumAge > 0, let lastBatterySettingsRead,
           Date().timeIntervalSince(lastBatterySettingsRead) < minimumAge {
            return
        }
        refreshBatterySettings()
    }

    func refreshBatterySettings() {
        if batterySettingsRefreshInFlight {
            batterySettingsRefreshRequested = true
            return
        }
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
            self.lastBatterySettingsRead = Date()
            let requested = self.batterySettingsRefreshRequested
            self.batterySettingsRefreshRequested = false
#if !APP_STORE
            guard revision == self.chargeLimitRevision else {
                self.refreshBatterySettings()
                return
            }
#endif
            self.publishBatterySettings(snapshot)
            if requested { self.refreshBatterySettings() }
        }
    }

    private func publishBatterySettings(_ settings: SystemBatterySettingsSnapshot) {
        guard batterySettings != settings else { return }
        objectWillChange.send()
        batterySettings = settings
    }

    private func resetAndRefresh() {
        sampleGeneration += 1
        powerBankGeneration += 1
        previousExternalState = nil
        resetPowerBankEstimation()
        invalidateSample(clearPowerBanks: true)
        refreshBatterySettingsIfNeeded(minimumAge: 0)
        refreshPowerBanksIfNeeded(minimumAge: 0)
        refresh()
    }

    private func refreshPowerBanksIfNeeded(minimumAge: TimeInterval? = nil) {
        // Check active banks every second. In their absence, avoid repeating the second
        // power-source enumeration on every core poll or high-frequency runtime retry.
        let age = minimumAge ?? (powerBanks.isEmpty ? 3 : 1)
        let now = Date()
        if let lastPowerBankRead, now.timeIntervalSince(lastPowerBankRead) >= 0,
           now.timeIntervalSince(lastPowerBankRead) < age {
            return
        }
        if powerBankReadInFlight {
            if minimumAge == 0 { powerBankRefreshRequested = true }
            return
        }
        powerBankReadInFlight = true
        lastPowerBankRead = now
        let generation = powerBankGeneration
        powerBankQueue.async { [weak self, readPowerBanks] in
            let candidates = autoreleasepool { readPowerBanks() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.powerBankReadInFlight = false
                if generation == self.powerBankGeneration { self.applyPowerBanks(candidates) }
                if self.powerBankRefreshRequested {
                    self.powerBankRefreshRequested = false
                    self.refreshPowerBanksIfNeeded(minimumAge: 0)
                }
            }
        }
    }

    private func resetPowerBankEstimation() {
        previousPowerBankID = nil
        powerBankWattSmoother.reset()
        powerBankRuntimeSmoother.reset()
        powerBankRuntimeEstimator.reset()
    }

    private func applyPowerBanks(_ rawCandidates: [PowerBankSample]) {
        var candidates = PowerBankParser.visible(rawCandidates)
        guard var primary = PowerBankParser.preferred(candidates) else {
            resetPowerBankEstimation()
            publishPowerBanks([])
            return
        }
        if previousPowerBankID != primary.id { resetPowerBankEstimation() }
        previousPowerBankID = primary.id
        if primary.timeToEmpty == nil {
            primary.timeToEmpty = powerBankRuntimeEstimator.estimate(for: primary)
        } else {
            powerBankRuntimeEstimator.reset()
        }
        let smoothing = smoothReadings()
        if smoothing {
            if let output = primary.outputWatts {
                primary.outputWatts = powerBankWattSmoother.add(output)
            } else {
                powerBankWattSmoother.reset()
            }
            if let rawRuntime = primary.timeToEmpty {
                let seconds = powerBankRuntimeSmoother.add(rawRuntime.seconds) ?? rawRuntime.seconds
                primary.timeToEmpty = RuntimeEstimate(seconds: seconds, source: rawRuntime.source)
            } else {
                powerBankRuntimeSmoother.reset()
            }
        }
        if let index = candidates.firstIndex(where: { $0.id == primary.id }) { candidates[index] = primary }
        publishPowerBanks(powerBanksWithTarget(candidates, macSample: sample, macRuntime: runtime))
    }

    private func powerBanksWithTarget(
        _ banks: [PowerBankSample], macSample: PowerSample, macRuntime: RuntimeEstimate?
    ) -> [PowerBankSample] {
        guard let primary = PowerBankParser.preferred(banks) else { return banks }
        var result = banks
        for index in result.indices {
            var bank = result[index]
            bank.estimatedPercentAtMacTarget = bank.id == primary.id && macSample.externalConnected && macSample.isCharging
                ? PowerBankEstimator.percentAtMacTarget(
                    currentPercent: bank.remainingPercent,
                    powerBankRuntime: bank.timeToEmpty,
                    macRuntime: macRuntime
                )
                : nil
            result[index] = bank
        }
        return result
    }

    private func equivalentPowerBanks(_ lhs: [PowerBankSample], _ rhs: [PowerBankSample]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { previous, next in
            var comparable = next
            comparable.timestamp = previous.timestamp
            return comparable == previous
        }
    }

    private func publishPowerBanks(_ banks: [PowerBankSample]) {
        if !equivalentPowerBanks(powerBanks, banks) { objectWillChange.send() }
        powerBanks = banks
    }

    private func installPowerSourceNotifications() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        // IOPSNotificationCreateRunLoopSource also fires when time or percentage changes.
        // Only a real source change may invalidate an in-flight power measurement.
        if let unmanagedSource = IOPSCreateLimitedPowerNotification({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.powerSourceChanged() }
        }, context) {
            let source = unmanagedSource.takeRetainedValue()
            powerSourceRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let unmanagedSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.refresh()
                monitor.refreshPowerBanksIfNeeded(minimumAge: 1)
            }
        }, context) {
            let source = unmanagedSource.takeRetainedValue()
            powerInfoRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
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
