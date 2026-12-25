import Foundation
import XCTest
@testable import CampusNetCore

final class CryptoAndConfigTests: XCTestCase {
    func testSRunCryptoMatchesIndependentVectors() throws {
        XCTAssertEqual(
            SRunCrypto.hmacMD5Hex(key: "srun-token-123", message: "p@ss:测试"),
            "a3777f8cbb1348030aa06fe08fb57cfc"
        )
        XCTAssertEqual(SRunCrypto.sha1Hex("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
        let json = #"{"username":"20260001","password":"p@ss:测试","ip":"10.20.30.40","acid":"1","enc_ver":"srun_bx1"}"#
        XCTAssertEqual(
            try SRunCrypto.srunInfo(json: json, token: "srun-token-123"),
            "{SRBX1}pmrQpQ4NrQwyKess2GbfvENJKM6fyTawSGmbLRiVgDsl5q2G3n0YO8yQHkr7xtFxc3J32MIlIPfL0H25wkEGL1/XSTAYOd8emKuea+r+IfkLsuVLEP6gHoDPNm+6+vs1jIt6O4kafhH="
        )
    }

    func testQueryEncodingAndIPv4Conversion() {
        XCTAssertEqual(
            PortalQuery.encode([("a", "x y"), ("password", "{MD5}ab")]),
            "a=x%20y&password=%7BMD5%7Dab"
        )
        XCTAssertEqual(PortalQuery.ipv4Number("10.20.30.40"), 169_090_600)
        XCTAssertNil(PortalQuery.ipv4Number("10.20.30.999"))
    }

    func testJSONPAcceptsWrappedAndBareObjects() throws {
        let wrapped = try JSONP.decode(Data("callback_1({\"error\":\"ok\"});".utf8))
        XCTAssertEqual(JSONP.string(wrapped["error"]), "ok")
        let bare = try JSONP.decode(Data("{\"result\":1}".utf8))
        XCTAssertEqual(JSONP.string(bare["result"]), "1")
        XCTAssertThrowsError(try JSONP.decode(Data("<html>login</html>".utf8)))
    }

    func testConfigRoundTripAndDefaults() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let config = AppConfig(campus: sampleCampus())
        try ConfigLoader.save(config, to: url)
        let loaded = try ConfigLoader.load(from: url)
        XCTAssertEqual(loaded, config)
        XCTAssertEqual(try posixPermissions(of: url), 0o600)
        let nested = directory.appendingPathComponent("private/runtime/config.json")
        try ConfigLoader.save(config, to: nested)
        XCTAssertEqual(try posixPermissions(of: nested.deletingLastPathComponent()), 0o700)
        let logURL = nested.deletingLastPathComponent().appendingPathComponent("runtime/check.log")
        FileLogger(url: logURL).write("mode check")
        XCTAssertEqual(try posixPermissions(of: logURL), 0o600)
    }

    func testDrcomRejectsHTTPDowngradeAndCrossHostAPI() {
        var config = AppConfig(campus: CampusConfig(
            ssid: "Campus",
            authAdapter: .drcom,
            portalBase: "https://portal.example",
            username: "user",
            drcom: DrcomConfig(apiBase: "http://portal.example")
        ))
        XCTAssertThrowsError(try ConfigLoader.validate(config))
        config.campus.drcom.apiBase = "https://other.example"
        XCTAssertThrowsError(try ConfigLoader.validate(config))
        config.campus.drcom.apiBase = "https://portal.example"
        XCTAssertNoThrow(try ConfigLoader.validate(config))
    }

    func testOldConfigDefaultsToWiFiAndEthernetRequiresInterface() throws {
        let oldJSON = """
        {"campus":{"ssid":"Old WiFi","portalBase":"http://10.0.0.1","username":"user","authAdapter":"SRun"}}
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(oldJSON.utf8))
        XCTAssertEqual(decoded.campus.linkMode, .wifi)
        XCTAssertEqual(decoded.campus.ruijie, RuijieConfig())

        var wired = decoded
        wired.campus.linkMode = .ethernet
        wired.campus.interfaceName = ""
        XCTAssertThrowsError(try ConfigLoader.validate(wired))
        wired.campus.interfaceName = "en6"
        XCTAssertNoThrow(try ConfigLoader.validate(wired))
    }

    func testRuijieRequiresExplicitPlaintextConsentAndPrivatePortal() {
        var config = AppConfig(campus: CampusConfig(
            ssid: "",
            interfaceName: "en6",
            linkMode: .ethernet,
            authAdapter: .ruijieQuickAuth,
            portalBase: "http://172.16.253.121",
            username: "user"
        ))
        XCTAssertThrowsError(try ConfigLoader.validate(config))
        config.campus.ruijie.allowInsecureHTTP = true
        XCTAssertNoThrow(try ConfigLoader.validate(config))
        config.campus.portalBase = "http://203.0.113.10"
        XCTAssertThrowsError(try ConfigLoader.validate(config))
        config.campus.portalBase = "https://portal.example"
        XCTAssertThrowsError(try ConfigLoader.validate(config))
        config.campus.portalBase = "http://127.0.0.1:8080"
        XCTAssertNoThrow(try ConfigLoader.validate(config))
        config.campus.portalBase = "http://169.254.1.1"
        XCTAssertThrowsError(try ConfigLoader.validate(config))
    }

    private func posixPermissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}
