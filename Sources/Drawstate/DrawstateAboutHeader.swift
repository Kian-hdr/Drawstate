import AppKit
import SwiftUI

struct DrawstateAboutHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(nsImage: icon(for: colorScheme))
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Drawstate")
                    .font(.title2.weight(.semibold))
                if let versionLabel {
                    Text(versionLabel)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 4)
    }

    var versionLabel: String? {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let version, let build { return "Version \(version) (\(build))" }
        if let version { return "Version \(version)" }
        return build.map { "Build \($0)" }
    }

    func icon(for colorScheme: ColorScheme) -> NSImage {
        let appearance = colorScheme == .dark ? "Dark" : "Light"
        if let url = bundle.url(forResource: "AboutIcon-\(appearance)", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        return NSWorkspace.shared.icon(forFile: bundle.bundlePath)
    }
}
