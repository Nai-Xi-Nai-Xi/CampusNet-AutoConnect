import Foundation
import XCTest
@testable import CampusNetCore

final class PortalAuthenticationTests: XCTestCase {
    func testSRunAlreadyOnlineDoesNotReadPasswordOrLogin() throws {
        let transport = StubTransport { _ in
            #"campusnet_status({"error":"ok","user_name":"20260001","client_ip":"10.0.0.8"})"#
        }
        let credentials = MemoryCredentials()
        let logger = RecordingLogger()
        let authenticator = try makeSRun(transport: transport, credentials: credentials, logger: logger)
        try authenticator.authenticate()
        XCTAssertEqual(transport.requestedURLs.count, 1)
        XCTAssertEqual(credentials.readCount, 0)
        XCTAssertTrue(logger.messages.contains("Campus account is already online."))
    }

    func testSRunLoginUsesHashedPasswordAndRequiresConfirmedStatus() throws {
        var statusCalls = 0
        let transport = StubTransport { url in
            let path = url.path
            if path.hasSuffix("/rad_user_info") {
                statusCalls += 1
                if statusCalls == 1 {
                    return #"campusnet_status({"error":"not_online","client_ip":"10.20.30.40"})"#
                }
                return #"campusnet_status({"error":"ok","user_name":"20260001"})"#
            }
            if path.hasSuffix("/get_challenge") {
                return #"campusnet_1({"error":"ok","challenge":"srun-token-123"})"#
            }
            if path.hasSuffix("/srun_portal") {
                return #"campusnet_2({"error":"ok"})"#
            }
            throw CampusNetError.portalUnreachable
        }
        let credentials = MemoryCredentials()
        let logger = RecordingLogger()
        let authenticator = try makeSRun(
            transport: transport,
            credentials: credentials,
            logger: logger,
            runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01)
        )
        try authenticator.authenticate()

        XCTAssertEqual(credentials.readCount, 1)
        XCTAssertEqual(statusCalls, 2)
        let login = try XCTUnwrap(transport.requestedURLs.first(where: { $0.path.hasSuffix("/srun_portal") }))
        let query = try XCTUnwrap(URLComponents(url: login, resolvingAgainstBaseURL: false)?.queryItems)
        let passwordItem = try XCTUnwrap(query.first(where: { $0.name == "password" })?.value)
        XCTAssertTrue(passwordItem.hasPrefix("{MD5}"))
        XCTAssertFalse(passwordItem.contains("p@ss"))
        let info = try XCTUnwrap(query.first(where: { $0.name == "info" })?.value)
        XCTAssertTrue(info.hasPrefix("{SRBX1}"))
        XCTAssertFalse(info.contains("p@ss"))
        XCTAssertFalse(logger.messages.joined(separator: "\n").contains("p@ss"))
    }

    func testSRunRejectedLoginNeverStartsPollingLoop() throws {
        let transport = StubTransport { url in
            if url.path.hasSuffix("/rad_user_info") {
                return #"campusnet_status({"error":"not_online","client_ip":"10.20.30.40"})"#
            }
            if url.path.hasSuffix("/get_challenge") {
                return #"campusnet_1({"error":"ok","challenge":"token"})"#
            }
            return #"campusnet_2({"error":"login_error"})"#
        }
        let authenticator = try makeSRun(transport: transport, credentials: MemoryCredentials())
        XCTAssertThrowsError(try authenticator.authenticate()) { error in
            XCTAssertEqual(error as? CampusNetError, .portalRejected("深澜认证服务器拒绝了登录请求。"))
        }
        XCTAssertEqual(transport.requestedURLs.filter { $0.path.hasSuffix("/srun_portal") }.count, 1)
    }

    func testDrcomAlreadyOnlineMatchesNumericIPAndPrefix() throws {
        let transport = StubTransport { url in
            if url.path.hasSuffix("/drcom/chkstatus") {
                return #"campusnet_identity({"v46ip":"10.20.30.40"})"#
            }
            return #"campusnet_status({"result":"1","list":[{"online_ip":"169090600","user_account":"school-20260001"}]})"#
        }
        let credentials = MemoryCredentials()
        var campus = sampleCampus(adapter: .drcom)
        campus.drcom.accountPrefix = "school-"
        let authenticator = try DrcomAuthenticator(
            campus: campus,
            runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01),
            transport: transport,
            networkInfo: FixedNetworkInfo(address: "10.20.30.40"),
            credentials: credentials,
            interfaceName: "en0",
            sleeper: NoopSleeper(),
            logger: RecordingLogger()
        )
        try authenticator.authenticate()
        XCTAssertEqual(credentials.readCount, 0)
        XCTAssertFalse(transport.requestedURLs.contains(where: { $0.path.hasSuffix("/login") }))
    }

    func testDrcomBase64LoginIsConfirmedByDeviceIP() throws {
        var statusCalls = 0
        let transport = StubTransport { url in
            if url.path.hasSuffix("/drcom/chkstatus") {
                return #"campusnet_identity({"v46ip":"10.20.30.40"})"#
            }
            if url.path.hasSuffix("/online_list") {
                statusCalls += 1
                if statusCalls == 1 {
                    return #"campusnet_status({"result":"1","list":[]})"#
                }
                return #"campusnet_status({"result":"1","list":[{"online_ip":"10.20.30.40","user_account":"20260001"}]})"#
            }
            if url.path.hasSuffix("/login") {
                return #"campusnet_login({"result":"1"})"#
            }
            throw CampusNetError.portalUnreachable
        }
        let credentials = MemoryCredentials()
        var campus = sampleCampus(adapter: .drcom)
        campus.drcom.passwordEncoding = .base64
        let authenticator = try DrcomAuthenticator(
            campus: campus,
            runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01),
            transport: transport,
            networkInfo: FixedNetworkInfo(address: "10.20.30.40"),
            credentials: credentials,
            interfaceName: "en0",
            sleeper: NoopSleeper(),
            logger: RecordingLogger()
        )
        try authenticator.authenticate()
        let login = try XCTUnwrap(transport.requestedURLs.first(where: { $0.path.hasSuffix("/login") }))
        let items = try XCTUnwrap(URLComponents(url: login, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(
            items.first(where: { $0.name == "user_password" })?.value,
            Data("p@ss:测试".utf8).base64EncodedString()
        )
        XCTAssertEqual(statusCalls, 2)
        XCTAssertEqual(credentials.readCount, 1)
    }

    func testDrcomRejectsSessionOwnedByAnotherAccount() throws {
        let transport = StubTransport { url in
            if url.path.hasSuffix("/drcom/chkstatus") {
                return #"campusnet_identity({"v46ip":"10.20.30.40"})"#
            }
            return #"campusnet_status({"result":"1","list":[{"online_ip":"10.20.30.40","user_account":"someone-else"}]})"#
        }
        let authenticator = try DrcomAuthenticator(
            campus: sampleCampus(adapter: .drcom),
            runtime: RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01),
            transport: transport,
            networkInfo: FixedNetworkInfo(address: "10.20.30.40"),
            credentials: MemoryCredentials(),
            interfaceName: "en0",
            sleeper: NoopSleeper(),
            logger: NullLogger()
        )
        XCTAssertThrowsError(try authenticator.authenticate()) { error in
            XCTAssertTrue(error.localizedDescription.contains("另一个账号"))
        }
    }

    private func makeSRun(
        transport: HTTPTransport,
        credentials: MemoryCredentials,
        logger: EventLogging = NullLogger(),
        runtime: RuntimeConfig = RuntimeConfig(authWaitSeconds: 0.2, pollIntervalSeconds: 0.01)
    ) throws -> SRunAuthenticator {
        try SRunAuthenticator(
            campus: sampleCampus(),
            runtime: runtime,
            transport: transport,
            networkInfo: FixedNetworkInfo(address: nil),
            credentials: credentials,
            interfaceName: "en0",
            sleeper: NoopSleeper(),
            logger: logger
        )
    }
}
