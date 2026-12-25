import Foundation

public struct ProcessOutput: Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String

    public init(status: Int32, stdout: String = "", stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol CommandExecuting {
    func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval?,
        currentDirectory: URL?
    ) throws -> ProcessOutput
}

private final class OutputCollector {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int

    init(limit: Int = 65_536) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = limit - data.count
        if remaining > 0 {
            data.append(chunk.prefix(remaining))
        }
    }

    func text() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

public struct SystemCommandRunner: CommandExecuting {
    public init() {}

    public func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval? = nil,
        currentDirectory: URL? = nil
    ) throws -> ProcessOutput {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw CampusNetError.missingFile("找不到可执行文件：\((executable as NSString).lastPathComponent)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let stdoutCollector = OutputCollector()
        let stderrCollector = OutputCollector()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stdoutCollector.append(data) }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stderrCollector.append(data) }
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw CampusNetError.commandFailed("无法启动 \((executable as NSString).lastPathComponent)。")
        }
        if let timeout = timeout {
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: min(0.1, max(0.01, deadline.timeIntervalSinceNow)))
            }
            if process.isRunning {
                process.terminate()
                Thread.sleep(forTimeInterval: 0.2)
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                throw CampusNetError.commandTimedOut("\((executable as NSString).lastPathComponent) 执行超时。")
            }
        } else {
            process.waitUntilExit()
        }
        Thread.sleep(forTimeInterval: 0.05)
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        if !stdoutData.isEmpty { stdoutCollector.append(stdoutData) }
        if !stderrData.isEmpty { stderrCollector.append(stderrData) }
        return ProcessOutput(status: process.terminationStatus, stdout: stdoutCollector.text(), stderr: stderrCollector.text())
    }
}
