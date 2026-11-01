import Foundation

/// Names the other side chooses (device and Mac names) end up in dialogs, the session badge,
/// notifications and the security log. They must not carry line breaks, invisible or
/// direction-changing characters, or whole sentences that read like instructions (D27).
public enum DisplayName {
    public static let maxLength = 40

    public static func sanitized(_ name: String) -> String {
        let visible = name.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned:
                return " "
            default:
                return Character(scalar)
            }
        }
        let collapsed = String(visible).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let short = collapsed.count > maxLength ? String(collapsed.prefix(maxLength - 1)) + "…" : collapsed
        return short.isEmpty ? "?" : short
    }
}
