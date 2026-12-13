import AppKit

@MainActor
enum DrawstatePopoverAnchor {
    static func rect(for button: NSButton, batteryWidth: CGFloat? = nil) -> NSRect {
        button.layoutSubtreeIfNeeded()
        // Anchor to the actual icon, not the center of the variable-width telemetry label.
        if button.image != nil, button.imagePosition != .noImage,
           let imageRect = button.cell?.imageRect(forBounds: button.bounds),
           !imageRect.isEmpty {
            // The charging/plug badge is appended to the battery image. Keep
            // the arrow on the battery, accounting for AppKit image scaling.
            if let batteryWidth, let image = button.image, image.size.width > 0 {
                var batteryRect = imageRect
                batteryRect.size.width *= min(1, max(0, batteryWidth / image.size.width))
                return batteryRect
            }
            return imageRect
        }
        return button.bounds
    }
}
