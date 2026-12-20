import Foundation

/// Appends timestamped lines to ~/Library/Logs/PhoneDeck/PhoneDeck.log, so drops and
/// failures leave a record (the file is trimmed to its last ~2 MB at launch).
enum AppLog {
    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/PhoneDeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("PhoneDeck.log")
        if let data = try? Data(contentsOf: url), data.count > 2_000_000 {
            try? data.suffix(1_000_000).write(to: url)
        }
        return url
    }()

    private static let queue = DispatchQueue(label: "PhoneDeck.log")
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func write(_ tag: String, _ message: String) {
        let line = "\(formatter.string(from: Date())) [\(tag)] \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
