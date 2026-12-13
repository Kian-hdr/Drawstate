import AppKit

enum DrawstateMenuRuntimeTypography {
    private static let units = try! NSRegularExpression(pattern: #"(?<=\d)[hm]"#)

    static func style(_ title: NSAttributedString, runtime: String, font: NSFont) -> NSAttributedString {
        guard title.string.hasSuffix(runtime) else { return title }
        let length = (runtime as NSString).length
        let matches = units.matches(in: runtime, range: NSRange(location: 0, length: length))
        guard !matches.isEmpty else { return title }

        let styled = NSMutableAttributedString(attributedString: title)
        let offset = title.length - length
        let unitFont = NSFont.monospacedDigitSystemFont(ofSize: font.pointSize * 0.75, weight: .regular)
        for match in matches {
            let range = NSRange(location: offset + match.range.location, length: match.range.length)
            styled.addAttributes([.font: unitFont, .baselineOffset: font.pointSize * 0.11], range: range)
        }
        return styled
    }
}
