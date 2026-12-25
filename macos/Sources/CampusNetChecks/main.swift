import CampusNetCore
import Darwin
import Foundation

struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

final class ChecksTransport: HTTPTransport {
    var handler: (URL) throws -> String
    var requestedURLs: [URL] = []
    init(_ handler: @escaping (URL) throws -> String) { self.handler = handler }
    func send(_ request: HTTPRequest) throws -> HTTPResponse {
        requestedURLs.append(request.url)
        return HTTPResponse(statusCode: 200, body: Data(try handler(request.url).utf8))
    }
}

final class ChecksResponseTransport: HTTPTransport {
    var handler: (URL) throws -> HTTPResponse
    var requestedURLs: [URL] = []
    init(_ handler: @escaping (URL) throws -> HTTPResponse) { self.handler = handler }
    func send(_ request: HTTPRequest) throws -> HTTPResponse {
        requestedURLs.append(request.url)
        return try handler(request.url)
    }
}

final class ChecksCredentials: CredentialStoring {
    var password: String?
    var reads = 0
    init(_ password: String? = "p@ss:测试") { self.password = password }
    func readPassword() throws -> String {
        reads += 1
        guard let password = password else { throw CampusNetError.credentialMissing }
        return password
    }
}

struct ChecksNetwork: LocalAddressProviding {
    let address: String?
    func ipv4(interfaceName: String?) -> String? { address }
}

final class MutableChecksNetwork: LocalAddressProviding {
    var address: String?
    init(_ address: String?) { self.address = address }
    func ipv4(interfaceName: String?) -> String? { address }
}

struct ChecksSleeper: Sleeping {
    func sleep(seconds: TimeInterval) {}
}

final class ChecksLogger: EventLogging {
    var messages: [String] = []
    func write(_ message: String) { messages.append(message) }
}

final class ChecksWiFi: WiFiControlling {
    var current: String?
    var visible = false
    var visibleError: Error?
    var authenticated = false
    var currentAfterAuth: String?
    var connects = 0
    var touched = 0
    func defaultInterfaceName() throws -> String { "en0" }
    func currentSSID(interfaceName: String?) throws -> String? {
        touched += 1
        return authenticated ? (currentAfterAuth ?? current) : current
    }
    func isVisible(ssid: String, interfaceName: String?) throws -> Bool {
        if let visibleError { throw visibleError }
        return visible
    }
    func connect(to ssid: String, interfaceName: String?) throws {
        connects += 1
        current = ssid
    }
}

final class ChecksAuthenticator: CampusAuthenticating {
    var error: Error?
    var beforeReturn: (() -> Void)?
    var calls = 0
    func authenticate() throws {
        calls += 1
        beforeReturn?()
        if let error = error { throw error }
    }
}

final class ChecksVPN: VPNStarting {
    var calls = 0
    func start(vpn: VPNConfig, campus: CampusConfig, configDirectory: URL, timeout: TimeInterval) throws {
        calls += 1
    }
}

final class ChecksCommands: CommandExecuting {
    var handler: ([String]) -> ProcessOutput
    var calls: [[String]] = []
    init(_ handler: @escaping ([String]) -> ProcessOutput) { self.handler = handler }
    func run(executable: String, arguments: [String], timeout: TimeInterval?, currentDirectory: URL?) throws -> ProcessOutput {
        let full = [executable] + arguments
        calls.append(full)
        return handler(arguments)
    }
}

final class ChecksProxy: ProxyConfiguring {
    var enabled: [(String, Int)] = []
    func serviceName(interfaceName: String?, configuredService: String) throws -> String {
        configuredService.isEmpty ? (interfaceName ?? "en0") : configuredService
    }
    func enableHTTPProxy(service: String, port: Int) throws {
        enabled.append((service, port))
    }
}

final class ChecksPorts: PortChecking {
    var ready: Bool
    init(ready: Bool) { self.ready = ready }
    func waitForTCP(host: String, port: Int, timeout: TimeInterval) -> Bool { ready }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure(description: message) }
}

func equal<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
    if actual != expected {
        throw CheckFailure(description: "\(message): expected \(expected), got \(actual)")
    }
}

func campus(_ adapter: AuthenticationAdapter = .srun) -> CampusConfig {
    CampusConfig(
        ssid: "Campus WiFi",
        portalBase: "http://portal.example",
        acID: "1",
        username: "20260001",
        drcom: DrcomConfig(
            apiBase: adapter == .drcom ? "http://portal.example" : "",
            passwordEncoding: .plain
        )
    ).with(adapter)
}

extension CampusConfig {
    fileprivate func with(_ adapter: AuthenticationAdapter) -> CampusConfig {
        var copy = self
        copy.authAdapter = adapter
        return copy
    }
}

func srun(
    _ transport: HTTPTransport,
    _ credentials: CredentialsProtocol,
    runtime: RuntimeConfig = RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01),
    logger: EventLogging = NullLogger()
) throws -> SRunAuthenticator {
    try SRunAuthenticator(
        campus: campus(),
        runtime: runtime,
        transport: transport,
        networkInfo: ChecksNetwork(address: nil),
        credentials: credentials,
        interfaceName: "en0",
        sleeper: ChecksSleeper(),
        logger: logger
    )
}

protocol CredentialsProtocol: CredentialStoring {}
extension ChecksCredentials: CredentialsProtocol {}

func runCheck(_ name: String, _ body: () throws -> Void) -> Bool {
    do {
        try body()
        print("PASS  \(name)")
        return true
    } catch {
        print("FAIL  \(name): \(error)")
        return false
    }
}

var failures = 0
var checksRun = 0
func test(_ name: String, _ body: () throws -> Void) {
    checksRun += 1
    if !runCheck(name, body) { failures += 1 }
}

test("SRun vectors") {
    try equal(
        SRunCrypto.hmacMD5Hex(key: "srun-token-123", message: "p@ss:测试"),
        "a3777f8cbb1348030aa06fe08fb57cfc",
        "HMAC-MD5"
    )
    try equal(SRunCrypto.sha1Hex("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d", "SHA-1")
    let json = #"{"username":"20260001","password":"p@ss:测试","ip":"10.20.30.40","acid":"1","enc_ver":"srun_bx1"}"#
    try equal(
        try SRunCrypto.srunInfo(json: json, token: "srun-token-123"),
        "{SRBX1}pmrQpQ4NrQwyKess2GbfvENJKM6fyTawSGmbLRiVgDsl5q2G3n0YO8yQHkr7xtFxc3J32MIlIPfL0H25wkEGL1/XSTAYOd8emKuea+r+IfkLsuVLEP6gHoDPNm+6+vs1jIt6O4kafhH=",
        "SRun encoded info"
    )
}

test("portal encoding and JSONP") {
    try equal(
        PortalQuery.encode([("a", "x y"), ("password", "{MD5}ab")]),
        "a=x%20y&password=%7BMD5%7Dab",
        "percent encoding"
    )
    try equal(PortalQuery.ipv4Number("10.20.30.40"), 169_090_600, "IPv4 number")
    let wrapped = try JSONP.decode(Data("callback_1({\"error\":\"ok\"});".utf8))
    try equal(JSONP.string(wrapped["error"]), "ok", "wrapped JSONP")
}

test("configuration round trip, permissions, and Dr.COM validation") {
    let directory = try makeTemp()
    defer { try? FileManager.default.removeItem(at: directory) }
    let directoryPermissionsBefore = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
    let url = directory.appendingPathComponent("config.json")
    let config = AppConfig(campus: campus())
    try ConfigLoader.save(config, to: url)
    try equal(try ConfigLoader.load(from: url), config, "round trip")
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    try equal((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "config permissions")
    let directoryPermissionsAfter = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
    try equal(directoryPermissionsAfter, directoryPermissionsBefore, "existing directory permissions changed")
    let nested = directory.appendingPathComponent("private/runtime/config.json")
    try ConfigLoader.save(config, to: nested)
    let nestedAttributes = try FileManager.default.attributesOfItem(atPath: nested.deletingLastPathComponent().path)
    try equal((nestedAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700, "new config directory permissions")
    let logURL = nested.deletingLastPathComponent().appendingPathComponent("runtime/check.log")
    FileLogger(url: logURL).write("mode check")
    let logAttributes = try FileManager.default.attributesOfItem(atPath: logURL.path)
    try equal((logAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "log file permissions")
    var invalid = AppConfig(campus: CampusConfig(
        ssid: "Campus",
        authAdapter: .drcom,
        portalBase: "https://portal.example",
        username: "user",
        drcom: DrcomConfig(apiBase: "http://portal.example")
    ))
    do {
        try ConfigLoader.validate(invalid)
        throw CheckFailure(description: "HTTPS downgrade was accepted")
    } catch is CampusNetError {}
    invalid.campus.drcom.apiBase = "https://portal.example"
    try ConfigLoader.validate(invalid)
}

test("SRun already-online short circuit") {
    let transport = ChecksTransport { _ in
        #"campusnet_status({"error":"ok","user_name":"20260001","client_ip":"10.0.0.8"})"#
    }
    let credentials = ChecksCredentials()
    try srun(transport, credentials).authenticate()
    try equal(transport.requestedURLs.count, 1, "request count")
    try equal(credentials.reads, 0, "password reads")
}

test("SRun login hashes password and waits for status confirmation") {
    var statusCalls = 0
    let transport = ChecksTransport { url in
        if url.path.hasSuffix("/rad_user_info") {
            statusCalls += 1
            return statusCalls == 1
                ? #"campusnet_status({"error":"not_online","client_ip":"10.20.30.40"})"#
                : #"campusnet_status({"error":"ok","user_name":"20260001"})"#
        }
        if url.path.hasSuffix("/get_challenge") {
            return #"campusnet_1({"error":"ok","challenge":"srun-token-123"})"#
        }
        return #"campusnet_2({"error":"ok"})"#
    }
    let credentials = ChecksCredentials()
    let logger = ChecksLogger()
    try srun(transport, credentials, logger: logger).authenticate()
    let login = try unwrap(transport.requestedURLs.first(where: { $0.path.hasSuffix("/srun_portal") }))
    let items = try unwrap(URLComponents(url: login, resolvingAgainstBaseURL: false)?.queryItems)
    let hashed = try unwrap(items.first(where: { $0.name == "password" })?.value)
    try check(hashed.hasPrefix("{MD5}") && !hashed.contains("p@ss"), "password was not hashed")
    try equal(statusCalls, 2, "status confirmations")
    try check(!logger.messages.joined().contains("p@ss"), "password leaked to log")
}

test("Dr.COM already-online numeric IP and prefix") {
    let transport = ChecksTransport { url in
        if url.path.hasSuffix("/drcom/chkstatus") {
            return #"campusnet_identity({"v46ip":"10.20.30.40"})"#
        }
        return #"campusnet_status({"result":"1","list":[{"online_ip":"169090600","user_account":"school-20260001"}]})"#
    }
    var config = campus(.drcom)
    config.drcom.accountPrefix = "school-"
    let credentials = ChecksCredentials()
    let authenticator = try DrcomAuthenticator(
        campus: config,
        runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01),
        transport: transport,
        networkInfo: ChecksNetwork(address: "10.20.30.40"),
        credentials: credentials,
        interfaceName: "en0",
        sleeper: ChecksSleeper(),
        logger: NullLogger()
    )
    try authenticator.authenticate()
    try equal(credentials.reads, 0, "password reads")
    try check(!transport.requestedURLs.contains(where: { $0.path.hasSuffix("/login") }), "unexpected login")
}

test("Dr.COM Base64 login requires matching device IP") {
    var statusCalls = 0
    let transport = ChecksTransport { url in
        if url.path.hasSuffix("/drcom/chkstatus") {
            return #"campusnet_identity({"v46ip":"10.20.30.40"})"#
        }
        if url.path.hasSuffix("/online_list") {
            statusCalls += 1
            return statusCalls == 1
                ? #"campusnet_status({"result":"1","list":[]})"#
                : #"campusnet_status({"result":"1","list":[{"online_ip":"10.20.30.40","user_account":"20260001"}]})"#
        }
        return #"campusnet_login({"result":"1"})"#
    }
    var config = campus(.drcom)
    config.drcom.passwordEncoding = .base64
    let authenticator = try DrcomAuthenticator(
        campus: config,
        runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.03),
        transport: transport,
        networkInfo: ChecksNetwork(address: "10.20.30.40"),
        credentials: ChecksCredentials(),
        interfaceName: "en0",
        sleeper: ThreadSleeper(),
        logger: NullLogger()
    )
    try authenticator.authenticate()
    let login = try unwrap(transport.requestedURLs.first(where: { $0.path.hasSuffix("/login") }))
    let items = try unwrap(URLComponents(url: login, resolvingAgainstBaseURL: false)?.queryItems)
    try equal(
        items.first(where: { $0.name == "user_password" })?.value,
        Data("p@ss:测试".utf8).base64EncodedString(),
        "encoded password"
    )
    try equal(statusCalls, 2, "status polls")
}

test("Ruijie QuickAuth validates observed parameters and does not log the password") {
    var probes = 0
    let transport = ChecksResponseTransport { url in
        if url.host == "2.2.2.2" {
            probes += 1
            if probes == 1 {
                let body = #"<script>location.replace("http://172.16.253.121/portalScript.do?wlanuserip=10.20.30.40&amp;wlanacname=AC1&amp;vlan=77&amp;mac=aabbccddeeff&amp;hostname=mac");</script>"#
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            return HTTPResponse(statusCode: 302, body: Data(), location: "http://172.16.253.121/portalLogout.do")
        }
        if url.path == "/PortalJsonAction.do" {
            return HTTPResponse(statusCode: 200, body: Data(#"{"authByRas":false,"serverForm":{"serverip":"172.16.253.121","portalVer":"v1"},"portalconfig":{"id":"42","timestamp":"1700","uuid":"abc"}}"#.utf8))
        }
        return HTTPResponse(statusCode: 200, body: Data(#"{"code":"0","message":"认证成功"}"#.utf8))
    }
    let credentials = ChecksCredentials()
    let logger = ChecksLogger()
    let campus = CampusConfig(
        ssid: "",
        interfaceName: "en6",
        linkMode: .ethernet,
        authAdapter: .ruijieQuickAuth,
        portalBase: "http://172.16.253.121",
        username: "20260001",
        ruijie: RuijieConfig(probeURL: "http://2.2.2.2/", allowInsecureHTTP: true)
    )
    let authenticator = try RuijieQuickAuthAuthenticator(
        campus: campus,
        runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01),
        transport: transport,
        credentials: credentials,
        sleeper: ChecksSleeper(),
        logger: logger
    )
    try authenticator.authenticate()
    try equal(credentials.reads, 1, "credential reads")
    try equal(probes, 2, "probe confirmations")
    let login = try unwrap(transport.requestedURLs.first(where: { $0.path == "/quickauth.do" }))
    let items = try unwrap(URLComponents(url: login, resolvingAgainstBaseURL: false)?.queryItems)
    try equal(items.first(where: { $0.name == "mac" })?.value, "aabbccddeeff", "MAC parameter")
    try equal(items.first(where: { $0.name == "uuid" })?.value, "abc", "UUID parameter")
    try check(!logger.messages.joined().contains("p@ss:测试"), "password leaked to logger")
}

test("Ruijie explicit HTTP consent and private portal validation") {
    var config = AppConfig(campus: CampusConfig(
        ssid: "",
        interfaceName: "en6",
        linkMode: .ethernet,
        authAdapter: .ruijieQuickAuth,
        portalBase: "http://172.16.253.121",
        username: "20260001"
    ))
    do {
        try ConfigLoader.validate(config)
        throw CheckFailure(description: "plaintext HTTP accepted without consent")
    } catch is CampusNetError {}
    config.campus.ruijie.allowInsecureHTTP = true
    try ConfigLoader.validate(config)
    config.campus.portalBase = "http://203.0.113.1"
    do {
        try ConfigLoader.validate(config)
        throw CheckFailure(description: "non-private portal was accepted")
    } catch is CampusNetError {}
}

test("Ruijie QuickAuth completes against a local simulated portal over HTTP") {
    let script = """
    import http.server
    import json
    import urllib.parse

    class Handler(http.server.BaseHTTPRequestHandler):
        def send_body(self, status, body, content_type, location=None):
            data = body.encode('utf-8')
            self.send_response(status)
            self.send_header('Content-Type', content_type)
            self.send_header('Content-Length', str(len(data)))
            if location is not None:
                self.send_header('Location', location)
            self.end_headers()
            self.wfile.write(data)

        def send_json(self, value):
            self.send_body(200, json.dumps(value), 'application/json')

        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            query = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            first = lambda name: query.get(name, [''])[0]
            if parsed.path == '/':
                if getattr(self.server, 'authenticated', False):
                    self.send_body(302, '', 'text/plain', '/portalLogout.do?wlanuserip=10.20.30.40')
                    return
                port = self.server.server_port
                body = (
                    '<script>location.replace("http://127.0.0.1:%d/portalScript.do?'
                    'wlanuserip=10.20.30.40&amp;wlanacname=AC1&amp;vlan=77'
                    '&amp;mac=aabbccddeeff&amp;hostname=mac");</script>'
                ) % port
                self.send_body(200, body, 'text/html')
                return
            if parsed.path == '/PortalJsonAction.do':
                valid = (
                    first('wlanuserip') == '10.20.30.40'
                    and first('wlanacname') == 'AC1'
                    and first('mac') == 'aabbccddeeff'
                    and first('viewStatus') == '1'
                    and self.headers.get('X-Requested-With') == 'XMLHttpRequest'
                )
                if not valid:
                    self.send_json({'error': 'invalid portal configuration request'})
                    return
                self.send_json({
                    'authByRas': False,
                    'serverForm': {'serverip': '172.16.253.121', 'portalVer': 'v1'},
                    'portalconfig': {'id': '42', 'timestamp': '1700', 'uuid': 'abc'}
                })
                return
            if parsed.path == '/quickauth.do':
                expected = {
                    'userid': '20260001',
                    'passwd': 'local-only-test-password',
                    'wlanuserip': '10.20.30.40',
                    'wlanacname': 'AC1',
                    'vlan': '77',
                    'mac': 'aabbccddeeff',
                    'uuid': 'abc',
                    'timestamp': '1700'
                }
                if all(first(name) == value for name, value in expected.items()):
                    self.server.authenticated = True
                    self.send_json({'code': '0', 'message': 'ok'})
                else:
                    self.send_json({'code': '90', 'message': 'invalid request'})
                return
            self.send_body(404, 'not found', 'text/plain')

        def log_message(self, format, *args):
            pass

    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    server.authenticated = False
    print(server.server_port, flush=True)
    server.serve_forever()
    """
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", "-c", script]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
    let line = try readLine(from: pipe.fileHandleForReading)
    let port = try unwrap(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    let base = try unwrap(URL(string: "http://127.0.0.1:\(port)"))
    let campus = CampusConfig(
        ssid: "",
        interfaceName: "en6",
        linkMode: .ethernet,
        authAdapter: .ruijieQuickAuth,
        portalBase: base.absoluteString,
        username: "20260001",
        ruijie: RuijieConfig(probeURL: "\(base.absoluteString)/", allowInsecureHTTP: true)
    )
    let runtime = RuntimeConfig(authWaitSeconds: 1, pollIntervalSeconds: 0.01)
    let config = AppConfig(campus: campus, runtime: runtime)
    try ConfigLoader.validate(config)
    let logger = ChecksLogger()
    let authenticator = try RuijieQuickAuthAuthenticator(
        campus: campus,
        runtime: runtime,
        transport: URLSessionTransport(timeout: 3),
        credentials: ChecksCredentials("local-only-test-password"),
        sleeper: ThreadSleeper(),
        logger: logger
    )
    try authenticator.authenticate()
    try equal(logger.messages.last, "Campus authentication confirmed.", "portal confirmation")
    try check(!logger.messages.joined().contains("local-only-test-password"), "password leaked to logger")
}

test("runner performs no action when target SSID is absent") {
    let harness = try makeRunnerHarness(current: nil, visible: false, authError: nil)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    try equal(harness.runner.execute(), 0, "exit status")
    try equal(harness.vpn.calls, 0, "VPN starts")
    try equal(harness.auth.calls, 0, "authentication calls")
    try check(!FileManager.default.fileExists(atPath: harness.log.path), "log should not be created")
}

test("wired runner authenticates only after the interface has IPv4") {
    let directory = try makeTemp()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("config.json")
    let runtime = RuntimeConfig(
        startupDelaySeconds: 0,
        networkWaitSeconds: 0.02,
        ssidWaitSeconds: 0.02,
        authWaitSeconds: 0.2,
        vpnWaitSeconds: 0.1,
        pollIntervalSeconds: 0.005,
        logPath: "runtime/campusnet.log"
    )
    let campus = CampusConfig(
        ssid: "",
        interfaceName: "en6",
        linkMode: .ethernet,
        portalBase: "http://portal.example",
        username: "20260001"
    )
    try ConfigLoader.save(AppConfig(campus: campus, runtime: runtime), to: url)
    let wifi = ChecksWiFi()
    let network = MutableChecksNetwork("10.0.0.8")
    let auth = ChecksAuthenticator()
    let vpn = ChecksVPN()
    let runner = Runner(
        configURL: url,
        wifi: wifi,
        networkInfo: network,
        vpnStarter: vpn,
        sleeper: ChecksSleeper(),
        console: NullConsole(),
        authenticatorProvider: { _, _, _, _ in auth }
    )
    try equal(runner.execute(), 0, "runner status")
    try equal(wifi.touched, 0, "Wi-Fi calls in Ethernet mode")
    try equal(auth.calls, 1, "auth calls")
    try equal(vpn.calls, 1, "VPN calls")
}

test("runner connects, authenticates, and starts VPN in order") {
    let harness = try makeRunnerHarness(current: nil, visible: true, authError: nil)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    harness.auth.beforeReturn = {
        harness.wifi.authenticated = true
        harness.wifi.currentAfterAuth = "Campus WiFi"
    }
    try equal(harness.runner.execute(), 0, "exit status")
    try equal(harness.wifi.connects, 1, "Wi-Fi connects")
    try equal(harness.auth.calls, 1, "authentication calls")
    try equal(harness.vpn.calls, 1, "VPN starts")
}

test("authentication failure and mid-auth disconnect skip VPN") {
    let failed = try makeRunnerHarness(
        current: "Campus WiFi",
        visible: true,
        authError: CampusNetError.portalRejected("认证失败，已跳过 VPN。")
    )
    defer { try? FileManager.default.removeItem(at: failed.directory) }
    try equal(failed.runner.execute(), 1, "failure exit status")
    try equal(failed.vpn.calls, 0, "VPN after failed auth")
    let dropped = try makeRunnerHarness(current: "Campus WiFi", visible: true, authError: nil)
    defer { try? FileManager.default.removeItem(at: dropped.directory) }
    dropped.auth.beforeReturn = { dropped.wifi.current = "Other Network" }
    try equal(dropped.runner.execute(), 1, "disconnect exit status")
    try equal(dropped.vpn.calls, 0, "VPN after disconnect")
}

test("Wi-Fi inspection errors fail visibly instead of looking like an absent SSID") {
    let harness = try makeRunnerHarness(current: nil, visible: false, authError: nil)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    harness.wifi.visibleError = CampusNetError.wifiUnavailable("测试扫描失败")
    try equal(harness.runner.execute(), 1, "inspection failure status")
    try equal(harness.vpn.calls, 0, "VPN after inspection failure")
    let log = try String(contentsOf: harness.log, encoding: .utf8)
    try check(log.contains("测试扫描失败"), "inspection error was not logged")
}

test("system command runner captures status and enforces timeouts") {
    let runner = SystemCommandRunner()
    let trueResult = try runner.run(executable: "/usr/bin/true", arguments: [], timeout: 2, currentDirectory: nil)
    try equal(trueResult.status, 0, "true exit status")
    let falseResult = try runner.run(executable: "/usr/bin/false", arguments: [], timeout: 2, currentDirectory: nil)
    try equal(falseResult.status, 1, "false exit status")
    let echoResult = try runner.run(executable: "/bin/echo", arguments: ["probe"], timeout: 2, currentDirectory: nil)
    try check(echoResult.stdout.contains("probe"), "stdout was not captured")
    do {
        _ = try runner.run(executable: "/bin/sleep", arguments: ["5"], timeout: 0.1, currentDirectory: nil)
        throw CheckFailure(description: "timed-out command was reported as successful")
    } catch CampusNetError.commandTimedOut {}
}

test("Clash adapter sets the proxy only after the local port is ready") {
    let directory = try makeTemp()
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = directory.appendingPathComponent("Clash Verge.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    let commands = ChecksCommands { arguments in ProcessOutput(status: arguments.first == "-g" ? 0 : 1) }
    let ports = ChecksPorts(ready: false)
    let proxy = ChecksProxy()
    let service = SystemVPNService(
        commands: commands,
        portChecker: ports,
        proxyManager: proxy,
        sleeper: ChecksSleeper(),
        logger: ChecksLogger()
    )
    var campus = campus()
    campus.wifiService = "Wi-Fi"
    let vpn = VPNConfig(
        adapter: .clashVerge,
        setSystemProxy: true,
        clashVerge: ClashVergeConfig(appPath: app.path, port: 7897)
    )
    do {
        try service.start(vpn: vpn, campus: campus, configDirectory: directory, timeout: 0.1)
        throw CheckFailure(description: "adapter accepted an unready local port")
    } catch CampusNetError.commandFailed {}
    try equal(proxy.enabled.count, 0, "proxy changes before port readiness")
    ports.ready = true
    try service.start(vpn: vpn, campus: campus, configDirectory: directory, timeout: 0.1)
    try equal(proxy.enabled.count, 1, "proxy enable calls")
    try equal(proxy.enabled.first?.0, "Wi-Fi", "proxy service")
    try equal(proxy.enabled.first?.1, 7897, "proxy port")
}

test("OpenVPN, native macOS VPN, and custom commands use macOS adapters") {
    let directory = try makeTemp()
    defer { try? FileManager.default.removeItem(at: directory) }
    let profile = directory.appendingPathComponent("campus.ovpn")
    try Data("client\n".utf8).write(to: profile)
    let commands = ChecksCommands { arguments in
        if arguments.first == "--nc" { return ProcessOutput(status: 0, stdout: "Connected\n") }
        return ProcessOutput(status: 0)
    }
    let service = SystemVPNService(
        commands: commands,
        portChecker: ChecksPorts(ready: true),
        proxyManager: ChecksProxy(),
        sleeper: ChecksSleeper(),
        logger: ChecksLogger()
    )
    let openVPN = VPNConfig(
        adapter: .openVPN,
        openVPN: OpenVPNConfig(
            executable: "/usr/bin/true",
            profilePath: profile.path,
            arguments: ["--config", "{profile}", "--daemon", "campusnet"]
        )
    )
    try service.start(vpn: openVPN, campus: campus(), configDirectory: directory, timeout: 1)
    try check(commands.calls.contains(where: { $0.contains(profile.path) }), "profile placeholder was not resolved")
    let tailscale = VPNConfig(
        adapter: .tailscale,
        tailscale: TailscaleConfig(executable: "/usr/bin/true", arguments: ["up"])
    )
    try service.start(vpn: tailscale, campus: campus(), configDirectory: directory, timeout: 1)
    try check(commands.calls.contains(["/usr/bin/true", "up"]), "Tailscale arguments were not passed")
    let native = VPNConfig(adapter: .macOSVPN, macOSVPN: MacOSVPNConfig(serviceName: "Campus VPN"))
    try service.start(vpn: native, campus: campus(), configDirectory: directory, timeout: 1)
    try check(commands.calls.contains(["/usr/sbin/scutil", "--nc", "start", "Campus VPN"]), "native VPN was not started")
    try check(commands.calls.contains(["/usr/sbin/scutil", "--nc", "status", "Campus VPN"]), "native VPN status was not checked")
    let custom = VPNConfig(
        adapter: .custom,
        custom: CustomCommandConfig(executable: "/usr/bin/true", arguments: ["{configDir}"])
    )
    try service.start(vpn: custom, campus: campus(), configDirectory: directory, timeout: 1)
}

test("system proxy manager restores state after a partial failure") {
    let commands = ChecksCommands { arguments in
        if arguments.first == "-listnetworkserviceorder" {
            return ProcessOutput(status: 0, stdout: "(1) USB Ethernet\n(Hardware Port: Ethernet, Device: en2)\n(2) Wi-Fi\n(Hardware Port: Wi-Fi, Device: en0)\n")
        }
        if arguments.first == "-getwebproxy" {
            return ProcessOutput(status: 0, stdout: "Enabled: 0\nServer: old.local\nPort: 8080\n")
        }
        if arguments.first == "-getsecurewebproxy" {
            return ProcessOutput(status: 0, stdout: "Enabled: 1\nServer: secure.old\nPort: 8443\n")
        }
        if arguments.first == "-setsecurewebproxy" { return ProcessOutput(status: 1) }
        return ProcessOutput(status: 0)
    }
    let manager = MacOSProxyManager(commands: commands)
    try equal(try manager.serviceName(interfaceName: "en0", configuredService: ""), "Wi-Fi", "Wi-Fi service")
    do {
        try manager.enableHTTPProxy(service: "Wi-Fi", port: 7897)
        throw CheckFailure(description: "partial proxy failure was ignored")
    } catch is CampusNetError {}
    let flattened = commands.calls.map { $0.joined(separator: " ") }
    try check(flattened.contains(where: { $0.contains("-setwebproxystate Wi-Fi off") }), "web proxy was not restored")
    try check(flattened.contains(where: { $0.contains("-setsecurewebproxystate Wi-Fi on") }), "secure proxy was not restored")
}

test("launch agent contains installed paths and one-shot run command") {
    let executable = URL(fileURLWithPath: "/Users/example/Library/Application Support/CampusNet-AutoConnect/bin/campusnet")
    let config = URL(fileURLWithPath: "/Users/example/Library/Application Support/CampusNet-AutoConnect/config.json")
    let data = try LaunchAgentInstaller.makePlistData(executable: executable, config: config)
    let object = try unwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    try equal(object["Label"] as? String, LaunchAgentInstaller.label, "label")
    try equal(object["RunAtLoad"] as? Bool, true, "RunAtLoad")
    try equal(object["KeepAlive"] as? Bool, false, "KeepAlive")
    try equal(
        object["ProgramArguments"] as? [String],
        [executable.path, "run", "--config", config.path],
        "program arguments"
    )
}

test("launch agent uninstall boots out the full per-user service target") {
    let home = try makeTemp()
    defer { try? FileManager.default.removeItem(at: home) }
    let paths = AppPaths(home: home)
    try FileManager.default.createDirectory(at: paths.launchAgent.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("test".utf8).write(to: paths.launchAgent)
    let commands = ChecksCommands { _ in ProcessOutput(status: 0) }
    let installer = LaunchAgentInstaller(paths: paths, commands: commands)
    try installer.uninstall()
    try equal(
        commands.calls.first,
        ["/bin/launchctl", "bootout", "gui/\(getuid())/\(LaunchAgentInstaller.label)"],
        "bootout target"
    )
    try check(!FileManager.default.fileExists(atPath: paths.launchAgent.path), "plist was not removed")
}

test("URLSession transport talks to HTTP directly and blocks credential redirects") {
    let script = """
    import http.server
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == '/redirect':
                self.send_response(302)
                self.send_header('Location', '/ok')
                self.end_headers()
            elif self.path.startswith('/cgi-bin/rad_user_info'):
                body = b'campusnet_status({"error":"ok","user_name":"20260001"})'
                self.send_response(200)
                self.send_header('Content-Type', 'application/javascript')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            else:
                body = b'{"error":"ok"}'
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)
        def log_message(self, format, *args):
            pass
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    print(server.server_port, flush=True)
    server.serve_forever()
    """
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", "-c", script]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
    let line = try readLine(from: pipe.fileHandleForReading)
    let port = try unwrap(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    try check(SocketPortChecker().waitForTCP(host: "127.0.0.1", port: port, timeout: 1), "local listening port was not detected")
    let base = try unwrap(URL(string: "http://127.0.0.1:\(port)"))
    let transport = URLSessionTransport(timeout: 3)
    let ok = try transport.send(HTTPRequest(url: base.appendingPathComponent("ok")))
    try equal(ok.statusCode, 200, "HTTP status")
    try equal(String(data: ok.body, encoding: .utf8), #"{"error":"ok"}"#, "HTTP body")
    let redirect = try transport.send(HTTPRequest(url: base.appendingPathComponent("redirect")))
    try equal(redirect.statusCode, 302, "redirect status")

    let directory = try makeTemp()
    defer { try? FileManager.default.removeItem(at: directory) }
    let configURL = directory.appendingPathComponent("config.json")
    let runtime = RuntimeConfig(
        startupDelaySeconds: 0,
        networkWaitSeconds: 0.05,
        ssidWaitSeconds: 0.05,
        authWaitSeconds: 0.2,
        vpnWaitSeconds: 0.1,
        pollIntervalSeconds: 0.01,
        logPath: "runtime/campusnet.log"
    )
    var localCampus = campus()
    localCampus.portalBase = base.absoluteString
    let config = AppConfig(campus: localCampus, runtime: runtime)
    try ConfigLoader.save(config, to: configURL)
    let wifi = ChecksWiFi()
    wifi.current = localCampus.ssid
    wifi.visible = true
    let vpn = ChecksVPN()
    let runner = Runner(
        configURL: configURL,
        wifi: wifi,
        vpnStarter: vpn,
        sleeper: ChecksSleeper(),
        console: NullConsole(),
        verbose: true,
        authenticatorProvider: { campus, runtime, interfaceName, logger in
            try SRunAuthenticator(
                campus: campus,
                runtime: runtime,
                transport: transport,
                networkInfo: ChecksNetwork(address: "10.0.0.8"),
                credentials: ChecksCredentials(),
                interfaceName: interfaceName,
                sleeper: ChecksSleeper(),
                logger: logger
            )
        }
    )
    try equal(runner.execute(), 0, "runner exit status")
    try equal(vpn.calls, 1, "runner VPN starts")
    let log = try String(contentsOf: directory.appendingPathComponent("runtime/campusnet.log"), encoding: .utf8)
    try check(log.contains("Campus account is already online."), "confirmed status was not logged")
    try check(log.contains("Run completed."), "run was not completed")
}

if failures > 0 {
    fputs("\n\(failures) check group(s) failed.\n", stderr)
    exit(1)
}
print("\nAll \(checksRun) check groups passed.")

func makeTemp() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("campusnet-checks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func unwrap<T>(_ value: T?) throws -> T {
    guard let value = value else { throw CheckFailure(description: "unexpected nil") }
    return value
}

struct RunnerHarness {
    let directory: URL
    let log: URL
    let runner: Runner
    let wifi: ChecksWiFi
    let auth: ChecksAuthenticator
    let vpn: ChecksVPN
}

func makeRunnerHarness(current: String?, visible: Bool, authError: Error?) throws -> RunnerHarness {
    let directory = try makeTemp()
    let configURL = directory.appendingPathComponent("config.json")
    let runtime = RuntimeConfig(
        startupDelaySeconds: 0,
        networkWaitSeconds: 0.03,
        ssidWaitSeconds: 0.03,
        authWaitSeconds: 0.2,
        vpnWaitSeconds: 0.1,
        pollIntervalSeconds: 0.005,
        logPath: "runtime/campusnet.log"
    )
    try ConfigLoader.save(AppConfig(campus: campus(), runtime: runtime), to: configURL)
    let wifi = ChecksWiFi()
    wifi.current = current
    wifi.visible = visible
    let auth = ChecksAuthenticator()
    auth.error = authError
    let vpn = ChecksVPN()
    let runner = Runner(
        configURL: configURL,
        wifi: wifi,
        vpnStarter: vpn,
        sleeper: ChecksSleeper(),
        console: NullConsole(),
        verbose: true,
        authenticatorProvider: { _, _, _, _ in auth }
    )
    return RunnerHarness(
        directory: directory,
        log: directory.appendingPathComponent("runtime/campusnet.log"),
        runner: runner,
        wifi: wifi,
        auth: auth,
        vpn: vpn
    )
}

struct NullConsole: ConsoleWriting {
    func write(_ text: String) {}
}

func readLine(from handle: FileHandle) throws -> String {
    var data = Data()
    while !data.contains(0x0a) {
        let byte = handle.readData(ofLength: 1)
        if byte.isEmpty { break }
        data.append(byte)
    }
    return String(decoding: data, as: UTF8.self)
}
