#if !APP_STORE
import Combine
import DrawstateCore
import Foundation

@MainActor
final class ChargeLimitSettings: ObservableObject {
    static let controlPreference = "experimentalChargeLimitControl"
    @Published private(set) var savedLimit: Int?
    @Published private(set) var dockOnly: Bool
    @Published private(set) var pendingLimit: Int?
    private(set) var scanning = false
    private(set) var applying = false
    @Published private(set) var error: String?

    var didVerifyLimit: ((Int) -> Void)?
    private let defaults: UserDefaults
    private let previouslySelectedDockID: String?
    private let isAvailable: () -> Bool
    private let detectDevices: @Sendable () -> [ThunderboltDock]?
    private let readLimit: @Sendable () -> Int?
    private let write: (Int) async throws -> Void
    private var transition = ChargeLimitTransition()
    private var powerRevision = 0
    private var modeRevision = 0
    private var onExternalPower = false
    private var scanRequested = false
    private var queuedWrite: LimitWrite?

    private struct LimitWrite {
        let limit: Int
        let save: Bool
        let modeRevision: Int
    }

    init(
        defaults: UserDefaults = .standard,
        isAvailable: @escaping () -> Bool = { ChargeLimitController.isAvailable },
        detectDevices: @escaping @Sendable () -> [ThunderboltDock]? = { ThunderboltDock.connectedDevices() },
        readLimit: @escaping @Sendable () -> Int? = { SystemBatterySettingsReader.readChargeLimit() },
        write: @escaping (Int) async throws -> Void = ChargeLimitController.setLimit
    ) {
        self.defaults = defaults
        self.isAvailable = isAvailable
        self.detectDevices = detectDevices
        self.readLimit = readLimit
        self.write = write
        let existing = defaults.integer(forKey: "configuredChargeLimit")
        savedLimit = SystemBatterySettingsParser.allowedChargeLimits.contains(existing) ? existing : nil
        let previousRule = defaults.string(forKey: "chargeLimitRule")
        dockOnly = previousRule == "limitWithDock"
        previouslySelectedDockID = defaults.data(forKey: "chargeLimitDock").flatMap {
            try? JSONDecoder().decode(ThunderboltDock.self, from: $0).id
        }
    }

    func chooseLimit(_ limit: Int, onPower: Bool = false) {
        guard controlEnabled, SystemBatterySettingsParser.allowedChargeLimits.contains(limit) else { return }
        if dockOnly {
            saveLimit(limit)
            powerChanged()
            error = nil
            scanIfNeeded(onPower: onPower)
        } else {
            pendingLimit = limit
            apply(limit, save: true)
        }
    }

    func setDockOnly(_ enabled: Bool, systemLimit: Int?, onPower: Bool) {
        guard controlEnabled, dockOnly != enabled else { return }
        let selected = pendingLimit ?? savedLimit ?? systemLimit
        dockOnly = enabled
        defaults.set(enabled ? "limitWithDock" : "manual", forKey: "chargeLimitRule")
        modeRevision += 1
        powerChanged()
        queuedWrite = nil
        scanRequested = false
        pendingLimit = nil
        error = nil
        if enabled {
            if let selected { saveLimit(selected) }
            scanIfNeeded(onPower: onPower)
        } else if let selected, applying || systemLimit != selected {
            pendingLimit = selected
            apply(selected, save: true)
        }
    }

    func powerChanged() {
        powerRevision += 1
        transition = ChargeLimitTransition()
    }

    func scanIfNeeded(onPower: Bool) {
        onExternalPower = onPower
        scanRequested = onPower && dockOnly
        startPendingScan()
    }

    private func startPendingScan() {
        guard controlEnabled, dockOnly, onExternalPower, scanRequested, !scanning, !applying else { return }
        scanRequested = false
        scanning = true
        let revision = powerRevision
        Task {
            defer {
                scanning = false
                startPendingScan()
            }

            for attempt in 0..<2 {
                if attempt == 1 {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard dockScanIsCurrent(revision) else { return }
                }

                let (devices, reported) = await Task.detached(priority: .userInitiated) { [detectDevices, readLimit] in
                    let devices = detectDevices()
                    let reported = devices != nil ? readLimit() : nil
                    return (devices, reported)
                }.value
                guard dockScanIsCurrent(revision) else { return }
                guard let devices, let limit = savedLimit, let reported else {
                    transition.resetObservation()
                    return
                }
                let dock = ThunderboltDock.detectedDock(in: devices, previouslySelectedID: previouslySelectedDockID)
                let target = dock == nil ? 100 : limit
                if let limit = transition.observe(target, reported: reported) {
                    apply(limit, save: false)
                    return
                }
                // Confirm a new mismatch in this scan rather than waiting for the next poll.
                guard transition.needsConfirmation(of: target, reported: reported) else { return }
            }
        }
    }

    private func dockScanIsCurrent(_ revision: Int) -> Bool {
        controlEnabled && dockOnly && onExternalPower && revision == powerRevision && !applying
    }

    func retryDockScan(onPower: Bool) {
        transition = ChargeLimitTransition()
        error = nil
        scanIfNeeded(onPower: onPower)
    }

    private var controlEnabled: Bool {
        defaults.bool(forKey: Self.controlPreference) && isAvailable()
    }

    private func apply(_ limit: Int, save: Bool) {
        queuedWrite = LimitWrite(limit: limit, save: save, modeRevision: modeRevision)
        error = nil
        guard !applying else { return }
        applying = true

        Task {
            while let request = queuedWrite {
                queuedWrite = nil
                do {
                    try await write(request.limit)
                    if request.save && request.modeRevision == modeRevision {
                        saveLimit(request.limit)
                    }
                    didVerifyLimit?(request.limit)
                } catch {
                    if request.modeRevision == modeRevision && queuedWrite == nil {
                        self.error = error.localizedDescription
                    }
                }
                if queuedWrite == nil && request.modeRevision == modeRevision {
                    pendingLimit = nil
                }
            }
            applying = false
            startPendingScan()
        }
    }

    private func saveLimit(_ limit: Int) {
        savedLimit = limit
        defaults.set(limit, forKey: "configuredChargeLimit")
    }
}
#endif
