import AppKit
import SwiftUI

@MainActor
enum DrawstatePopoverSizing {
    static func prepare<Content: View>(
        _ popover: NSPopover,
        host: NSHostingController<Content>,
        width: CGFloat
    ) {
        // A new hosting view has a zero frame. Measure before show(), otherwise
        // AppKit chooses an edge position for zero content and SwiftUI grows it
        // beyond that position later. Never translate the popover window itself.
        let measured = host.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude))
        let size = NSSize(width: width, height: ceil(measured.height))
        host.view.setFrameSize(size)
        host.preferredContentSize = size
        popover.contentSize = size
    }
}
