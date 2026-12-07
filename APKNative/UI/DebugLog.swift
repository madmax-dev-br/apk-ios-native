import Foundation

/// Keeps the app's console (stdout and stderr: `[vm]` traces, System.out, android.util.Log, FALHA reports) in memory,
/// so the debug panel can show and share it on a device with no Xcode attached. The output still reaches the
/// original console, and is also written to Documents/Logs/console.log (Files › No meu iPhone › APK Native), so a
/// run that froze can still be read after the app is closed: the next launch keeps it as console-anterior.log.
final class DebugLog: @unchecked Sendable {
    static let shared = DebugLog()

    private let lock = NSLock()
    private var buffer = Data()
    private let limit = 1_500_000          // bytes kept (the newest)
    private var started = false
    private var original: Int32 = -1
    private let startedAt = Date()
    private var file: FileHandle?

    static var logsDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var currentFile: URL { logsDir.appendingPathComponent("console.log") }
    static var previousFile: URL { logsDir.appendingPathComponent("console-anterior.log") }

    /// The log of the previous run, if there is one.
    var previousRun: String? { try? String(contentsOf: DebugLog.previousFile, encoding: .utf8) }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        let fm = FileManager.default
        try? fm.removeItem(at: DebugLog.previousFile)
        try? fm.moveItem(at: DebugLog.currentFile, to: DebugLog.previousFile)
        fm.createFile(atPath: DebugLog.currentFile.path, contents: nil)
        file = try? FileHandle(forWritingTo: DebugLog.currentFile)
        setvbuf(stdout, nil, _IOLBF, 0)   // line by line, so a hang still leaves the last lines
        original = dup(STDOUT_FILENO)
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return }
        dup2(fds[1], STDOUT_FILENO)
        dup2(fds[1], STDERR_FILENO)
        close(fds[1])
        let reader = fds[0], echo = original
        Thread.detachNewThread { [weak self] in
            var chunk = [UInt8](repeating: 0, count: 16384)
            while true {
                let n = read(reader, &chunk, chunk.count)
                if n <= 0 { break }
                if echo >= 0 { _ = chunk.withUnsafeBytes { write(echo, $0.baseAddress, n) } }
                self?.append(chunk, n)
            }
        }
    }

    private func append(_ bytes: [UInt8], _ n: Int) {
        lock.lock(); defer { lock.unlock() }
        buffer.append(contentsOf: bytes[0..<n])
        if buffer.count > limit { buffer.removeFirst(buffer.count - limit * 3 / 4) }
        if let f = file {
            f.write(Data(bytes[0..<n]))
            if f.offsetInFile > 20_000_000 { file = nil; try? f.close() }   // stops growing past 20 MB
        }
    }

    /// Notes in the log when the main thread stops answering (a frozen app cannot open the debug panel, but the
    /// note lands in console.log).
    func startWatchdog(holder: @escaping () -> String?) {
        Thread.detachNewThread {
            var reported = false
            while true {
                let s = DispatchSemaphore(value: 0)
                let t0 = Date()
                DispatchQueue.main.async { s.signal() }
                if s.wait(timeout: .now() + 5) == .timedOut {
                    if !reported {
                        reported = true
                        print("[watchdog] a thread principal não responde há 5 s; lock da VM com: \(holder() ?? "ninguém")")
                    }
                    s.wait()
                    print(String(format: "[watchdog] a thread principal voltou após %.1f s", Date().timeIntervalSince(t0)))
                    reported = false
                }
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    /// The captured console, oldest first.
    var text: String {
        fflush(stdout)
        lock.lock(); defer { lock.unlock() }
        return String(decoding: buffer, as: UTF8.self)
    }

    var uptime: TimeInterval { Date().timeIntervalSince(startedAt) }
}
