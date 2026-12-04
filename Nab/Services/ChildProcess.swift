import Foundation

/// A command-line tool run as a child process, with its arguments passed as an array so a
/// URL is never interpreted by a shell.
final class ChildProcess: @unchecked Sendable {
    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let lock = NSLock()
    private var interrupted = false
    private var exitStatus: Int32?
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []

    var standardOutput: FileHandle { outputPipe.fileHandleForReading }
    var standardError: FileHandle { errorPipe.fileHandleForReading }

    /// Whether the app stopped the process, as opposed to it failing on its own.
    var wasInterrupted: Bool { lock.withLock { interrupted } }

    init(executable: URL, arguments: [String], environment: [String: String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.standardInput = FileHandle.nullDevice

        process.terminationHandler = { [weak self] process in
            self?.didExit(with: process.terminationStatus)
        }
    }

    func run() throws {
        try process.run()
    }

    /// Waits until the process has exited and returns its status.
    ///
    /// Cancelling the waiting task doesn't end the wait early: there is no status until the
    /// process has really ended, and asking `Process` for one sooner raises an exception.
    /// Callers that are cancelled stop the process instead, and the wait ends when it exits.
    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let status: Int32? = lock.withLock {
                if let exitStatus { return exitStatus }
                exitWaiters.append(continuation)
                return nil
            }
            if let status { continuation.resume(returning: status) }
        }
    }

    private func didExit(with status: Int32) {
        let waiters = lock.withLock {
            exitStatus = status
            defer { exitWaiters = [] }
            return exitWaiters
        }
        for waiter in waiters { waiter.resume(returning: status) }
    }

    /// Sends SIGINT, which lets yt-dlp stop cleanly and keep partial files resumable.
    func interrupt() {
        lock.withLock { interrupted = true }
        if process.isRunning { process.interrupt() }
    }

    func terminate() {
        lock.withLock { interrupted = true }
        if process.isRunning { process.terminate() }
    }
}

extension FileHandle {
    /// The lines a child process writes to a pipe, as they arrive.
    ///
    /// `FileHandle.bytes` reads every handle through one shared reader, so a process that's
    /// quiet for a while (FFmpeg converting, a livestream between segments) would hold up the
    /// output of every other running download, and the end of it. Each handle here is read on
    /// its own as soon as data arrives. Lines end at `\n` or `\r`; empty lines are skipped.
    func lines() -> AsyncStream<String> {
        AsyncStream { continuation in
            let splitter = LineSplitter()
            readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    // End of file: the process closed its side of the pipe.
                    handle.readabilityHandler = nil
                    if let last = splitter.finish() { continuation.yield(last) }
                    continuation.finish()
                    return
                }
                for line in splitter.append(data) { continuation.yield(line) }
            }
            continuation.onTermination = { [weak self] _ in
                self?.readabilityHandler = nil
            }
        }
    }
}

/// Collects bytes until a line ends. A handle's readability handler runs one call at a time,
/// and the lock keeps that true even if a caller doesn't.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func append(_ data: Data) -> [String] {
        lock.withLock {
            pending.append(data)
            var lines: [String] = []
            while let end = pending.firstIndex(where: { $0 == UInt8(ascii: "\n") || $0 == UInt8(ascii: "\r") }) {
                let line = pending[pending.startIndex..<end]
                if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
                pending.removeSubrange(pending.startIndex...end)
            }
            return lines
        }
    }

    func finish() -> String? {
        lock.withLock {
            defer { pending = Data() }
            return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
        }
    }
}

struct ProcessResult: Sendable {
    let status: Int32
    let output: Data
    let errorOutput: String
}

enum ProcessRunner {
    /// Runs a tool to completion and collects everything it printed. Cancelling the calling
    /// task stops the tool.
    @concurrent
    static func run(_ executable: URL, arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        let child = ChildProcess(executable: executable, arguments: arguments, environment: environment)
        try child.run()
        return await withTaskCancellationHandler {
            // Read both pipes while waiting so a large report can't fill a pipe and stall the tool.
            let output = Task.detached { (try? child.standardOutput.readToEnd()) ?? Data() }
            let errors = Task.detached { (try? child.standardError.readToEnd()) ?? Data() }
            let status = await child.waitForExit()
            return ProcessResult(
                status: status,
                output: await output.value,
                errorOutput: String(decoding: await errors.value, as: UTF8.self)
            )
        } onCancel: {
            child.terminate()
        }
    }
}
