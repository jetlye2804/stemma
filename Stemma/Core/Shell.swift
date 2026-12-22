import Foundation

/// Runs external tools (git, gh) off the main thread.
/// GUI apps launch with a minimal PATH, so we resolve tools from common locations and extend PATH
/// for child processes (git hooks such as husky need node, the gh credential helper needs gh).
nonisolated enum Shell {
    struct Result: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
        var out: String { String(decoding: stdout, as: UTF8.self) }
        var err: String { String(decoding: stderr, as: UTF8.self) }
    }

    #if DEBUG
    static let perfLog = ProcessInfo.processInfo.environment["AG_PERF"] != nil
    #endif
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    static func which(_ tool: String) -> String? {
        searchPaths.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let path = env["PATH"] ?? ""
        env["PATH"] = (searchPaths + [path]).joined(separator: ":")
        env["GIT_TERMINAL_PROMPT"] = "0"   // never hang waiting for a password prompt
        env["GIT_OPTIONAL_LOCKS"] = "0"    // background status refreshes must not take index.lock
        env["GIT_EDITOR"] = "true"         // accept default messages (merge, rebase --continue, revert)
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        return env
    }

    /// Runs `executable args` and collects output. `onStderrLine` streams stderr (git progress output).
    /// Never throws on non-zero exit; check `status`. Throws if the process cannot be launched, or
    /// `CancellationError` if the calling Task is cancelled (the process is terminated).
    @concurrent static func run(
        _ executable: String,
        _ args: [String],
        cwd: URL? = nil,
        env extra: [String: String] = [:],
        stdin: Data? = nil,
        onStderrLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.currentDirectoryURL = cwd
        p.environment = environment.merging(extra) { $1 }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let inPipe = Pipe()
        p.standardInput = stdin == nil ? FileHandle.nullDevice : inPipe

        #if DEBUG
        let perfStart = CFAbsoluteTimeGetCurrent()
        defer { if Shell.perfLog { FileHandle.standardError.write(Data(String(format: "PERF %.3f %@ %@\n", CFAbsoluteTimeGetCurrent() - perfStart, cwd?.lastPathComponent ?? "-", args.dropFirst(args.first == "-c" ? 4 : 0).prefix(2).joined(separator: " ")).utf8)) } }
        #endif
        let exit = ExitSignal()
        p.terminationHandler = { _ in exit.fire() }   // set before run(); waitUntilExit() can miss fast exits
        try p.run()
        if let stdin {
            DispatchQueue.global().async {   // write off-thread so a large stdin can't deadlock against output
                inPipe.fileHandleForWriting.write(stdin)
                try? inPipe.fileHandleForWriting.close()
            }
        }
        // Blocking reads on dispatch threads (not the cooperative pool). readabilityHandler is avoided:
        // it does not reliably deliver EOF.
        // Cancelling the calling Task terminates the process (e.g. Cancel during clone) and throws CancellationError.
        let (o, e) = await withTaskCancellationHandler {
            async let stdoutData = readToEnd(out.fileHandleForReading, onLine: nil)
            async let stderrData = readToEnd(err.fileHandleForReading, onLine: onStderrLine)
            let result = await (stdoutData, stderrData)
            await exit.wait()
            return result
        } onCancel: {
            p.terminate()
        }
        try Task.checkCancellation()
        return Result(status: p.terminationStatus, stdout: o, stderr: e)
    }

    private static func readToEnd(_ h: FileHandle, onLine: (@Sendable (String) -> Void)?) async -> Data {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                guard let onLine else { return c.resume(returning: h.readDataToEndOfFile()) }
                var all = Data()
                while case let chunk = h.availableData, !chunk.isEmpty {
                    all.append(chunk)
                    // git progress redraws lines with \r
                    String(decoding: chunk, as: UTF8.self)
                        .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                        .forEach { onLine(String($0)) }
                }
                c.resume(returning: all)
            }
        }
    }
}

/// One-shot signal: `wait()` returns once `fire()` has been called (before or after).
nonisolated private final class ExitSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiter: CheckedContinuation<Void, Never>?

    func fire() {
        let w: CheckedContinuation<Void, Never>? = lock.withLock { fired = true; defer { waiter = nil }; return waiter }
        w?.resume()
    }

    func wait() async {
        await withCheckedContinuation { c in
            let done: Bool = lock.withLock { if fired { return true }; waiter = c; return false }
            if done { c.resume() }
        }
    }
}
