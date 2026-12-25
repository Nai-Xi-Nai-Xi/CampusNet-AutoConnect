import Foundation
import XCTest
@testable import CampusNetCore

final class RunnerAndSystemTests: XCTestCase {
    func testNoVisibleNetworkDoesNothingAndWritesNoLog() throws {
        let harness = try makeHarness(current: nil, visible: false, authError: nil)
        defer { harness.cleanup() }
        let status = harness.runner.execute()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(harness.vpn.calls, 0)
        XCTAssertEqual(harness.authorizer.calls, 0)
        XCTAssertEqual(harness.wifi.connectCalls.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: harness.logURL.path))
    }

    func testDiscoveryConnectsAuthenticatesThenStartsVPN() throws {
        let harness = try makeHarness(current: nil, visible: true, authError: nil)
        defer { harness.cleanup() }
        harness.authorizer.onAuthenticate = {
            harness.wifi.authenticated = true
            harness.wifi.currentAfterAuth = "Campus WiFi"
        }
        let status = harness.runner.execute()
        XCTAssertEqual(status, 0)
        XCTAssertEqual(harness.wifi.connectCalls.count, 1)
        XCTAssertEqual(harness.authorizer.calls, 1)
        XCTAssertEqual(harness.vpn.calls, 1)
        let log = try String(contentsOf: harness.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("Connected to campus Wi-Fi"))
        XCTAssertTrue(log.contains("Run completed."))
    }

    func testAuthenticationFailureSkipsVPN() throws {
        let harness = try makeHarness(
            current: "Campus WiFi",
            visible: true,
            authError: CampusNetError.portalRejected("认证失败，已跳过 VPN。")
        )
        defer { harness.cleanup() }
        let status = harness.runner.execute()
        XCTAssertEqual(status, 1)
        XCTAssertEqual(harness.authorizer.calls, 1)
        XCTAssertEqual(harness.vpn.calls, 0)
        XCTAssertTrue(harness.console.lines.contains(where: { $0.contains("已跳过 VPN") }))
        let log = try String(contentsOf: harness.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("Run failed:"))
        XCTAssertTrue(log.contains("Run completed.") == false)
    }

    func testWiFiDisconnectDuringAuthenticationSkipsVPN() throws {
        let harness = try makeHarness(current: "Campus WiFi", visible: true, authError: nil)
        defer { harness.cleanup() }
        harness.authorizer.onAuthenticate = { harness.wifi.current = "Other Network" }
        let status = harness.runner.execute()
        XCTAssertEqual(status, 1)
        XCTAssertEqual(harness.vpn.calls, 0)
        let log = try String(contentsOf: harness.logURL, encoding: .utf8)
        XCTAssertTrue(log.contains("认证期间校园 Wi-Fi 已断开"))
    }

    func testDisabledCampusDoesNotTouchWiFiOrVPN() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var config = AppConfig(campus: sampleCampus(), runtime: RuntimeConfig(startupDelaySeconds: 0, logPath: "runtime/campusnet.log"))
        config.campus.enabled = false
        let url = directory.appendingPathComponent("config.json")
        try ConfigLoader.save(config, to: url)
        let wifi = MockWiFi()
        let vpn = MockVPN()
        let runner = Runner(configURL: url, wifi: wifi, vpnStarter: vpn, sleeper: NoopSleeper())
        XCTAssertEqual(runner.execute(), 0)
        XCTAssertEqual(wifi.currentCalls, 0)
        XCTAssertEqual(vpn.calls, 0)
    }

    func testProxyManagerFindsServiceAndRollsBackPartialFailure() throws {
        let commands = StubCommandRunner { _, arguments, _, _ in
            if arguments.first == "-listnetworkserviceorder" {
                return ProcessOutput(status: 0, stdout: """
                An asterisk (*) denotes that a network service is disabled.
                (1) USB Ethernet
                (Hardware Port: Ethernet, Device: en2)
                (2) Wi-Fi
                (Hardware Port: Wi-Fi, Device: en0)
                """)
            }
            if arguments.first == "-getwebproxy" {
                return ProcessOutput(status: 0, stdout: "Enabled: 0\nServer: old.local\nPort: 8080\n")
            }
            if arguments.first == "-getsecurewebproxy" {
                return ProcessOutput(status: 0, stdout: "Enabled: 1\nServer: secure.old\nPort: 8443\n")
            }
            if arguments.first == "-setsecurewebproxy" {
                return ProcessOutput(status: 1)
            }
            return ProcessOutput(status: 0)
        }
        let manager = MacOSProxyManager(commands: commands)
        XCTAssertEqual(try manager.serviceName(interfaceName: "en0", configuredService: ""), "Wi-Fi")
        XCTAssertThrowsError(try manager.enableHTTPProxy(service: "Wi-Fi", port: 7897))
        let flatCalls = commands.calls.map { $0.0.joined(separator: " ") }
        XCTAssertTrue(flatCalls.contains(where: { $0.contains("-setwebproxystate Wi-Fi off") }))
        XCTAssertTrue(flatCalls.contains(where: { $0.contains("-setsecurewebproxystate Wi-Fi on") }))
    }

    func testLaunchAgentPlistContainsOnlyInstalledPathsAndRunCommand() throws {
        let executable = URL(fileURLWithPath: "/Users/example/Library/Application Support/CampusNet-AutoConnect/bin/campusnet")
        let config = URL(fileURLWithPath: "/Users/example/Library/Application Support/CampusNet-AutoConnect/config.json")
        let data = try LaunchAgentInstaller.makePlistData(executable: executable, config: config)
        let object = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(object["Label"] as? String, LaunchAgentInstaller.label)
        XCTAssertEqual(object["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(object["KeepAlive"] as? Bool, false)
        XCTAssertEqual(object["ProgramArguments"] as? [String], [executable.path, "run", "--config", config.path])
    }

    func testLaunchAgentUninstallBootsOutFullServiceTarget() throws {
        let home = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = AppPaths(home: home)
        try FileManager.default.createDirectory(at: paths.launchAgent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("test".utf8).write(to: paths.launchAgent)
        let commands = StubCommandRunner { _, _, _, _ in ProcessOutput(status: 0) }
        let installer = LaunchAgentInstaller(paths: paths, commands: commands)
        try installer.uninstall()
        XCTAssertEqual(
            commands.calls.first?.0,
            ["/bin/launchctl", "bootout", "gui/\(getuid())/\(LaunchAgentInstaller.label)"]
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.launchAgent.path))
    }

    func testEthernetModeWaitsForIPv4ThenAuthenticatesAndStartsVPN() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let runtime = RuntimeConfig(
            startupDelaySeconds: 0,
            networkWaitSeconds: 0.03,
            ssidWaitSeconds: 0.03,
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
        let wifi = MockWiFi()
        let network = MutableNetworkInfo(address: "10.0.0.8")
        let authenticator = MockAuthenticator()
        let vpn = MockVPN()
        let runner = Runner(
            configURL: url,
            wifi: wifi,
            networkInfo: network,
            vpnStarter: vpn,
            sleeper: NoopSleeper(),
            authenticatorProvider: { _, _, _, _ in authenticator }
        )
        XCTAssertEqual(runner.execute(), 0)
        XCTAssertEqual(wifi.currentCalls, 0)
        XCTAssertEqual(authenticator.calls, 1)
        XCTAssertEqual(vpn.calls, 1)
        let log = try String(contentsOf: directory.appendingPathComponent("runtime/campusnet.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("Connected to campus Ethernet interface: en6"))
        XCTAssertTrue(log.contains("Run completed."))
    }

    func testEthernetWithoutIPv4IsQuietNoOp() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let runtime = RuntimeConfig(
            startupDelaySeconds: 0,
            networkWaitSeconds: 0.01,
            authWaitSeconds: 0.2,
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
        let authenticator = MockAuthenticator()
        let vpn = MockVPN()
        let runner = Runner(
            configURL: url,
            networkInfo: MutableNetworkInfo(address: nil),
            vpnStarter: vpn,
            sleeper: NoopSleeper(),
            authenticatorProvider: { _, _, _, _ in authenticator }
        )
        XCTAssertEqual(runner.execute(), 0)
        XCTAssertEqual(authenticator.calls, 0)
        XCTAssertEqual(vpn.calls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("runtime/campusnet.log").path))
    }

    func testEthernetLossDuringAuthenticationSkipsVPN() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let runtime = RuntimeConfig(
            startupDelaySeconds: 0,
            networkWaitSeconds: 0.03,
            authWaitSeconds: 0.2,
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
        let network = MutableNetworkInfo(address: "10.0.0.8")
        let authenticator = MockAuthenticator()
        let vpn = MockVPN()
        authenticator.onAuthenticate = { network.address = nil }
        let runner = Runner(
            configURL: url,
            networkInfo: network,
            vpnStarter: vpn,
            sleeper: NoopSleeper(),
            authenticatorProvider: { _, _, _, _ in authenticator }
        )
        XCTAssertEqual(runner.execute(), 1)
        XCTAssertEqual(vpn.calls, 0)
    }

    private struct Harness {
        let directory: URL
        let logURL: URL
        let runner: Runner
        let wifi: MockWiFi
        let vpn: MockVPN
        let authorizer: MockAuthenticator
        let console: RecordingConsole
        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeHarness(current: String?, visible: Bool, authError: Error?) throws -> Harness {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("config.json")
        let runtime = RuntimeConfig(
            startupDelaySeconds: 0,
            networkWaitSeconds: 0.03,
            ssidWaitSeconds: 0.03,
            authWaitSeconds: 0.2,
            vpnWaitSeconds: 0.1,
            pollIntervalSeconds: 0.005,
            logPath: "runtime/campusnet.log"
        )
        try ConfigLoader.save(AppConfig(campus: sampleCampus(), runtime: runtime), to: url)
        let wifi = MockWiFi()
        wifi.current = current
        wifi.visible = visible
        let vpn = MockVPN()
        let authorizer = MockAuthenticator()
        authorizer.error = authError
        let console = RecordingConsole()
        let runner = Runner(
            configURL: url,
            wifi: wifi,
            vpnStarter: vpn,
            sleeper: NoopSleeper(),
            console: console,
            verbose: true,
            authenticatorProvider: { _, _, _, _ in authorizer }
        )
        return Harness(
            directory: directory,
            logURL: directory.appendingPathComponent("runtime/campusnet.log"),
            runner: runner,
            wifi: wifi,
            vpn: vpn,
            authorizer: authorizer,
            console: console
        )
    }
}
