import AppKit
import Combine
import SwiftUI
import DrawstateCore

@MainActor
final class DrawstateAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = PowerMonitor()
    private let popoverLayout = DrawstatePopoverLayout()
    private var statusItem: NSStatusItem?
    private var menuBarButton: NSButton?
    private var menuBatteryImageWidth: CGFloat?
    private let runtimeSpinner = RuntimeSpinner()
    private var statusTitle: String?
    private let popover = NSPopover()
    private var popoverHost: NSHostingController<DrawstatePanel>?
    private var welcomeWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()
    private var transientIdentity: String?
    private var transientStartedAt = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.arguments.contains("--set-login-item-once=on") {
            do { try LaunchAtLoginManager.setEnabled(true) }
            catch { NSLog("Drawstate login item could not be enabled: %@", error.localizedDescription) }
        }
        configureStatusItem()
        DispatchQueue.main.async { [weak self] in self?.hidePlaceholderWindow() }
        NotificationCenter.default.publisher(for: .drawstateShowWelcome)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.showWelcomeWindow() }
            .store(in: &cancellables)
        monitor.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateStatusItem() }
            }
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
        if popover.isShown { popover.performClose(nil) }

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
        runtimeSpinner.style = .spinning
        runtimeSpinner.controlSize = .small
        runtimeSpinner.isIndeterminate = true
        runtimeSpinner.isDisplayedWhenStopped = false
        runtimeSpinner.isHidden = true
        runtimeSpinner.setAccessibilityElement(false)
        runtimeSpinner.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(runtimeSpinner)
        NSLayoutConstraint.activate([
            runtimeSpinner.widthAnchor.constraint(equalToConstant: 14),
            runtimeSpinner.heightAnchor.constraint(equalTo: runtimeSpinner.widthAnchor),
            runtimeSpinner.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            runtimeSpinner.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -6)
        ])
        button.postsFrameChangedNotifications = true
        button.postsBoundsChangedNotifications = true
        NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: button)
            .merge(with: NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: button))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updatePopoverAnchor() }
            .store(in: &cancellables)
        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(
            rootView: DrawstatePanel(monitor: monitor, layout: popoverLayout) { [weak self] in
                self?.showSettings()
            }
        )
        // Keep native sizing in sync as dashboard cards change.
        host.sizingOptions.insert(.preferredContentSize)
        popoverHost = host
        popover.contentViewController = host
        updateStatusItem()
    }

    @objc private func togglePopover(_ sender: NSButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            let presentationScreen = sender.window?.screen ?? NSScreen.main
            popoverLayout.update(for: presentationScreen)
            if let host = popoverHost {
                DrawstatePopoverSizing.prepare(popover, host: host, width: popoverLayout.width)
            }
            popover.show(relativeTo: DrawstatePopoverAnchor.rect(for: sender, batteryWidth: menuBatteryImageWidth), of: sender, preferredEdge: .minY)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.popover.contentViewController?.view.window?.makeFirstResponder(nil)
            }
        }
    }

    private func updatePopoverAnchor() {
        guard popover.isShown, let button = menuBarButton else { return }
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

        var parts: [String] = []
        if showPercentage && !shouldEmbed {
            parts.append(PowerFormatting.percent(monitor.sample.batteryPercent))
        }
        if showWattage {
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
        let showsSpinner = showRuntime && monitor.isRuntimePending
        let runtimeText = showRuntime && !showsSpinner
            ? runtimeMenuText(compact: compact, hideTemporary: hideTemporary) : nil
        if let runtimeText { parts.append(runtimeText) }

        menuBatteryImageWidth = nil
        if showIcon || (parts.isEmpty && !showsSpinner) {
            if shouldEmbed,
               let percentage = PowerFormatting.roundedPercent(monitor.sample.batteryPercent) {
                button.image = DrawstateMenuIconFactory.batteryPercentageImage(percentage)
                button.image?.isTemplate = false
            } else {
                let symbol = NSImage(
                    systemSymbolName: fallbackSymbol,
                    accessibilityDescription: "Drawstate battery"
                )
                button.image = symbol?.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
                )
                button.image?.isTemplate = true
            }
            if let battery = button.image {
                menuBatteryImageWidth = battery.size.width
                button.image = DrawstateMenuIconFactory.addingPowerStatus(powerStatus, to: battery)
            }
        } else {
            button.image = nil
        }
        let title = parts.joined(separator: " ")
        if statusTitle != title || runtimeSpinner.isHidden == showsSpinner {
            statusTitle = title
            button.title = title
            if showsSpinner {
                button.attributedTitle = RuntimeSpinner.reservingSpace(in: button.attributedTitle)
                runtimeSpinner.isHidden = false
                runtimeSpinner.startAnimation(nil)
            } else {
                runtimeSpinner.stopAnimation(nil)
                runtimeSpinner.isHidden = true
                if let runtimeText, let font = button.font {
                    button.attributedTitle = DrawstateMenuRuntimeTypography.style(
                        button.attributedTitle, runtime: runtimeText, font: font
                    )
                }
            }
        }
        button.imagePosition = button.image == nil
            ? .noImage
            : (title.isEmpty && !showsSpinner ? .imageOnly : .imageLeading)
        statusItem?.length = NSStatusItem.variableLength
        var accessibleParts = ["Drawstate", powerStatus.description]
        if shouldEmbed { accessibleParts.append(PowerFormatting.percent(monitor.sample.batteryPercent)) }
        accessibleParts.append(contentsOf: parts)
        if showsSpinner { accessibleParts.append("Estimating battery runtime") }
        button.toolTip = accessibleParts.joined(separator: ", ")
        button.setAccessibilityLabel(button.toolTip)
        // Status-item width is laid out by macOS after its image/title changes.
        DispatchQueue.main.async { [weak self] in self?.updatePopoverAnchor() }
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
        if monitor.sample.state == .full { return "Full" }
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
        }
        if let temporary {
            return !hideTemporary || PowerFormatting.temporaryStatusIsVisible(
                since: transientStartedAt,
                now: Date()
            )
                ? temporary : nil
        }
        return compact ? PowerFormatting.compactRuntime(monitor.runtime) : PowerFormatting.runtime(monitor.runtime)
    }

    func showWelcomeWindow() {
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
        } else if window === welcomeWindow {
            UserDefaults.standard.set(true, forKey: "hasCompletedWelcome")
            welcomeWindow = nil
        }
    }
}

/// Leaves the entire status button clickable, including the spinner.
final class RuntimeSpinner: NSProgressIndicator {
    private static let emptyTitleSpacer = spacer(width: 14)
    private static let textTitleSpacer = spacer(width: 19)

    static func reservingSpace(in title: NSAttributedString) -> NSAttributedString {
        let paddedTitle = NSMutableAttributedString(attributedString: title)
        paddedTitle.append(title.length == 0 ? emptyTitleSpacer : textTitleSpacer)
        return paddedTitle
    }

    private static func spacer(width: CGFloat) -> NSAttributedString {
        let size = NSSize(width: width, height: 1)
        let attachment = NSTextAttachment()
        // The native button cell collapses attachments that lack an image.
        attachment.image = NSImage(size: size, flipped: false) { _ in true }
        attachment.bounds = NSRect(origin: .zero, size: size)
        return NSAttributedString(attachment: attachment)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
