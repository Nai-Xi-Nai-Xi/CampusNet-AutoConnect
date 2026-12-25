import Darwin
import Foundation

public struct AppPaths {
    public let home: URL
    public let supportDirectory: URL
    public let defaultConfig: URL
    public let installedExecutable: URL
    public let launchAgent: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        supportDirectory = home.appendingPathComponent("Library/Application Support/CampusNet-AutoConnect", isDirectory: true)
        defaultConfig = supportDirectory.appendingPathComponent("config.json")
        installedExecutable = supportDirectory.appendingPathComponent("bin/campusnet")
        launchAgent = home.appendingPathComponent("Library/LaunchAgents/io.github.campusnet.autoconnect.plist")
    }
}

public final class LaunchAgentInstaller {
    public static let label = "io.github.campusnet.autoconnect"
    private let paths: AppPaths
    private let commands: CommandExecuting

    public init(paths: AppPaths = AppPaths(), commands: CommandExecuting = SystemCommandRunner()) {
        self.paths = paths
        self.commands = commands
    }

    public func install(configSource: URL, executableSource: URL) throws -> URL {
        let config = try ConfigLoader.load(from: configSource)
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: paths.supportDirectory, withIntermediateDirectories: true)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.supportDirectory.path)
            let binDirectory = paths.installedExecutable.deletingLastPathComponent()
            try fileManager.createDirectory(at: binDirectory, withIntermediateDirectories: true)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binDirectory.path)

            let source = executableSource.standardizedFileURL.resolvingSymlinksInPath()
            let destination = paths.installedExecutable.standardizedFileURL
            if source.path != destination.path {
                let staged = binDirectory.appendingPathComponent("campusnet.new")
                try? fileManager.removeItem(at: staged)
                try fileManager.copyItem(at: source, to: staged)
                try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
                if fileManager.fileExists(atPath: destination.path) {
                    _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
                } else {
                    try fileManager.moveItem(at: staged, to: destination)
                }
            } else {
                try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
            }
            try ConfigLoader.save(config, to: paths.defaultConfig)
        } catch let error as CampusNetError {
            throw error
        } catch {
            throw CampusNetError.installFailed("复制程序和配置失败：\(error.localizedDescription)")
        }

        let plistData = try Self.makePlistData(
            executable: paths.installedExecutable,
            config: paths.defaultConfig
        )
        let previousPlist = try? Data(contentsOf: paths.launchAgent)
        let plistDirectory = paths.launchAgent.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: plistDirectory, withIntermediateDirectories: true)
            try plistData.write(to: paths.launchAgent, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: paths.launchAgent.path)
        } catch {
            throw CampusNetError.installFailed("无法写入登录启动项。")
        }

        let domain = "gui/\(getuid())"
        _ = try? commands.run(
            executable: "/bin/launchctl",
            arguments: ["bootout", "\(domain)/\(Self.label)"],
            timeout: 10,
            currentDirectory: nil
        )
        let bootstrap = try commands.run(
            executable: "/bin/launchctl",
            arguments: ["bootstrap", domain, paths.launchAgent.path],
            timeout: 20,
            currentDirectory: nil
        )
        guard bootstrap.status == 0 else {
            if let previousPlist = previousPlist {
                try? previousPlist.write(to: paths.launchAgent, options: .atomic)
                _ = try? commands.run(
                    executable: "/bin/launchctl",
                    arguments: ["bootstrap", domain, paths.launchAgent.path],
                    timeout: 20,
                    currentDirectory: nil
                )
            } else {
                try? fileManager.removeItem(at: paths.launchAgent)
            }
            throw CampusNetError.installFailed("launchctl 未能加载登录启动项。")
        }
        return paths.launchAgent
    }

    public func uninstall() throws {
        let fileManager = FileManager.default
        _ = try? commands.run(
            executable: "/bin/launchctl",
            arguments: ["bootout", "gui/\(getuid())/\(Self.label)"],
            timeout: 10,
            currentDirectory: nil
        )
        if fileManager.fileExists(atPath: paths.launchAgent.path) {
            do {
                try fileManager.removeItem(at: paths.launchAgent)
            } catch {
                throw CampusNetError.installFailed("无法移除登录启动项。")
            }
        }
    }

    public func isLoaded() -> Bool {
        guard let output = try? commands.run(
            executable: "/bin/launchctl",
            arguments: ["print", "gui/\(getuid())/\(Self.label)"],
            timeout: 8,
            currentDirectory: nil
        ) else { return false }
        return output.status == 0
    }

    public static func makePlistData(executable: URL, config: URL) throws -> Data {
        let propertyList: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable.path, "run", "--config", config.path],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Background",
            "ThrottleInterval": 30,
            "WorkingDirectory": config.deletingLastPathComponent().path
        ]
        do {
            return try PropertyListSerialization.data(
                fromPropertyList: propertyList,
                format: .xml,
                options: 0
            )
        } catch {
            throw CampusNetError.installFailed("无法生成登录启动项。")
        }
    }
}
