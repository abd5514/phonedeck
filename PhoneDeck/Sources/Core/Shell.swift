import Foundation

/// Runs command-line tools (adb, ios, xcrun) from the GUI app.
///
/// GUI apps don't get the PATH from your shell profile, so each tool's
/// full path is looked up once through a login shell and cached.
enum Shell {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
        var ok: Bool { status == 0 }
    }

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    /// Full path of a tool such as "adb" or "ios", or nil if it isn't installed.
    static func which(_ tool: String) -> String? {
        lock.lock()
        if let hit = cache[tool] { lock.unlock(); return hit }
        lock.unlock()
        // Common install places first: no shell, so nothing can hang or ask for permission.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["/usr/bin", "/bin", "/opt/homebrew/bin", "/usr/local/bin",
                    home + "/Library/Android/sdk/platform-tools", home + "/Library/Android/sdk/emulator"]
        var path = dirs.map { $0 + "/" + tool }.first { FileManager.default.isExecutableFile(atPath: $0) }
        if path == nil {
            // Else ask a login shell (it knows the PATH from your profile), for at most 10 s.
            let found = runSync("/bin/zsh", ["-lic", "command -v \(tool)"], timeout: 10).stdout
                .split(separator: "\n").last.map(String.init)?
                .trimmingCharacters(in: .whitespaces)
            if let found, found.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: found) { path = found }
            else { AppLog.write("shell", "could not find \(tool) (login shell gave no path)") }
        }
        guard let path else { return nil }
        lock.lock(); cache[tool] = path; lock.unlock()
        return path
    }

    /// Runs a tool by name (looked up with `which`) and waits for it to finish.
    static func run(_ tool: String, _ args: [String]) async -> Result {
        await Task.detached {
            guard let path = which(tool) else {
                return Result(status: 127, stdout: "", stderr: "\(tool) not found")
            }
            return runSync(path, args)
        }.value
    }

    /// Like `run`, but keeps stdout as bytes (e.g. a PNG from `adb exec-out screencap -p`).
    static func runData(_ tool: String, _ args: [String]) async -> (status: Int32, data: Data, stderr: String) {
        await Task.detached { runDataSync(tool, args) }.value
    }

    private static func runDataSync(_ tool: String, _ args: [String]) -> (status: Int32, data: Data, stderr: String) {
        guard let path = which(tool) else { return (127, Data(), "\(tool) not found") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, Data(), error.localizedDescription) }
        // Read stderr on another thread so neither pipe can fill up and block the tool.
        var errData = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        process.waitUntilExit()
        return (process.terminationStatus, data, String(decoding: errData, as: UTF8.self))
    }

    /// Starts a long-running tool (e.g. the scrcpy server via `adb shell`) and
    /// returns right away. Each output line is passed to `onLine` on a background queue.
    /// Call from a background thread: the first lookup of the tool's path runs a shell.
    static func start(_ tool: String, _ args: [String], environment: [String: String] = [:],
                      onLine: @escaping (String) -> Void,
                      onExit: @escaping (Int32) -> Void) throws -> Process {
        guard let path = which(tool) else {
            throw NSError(domain: "Shell", code: 127,
                          userInfo: [NSLocalizedDescriptionKey: "\(tool) not found"])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        var pending = ""
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            pending += String(decoding: chunk, as: UTF8.self)
            while let nl = pending.firstIndex(of: "\n") {
                onLine(String(pending[..<nl]))
                pending = String(pending[pending.index(after: nl)...])
            }
        }
        process.terminationHandler = { onExit($0.terminationStatus) }
        try process.run()
        return process
    }

    static func runSync(_ executable: String, _ args: [String], timeout: TimeInterval? = nil) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            return Result(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
        // Read before waiting so a large output can't fill the pipe and block.
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus,
                      stdout: String(decoding: o, as: UTF8.self),
                      stderr: String(decoding: e, as: UTF8.self))
    }
}
