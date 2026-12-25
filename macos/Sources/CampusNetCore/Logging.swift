import Foundation

public final class FileLogger: EventLogging {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func write(_ message: String) {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        do {
            let directoryExisted = fileManager.fileExists(atPath: directory.path)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if !directoryExisted {
                try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let line = "\(formatter.string(from: Date())) \(message)\n"
            if !fileManager.fileExists(atPath: url.path) {
                fileManager.createFile(
                    atPath: url.path,
                    contents: Data(line.utf8),
                    attributes: [.posixPermissions: 0o600]
                )
                return
            }
            let handle = try FileHandle(forWritingTo: url)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(line.utf8))
            try handle.close()
        } catch {
            // Logging must not turn a successful campus connection into a failure.
        }
    }
}
