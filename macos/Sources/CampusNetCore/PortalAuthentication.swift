import Foundation

public protocol EventLogging {
    func write(_ message: String)
}

public struct NullLogger: EventLogging {
    public init() {}
    public func write(_ message: String) {}
}

public protocol CampusAuthenticating {
    func authenticate() throws
}

public protocol CredentialStoring {
    func readPassword() throws -> String
}

public protocol LocalAddressProviding {
    func ipv4(interfaceName: String?) -> String?
}

public protocol Sleeping {
    func sleep(seconds: TimeInterval)
}

public struct ThreadSleeper: Sleeping {
    public init() {}
    public func sleep(seconds: TimeInterval) {
        guard seconds > 0 else { return }
        Thread.sleep(forTimeInterval: seconds)
    }
}

public enum PortalQuery {
    public static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
    }

    public static func percentEncode(_ value: String) -> String {
        value.utf8.map { byte -> String in
            let isUnreserved = (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
            return isUnreserved ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
        }.joined()
    }

    public static func ipv4Number(_ value: String) -> UInt32? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let number = UInt32(part), number <= 255 else { return nil }
            result = (result << 8) | number
        }
        return result
    }
}

public enum JSONP {
    public static func decode(_ data: Data) throws -> [String: Any] {
        guard var text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            throw CampusNetError.portalRejected("校园认证服务器返回了空内容。")
        }
        if !text.hasPrefix("{") {
            guard let open = text.firstIndex(of: "("), let close = text.lastIndex(of: ")"), open < close else {
                throw CampusNetError.portalRejected("无法识别校园认证服务器的返回格式。")
            }
            let prefix = text[..<open].trimmingCharacters(in: .whitespaces)
            guard !prefix.isEmpty,
                  prefix.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "._$".unicodeScalars.contains($0) }) else {
                throw CampusNetError.portalRejected("无法识别校园认证服务器的返回格式。")
            }
            text = String(text[text.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard text.hasPrefix("{"), text.hasSuffix("}") else {
            throw CampusNetError.portalRejected("无法识别校园认证服务器的返回格式。")
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let dictionary = object as? [String: Any] else {
            throw CampusNetError.portalRejected("无法识别校园认证服务器的返回格式。")
        }
        return dictionary
    }

    public static func string(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }
}

private final class PortalClient {
    let transport: HTTPTransport
    let referer: URL

    init(transport: HTTPTransport, referer: URL) {
        self.transport = transport
        self.referer = referer
    }

    func get(_ url: URL) throws -> [String: Any] {
        let response: HTTPResponse
        do {
            response = try transport.send(HTTPRequest(url: url, referer: referer))
        } catch {
            throw CampusNetError.portalUnreachable
        }
        guard (200..<300).contains(response.statusCode) else {
            throw CampusNetError.portalUnreachable
        }
        return try JSONP.decode(response.body)
    }
}

public final class SRunAuthenticator: CampusAuthenticating {
    private let campus: CampusConfig
    private let runtime: RuntimeConfig
    private let client: PortalClient
    private let base: URL
    private let interfaceName: String?
    private let networkInfo: LocalAddressProviding
    private let credentials: CredentialStoring
    private let sleeper: Sleeping
    private let logger: EventLogging

    public init(
        campus: CampusConfig,
        runtime: RuntimeConfig,
        transport: HTTPTransport,
        networkInfo: LocalAddressProviding,
        credentials: CredentialStoring,
        interfaceName: String?,
        sleeper: Sleeping = ThreadSleeper(),
        logger: EventLogging = NullLogger()
    ) throws {
        self.campus = campus
        self.runtime = runtime
        self.base = try ConfigLoader.validatedBaseURL(campus.portalBase, field: "PortalBase")
        self.client = PortalClient(transport: transport, referer: self.base)
        self.networkInfo = networkInfo
        self.credentials = credentials
        self.interfaceName = interfaceName
        self.sleeper = sleeper
        self.logger = logger
    }

    public func authenticate() throws {
        let baseString = campus.portalBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = campus.portalPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let infoURL = URL(string: "\(baseString)/\(path)/rad_user_info?callback=campusnet_status") else {
            throw CampusNetError.invalidConfig("Deep SRun 查询地址无效。")
        }

        var status: [String: Any]?
        do {
            status = try client.get(infoURL)
            if isOnline(status!, username: campus.username) {
                logger.write("Campus account is already online.")
                return
            }
        } catch {
            logger.write("Could not read the initial SRun status; trying the login flow.")
        }

        var ip = JSONP.string(status?["client_ip"])
        if ip.isEmpty { ip = JSONP.string(status?["online_ip"]) }
        if ip.isEmpty { ip = networkInfo.ipv4(interfaceName: interfaceName) ?? "" }
        guard !ip.isEmpty, PortalQuery.ipv4Number(ip) != nil else {
            throw CampusNetError.portalRejected("无法确定校园网 IPv4 地址。")
        }

        let milliseconds = Int64(Date().timeIntervalSince1970 * 1000)
        let callback = "campusnet_\(milliseconds)"
        let challengeQuery = PortalQuery.encode([
            ("username", campus.username),
            ("ip", ip),
            ("callback", callback)
        ])
        guard let challengeURL = URL(string: "\(baseString)/\(path)/get_challenge?\(challengeQuery)") else {
            throw CampusNetError.invalidConfig("Deep SRun challenge 地址无效。")
        }
        let challenge = try client.get(challengeURL)
        let error = JSONP.string(challenge["error"])
        let result = JSONP.string(challenge["res"])
        let token = JSONP.string(challenge["challenge"])
        guard (error == "ok" || result == "ok"), !token.isEmpty else {
            throw CampusNetError.portalRejected("无法取得深澜认证 challenge。")
        }
        let reportedIP = JSONP.string(challenge["client_ip"])
        if !reportedIP.isEmpty {
            ip = reportedIP
        } else if !JSONP.string(challenge["online_ip"]).isEmpty {
            ip = JSONP.string(challenge["online_ip"])
        }

        let password = try credentials.readPassword()
        let hmac = SRunCrypto.hmacMD5Hex(key: token, message: password)
        struct LoginInfo: Encodable {
            let username: String
            let password: String
            let ip: String
            let acid: String
            let enc_ver: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let infoData = try encoder.encode(LoginInfo(
            username: campus.username,
            password: password,
            ip: ip,
            acid: campus.acID,
            enc_ver: "srun_bx1"
        ))
        guard let infoJSON = String(data: infoData, encoding: .utf8) else {
            throw CampusNetError.portalRejected("无法生成深澜认证数据。")
        }
        let encodedInfo = try SRunCrypto.srunInfo(json: infoJSON, token: token)
        let checksumInput = [
            token, campus.username, token, hmac, token, campus.acID, token, ip,
            token, "200", token, "1", token, encodedInfo
        ].joined()
        let checksum = SRunCrypto.sha1Hex(checksumInput)
        let loginQuery = PortalQuery.encode([
            ("action", "login"),
            ("username", campus.username),
            ("password", "{MD5}\(hmac)"),
            ("os", "Macintosh"),
            ("name", "macOS"),
            ("double_stack", "0"),
            ("chksum", checksum),
            ("info", encodedInfo),
            ("ac_id", campus.acID),
            ("ip", ip),
            ("n", "200"),
            ("type", "1"),
            ("callback", callback)
        ])
        guard let loginURL = URL(string: "\(baseString)/\(path)/srun_portal?\(loginQuery)") else {
            throw CampusNetError.invalidConfig("Deep SRun 登录地址无效。")
        }
        let reply = try client.get(loginURL)
        guard JSONP.string(reply["error"]) == "ok"
                || JSONP.string(reply["res"]) == "ok"
                || JSONP.string(reply["suc_msg"]) == "login_ok" else {
            throw CampusNetError.portalRejected("深澜认证服务器拒绝了登录请求。")
        }
        logger.write("Campus login request submitted.")

        let deadline = Date().addingTimeInterval(runtime.authWaitSeconds)
        repeat {
            sleeper.sleep(seconds: runtime.pollIntervalSeconds)
            do {
                let current = try client.get(infoURL)
                if isOnline(current, username: campus.username) {
                    logger.write("Campus authentication confirmed.")
                    return
                }
            } catch {
                logger.write("Waiting for campus authentication confirmation.")
            }
        } while Date() < deadline
        throw CampusNetError.portalRejected("深澜在线状态尚未确认，已跳过 VPN。")
    }

    private func isOnline(_ status: [String: Any], username: String) -> Bool {
        guard JSONP.string(status["error"]) == "ok" else { return false }
        let reported = JSONP.string(status["user_name"] ?? status["username"])
        return reported == username
    }
}

public final class DrcomAuthenticator: CampusAuthenticating {
    private let campus: CampusConfig
    private let runtime: RuntimeConfig
    private let client: PortalClient
    private let base: URL
    private let api: URL
    private let interfaceName: String?
    private let networkInfo: LocalAddressProviding
    private let credentials: CredentialStoring
    private let sleeper: Sleeping
    private let logger: EventLogging

    public init(
        campus: CampusConfig,
        runtime: RuntimeConfig,
        transport: HTTPTransport,
        networkInfo: LocalAddressProviding,
        credentials: CredentialStoring,
        interfaceName: String?,
        sleeper: Sleeping = ThreadSleeper(),
        logger: EventLogging = NullLogger()
    ) throws {
        self.campus = campus
        self.runtime = runtime
        self.base = try ConfigLoader.validatedBaseURL(campus.portalBase, field: "PortalBase")
        self.api = try ConfigLoader.validatedBaseURL(campus.drcom.apiBase, field: "Drcom.ApiBase")
        guard api.host?.lowercased() == base.host?.lowercased() else {
            throw CampusNetError.invalidConfig("Dr.COM API 必须与登录页使用同一主机。")
        }
        if base.scheme?.lowercased() == "https", api.scheme?.lowercased() != "https" {
            throw CampusNetError.invalidConfig("Dr.COM API 不允许从 HTTPS 降级到 HTTP。")
        }
        self.client = PortalClient(transport: transport, referer: base)
        self.networkInfo = networkInfo
        self.credentials = credentials
        self.interfaceName = interfaceName
        self.sleeper = sleeper
        self.logger = logger
    }

    public func authenticate() throws {
        var ip = networkInfo.ipv4(interfaceName: interfaceName) ?? ""
        let baseString = campus.portalBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let identityURL = URL(string: "\(baseString)/drcom/chkstatus?callback=campusnet_identity") else {
            throw CampusNetError.invalidConfig("Dr.COM 身份查询地址无效。")
        }
        let identity = try client.get(identityURL)
        for field in ["v46ip", "client_ip", "online_ip", "lip"] {
            let candidate = JSONP.string(identity[field])
            if !candidate.isEmpty {
                ip = candidate
                break
            }
        }
        guard let ipNumber = PortalQuery.ipv4Number(ip) else {
            throw CampusNetError.portalRejected("Dr.COM 没有返回可用的 IPv4 地址。")
        }

        let apiString = campus.drcom.apiBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let statusQuery = PortalQuery.encode([
            ("callback", "campusnet_status"),
            ("user_account", ""),
            ("user_password", "123"),
            ("wlan_user_ip", String(ipNumber)),
            ("curr_user_ip", String(ipNumber)),
            ("wlan_user_mac", "000000000000"),
            ("jsVersion", "4.1.3"),
            ("lang", "zh")
        ])
        guard let statusURL = URL(string: "\(apiString)/eportal/portal/online_list?\(statusQuery)") else {
            throw CampusNetError.invalidConfig("Dr.COM 在线状态地址无效。")
        }
        let initialStatus = try client.get(statusURL)
        if try isOnline(initialStatus, ip: ip, ipNumber: ipNumber) {
            logger.write("Campus account is already online.")
            return
        }

        var password = try credentials.readPassword()
        switch campus.drcom.passwordEncoding {
        case .plain:
            break
        case .base64:
            password = Data(password.utf8).base64EncodedString()
        }
        let loginQuery = PortalQuery.encode([
            ("callback", "campusnet_login"),
            ("login_method", "1"),
            ("user_account", campus.drcom.accountPrefix + campus.username),
            ("user_password", password),
            ("wlan_user_ip", ip),
            ("wlan_user_ipv6", ""),
            ("wlan_user_mac", "000000000000"),
            ("wlan_ac_ip", campus.drcom.acIP),
            ("wlan_ac_name", ""),
            ("jsVersion", "4.1.3"),
            ("terminal_type", "1"),
            ("lang", "zh-cn")
        ])
        guard let loginURL = URL(string: "\(apiString)/eportal/portal/login?\(loginQuery)") else {
            throw CampusNetError.invalidConfig("Dr.COM 登录地址无效。")
        }
        let reply = try client.get(loginURL)
        guard JSONP.string(reply["result"]) == "1" else {
            throw CampusNetError.portalRejected("Dr.COM 拒绝了登录请求。")
        }
        logger.write("Campus login request submitted.")

        let deadline = Date().addingTimeInterval(runtime.authWaitSeconds)
        repeat {
            sleeper.sleep(seconds: runtime.pollIntervalSeconds)
            let status = try client.get(statusURL)
            if try isOnline(status, ip: ip, ipNumber: ipNumber) {
                logger.write("Campus authentication confirmed.")
                return
            }
        } while Date() < deadline
        throw CampusNetError.portalRejected("Dr.COM 尚未确认当前设备在线，已跳过 VPN。")
    }

    private func isOnline(_ status: [String: Any], ip: String, ipNumber: UInt32) throws -> Bool {
        guard JSONP.string(status["result"]) == "1", let listValue = status["list"] else {
            throw CampusNetError.portalRejected("无法识别 Dr.COM 在线设备列表。")
        }
        let sessions: [[String: Any]]
        if let array = listValue as? [[String: Any]] {
            sessions = array
        } else if let dictionary = listValue as? [String: Any] {
            sessions = [dictionary]
        } else {
            throw CampusNetError.portalRejected("无法识别 Dr.COM 在线设备列表。")
        }
        for session in sessions {
            let onlineIP = JSONP.string(session["online_ip"])
            guard onlineIP == ip || onlineIP == String(ipNumber) else { continue }
            var reported = JSONP.string(session["user_account"])
            if !campus.drcom.accountPrefix.isEmpty, reported.hasPrefix(campus.drcom.accountPrefix) {
                reported.removeFirst(campus.drcom.accountPrefix.count)
            }
            if !reported.isEmpty, reported != campus.username {
                throw CampusNetError.portalRejected("当前校园网会话属于另一个账号，请先手动断开。")
            }
            return true
        }
        return false
    }
}

public enum AuthenticatorFactory {
    public static func make(
        campus: CampusConfig,
        runtime: RuntimeConfig,
        transport: HTTPTransport,
        networkInfo: LocalAddressProviding,
        credentials: CredentialStoring,
        interfaceName: String?,
        sleeper: Sleeping,
        logger: EventLogging
    ) throws -> CampusAuthenticating {
        switch campus.authAdapter {
        case .srun:
            return try SRunAuthenticator(
                campus: campus,
                runtime: runtime,
                transport: transport,
                networkInfo: networkInfo,
                credentials: credentials,
                interfaceName: interfaceName,
                sleeper: sleeper,
                logger: logger
            )
        case .drcom:
            return try DrcomAuthenticator(
                campus: campus,
                runtime: runtime,
                transport: transport,
                networkInfo: networkInfo,
                credentials: credentials,
                interfaceName: interfaceName,
                sleeper: sleeper,
                logger: logger
            )
        case .ruijieQuickAuth:
            return try RuijieQuickAuthAuthenticator(
                campus: campus,
                runtime: runtime,
                transport: transport,
                credentials: credentials,
                sleeper: sleeper,
                logger: logger
            )
        }
    }
}
