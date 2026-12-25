import Darwin
import Foundation

public protocol VPNStarting {
    func start(
        vpn: VPNConfig,
        campus: CampusConfig,
        configDirectory: URL,
        timeout: TimeInterval
    ) throws
}

public protocol PortChecking {
    func waitForTCP(host: String, port: Int, timeout: TimeInterval) -> Bool
}

public struct SocketPortChecker: PortChecking {
    public init() {}

    public func waitForTCP(host: String, port: Int, timeout: TimeInterval) -> Bool {
        guard port > 0, port <= 65_535 else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(UInt16(port).bigEndian)
            if host.withCString({ inet_pton(AF_INET, $0, &address.sin_addr) }) == 1 {
                let descriptor = socket(AF_INET, SOCK_STREAM, 0)
                if descriptor >= 0 {
                    let result = withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    close(descriptor)
                    if result == 0 { return true }
                }
            }
            if Date() >= deadline || timeout <= 0 { break }
            Thread.sleep(forTimeInterval: min(0.5, max(0.05, deadline.timeIntervalSinceNow)))
        } while Date() < deadline
        return false
    }
}

public protocol ProxyConfiguring {
    func serviceName(interfaceName: String?, configuredService: String) throws -> String
    func enableHTTPProxy(service: String, port: Int) throws
}

public final class MacOSProxyManager: ProxyConfiguring {
    private let commands: CommandExecuting

    public init(commands: CommandExecuting = SystemCommandRunner()) {
        self.commands = commands
    }

    public func serviceName(interfaceName: String?, configuredService: String) throws -> String {
        if !configuredService.isEmpty { return configuredService }
        let output = try commands.run(
            executable: "/usr/sbin/networksetup",
            arguments: ["-listnetworkserviceorder"],
            timeout: 8,
            currentDirectory: nil
        )
        guard output.status == 0 else {
            throw CampusNetError.commandFailed("无法读取 macOS 网络服务列表。")
        }
        let device = interfaceName?.isEmpty == false ? interfaceName! : "en0"
        let lines = output.stdout.components(separatedBy: .newlines)
        var candidate: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("("), !trimmed.hasPrefix("(Hardware Port:"),
               let close = trimmed.firstIndex(of: ")") {
                let value = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { candidate = value }
            } else if let candidate = candidate, trimmed.contains("Device: \(device))") {
                return candidate
            }
        }
        throw CampusNetError.commandFailed("找不到接口 \(device) 对应的 macOS 网络服务。请配置 campus.wifiService。")
    }

    public func enableHTTPProxy(service: String, port: Int) throws {
        guard (1...65_535).contains(port) else {
            throw CampusNetError.invalidConfig("Clash Verge 的本地代理端口无效。")
        }
        let previousWeb = try? snapshot(kind: "webproxy", service: service)
        let previousSecure = try? snapshot(kind: "securewebproxy", service: service)
        do {
            try setProxy(kind: "webproxy", service: service, port: port)
            try setProxy(kind: "securewebproxy", service: service, port: port)
        } catch {
            if let previousWeb { try? restore(kind: "webproxy", service: service, snapshot: previousWeb) }
            if let previousSecure { try? restore(kind: "securewebproxy", service: service, snapshot: previousSecure) }
            throw error
        }
    }

    private struct ProxySnapshot {
        var enabled: Bool
        var server: String
        var port: String
    }

    private func snapshot(kind: String, service: String) throws -> ProxySnapshot {
        let output = try commands.run(
            executable: "/usr/sbin/networksetup",
            arguments: ["-get\(kind)", service],
            timeout: 8,
            currentDirectory: nil
        )
        guard output.status == 0 else {
            throw CampusNetError.commandFailed("无法读取现有代理设置。")
        }
        func value(_ label: String) -> String {
            let prefix = "\(label):"
            return output.stdout.components(separatedBy: .newlines)
                .first(where: { $0.hasPrefix(prefix) })?
                .dropFirst(prefix.count)
                .trimmingCharacters(in: .whitespaces) ?? ""
        }
        return ProxySnapshot(enabled: value("Enabled") == "1", server: value("Server"), port: value("Port"))
    }

    private func setProxy(kind: String, service: String, port: Int) throws {
        let output = try commands.run(
            executable: "/usr/sbin/networksetup",
            arguments: ["-set\(kind)", service, "127.0.0.1", String(port)],
            timeout: 10,
            currentDirectory: nil
        )
        guard output.status == 0 else {
            throw CampusNetError.commandFailed("macOS 未允许修改系统代理；VPN 的本地端口未设为系统代理。")
        }
    }

    private func restore(kind: String, service: String, snapshot: ProxySnapshot) throws {
        if !snapshot.server.isEmpty, !snapshot.port.isEmpty {
            _ = try commands.run(
                executable: "/usr/sbin/networksetup",
                arguments: ["-set\(kind)", service, snapshot.server, snapshot.port],
                timeout: 10,
                currentDirectory: nil
            )
        }
        let state = snapshot.enabled ? "on" : "off"
        _ = try commands.run(
            executable: "/usr/sbin/networksetup",
            arguments: ["-set\(kind)state", service, state],
            timeout: 10,
            currentDirectory: nil
        )
    }
}

public final class SystemVPNService: VPNStarting {
    private let commands: CommandExecuting
    private let portChecker: PortChecking
    private let proxyManager: ProxyConfiguring
    private let sleeper: Sleeping
    private let logger: EventLogging

    public init(
        commands: CommandExecuting = SystemCommandRunner(),
        portChecker: PortChecking = SocketPortChecker(),
        proxyManager: ProxyConfiguring = MacOSProxyManager(),
        sleeper: Sleeping = ThreadSleeper(),
        logger: EventLogging = NullLogger()
    ) {
        self.commands = commands
        self.portChecker = portChecker
        self.proxyManager = proxyManager
        self.sleeper = sleeper
        self.logger = logger
    }

    public func start(
        vpn: VPNConfig,
        campus: CampusConfig,
        configDirectory: URL,
        timeout: TimeInterval
    ) throws {
        switch vpn.adapter {
        case .clashVerge:
            try startClash(vpn: vpn, campus: campus, configDirectory: configDirectory, timeout: timeout)
        case .openVPN:
            try startCommand(
                executable: vpn.openVPN.executable,
                candidates: ["/opt/homebrew/sbin/openvpn", "/usr/local/sbin/openvpn"],
                arguments: vpn.openVPN.arguments,
                profile: vpn.openVPN.profilePath,
                configDirectory: configDirectory,
                timeout: timeout,
                name: "OpenVPN"
            )
        case .tailscale:
            try startCommand(
                executable: vpn.tailscale.executable,
                candidates: [
                    "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
                    "/opt/homebrew/bin/tailscale",
                    "/usr/local/bin/tailscale"
                ],
                arguments: vpn.tailscale.arguments,
                profile: "",
                configDirectory: configDirectory,
                timeout: timeout,
                name: "Tailscale"
            )
        case .macOSVPN:
            try startNativeVPN(config: vpn.macOSVPN, timeout: timeout)
        case .custom:
            try startCustom(config: vpn.custom, configDirectory: configDirectory, timeout: timeout)
        }
    }

    private func startClash(vpn: VPNConfig, campus: CampusConfig, configDirectory: URL, timeout: TimeInterval) throws {
        let appURL = ConfigLoader.resolvePath(vpn.clashVerge.appPath, relativeTo: configDirectory)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw CampusNetError.missingFile("找不到 Clash Verge：\(appURL.path)")
        }
        let launched = try commands.run(
            executable: "/usr/bin/open",
            arguments: ["-g", "-a", appURL.path],
            timeout: 15,
            currentDirectory: nil
        )
        guard launched.status == 0 else {
            throw CampusNetError.commandFailed("无法启动 Clash Verge。")
        }
        if vpn.setSystemProxy {
            guard vpn.clashVerge.port > 0 else {
                throw CampusNetError.invalidConfig("启用系统代理前必须配置 Clash Verge 本地端口。")
            }
            guard portChecker.waitForTCP(host: "127.0.0.1", port: vpn.clashVerge.port, timeout: timeout) else {
                throw CampusNetError.commandFailed("Clash Verge 已启动，但本地代理端口尚未就绪；系统代理保持原状。")
            }
            let interfaceName = campus.interfaceName.isEmpty ? try SystemWiFi().defaultInterfaceName() : campus.interfaceName
            let service = try proxyManager.serviceName(interfaceName: interfaceName, configuredService: campus.wifiService)
            try proxyManager.enableHTTPProxy(service: service, port: vpn.clashVerge.port)
        }
        logger.write("Clash Verge adapter completed.")
    }

    private func startCommand(
        executable: String,
        candidates: [String],
        arguments: [String],
        profile: String,
        configDirectory: URL,
        timeout: TimeInterval,
        name: String
    ) throws {
        let resolvedExecutable = try resolveExecutable(executable, candidates: candidates, configDirectory: configDirectory)
        let resolvedProfile = profile.isEmpty ? "" : ConfigLoader.resolvePath(profile, relativeTo: configDirectory).path
        if !profile.isEmpty, !FileManager.default.fileExists(atPath: resolvedProfile) {
            throw CampusNetError.missingFile("\(name) 配置或策略文件不存在。")
        }
        let resolvedArguments = arguments.map {
            $0.replacingOccurrences(of: "{profile}", with: resolvedProfile)
                .replacingOccurrences(of: "{configDir}", with: configDirectory.path)
        }
        let output = try commands.run(
            executable: resolvedExecutable,
            arguments: resolvedArguments,
            timeout: timeout,
            currentDirectory: configDirectory
        )
        guard output.status == 0 else {
            throw CampusNetError.commandFailed("\(name) 返回退出码 \(output.status)。请检查客户端配置和权限。")
        }
        logger.write("\(name) adapter completed.")
    }

    private func startNativeVPN(config: MacOSVPNConfig, timeout: TimeInterval) throws {
        let service = config.serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !service.isEmpty else {
            throw CampusNetError.invalidConfig("macOS 自带 VPN 需要填写服务名称。")
        }
        let started = try commands.run(
            executable: "/usr/sbin/scutil",
            arguments: ["--nc", "start", service],
            timeout: 10,
            currentDirectory: nil
        )
        guard started.status == 0 else {
            throw CampusNetError.commandFailed("macOS 未能启动 VPN 服务“\(service)”。")
        }
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            sleeper.sleep(seconds: 0.5)
            let status = try commands.run(
                executable: "/usr/sbin/scutil",
                arguments: ["--nc", "status", service],
                timeout: 5,
                currentDirectory: nil
            )
            let firstLine = status.stdout.components(separatedBy: .newlines).first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if status.status == 0, firstLine == "Connected" {
                logger.write("macOS VPN adapter completed.")
                return
            }
        } while Date() < deadline
        throw CampusNetError.commandFailed("macOS VPN 服务未在限定时间内报告 Connected。")
    }

    private func startCustom(config: CustomCommandConfig, configDirectory: URL, timeout: TimeInterval) throws {
        guard !config.executable.isEmpty else {
            throw CampusNetError.invalidConfig("自定义 VPN 命令缺少可执行文件。")
        }
        let resolvedExecutable = try resolveExecutable(config.executable, candidates: [], configDirectory: configDirectory)
        let arguments = config.arguments.map {
            $0.replacingOccurrences(of: "{configDir}", with: configDirectory.path)
        }
        let output = try commands.run(
            executable: resolvedExecutable,
            arguments: arguments,
            timeout: timeout,
            currentDirectory: configDirectory
        )
        guard output.status == 0 else {
            throw CampusNetError.commandFailed("自定义 VPN 命令返回退出码 \(output.status)。")
        }
        logger.write("Custom VPN adapter completed.")
    }

    private func resolveExecutable(_ configured: String, candidates: [String], configDirectory: URL) throws -> String {
        var paths: [String] = []
        if !configured.isEmpty {
            paths.append(ConfigLoader.resolvePath(configured, relativeTo: configDirectory).path)
        }
        paths.append(contentsOf: candidates)
        for path in paths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        throw CampusNetError.missingFile("找不到 VPN 可执行文件。")
    }
}
