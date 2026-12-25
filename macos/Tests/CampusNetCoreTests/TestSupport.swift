import Foundation
@testable import CampusNetCore

final class StubTransport: HTTPTransport {
    var handler: (URL) throws -> String
    var requestedURLs: [URL] = []

    init(handler: @escaping (URL) throws -> String) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) throws -> HTTPResponse {
        requestedURLs.append(request.url)
        let body = try handler(request.url)
        return HTTPResponse(statusCode: 200, body: Data(body.utf8))
    }
}

final class ResponseStubTransport: HTTPTransport {
    var handler: (URL) throws -> HTTPResponse
    var requestedURLs: [URL] = []

    init(handler: @escaping (URL) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest) throws -> HTTPResponse {
        requestedURLs.append(request.url)
        return try handler(request.url)
    }
}

final class MemoryCredentials: CredentialStoring {
    var password: String?
    var readCount = 0

    init(password: String? = "p@ss:测试") {
        self.password = password
    }

    func readPassword() throws -> String {
        readCount += 1
        guard let password = password else { throw CampusNetError.credentialMissing }
        return password
    }
}

struct FixedNetworkInfo: LocalAddressProviding {
    var address: String?
    func ipv4(interfaceName: String?) -> String? { address }
}

final class MutableNetworkInfo: LocalAddressProviding {
    var address: String?
    init(address: String?) { self.address = address }
    func ipv4(interfaceName: String?) -> String? { address }
}

final class RecordingLogger: EventLogging {
    var messages: [String] = []
    func write(_ message: String) { messages.append(message) }
}

struct NoopSleeper: Sleeping {
    func sleep(seconds: TimeInterval) {}
}

final class MockWiFi: WiFiControlling {
    var defaultInterface = "en0"
    var current: String?
    var visible = false
    var currentAfterAuth: String?
    var authenticated = false
    var connectCalls: [(String, String?)] = []
    var currentCalls = 0

    func defaultInterfaceName() throws -> String { defaultInterface }

    func currentSSID(interfaceName: String?) throws -> String? {
        currentCalls += 1
        return authenticated ? (currentAfterAuth ?? current) : current
    }

    func isVisible(ssid: String, interfaceName: String?) throws -> Bool { visible }

    func connect(to ssid: String, interfaceName: String?) throws {
        connectCalls.append((ssid, interfaceName))
        current = ssid
    }
}

final class MockAuthenticator: CampusAuthenticating {
    var error: Error?
    var onAuthenticate: (() -> Void)?
    var calls = 0

    func authenticate() throws {
        calls += 1
        onAuthenticate?()
        if let error = error { throw error }
    }
}

final class MockVPN: VPNStarting {
    var calls = 0
    var error: Error?

    func start(vpn: VPNConfig, campus: CampusConfig, configDirectory: URL, timeout: TimeInterval) throws {
        calls += 1
        if let error = error { throw error }
    }
}

final class RecordingConsole: ConsoleWriting {
    var lines: [String] = []
    func write(_ text: String) { lines.append(text) }
}

final class StubCommandRunner: CommandExecuting {
    var handler: (String, [String], TimeInterval?, URL?) throws -> ProcessOutput
    var calls: [([String], ProcessOutput)] = []

    init(handler: @escaping (String, [String], TimeInterval?, URL?) throws -> ProcessOutput) {
        self.handler = handler
    }

    func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval?,
        currentDirectory: URL?
    ) throws -> ProcessOutput {
        let output = try handler(executable, arguments, timeout, currentDirectory)
        calls.append(([executable] + arguments, output))
        return output
    }
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("campusnet-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func sampleCampus(adapter: AuthenticationAdapter = .srun) -> CampusConfig {
    CampusConfig(
        ssid: "Campus WiFi",
        portalBase: "http://portal.example",
        acID: "1",
        username: "20260001",
        drcom: DrcomConfig(
            apiBase: adapter == .drcom ? "http://portal.example" : "",
            acIP: "",
            accountPrefix: "",
            passwordEncoding: .plain
        )
    ).withAdapter(adapter)
}

private extension CampusConfig {
    func withAdapter(_ adapter: AuthenticationAdapter) -> CampusConfig {
        var copy = self
        copy.authAdapter = adapter
        return copy
    }
}
