import Foundation

public protocol ConsoleWriting {
    func write(_ text: String)
}

public struct StandardConsole: ConsoleWriting {
    public init() {}
    public func write(_ text: String) {
        print(text)
    }
}

public typealias AuthenticatorProvider = (
    _ campus: CampusConfig,
    _ runtime: RuntimeConfig,
    _ interfaceName: String?,
    _ logger: EventLogging
) throws -> CampusAuthenticating

public final class Runner {
    private let configURL: URL
    private let wifi: WiFiControlling
    private let vpnStarter: VPNStarting
    private let sleeper: Sleeping
    private let console: ConsoleWriting
    private let verbose: Bool
    private let authenticatorProvider: AuthenticatorProvider?

    public init(
        configURL: URL,
        wifi: WiFiControlling = SystemWiFi(),
        vpnStarter: VPNStarting = SystemVPNService(),
        sleeper: Sleeping = ThreadSleeper(),
        console: ConsoleWriting = StandardConsole(),
        verbose: Bool = false,
        authenticatorProvider: AuthenticatorProvider? = nil
    ) {
        self.configURL = configURL
        self.wifi = wifi
        self.vpnStarter = vpnStarter
        self.sleeper = sleeper
        self.console = console
        self.verbose = verbose
        self.authenticatorProvider = authenticatorProvider
    }

    public func execute() -> Int32 {
        let config: AppConfig
        do {
            config = try ConfigLoader.load(from: configURL)
        } catch {
            reportFailure(error, logger: nil)
            return 1
        }
        let configDirectory = configURL.deletingLastPathComponent()
        let logURL = ConfigLoader.resolvePath(config.runtime.logPath, relativeTo: configDirectory)
        let logger = FileLogger(url: logURL)

        do {
            if config.runtime.startupDelaySeconds > 0 {
                sleeper.sleep(seconds: config.runtime.startupDelaySeconds)
            }
            if !config.campus.enabled {
                show("校园网自动连接未启用，本次不做任何操作。")
                return 0
            }

            let ssid = config.campus.ssid
            guard !ssid.isEmpty else {
                throw CampusNetError.invalidConfig("校园 Wi-Fi 名称不能为空。")
            }
            let interfaceName = config.campus.interfaceName.isEmpty
                ? try wifi.defaultInterfaceName()
                : config.campus.interfaceName
            var alreadyConnected = try wifi.currentSSID(interfaceName: interfaceName) == ssid
            var targetVisible = alreadyConnected
            if !targetVisible {
                show("正在查找校园 Wi-Fi：\(ssid)")
                targetVisible = try waitUntilVisible(
                    ssid: ssid,
                    interfaceName: interfaceName,
                    timeout: config.runtime.networkWaitSeconds,
                    alreadyConnected: alreadyConnected
                )
            }
            if !targetVisible {
                show("没有发现指定校园 Wi-Fi，本次不做任何操作。")
                return 0
            }

            logger.write("Run started.")
            if !alreadyConnected {
                try wifi.connect(to: ssid, interfaceName: interfaceName)
                alreadyConnected = waitUntilConnected(
                    ssid: ssid,
                    interfaceName: interfaceName,
                    timeout: config.runtime.ssidWaitSeconds
                )
            }
            guard alreadyConnected else {
                throw CampusNetError.wifiNotConnected
            }

            logger.write("Connected to campus Wi-Fi: \(ssid)")
            show("已连接校园 Wi-Fi，正在完成网页认证...")
            let authenticator: CampusAuthenticating
            if let provider = authenticatorProvider {
                authenticator = try provider(config.campus, config.runtime, interfaceName, logger)
            } else {
                authenticator = try AuthenticatorFactory.make(
                    campus: config.campus,
                    runtime: config.runtime,
                    transport: URLSessionTransport(),
                    networkInfo: SystemNetworkInfo(),
                    credentials: KeychainCredentialStore(),
                    interfaceName: interfaceName,
                    sleeper: sleeper,
                    logger: logger
                )
            }
            try authenticator.authenticate()

            guard try wifi.currentSSID(interfaceName: interfaceName) == ssid else {
                throw CampusNetError.wifiUnavailable("认证期间校园 Wi-Fi 已断开，已跳过 VPN。")
            }
            if config.vpn.enabled {
                show("校园网已确认，正在启动 \(config.vpn.adapter.rawValue)...")
                try vpnStarter.start(
                    vpn: config.vpn,
                    campus: config.campus,
                    configDirectory: configDirectory,
                    timeout: config.runtime.vpnWaitSeconds
                )
            }
            logger.write("Run completed.")
            show("本次连接流程已结束。")
            return 0
        } catch {
            logger.write("Run failed: \(error.localizedDescription)")
            reportFailure(error, logger: logger)
            return 1
        }
    }

    private func waitUntilVisible(
        ssid: String,
        interfaceName: String,
        timeout: TimeInterval,
        alreadyConnected: Bool
    ) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try wifi.currentSSID(interfaceName: interfaceName) == ssid
                || wifi.isVisible(ssid: ssid, interfaceName: interfaceName) {
                return true
            }
            sleeper.sleep(seconds: min(2, max(0, deadline.timeIntervalSinceNow)))
        }
        return false
    }

    private func waitUntilConnected(ssid: String, interfaceName: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (try? wifi.currentSSID(interfaceName: interfaceName)) == ssid {
                return true
            }
            sleeper.sleep(seconds: min(2, max(0, deadline.timeIntervalSinceNow)))
        }
        return false
    }

    private func show(_ text: String) {
        if verbose { console.write(text) }
    }

    private func reportFailure(_ error: Error, logger: FileLogger?) {
        if verbose {
            console.write("连接失败：\(error.localizedDescription)")
            if let logger = logger {
                console.write("日志位置：\(logger.url.path)")
            }
        }
    }
}
