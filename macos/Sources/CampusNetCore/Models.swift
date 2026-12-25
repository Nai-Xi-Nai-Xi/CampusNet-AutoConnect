import Foundation

public enum AuthenticationAdapter: String, Codable {
    case srun = "SRun"
    case drcom = "Drcom"
    case ruijieQuickAuth = "RuijieQuickAuth"
}

public enum CampusLinkMode: String, Codable {
    case wifi = "WiFi"
    case ethernet = "Ethernet"
}

public enum PasswordEncoding: String, Codable {
    case plain = "Plain"
    case base64 = "Base64"
}

public enum VPNAdapter: String, Codable {
    case clashVerge = "ClashVerge"
    case openVPN = "OpenVPN"
    case tailscale = "Tailscale"
    case macOSVPN = "MacOSVpn"
    case custom = "Custom"
}

public struct DrcomConfig: Codable, Equatable {
    public var apiBase: String
    public var acIP: String
    public var accountPrefix: String
    public var passwordEncoding: PasswordEncoding

    public init(apiBase: String = "", acIP: String = "", accountPrefix: String = "", passwordEncoding: PasswordEncoding = .plain) {
        self.apiBase = apiBase
        self.acIP = acIP
        self.accountPrefix = accountPrefix
        self.passwordEncoding = passwordEncoding
    }

    private enum CodingKeys: String, CodingKey {
        case apiBase, acIP = "acIp", accountPrefix, passwordEncoding
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        apiBase = try values.decodeIfPresent(String.self, forKey: .apiBase) ?? ""
        acIP = try values.decodeIfPresent(String.self, forKey: .acIP) ?? ""
        accountPrefix = try values.decodeIfPresent(String.self, forKey: .accountPrefix) ?? ""
        passwordEncoding = try values.decodeIfPresent(PasswordEncoding.self, forKey: .passwordEncoding) ?? .plain
    }
}

public struct RuijieConfig: Codable, Equatable {
    public var probeURL: String
    public var allowInsecureHTTP: Bool

    public init(probeURL: String = "http://2.2.2.2/", allowInsecureHTTP: Bool = false) {
        self.probeURL = probeURL
        self.allowInsecureHTTP = allowInsecureHTTP
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        probeURL = try values.decodeIfPresent(String.self, forKey: .probeURL) ?? "http://2.2.2.2/"
        allowInsecureHTTP = try values.decodeIfPresent(Bool.self, forKey: .allowInsecureHTTP) ?? false
    }
}

public struct CampusConfig: Codable, Equatable {
    public var enabled: Bool
    public var ssid: String
    public var interfaceName: String
    public var wifiService: String
    public var linkMode: CampusLinkMode
    public var authAdapter: AuthenticationAdapter
    public var portalBase: String
    public var portalPath: String
    public var acID: String
    public var username: String
    public var drcom: DrcomConfig
    public var ruijie: RuijieConfig

    public init(
        enabled: Bool = true,
        ssid: String,
        interfaceName: String = "",
        wifiService: String = "",
        linkMode: CampusLinkMode = .wifi,
        authAdapter: AuthenticationAdapter = .srun,
        portalBase: String,
        portalPath: String = "cgi-bin",
        acID: String = "1",
        username: String,
        drcom: DrcomConfig = DrcomConfig(),
        ruijie: RuijieConfig = RuijieConfig()
    ) {
        self.enabled = enabled
        self.ssid = ssid
        self.interfaceName = interfaceName
        self.wifiService = wifiService
        self.linkMode = linkMode
        self.authAdapter = authAdapter
        self.portalBase = portalBase
        self.portalPath = portalPath
        self.acID = acID
        self.username = username
        self.drcom = drcom
        self.ruijie = ruijie
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, ssid, interfaceName, wifiService, linkMode, authAdapter, portalBase, portalPath
        case acID = "acId"
        case username, drcom, ruijie
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        ssid = try values.decodeIfPresent(String.self, forKey: .ssid) ?? ""
        interfaceName = try values.decodeIfPresent(String.self, forKey: .interfaceName) ?? ""
        wifiService = try values.decodeIfPresent(String.self, forKey: .wifiService) ?? ""
        linkMode = try values.decodeIfPresent(CampusLinkMode.self, forKey: .linkMode) ?? .wifi
        authAdapter = try values.decodeIfPresent(AuthenticationAdapter.self, forKey: .authAdapter) ?? .srun
        portalBase = try values.decodeIfPresent(String.self, forKey: .portalBase) ?? ""
        portalPath = try values.decodeIfPresent(String.self, forKey: .portalPath) ?? "cgi-bin"
        acID = try values.decodeIfPresent(String.self, forKey: .acID) ?? "1"
        username = try values.decodeIfPresent(String.self, forKey: .username) ?? ""
        drcom = try values.decodeIfPresent(DrcomConfig.self, forKey: .drcom) ?? DrcomConfig()
        ruijie = try values.decodeIfPresent(RuijieConfig.self, forKey: .ruijie) ?? RuijieConfig()
    }
}

public struct ClashVergeConfig: Codable, Equatable {
    public var appPath: String
    public var port: Int

    public init(appPath: String = "/Applications/Clash Verge.app", port: Int = 7897) {
        self.appPath = appPath
        self.port = port
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        appPath = try values.decodeIfPresent(String.self, forKey: .appPath) ?? "/Applications/Clash Verge.app"
        port = try values.decodeIfPresent(Int.self, forKey: .port) ?? 7897
    }
}

public struct OpenVPNConfig: Codable, Equatable {
    public var executable: String
    public var profilePath: String
    public var arguments: [String]

    public init(
        executable: String = "",
        profilePath: String = "",
        arguments: [String] = ["--config", "{profile}", "--daemon", "campusnet"]
    ) {
        self.executable = executable
        self.profilePath = profilePath
        self.arguments = arguments
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        executable = try values.decodeIfPresent(String.self, forKey: .executable) ?? ""
        profilePath = try values.decodeIfPresent(String.self, forKey: .profilePath) ?? ""
        arguments = try values.decodeIfPresent([String].self, forKey: .arguments)
            ?? ["--config", "{profile}", "--daemon", "campusnet"]
    }
}

public struct TailscaleConfig: Codable, Equatable {
    public var executable: String
    public var arguments: [String]

    public init(executable: String = "", arguments: [String] = ["up"]) {
        self.executable = executable
        self.arguments = arguments
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        executable = try values.decodeIfPresent(String.self, forKey: .executable) ?? ""
        arguments = try values.decodeIfPresent([String].self, forKey: .arguments) ?? ["up"]
    }
}

public struct MacOSVPNConfig: Codable, Equatable {
    public var serviceName: String

    public init(serviceName: String = "") {
        self.serviceName = serviceName
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        serviceName = try values.decodeIfPresent(String.self, forKey: .serviceName) ?? ""
    }
}

public struct CustomCommandConfig: Codable, Equatable {
    public var executable: String
    public var arguments: [String]

    public init(executable: String = "", arguments: [String] = []) {
        self.executable = executable
        self.arguments = arguments
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        executable = try values.decodeIfPresent(String.self, forKey: .executable) ?? ""
        arguments = try values.decodeIfPresent([String].self, forKey: .arguments) ?? []
    }
}

public struct VPNConfig: Codable, Equatable {
    public var enabled: Bool
    public var adapter: VPNAdapter
    public var setSystemProxy: Bool
    public var clashVerge: ClashVergeConfig
    public var openVPN: OpenVPNConfig
    public var tailscale: TailscaleConfig
    public var macOSVPN: MacOSVPNConfig
    public var custom: CustomCommandConfig

    public init(
        enabled: Bool = true,
        adapter: VPNAdapter = .clashVerge,
        setSystemProxy: Bool = false,
        clashVerge: ClashVergeConfig = ClashVergeConfig(),
        openVPN: OpenVPNConfig = OpenVPNConfig(),
        tailscale: TailscaleConfig = TailscaleConfig(),
        macOSVPN: MacOSVPNConfig = MacOSVPNConfig(),
        custom: CustomCommandConfig = CustomCommandConfig()
    ) {
        self.enabled = enabled
        self.adapter = adapter
        self.setSystemProxy = setSystemProxy
        self.clashVerge = clashVerge
        self.openVPN = openVPN
        self.tailscale = tailscale
        self.macOSVPN = macOSVPN
        self.custom = custom
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        adapter = try values.decodeIfPresent(VPNAdapter.self, forKey: .adapter) ?? .clashVerge
        setSystemProxy = try values.decodeIfPresent(Bool.self, forKey: .setSystemProxy) ?? false
        clashVerge = try values.decodeIfPresent(ClashVergeConfig.self, forKey: .clashVerge) ?? ClashVergeConfig()
        openVPN = try values.decodeIfPresent(OpenVPNConfig.self, forKey: .openVPN) ?? OpenVPNConfig()
        tailscale = try values.decodeIfPresent(TailscaleConfig.self, forKey: .tailscale) ?? TailscaleConfig()
        macOSVPN = try values.decodeIfPresent(MacOSVPNConfig.self, forKey: .macOSVPN) ?? MacOSVPNConfig()
        custom = try values.decodeIfPresent(CustomCommandConfig.self, forKey: .custom) ?? CustomCommandConfig()
    }
}

public struct RuntimeConfig: Codable, Equatable {
    public var startupDelaySeconds: TimeInterval
    public var networkWaitSeconds: TimeInterval
    public var ssidWaitSeconds: TimeInterval
    public var authWaitSeconds: TimeInterval
    public var vpnWaitSeconds: TimeInterval
    public var pollIntervalSeconds: TimeInterval
    public var logPath: String

    public init(
        startupDelaySeconds: TimeInterval = 8,
        networkWaitSeconds: TimeInterval = 15,
        ssidWaitSeconds: TimeInterval = 60,
        authWaitSeconds: TimeInterval = 45,
        vpnWaitSeconds: TimeInterval = 45,
        pollIntervalSeconds: TimeInterval = 2,
        logPath: String = "runtime/campusnet.log"
    ) {
        self.startupDelaySeconds = startupDelaySeconds
        self.networkWaitSeconds = networkWaitSeconds
        self.ssidWaitSeconds = ssidWaitSeconds
        self.authWaitSeconds = authWaitSeconds
        self.vpnWaitSeconds = vpnWaitSeconds
        self.pollIntervalSeconds = pollIntervalSeconds
        self.logPath = logPath
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        startupDelaySeconds = try values.decodeIfPresent(TimeInterval.self, forKey: .startupDelaySeconds) ?? 8
        networkWaitSeconds = try values.decodeIfPresent(TimeInterval.self, forKey: .networkWaitSeconds) ?? 15
        ssidWaitSeconds = try values.decodeIfPresent(TimeInterval.self, forKey: .ssidWaitSeconds) ?? 60
        authWaitSeconds = try values.decodeIfPresent(TimeInterval.self, forKey: .authWaitSeconds) ?? 45
        vpnWaitSeconds = try values.decodeIfPresent(TimeInterval.self, forKey: .vpnWaitSeconds) ?? 45
        pollIntervalSeconds = try values.decodeIfPresent(TimeInterval.self, forKey: .pollIntervalSeconds) ?? 2
        logPath = try values.decodeIfPresent(String.self, forKey: .logPath) ?? "runtime/campusnet.log"
    }
}

public struct AppConfig: Codable, Equatable {
    public var campus: CampusConfig
    public var vpn: VPNConfig
    public var runtime: RuntimeConfig

    public init(campus: CampusConfig, vpn: VPNConfig = VPNConfig(), runtime: RuntimeConfig = RuntimeConfig()) {
        self.campus = campus
        self.vpn = vpn
        self.runtime = runtime
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        campus = try values.decode(CampusConfig.self, forKey: .campus)
        vpn = try values.decodeIfPresent(VPNConfig.self, forKey: .vpn) ?? VPNConfig()
        runtime = try values.decodeIfPresent(RuntimeConfig.self, forKey: .runtime) ?? RuntimeConfig()
    }
}
