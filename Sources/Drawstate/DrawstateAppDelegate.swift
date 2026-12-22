import AppKit
import Combine
import Darwin
import OSLog
import SwiftUI
import DrawstateCore

@MainActor
final class DrawstateAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let monitor = PowerMonitor()
    private let popoverLayout = DrawstatePopoverLayout()
    private var statusItem: NSStatusItem?
    private var menuBarButton: NSButton?
    private var menuBatteryImageWidth: CGFloat?
    private let runtimeLoadingDots = RuntimeLoadingDots()
    private enum StatusImage: Equatable {
        case percentage(Int, DrawstateMenuPowerStatus, loading: Bool, dark: Bool)
        case symbol(String, DrawstateMenuPowerStatus, loading: Bool, dark: Bool)
        case pause
        case hidden
    }
    private var statusImage: StatusImage?
    private var statusTitle: String?
    private var statusRuntimeText: String?
    private var hasLoadingTextSpacer = false
    private var statusUpdatePending = false
    private var statusGeometryUpdatePending = false
    private var popover: NSPopover?
    private var welcomeWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var memoryReliefTask: Task<Void, Never>?
    private var lastMemoryRelief = Date.distantPast
    private var cancellables = Set<AnyCancellable>()
    private var transientIdentity: String?
    private var transientStartedAt = Date()
    private let performanceLog = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Drawstate",
        category: "Performance"
    )
    private var firstPowerReadingRecorded = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.arguments.contains("--set-login-item-once=on") {
            do { try LaunchAtLoginManager.setEnabled(true) }
            catch { NSLog("Drawstate login item could not be enabled: %@", error.localizedDescription) }
        }
        configureStatusItem()
#if !APP_STORE
        DrawstateUpdater.shared.start()
        if ProcessInfo.processInfo.arguments.contains("--check-for-updates") {
            DispatchQueue.main.async { DrawstateUpdater.shared.checkForUpdates() }
        }
#endif
        DispatchQueue.main.async { [weak self] in self?.hidePlaceholderWindow() }
        NotificationCenter.default.publisher(for: .drawstateShowWelcome)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.showWelcomeWindow() }
            .store(in: &cancellables)
        monitor.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleStatusItemUpdate()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleStatusItemUpdate() }
            .store(in: &cancellables)
        NSApplication.shared.publisher(for: \.effectiveAppearance, options: [.new])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleStatusItemUpdate() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleStatusItemUpdate() }
            .store(in: &cancellables)

        if !UserDefaults.standard.bool(forKey: "hasCompletedWelcome") ||
            ProcessInfo.processInfo.arguments.contains("--show-welcome") {
            DispatchQueue.main.async { [weak self] in self?.showWelcomeWindow() }
        }
    }

    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func hidePlaceholderWindow() {
        NSApp.windows.filter { $0.title == "Drawstate" }.forEach { $0.orderOut(nil) }
    }

    func showSettings() {
        cancelMemoryRelief()
        if let popover, popover.isShown { popover.performClose(nil) }

        let window: NSWindow
        if let settingsWindow {
            window = settingsWindow
        } else {
            let screen = menuBarButton?.window?.screen ?? NSScreen.main
            let visibleFrame = screen?.visibleFrame
            let size = NSSize(
                width: min(590, visibleFrame.map { $0.width - 32 } ?? 590),
                height: min(580, visibleFrame.map { $0.height - 52 } ?? 580)
            )
            window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Drawstate Settings"
            window.identifier = NSUserInterfaceItemIdentifier("Drawstate.Settings")
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.collectionBehavior = [.moveToActiveSpace]
            window.tabbingMode = .disallowed
            window.delegate = self
            let hosting = NSHostingView(rootView: DrawstateSettings())
            hosting.sizingOptions = []
            hosting.autoresizingMask = [.width, .height]
            window.contentView = hosting
            window.contentMinSize = NSSize(width: 460, height: 360)
            window.setContentSize(size)
            if let visibleFrame {
                window.setFrameOrigin(NSPoint(
                    x: visibleFrame.midX - window.frame.width / 2,
                    y: visibleFrame.midY - window.frame.height / 2
                ))
            } else {
                window.center()
            }
            settingsWindow = window
        }

        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "com.kiankonradtajbakhsh.drawstate.statusItem"
        item.behavior = [.removalAllowed]
        item.isVisible = true
        statusItem = item

        guard let button = item.button else { return }
        menuBarButton = button
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        button.imageScaling = .scaleProportionallyDown
        runtimeLoadingDots.install(in: button)
        button.postsFrameChangedNotifications = true
        button.postsBoundsChangedNotifications = true
        NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: button)
            .merge(with: NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: button))
            .sink { [weak self] _ in self?.scheduleStatusItemGeometryUpdate() }
            .store(in: &cancellables)
        updateStatusItem()
    }

    private func makePopover() -> (NSPopover, NSHostingController<DrawstatePanel>) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(
            rootView: DrawstatePanel(monitor: monitor, layout: popoverLayout) { [weak self] in
                self?.showSettings()
            }
        )
        // Keep native sizing in sync as dashboard cards change.
        host.sizingOptions.insert(.preferredContentSize)
        popover.contentViewController = host
        return (popover, host)
    }

    @objc private func togglePopover(_ sender: NSButton) {
        if let popover, popover.isShown {
            popover.performClose(sender)
        } else {
            cancelMemoryRelief()
            monitor.setDashboardVisible(true)
            let presentationScreen = sender.window?.screen ?? NSScreen.main
            popoverLayout.update(for: presentationScreen)
            let (popover, host) = makePopover()
            self.popover = popover
            DrawstatePopoverSizing.prepare(popover, host: host, width: popoverLayout.width)
            popover.show(relativeTo: DrawstatePopoverAnchor.rect(for: sender, batteryWidth: menuBatteryImageWidth), of: sender, preferredEdge: .minY)
            if !popover.isShown {
                monitor.setDashboardVisible(false)
                popover.contentViewController = nil
                self.popover = nil
                return
            }
            DispatchQueue.main.async { [weak popover] in
                popover?.contentViewController?.view.window?.makeFirstResponder(nil)
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover,
              popover === closed, !closed.isShown else { return }
        monitor.setDashboardVisible(false)
        // Release the native container as well as the observing SwiftUI hierarchy.
        closed.contentViewController = nil
        popover = nil
        scheduleMemoryRelief()
    }

    private func cancelMemoryRelief() {
        memoryReliefTask?.cancel()
        memoryReliefTask = nil
    }

    private func scheduleMemoryRelief() {
        guard memoryReliefTask == nil, Date().timeIntervalSince(lastMemoryRelief) >= 60 else { return }
        memoryReliefTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.memoryReliefTask = nil
            guard self.popover == nil, self.settingsWindow == nil, self.welcomeWindow == nil else { return }
            self.lastMemoryRelief = Date()
            // Ask the system allocator for a small amount of unused memory only after
            // an idle close. This never runs on the presentation/telemetry path.
            let released = await Task.detached(priority: .utility) {
                malloc_zone_pressure_relief(malloc_default_zone(), 8 * 1024 * 1024)
            }.value
            self.performanceLog.info("Released \(released, privacy: .public) bytes of unused allocator pages")
        }
    }

    private func scheduleStatusItemUpdate() {
        guard !statusUpdatePending else { return }
        statusUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusUpdatePending = false
            self.updateStatusItem()
        }
    }

    private func scheduleStatusItemGeometryUpdate() {
        guard !statusGeometryUpdatePending else { return }
        statusGeometryUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusGeometryUpdatePending = false
            self.updateStatusItemGeometry()
        }
    }

    private func updateStatusItemGeometry() {
        guard let button = menuBarButton else { return }
        if !runtimeLoadingDots.isHidden {
            runtimeLoadingDots.position(in: button, groupedWithBattery: menuBatteryImageWidth != nil)
        }
        guard let popover, popover.isShown else { return }
        // Let AppKit place the window and arrow together, including at screen edges.
        let anchor = DrawstatePopoverAnchor.rect(for: button, batteryWidth: menuBatteryImageWidth)
        if popover.positioningRect != anchor { popover.positioningRect = anchor }
    }

    private func updateStatusItem() {
        guard let button = menuBarButton else { return }
        let defaults = UserDefaults.standard
        let compact = defaults.object(forKey: "compactMenuText") as? Bool ?? true
        let showIcon = defaults.object(forKey: "showMenuIcon") as? Bool ?? true
        let showPercentage = defaults.object(forKey: "showMenuPercentage") as? Bool ?? true
        let showWattage = defaults.object(forKey: "showMenuWattage") as? Bool ?? true
        let showRuntime = defaults.object(forKey: "showMenuRuntime") as? Bool ?? true
        let showDirection = defaults.object(forKey: "showPowerDirectionSign") as? Bool ?? true
        let embeddedPercentage = defaults.object(forKey: "percentageInsideBatteryIcon") as? Bool ?? true
        let hideTemporary = defaults.object(forKey: "hideTemporaryMenuStates") as? Bool ?? true
        let powerStatus = DrawstateMenuPowerStatus(sample: monitor.sample)
        let shouldEmbed = showIcon && showPercentage && embeddedPercentage &&
            PowerFormatting.roundedPercent(monitor.sample.batteryPercent) != nil
        let showsPowerLoading = showWattage && monitor.showsPowerProgress
        let showsRuntimeLoading = showRuntime && monitor.showsRuntimeProgress
        let showsLoading = showsPowerLoading || showsRuntimeLoading

        var parts: [String] = []
        if showPercentage && !shouldEmbed {
            parts.append(PowerFormatting.percent(monitor.sample.batteryPercent))
        }
        if showWattage && !showsPowerLoading {
            parts.append(showDirection
                ? PowerFormatting.directionalWatts(
                    monitor.displayWatts,
                    receiving: monitor.sample.externalConnected,
                    compact: compact
                )
                : (compact
                    ? PowerFormatting.compactWatts(monitor.displayWatts)
                    : PowerFormatting.watts(monitor.displayWatts)))
        }
        let runtimeText = showRuntime && !showsRuntimeLoading
            ? runtimeMenuText(compact: compact, hideTemporary: hideTemporary) : nil
        let showsPause = powerStatus == .paused && runtimeText != nil
        if let runtimeText, !showsPause { parts.append(runtimeText) }

        let image: StatusImage
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if showIcon || (parts.isEmpty && !showsLoading && !showsPause) {
            if shouldEmbed,
               let percentage = PowerFormatting.roundedPercent(monitor.sample.batteryPercent) {
                image = .percentage(percentage, powerStatus, loading: showsLoading, dark: dark)
            } else {
                image = .symbol(fallbackSymbol, powerStatus, loading: showsLoading, dark: dark)
            }
        } else if showsPause {
            image = .pause
        } else {
            image = .hidden
        }

        let imageChanged = statusImage != image
        if imageChanged {
            statusImage = image
            updateStatusImage(image, on: button)
        }
        let title = parts.joined(separator: " ")
        let needsLoadingTextSpacer = showsLoading && menuBatteryImageWidth == nil
        let titleChanged = statusTitle != title || statusRuntimeText != runtimeText || hasLoadingTextSpacer != needsLoadingTextSpacer
        if titleChanged {
            statusTitle = title
            statusRuntimeText = runtimeText
            hasLoadingTextSpacer = needsLoadingTextSpacer
            button.title = title
            if needsLoadingTextSpacer {
                button.attributedTitle = RuntimeLoadingDots.reservingSpace(in: button.attributedTitle)
            } else if let runtimeText, let font = button.font {
                button.attributedTitle = DrawstateMenuRuntimeTypography.style(
                    button.attributedTitle, runtime: runtimeText, font: font
                )
            }
        }
        runtimeLoadingDots.setLoading(showsLoading)
        let imagePosition: NSControl.ImagePosition = button.image == nil
            ? .noImage
            : (title.isEmpty ? .imageOnly : .imageLeading)
        let positionChanged = button.imagePosition != imagePosition
        if positionChanged { button.imagePosition = imagePosition }
        var accessibleParts = ["Drawstate", powerStatus.description]
        if shouldEmbed { accessibleParts.append(PowerFormatting.percent(monitor.sample.batteryPercent)) }
        accessibleParts.append(contentsOf: parts)
        if showsPowerLoading { accessibleParts.append("Reading power") }
        if showsRuntimeLoading { accessibleParts.append("Estimating battery runtime") }
        let accessibilityLabel = accessibleParts.joined(separator: ", ")
        if button.toolTip != accessibilityLabel {
            button.toolTip = accessibilityLabel
            button.setAccessibilityLabel(accessibilityLabel)
        }
        // Status-item width is laid out by macOS after its image/title changes.
        if imageChanged || titleChanged || positionChanged {
            scheduleStatusItemGeometryUpdate()
        }
        if !firstPowerReadingRecorded, monitor.displayWatts != nil {
            firstPowerReadingRecorded = true
            let launch = NSRunningApplication.current.launchDate ?? Date()
            let milliseconds = max(0, Int(Date().timeIntervalSince(launch) * 1000))
            let visible = statusItem?.isVisible == true
            performanceLog.notice("First valid power reading applied after \(milliseconds, privacy: .public) ms; status item enabled: \(visible, privacy: .public)")
        }
    }

    private func updateStatusImage(_ image: StatusImage, on button: NSButton) {
        menuBatteryImageWidth = nil
        let battery: NSImage?
        let status: DrawstateMenuPowerStatus
        let loading: Bool
        switch image {
        case let .percentage(percent, powerStatus, showsLoading, _):
            battery = DrawstateMenuIconFactory.batteryPercentageImage(percent)
            status = powerStatus
            loading = showsLoading
        case let .symbol(name, powerStatus, showsLoading, _):
            battery = NSImage(systemSymbolName: name, accessibilityDescription: "Drawstate battery")?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            battery?.isTemplate = true
            status = powerStatus
            loading = showsLoading
        case .pause:
            button.image = DrawstateMenuIconFactory.powerStatusSymbol(.paused)
            button.image?.isTemplate = true
            return
        case .hidden:
            button.image = nil
            return
        }
        guard let battery else {
            button.image = nil
            return
        }
        menuBatteryImageWidth = battery.size.width
        let powerImage = DrawstateMenuIconFactory.addingPowerStatus(status, to: battery)
        button.image = loading ? RuntimeLoadingDots.reservingSpace(beside: powerImage) : powerImage
    }

    private var fallbackSymbol: String {
        guard let percentage = PowerFormatting.roundedPercent(monitor.sample.batteryPercent) else {
            return "exclamationmark.circle"
        }
        switch percentage {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func runtimeMenuText(compact: Bool, hideTemporary: Bool) -> String? {
        if monitor.sample.state == .full {
            transientIdentity = nil
            return "Full"
        }
        let temporaryDuration: TimeInterval = 4
        let temporary: String?
        switch monitor.sample.state {
        case .paused: temporary = "Paused"
        case .external where !monitor.sample.isCharging: temporary = compact ? "Plugged" : "Connected"
        case .unavailable: temporary = compact ? "No data" : "Unavailable"
        default: temporary = nil
        }
        if transientIdentity != temporary {
            transientIdentity = temporary
            transientStartedAt = Date()
            // Sample deduplication may eliminate the next periodic redraw. Expire the
            // temporary text once even when telemetry remains identical.
            if temporary != nil {
                let startedAt = transientStartedAt
                DispatchQueue.main.asyncAfter(deadline: .now() + temporaryDuration) { [weak self] in
                    guard let self, self.transientIdentity != nil, self.transientStartedAt == startedAt else { return }
                    self.scheduleStatusItemUpdate()
                }
            }
        }
        if let temporary {
            return !hideTemporary || PowerFormatting.temporaryStatusIsVisible(
                since: transientStartedAt,
                now: Date(),
                duration: temporaryDuration
            )
                ? temporary : nil
        }
        return compact ? PowerFormatting.compactRuntime(monitor.runtime) : PowerFormatting.runtime(monitor.runtime)
    }

    func showWelcomeWindow() {
        cancelMemoryRelief()
        if let welcomeWindow {
            NSApplication.shared.activate(ignoringOtherApps: true)
            welcomeWindow.makeKeyAndOrderFront(nil)
            return
        }

        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 144, height: 144)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Drawstate"
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .documentWindow
        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: DrawstateWelcomeView(appIcon: icon) { [weak window] in
                UserDefaults.standard.set(true, forKey: "hasCompletedWelcome")
                window?.close()
            }
        )
        window.center()
        welcomeWindow = window
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            settingsWindow = nil
            scheduleMemoryRelief()
        } else if window === welcomeWindow {
            UserDefaults.standard.set(true, forKey: "hasCompletedWelcome")
            welcomeWindow = nil
            scheduleMemoryRelief()
        }
    }
}
