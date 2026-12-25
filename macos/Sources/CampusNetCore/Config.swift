import Foundation

public enum CampusNetError: Error, LocalizedError, Equatable {
    case missingConfig
    case invalidConfig(String)
    case wifiUnavailable(String)
    case wifiNotConnected
    case credentialMissing
    case credentialStore(String)
    case portalUnreachable
    case portalRejected(String)
    case commandFailed(String)
    case commandTimedOut(String)
    case missingFile(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingConfig:
            return "找不到配置文件，请先运行 campusnet setup。"
        case let .invalidConfig(message), let .wifiUnavailable(message),
             let .credentialStore(message), let .portalRejected(message),
             let .commandFailed(message), let .commandTimedOut(message),
             let .missingFile(message), let .installFailed(message):
            return message
        case .wifiNotConnected:
            return "尚未连接到指定校园 Wi-Fi。"
        case .credentialMissing:
            return "钥匙串中没有校园网密码，请运行 campusnet credentials set。"
        case .portalUnreachable:
            return "无法连接校园认证服务器，或服务器返回了无法识别的内容。"
        }
    }
}

public enum ConfigLoader {
    public static func load(from url: URL) throws -> AppConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CampusNetError.missingConfig
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw CampusNetError.invalidConfig("无法读取配置文件。")
        }
        let config: AppConfig
        do {
            config = try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            throw CampusNetError.invalidConfig("配置文件不是有效的 macOS 配置 JSON。")
        }
        try validate(config)
        return config
    }

    public static func save(_ config: AppConfig, to url: URL) throws {
        try validate(config)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0a)
        let directory = url.deletingLastPathComponent()
        do {
            let directoryExisted = FileManager.default.fileExists(atPath: directory.path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !directoryExisted {
                try setMode(0o700, on: directory)
            }
            try data.write(to: url, options: .atomic)
            try setMode(0o600, on: url)
        } catch {
            throw CampusNetError.invalidConfig("无法保存配置文件。")
        }
    }

    public static func validate(_ config: AppConfig) throws {
        let campus = config.campus
        let runtime = config.runtime
        guard runtime.startupDelaySeconds >= 0,
              runtime.networkWaitSeconds >= 0,
              runtime.ssidWaitSeconds >= 0,
              runtime.authWaitSeconds > 0,
              runtime.vpnWaitSeconds > 0,
              runtime.pollIntervalSeconds > 0 else {
            throw CampusNetError.invalidConfig("运行时间参数无效。")
        }
        if !campus.enabled { return }
        guard !campus.ssid.isEmpty else {
            throw CampusNetError.invalidConfig("校园 Wi-Fi 名称不能为空。")
        }
        guard !campus.username.isEmpty else {
            throw CampusNetError.invalidConfig("校园网账号不能为空。")
        }
        let portal = try validatedBaseURL(campus.portalBase, field: "PortalBase")
        switch campus.authAdapter {
        case .srun:
            guard !campus.acID.isEmpty else {
                throw CampusNetError.invalidConfig("深澜认证需要填写 acId。")
            }
        case .drcom:
            let api = try validatedBaseURL(campus.drcom.apiBase, field: "Drcom.ApiBase")
            guard api.host?.lowercased() == portal.host?.lowercased() else {
                throw CampusNetError.invalidConfig("Dr.COM API 必须与登录页使用同一主机。")
            }
            if portal.scheme?.lowercased() == "https", api.scheme?.lowercased() != "https" {
                throw CampusNetError.invalidConfig("Dr.COM API 不允许从 HTTPS 降级到 HTTP。")
            }
        }
    }

    public static func validatedBaseURL(_ raw: String, field: String) throws -> URL {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let url = components.url else {
            throw CampusNetError.invalidConfig("\(field) 不是有效的 HTTP 或 HTTPS 地址。")
        }
        return url
    }

    public static func resolvePath(_ raw: String, relativeTo baseURL: URL) -> URL {
        let expanded = NSString(string: raw).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return baseURL.appendingPathComponent(expanded).standardizedFileURL
    }

    private static func setMode(_ mode: Int, on url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
}
