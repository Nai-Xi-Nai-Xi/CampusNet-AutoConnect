import Foundation
import XCTest
@testable import CampusNetCore

final class RuijieAuthenticationTests: XCTestCase {
    func testAlreadyOnlineStopsWithoutCredentialRead() throws {
        let transport = ResponseStubTransport { url in
            XCTAssertEqual(url.absoluteString, "http://2.2.2.2/")
            return HTTPResponse(
                statusCode: 302,
                body: Data(),
                location: "http://172.16.253.121/portalLogout.do?wlanuserip=10.0.0.2"
            )
        }
        let credentials = MemoryCredentials()
        let logger = RecordingLogger()
        let authenticator = try makeAuthenticator(transport: transport, credentials: credentials, logger: logger)
        try authenticator.authenticate()
        XCTAssertEqual(credentials.readCount, 0)
        XCTAssertEqual(transport.requestedURLs.count, 1)
        XCTAssertEqual(logger.messages, ["Campus account is already online."])
    }

    func testQuickAuthLoginSendsObservedParametersThenConfirmsOnline() throws {
        var probeCalls = 0
        let transport = ResponseStubTransport { url in
            if url.host == "2.2.2.2" {
                probeCalls += 1
                if probeCalls == 1 { return Self.needLoginResponse() }
                return HTTPResponse(
                    statusCode: 302,
                    body: Data(),
                    location: "http://172.16.253.121/portalLogout.do"
                )
            }
            if url.path == "/PortalJsonAction.do" {
                return Self.jsonResponse(#"{"authByRas":false,"serverForm":{"serverip":"172.16.253.121","portalVer":1},"portalconfig":{"id":42,"timestamp":1700,"uuid":"abc"}}"#)
            }
            if url.path == "/quickauth.do" {
                return Self.jsonResponse(#"{"code":"0","message":"认证成功"}"#)
            }
            throw CampusNetError.portalUnreachable
        }
        let credentials = MemoryCredentials()
        let logger = RecordingLogger()
        let authenticator = try makeAuthenticator(
            transport: transport,
            credentials: credentials,
            logger: logger,
            runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01)
        )
        try authenticator.authenticate()

        XCTAssertEqual(credentials.readCount, 1)
        XCTAssertEqual(probeCalls, 2)
        let configRequest = try XCTUnwrap(transport.requestedURLs.first(where: { $0.path == "/PortalJsonAction.do" }))
        XCTAssertEqual(
            URLComponents(url: configRequest, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "viewStatus" })?.value,
            "1"
        )
        let loginRequest = try XCTUnwrap(transport.requestedURLs.first(where: { $0.path == "/quickauth.do" }))
        let items = try XCTUnwrap(URLComponents(url: loginRequest, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first(where: { $0.name == "userid" })?.value, "20260001")
        XCTAssertEqual(items.first(where: { $0.name == "passwd" })?.value, "p@ss:测试")
        XCTAssertEqual(items.first(where: { $0.name == "wlanuserip" })?.value, "10.20.30.40")
        XCTAssertEqual(items.first(where: { $0.name == "wlanacname" })?.value, "AC1")
        XCTAssertEqual(items.first(where: { $0.name == "mac" })?.value, "aabbccddeeff")
        XCTAssertEqual(items.first(where: { $0.name == "uuid" })?.value, "abc")
        XCTAssertEqual(items.first(where: { $0.name == "portalpageid" })?.value, "42")
        XCTAssertEqual(items.first(where: { $0.name == "timestamp" })?.value, "1700")
        XCTAssertEqual(items.first(where: { $0.name == "version" })?.value, "1")
        XCTAssertFalse(logger.messages.joined().contains("p@ss:测试"))
        XCTAssertTrue(logger.messages.contains("Campus login request submitted."))
        XCTAssertEqual(logger.messages.last, "Campus authentication confirmed.")
    }

    func testTerminalOrSharingLimitStopsWithoutRawMessageLogging() throws {
        let transport = ResponseStubTransport { url in
            if url.host == "2.2.2.2" { return Self.needLoginResponse() }
            if url.path == "/PortalJsonAction.do" {
                return Self.jsonResponse(#"{"authByRas":false,"serverForm":{"serverip":"172.16.253.121","portalVer":"v1"},"portalconfig":{"id":"42","timestamp":"1700","uuid":"abc"}}"#)
            }
            return Self.jsonResponse(#"{"code":"9","message":"已达到允许的终端数量上限，禁止共享"}"#)
        }
        let logger = RecordingLogger()
        let authenticator = try makeAuthenticator(
            transport: transport,
            credentials: MemoryCredentials(),
            logger: logger
        )
        XCTAssertThrowsError(try authenticator.authenticate()) { error in
            XCTAssertTrue(error.localizedDescription.contains("终端数量或共享限制"))
        }
        XCTAssertFalse(logger.messages.joined().contains("禁止共享"))
        XCTAssertEqual(transport.requestedURLs.filter { $0.path == "/quickauth.do" }.count, 1)
    }

    func testRSAPortalStopsBeforeReadingPassword() throws {
        let transport = ResponseStubTransport { url in
            if url.host == "2.2.2.2" { return Self.needLoginResponse() }
            return Self.jsonResponse(#"{"authByRas":true}"#)
        }
        let credentials = MemoryCredentials()
        let authenticator = try makeAuthenticator(transport: transport, credentials: credentials)
        XCTAssertThrowsError(try authenticator.authenticate()) { error in
            XCTAssertTrue(error.localizedDescription.contains("RSA"))
        }
        XCTAssertEqual(credentials.readCount, 0)
    }

    func testWrongPasswordStopsAfterOneRequestWithoutLoggingPortalMessage() throws {
        let transport = ResponseStubTransport { url in
            if url.host == "2.2.2.2" { return Self.needLoginResponse() }
            if url.path == "/PortalJsonAction.do" {
                return Self.jsonResponse(#"{"authByRas":false,"serverForm":{"serverip":"172.16.253.121","portalVer":"v1"},"portalconfig":{"id":"42","timestamp":"1700","uuid":"abc"}}"#)
            }
            return Self.jsonResponse(#"{"code":"1","message":"用户名或密码错误"}"#)
        }
        let credentials = MemoryCredentials()
        let logger = RecordingLogger()
        let authenticator = try makeAuthenticator(
            transport: transport,
            credentials: credentials,
            logger: logger
        )
        XCTAssertThrowsError(try authenticator.authenticate()) { error in
            XCTAssertTrue(error.localizedDescription.contains("账号、密码或账号状态"))
        }
        XCTAssertEqual(credentials.readCount, 1)
        XCTAssertEqual(transport.requestedURLs.filter { $0.path == "/quickauth.do" }.count, 1)
        XCTAssertFalse(logger.messages.joined().contains("用户名或密码错误"))
        XCTAssertFalse(logger.messages.joined().contains("p@ss:测试"))
    }

    func testUnreachablePortalStopsBeforeReadingPassword() throws {
        let transport = ResponseStubTransport { _ in
            throw CampusNetError.portalUnreachable
        }
        let credentials = MemoryCredentials()
        let authenticator = try makeAuthenticator(transport: transport, credentials: credentials)
        XCTAssertThrowsError(try authenticator.authenticate()) { error in
            XCTAssertEqual(error as? CampusNetError, .portalUnreachable)
        }
        XCTAssertEqual(credentials.readCount, 0)
    }

    private func makeAuthenticator(
        transport: HTTPTransport,
        credentials: MemoryCredentials,
        logger: EventLogging = NullLogger(),
        runtime: RuntimeConfig = RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01)
    ) throws -> RuijieQuickAuthAuthenticator {
        let campus = CampusConfig(
            ssid: "",
            interfaceName: "en6",
            linkMode: .ethernet,
            authAdapter: .ruijieQuickAuth,
            portalBase: "http://172.16.253.121",
            username: "20260001",
            ruijie: RuijieConfig(probeURL: "http://2.2.2.2/", allowInsecureHTTP: true)
        )
        return try RuijieQuickAuthAuthenticator(
            campus: campus,
            runtime: runtime,
            transport: transport,
            credentials: credentials,
            sleeper: NoopSleeper(),
            logger: logger
        )
    }

    private static func needLoginResponse() -> HTTPResponse {
        let body = #"<script>location.replace("http://172.16.253.121/portalScript.do?wlanuserip=10.20.30.40&amp;wlanacname=AC1&amp;vlan=77&amp;mac=aabbccddeeff&amp;hostname=mac");</script>"#
        return HTTPResponse(statusCode: 200, body: Data(body.utf8))
    }

    private static func jsonResponse(_ json: String) -> HTTPResponse {
        HTTPResponse(statusCode: 200, body: Data(json.utf8))
    }
}
