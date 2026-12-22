import AppKit
import QuartzCore
import SwiftUI

final class RuntimeLoadingDots: NSView {
    static let size = NSSize(width: 18, height: 8)
    private static let dotDiameter: CGFloat = 3
    private static let dotSpacing: CGFloat = 5
    private static let duration: CFTimeInterval = 1.35
    private static let phaseOffsets: [CFTimeInterval] = [0, 1.19, 1.03]
    private static let soloSpacer = spacer(width: size.width + 4)
    private static let textSpacer = spacer(width: size.width + 7)

    private let dotGroup = CALayer()
    private let dots = (0..<3).map { _ in CALayer() }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        dotGroup.bounds = CGRect(origin: .zero, size: Self.size)
        dotGroup.position = CGPoint(x: bounds.midX, y: bounds.midY)
        layer?.addSublayer(dotGroup)
        for (index, dot) in dots.enumerated() {
            dot.bounds = CGRect(x: 0, y: 0, width: Self.dotDiameter, height: Self.dotDiameter)
            dot.position = CGPoint(x: Self.size.width / 2 + CGFloat(index - 1) * Self.dotSpacing,
                                   y: Self.size.height / 2)
            dot.cornerRadius = Self.dotDiameter / 2
            dotGroup.addSublayer(dot)
        }
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotGroup.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func install(in button: NSStatusBarButton) {
        isHidden = true
        setAccessibilityElement(false)
        button.addSubview(self)
    }

    func position(in button: NSButton, groupedWithBattery: Bool) {
        let center: CGPoint
        if groupedWithBattery, let image = button.image,
           let imageRect = button.cell?.imageRect(forBounds: button.bounds), !imageRect.isEmpty {
            let iconScale = imageRect.width / image.size.width
            center = CGPoint(x: imageRect.maxX - Self.size.width * iconScale / 2, y: imageRect.midY)
        } else {
            center = CGPoint(x: button.bounds.maxX - 6 - Self.size.width / 2, y: button.bounds.midY)
        }
        let newFrame = NSRect(x: center.x - Self.size.width / 2, y: center.y - Self.size.height / 2,
                              width: Self.size.width, height: Self.size.height)
        if frame != newFrame { frame = newFrame }
    }

    func setLoading(_ loading: Bool, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        if isHidden == loading { isHidden = !loading }
        guard loading, !reduceMotion else {
            guard dots.first?.animation(forKey: "fade") != nil else { return }
            for dot in dots { dot.removeAnimation(forKey: "fade") }
            return
        }
        guard dots.first?.animation(forKey: "fade") == nil else { return }
        let start = CACurrentMediaTime()
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        for (dot, phaseOffset) in zip(dots, Self.phaseOffsets) {
            let animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.values = [NSNumber(value: 0.3), NSNumber(value: 1.0), NSNumber(value: 0.3)]
            animation.keyTimes = [0, 0.45, 1]
            animation.timingFunctions = [ease, ease]
            animation.beginTime = dot.convertTime(start, from: nil) - phaseOffset
            animation.duration = Self.duration
            animation.repeatCount = .infinity
            dot.add(animation, forKey: "fade")
        }
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let color = NSColor.labelColor.cgColor
            for dot in dots { dot.backgroundColor = color }
            CATransaction.commit()
        }
    }

    static func reservingSpace(beside image: NSImage) -> NSImage {
        let size = NSSize(width: image.size.width + Self.size.width, height: image.size.height)
        let paddedImage = NSImage(size: size, flipped: false) { _ in
            image.draw(in: NSRect(origin: .zero, size: image.size))
            return true
        }
        paddedImage.isTemplate = image.isTemplate
        paddedImage.accessibilityDescription = image.accessibilityDescription
        return paddedImage
    }

    static func reservingSpace(in title: NSAttributedString) -> NSAttributedString {
        let paddedTitle = NSMutableAttributedString(attributedString: title)
        paddedTitle.append(title.length == 0 ? soloSpacer : textSpacer)
        return paddedTitle
    }

    private static func spacer(width: CGFloat) -> NSAttributedString {
        let size = NSSize(width: width, height: 1)
        let attachment = NSTextAttachment()
        // A clear image gives the native button cell a stable width for the dots.
        attachment.image = NSImage(size: size, flipped: false) { _ in true }
        attachment.bounds = NSRect(origin: .zero, size: size)
        return NSAttributedString(attachment: attachment)
    }

    // Forward input to the underlying status button.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct RuntimeLoadingDotsRepresentable: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> RuntimeLoadingDots { RuntimeLoadingDots() }

    func updateNSView(_ view: RuntimeLoadingDots, context: Context) {
        view.setLoading(true, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ nsView: RuntimeLoadingDots, coordinator: ()) {
        nsView.setLoading(false)
    }
}
