import XCTest
@testable import GitSpeedCore

final class CertificateTrustTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["GITSPEED_CERT_TESTS"] == "1",
            "会临时修改当前用户钥匙串信任设置，设置 GITSPEED_CERT_TESTS=1 后运行"
        )
        let tmp = NSTemporaryDirectory() + "gitspeed-cert-test-\(UUID().uuidString)"
        setenv("GITSPEED_HOME", tmp, 1)
        AppPaths.ensureDirectories()
    }

    func testInstallAndRestoreTrust() throws {
        _ = try CertificateManager.shared.ensureCA()
        defer { try? CertificateManager.shared.restoreTrust() }
        var info = CertificateManager.shared.caInfo()
        XCTAssertTrue(info.exists)
        XCTAssertFalse(info.trusted)

        try CertificateManager.shared.installTrust()
        info = CertificateManager.shared.caInfo()
        XCTAssertTrue(info.trusted, "安装后应处于受信任状态")
        XCTAssertTrue(info.certInLoginKeychain, "证书应写入登录钥匙串")

        try CertificateManager.shared.restoreTrust()
        info = CertificateManager.shared.caInfo()
        XCTAssertFalse(info.trusted, "还原后应不再受信任")
        XCTAssertFalse(info.certInLoginKeychain, "还原后登录钥匙串中不应再有证书")
        XCTAssertFalse(info.certInSystemKeychain)
    }
}
