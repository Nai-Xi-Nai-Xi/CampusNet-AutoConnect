import Foundation

/// Captures the Ruijie web portal flow used by the current Shaoguan University
/// dormitory network as observed by public student-maintained clients. It is an
/// optional adapter, not an official school protocol.
public final class RuijieQuickAuthAuthenticator: CampusAuthenticating {
    private struct ScriptTarget {
        var parameters: String
        var detectedBase: URL?
    }

    private let campus: CampusConfig
    private let runtime: RuntimeConfig
    private let transport: HTTPTransport
    private let configuredBase: URL
    private let probeURL: URL
    private let credentials: CredentialStoring
    private let sleeper: Sleeping
    private let logger: EventLogging

    public init(
        campus: CampusConfig,
        runtime: RuntimeConfig,
        transport: HTTPTransport,
        credentials: CredentialStoring,
        sleeper: Sleeping = ThreadSleeper(),
        logger: EventLogging = NullLogger()
    ) throws {
        self.campus = campus
        self.runtime = runtime
        self.transport = transport
        self.configuredBase = try ConfigLoader.validatedBaseURL(campus.portalBase, field: "PortalBase")
        self.probeURL = try ConfigLoader.validatedBaseURL(campus.ruijie.probeURL, field: "Ruijie.ProbeURL")
        self.credentials = credentials
        self.sleeper = sleeper
        self.logger = logger
    }

    public func authenticate() throws {
        let first = try probe()
        switch first {
        case .online:
            logger.write("Campus account is already online.")
            return
        case let .needLogin(target):
            try login(target)
        case .unknown:
            throw CampusNetError.portalRejected("无法识别学校锐捷门户的探测响应。")
        }

        let deadline = Date().addingTimeInterval(runtime.authWaitSeconds)
        repeat {
            sleeper.sleep(seconds: runtime.pollIntervalSeconds)
            do {
                if case .online = try probe() {
                    logger.write("Campus authentication confirmed.")
                    return
                }
            } catch {
                logger.write("Waiting for campus authentication confirmation.")
            }
        } while Date() < deadline
        throw CampusNetError.portalRejected("锐捷门户登录请求已被接受，但尚未确认在线，已跳过 VPN。")
    }

    private enum ProbeState {
        case online
        case needLogin(ScriptTarget)
        case unknown
    }

    private func probe() throws -> ProbeState {
        let response = try send(HTTPRequest(url: probeURL))
        let redirectStatuses = [301, 302, 303, 307, 308]
        if redirectStatuses.contains(response.statusCode),
           response.location?.lowercased().contains("portallogout.do") == true {
            return .online
        }
        guard let body = String(data: response.body, encoding: .utf8),
              let target = parsePortalScript(body) else {
            return .unknown
        }
        return .needLogin(target)
    }

    private func login(_ target: ScriptTarget) throws {
        guard let base = choosePortalBase(target.detectedBase) else {
            throw CampusNetError.invalidConfig("学校门户返回了不安全的认证服务器地址。")
        }
        let baseString = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parameters = target.parameters.replacingOccurrences(of: "&amp;", with: "&")
        let refererString = "\(baseString)/portal.do?\(parameters)"
        guard let referer = URL(string: refererString),
              let configURL = URL(string: "\(baseString)/PortalJsonAction.do?\(parameters)&viewStatus=1") else {
            throw CampusNetError.portalRejected("学校锐捷门户地址格式无法识别。")
        }
        let ajaxHeaders = [
            "Accept": "application/json, text/javascript, */*; q=0.01",
            "X-Requested-With": "XMLHttpRequest"
        ]
        let configurationResponse = try send(HTTPRequest(url: configURL, referer: referer, headers: ajaxHeaders))
        guard (200..<300).contains(configurationResponse.statusCode),
              let configuration = try? JSONSerialization.jsonObject(with: configurationResponse.body) as? [String: Any] else {
            throw CampusNetError.portalRejected("锐捷门户配置不是有效 JSON。")
        }
        if Self.isTrue(configuration["authByRas"]) {
            throw CampusNetError.portalRejected("学校门户启用了当前适配器尚未支持的 RSA 登录。")
        }

        let parametersMap = Self.parseQuery(parameters)
        guard let serverForm = configuration["serverForm"] as? [String: Any],
              let portalConfig = configuration["portalconfig"] as? [String: Any] else {
            throw CampusNetError.portalRejected("锐捷门户配置缺少必要字段。")
        }
        let serverIP = JSONP.string(serverForm["serverip"])
        let portalVersion = JSONP.string(serverForm["portalVer"])
        let portalPageID = JSONP.string(portalConfig["id"])
        let timestamp = JSONP.string(portalConfig["timestamp"])
        let uuid = JSONP.string(portalConfig["uuid"])
        let userIP = parametersMap["wlanuserip"] ?? ""
        let acName = parametersMap["wlanacname"] ?? ""
        let mac = parametersMap["mac"] ?? ""
        guard !serverIP.isEmpty, !timestamp.isEmpty, !uuid.isEmpty,
              !userIP.isEmpty, !acName.isEmpty, !mac.isEmpty else {
            throw CampusNetError.portalRejected("锐捷门户返回的本机认证参数不完整。")
        }

        let password = try credentials.readPassword()
        let loginQuery = PortalQuery.encode([
            ("userid", campus.username),
            ("passwd", password),
            ("wlanuserip", userIP),
            ("wlanacname", acName),
            ("wlanacIp", serverIP),
            ("ssid", ""),
            ("vlan", parametersMap["vlan"] ?? ""),
            ("mac", mac),
            ("version", portalVersion),
            ("portalpageid", portalPageID),
            ("timestamp", timestamp),
            ("uuid", uuid),
            ("portaltype", "0"),
            ("hostname", parametersMap["hostname"] ?? ""),
            ("bindCtrlId", ""),
            ("validateType", "0"),
            ("bindOperatorType", "2"),
            ("sendFttrNotice", "0")
        ])
        guard let loginURL = URL(string: "\(baseString)/quickauth.do?\(loginQuery)") else {
            throw CampusNetError.portalRejected("无法生成锐捷门户登录请求。")
        }
        let loginResponse = try send(HTTPRequest(url: loginURL, referer: referer, headers: ajaxHeaders))
        guard (200..<300).contains(loginResponse.statusCode),
              let reply = try? JSONSerialization.jsonObject(with: loginResponse.body) as? [String: Any] else {
            throw CampusNetError.portalRejected("锐捷门户登录响应不是有效 JSON。")
        }
        let code = JSONP.string(reply["code"])
        guard code == "0" else {
            let message = JSONP.string(reply["message"])
            if Self.looksLikeAccountProblem(message) {
                throw CampusNetError.portalRejected("学校门户提示账号、密码或账号状态存在问题，请先用官方页面核对。")
            }
            if Self.looksLikeDeviceOrSharingLimit(message) {
                throw CampusNetError.portalRejected("学校门户可能已达到终端数量或共享限制；本次已停止，不会继续重试或绕过。")
            }
            throw CampusNetError.portalRejected("锐捷门户拒绝了登录请求。")
        }
        logger.write("Campus login request submitted.")
    }

    private func send(_ request: HTTPRequest) throws -> HTTPResponse {
        do {
            return try transport.send(request)
        } catch {
            throw CampusNetError.portalUnreachable
        }
    }

    private func choosePortalBase(_ detected: URL?) -> URL? {
        if let detected = detected,
           let host = detected.host,
           ConfigLoader.isLocalPortalIPv4Literal(host) {
            if configuredBase.scheme?.lowercased() == "https",
               detected.scheme?.lowercased() != "https" {
                return nil
            }
            return detected
        }
        return configuredBase
    }

    private func parsePortalScript(_ body: String) -> ScriptTarget? {
        let pattern = #"(?:(https?://[^/"'\s]+)[^"'\s]*?)?portalScript\.do\?([^"'\s+]+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = expression.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let parametersRange = Range(match.range(at: 2), in: body) else {
            return nil
        }
        var detectedBase: URL?
        if match.range(at: 1).location != NSNotFound,
           let baseRange = Range(match.range(at: 1), in: body) {
            let raw = String(body[baseRange])
            if let candidate = URL(string: raw),
               let host = candidate.host,
               ConfigLoader.isLocalPortalIPv4Literal(host) {
                detectedBase = candidate
            }
        }
        return ScriptTarget(parameters: String(body[parametersRange]), detectedBase: detectedBase)
    }

    private static func parseQuery(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in raw.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let namePart = parts.first else { continue }
            let name = decodeQueryComponent(String(namePart))
            let value = parts.count == 2 ? decodeQueryComponent(String(parts[1])) : ""
            if !name.isEmpty { result[name] = value }
        }
        return result
    }

    private static func decodeQueryComponent(_ value: String) -> String {
        value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? value
    }

    private static func isTrue(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        let text = JSONP.string(value).lowercased()
        return text == "true" || text == "1"
    }

    private static func looksLikeAccountProblem(_ message: String) -> Bool {
        let terms = [
            "密码", "口令", "用户名", "用户不存在", "账号不存在", "帐号不存在",
            "账号错误", "帐号错误", "锁定", "冻结", "停用", "禁用", "欠费", "停机"
        ]
        return terms.contains(where: message.contains)
    }

    private static func looksLikeDeviceOrSharingLimit(_ message: String) -> Bool {
        let terms = ["终端", "设备", "共享", "代理", "上限", "超限", "达到", "绑定", "已在线"]
        return terms.contains(where: message.contains)
    }
}
