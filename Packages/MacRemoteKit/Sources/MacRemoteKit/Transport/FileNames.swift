import Foundation

public enum FileNames {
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
