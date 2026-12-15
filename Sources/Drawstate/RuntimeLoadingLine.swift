import AppKit
import QuartzCore
import SwiftUI

final class RuntimeLoadingLine: NSView {
    static let size = NSSize(width: 18, height: 8)
    private static let lineHeight: CGFloat = 2
    private static let segmentWidth: CGFloat = 6
    private static let soloSpacer = spacer(width: size.width + 4)
    private static let textSpacer = spacer(width: size.width + 7)

    private let track = CALayer()
    private let segment = CALayer()

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        track.frame = CGRect(x: 0, y: 3, width: Self.size.width, height: Self.lineHeight)
        track.cornerRadius = Self.lineHeight / 2
        track.masksToBounds = true
        segment.bounds = CGRect(x: 0, y: 0, width: Self.segmentWidth, height: Self.lineHeight)
        segment.position = CGPoint(x: Self.size.width / 2, y: Self.lineHeight / 2)
        segment.cornerRadius = Self.lineHeight / 2
        layer?.addSublayer(track)
        track.addSublayer(segment)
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
        track.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func install(in button: NSStatusBarButton) {
        isHidden = true
        setAccessibilityElement(false)
        translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(self)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.size.width),
            heightAnchor.constraint(equalToConstant: Self.size.height),
            centerYAnchor.constraint(equalTo: button.centerYAnchor),
            trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -6)
        ])
    }

    func setLoading(_ loading: Bool, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        if isHidden == loading { isHidden = !loading }
        guard loading, !reduceMotion else {
            segment.removeAnimation(forKey: "slide")
            return
        }
        guard segment.animation(forKey: "slide") == nil else { return }
        let animation = CABasicAnimation(keyPath: "position.x")
        animation.fromValue = Self.segmentWidth / 2
        animation.toValue = Self.size.width - Self.segmentWidth / 2
        animation.beginTime = segment.convertTime(CACurrentMediaTime(), from: nil)
        animation.duration = 0.72
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        segment.add(animation, forKey: "slide")
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.backgroundColor = NSColor.labelColor.withAlphaComponent(0.22).cgColor
            segment.backgroundColor = NSColor.labelColor.withAlphaComponent(0.86).cgColor
            CATransaction.commit()
        }
    }

    static func reservingSpace(in title: NSAttributedString) -> NSAttributedString {
        let paddedTitle = NSMutableAttributedString(attributedString: title)
        paddedTitle.append(title.length == 0 ? soloSpacer : textSpacer)
        return paddedTitle
    }

    private static func spacer(width: CGFloat) -> NSAttributedString {
        let size = NSSize(width: width, height: 1)
        let attachment = NSTextAttachment()
        // A clear image gives the native button cell a stable width for the line.
        attachment.image = NSImage(size: size, flipped: false) { _ in true }
        attachment.bounds = NSRect(origin: .zero, size: size)
        return NSAttributedString(attachment: attachment)
    }

    // Forward input to the underlying status button.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct RuntimeLoadingLineRepresentable: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> RuntimeLoadingLine { RuntimeLoadingLine() }

    func updateNSView(_ view: RuntimeLoadingLine, context: Context) {
        view.setLoading(true, reduceMotion: reduceMotion)
    }
}
