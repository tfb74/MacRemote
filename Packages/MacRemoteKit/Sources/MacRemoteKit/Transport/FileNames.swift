import Foundation

public enum FileNames {
    /// A file name offered by the peer, never trusted as a path; empty names get a localized placeholder.
    public static func safeIncomingName(_ name: String) -> String {
        // Bidi overrides and invisible characters (category Cf) could disguise the extension:
        // "invoice\u{202E}fdp.exe" would show as "invoiceexe.pdf". Control characters go too.
        let visible = String(String.UnicodeScalarView(name.unicodeScalars.filter {
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .control
        }))
        let safe = (visible as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "_")
        return safe.isEmpty ? String(localized: "File", bundle: KitLocalization.bundle,
                                     comment: "Placeholder name for a received file without a name.") : safe
    }

    /// Moves `source` into `folder` as `name`, adding " 2", " 3", … instead of overwriting.
    public static func moveUnique(_ source: URL, into folder: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var target = folder.appendingPathComponent(name)
        var counter = 2
        while FileManager.default.fileExists(atPath: target.path) {
            let candidate = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            target = folder.appendingPathComponent(candidate)
            counter += 1
        }
        try FileManager.default.moveItem(at: source, to: target)
        try? FileManager.default.removeItem(at: source.deletingLastPathComponent())
        return target
    }
}
