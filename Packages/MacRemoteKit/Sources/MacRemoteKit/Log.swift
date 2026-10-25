import os

/// Unified logging. Read with: /usr/bin/log stream --predicate 'subsystem == "com.felixbaumann.macremote"'
/// (`log` alone is a zsh builtin).
public enum Log {
    public static let subsystem = "com.felixbaumann.macremote"

    public static let peer = Logger(subsystem: subsystem, category: "peer")
    public static let signaling = Logger(subsystem: subsystem, category: "signaling")
    public static let session = Logger(subsystem: subsystem, category: "session")
    public static let capture = Logger(subsystem: subsystem, category: "capture")
}
