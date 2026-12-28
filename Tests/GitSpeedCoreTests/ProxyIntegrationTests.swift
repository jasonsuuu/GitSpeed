import XCTest
@testable import GitSpeedCore

final class ProxyIntegrationTests: XCTestCase {
    private var proxyPort = 32181
    private var caPath = ""

    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["GITSPEED_INTEGRATION_TESTS"] == "1",
            "需要网络环境，设置 GITSPEED_INTEGRATION_TESTS=1 后运行集成测试"
        )
        let tmp = NSTemporaryDirectory() + "gitspeed-test-\(UUID().uuidString)"
        setenv("GITSPEED_HOME", tmp, 1)
        AppPaths.ensureDirectories()
        _ = try CertificateManager.shared.ensureCA()
        caPath = AppPaths.caCertPEM.path
    }

    override func tearDown() async throws {
        ProxyEngine.shared.stop()
    }

    private func curl(_ args: [String], timeout: TimeInterval = 20) -> ProcessResult {
        ProcessRunner.run("/usr/bin/curl", arguments: args, timeout: timeout)
    }

    func testMITMSuccessInterceptAndTunnel() throws {
        var config = AppConfig()
        config.httpsPort = proxyPort
        config.httpPort = proxyPort + 1
        config.enableDnsOptimization = true
        var action = RuleAction()
        action.success = true
        action.status = 200
        config.intercepts.insert(
            InterceptGroup(domainPattern: "example.com", rules: [InterceptRule(pathPattern: ".*", action: action)]),
            at: 0
        )
        try ProxyEngine.shared.start(config: config)

        // 1. 命中 success 规则：MITM 返回自定义 200
        let mitm = curl([
            "-sS", "-x", "http://127.0.0.1:\(proxyPort)", "--cacert", caPath,
            "-o", "-", "-w", "\nHTTP:%{http_code}", "https://example.com/test"
        ])
        XCTAssertEqual(mitm.exitCode, 0, "curl 失败：\(mitm.stderr)")
        XCTAssertTrue(mitm.stdout.contains("GitSpeed 200"), "应返回 success 拦截响应：\(mitm.stdout)")
        XCTAssertTrue(mitm.stdout.contains("HTTP:200"))

        // 2. 未命中规则的域名：直连隧道，不改证书（系统根证书校验通过）
        let tunnel = curl([
            "-sS", "-x", "http://127.0.0.1:\(proxyPort)",
            "-o", "/dev/null", "-w", "HTTP:%{http_code}", "https://www.apple.com/"
        ], timeout: 25)
        XCTAssertEqual(tunnel.exitCode, 0, "curl 隧道失败：\(tunnel.stderr)")
        XCTAssertTrue(tunnel.stdout.contains("HTTP:200"), "直连隧道应返回 200：\(tunnel.stdout)")

        // 3. 明文 HTTP 代理：命中 success 规则
        let plain = curl([
            "-sS", "-x", "http://127.0.0.1:\(proxyPort)",
            "-o", "-", "-w", "\nHTTP:%{http_code}", "http://example.com/plain"
        ])
        XCTAssertEqual(plain.exitCode, 0, "curl 失败：\(plain.stderr)")
        XCTAssertTrue(plain.stdout.contains("GitSpeed 200"), plain.stdout)
    }

    func testMITMRedirectGithubRelease() throws {
        var config = AppConfig()
        config.httpsPort = proxyPort
        config.httpPort = proxyPort + 1
        try ProxyEngine.shared.start(config: config)

        let result = curl([
            "-sS", "-I", "-x", "http://127.0.0.1:\(proxyPort)", "--cacert", caPath,
            "https://github.com/apple/swift/releases/download/1.0/test.zip"
        ])
        XCTAssertEqual(result.exitCode, 0, "curl 失败：\(result.stderr)")
        XCTAssertTrue(result.stdout.contains("302"), result.stdout)
        XCTAssertTrue(result.stdout.lowercased().contains("location: https://ghp.ci/https://github.com/apple/swift/releases/download/1.0/test.zip"), result.stdout)
    }

    func testDefaultModeGithubMITM() throws {
        var config = AppConfig()
        config.httpsPort = proxyPort
        config.httpPort = proxyPort + 1
        try ProxyEngine.shared.start(config: config)

        let result = curl([
            "-sS", "-x", "http://127.0.0.1:\(proxyPort)", "--cacert", caPath,
            "-o", "/dev/null", "-w", "HTTP:%{http_code}", "https://github.com/"
        ], timeout: 30)
        XCTAssertEqual(result.exitCode, 0, "curl 失败：\(result.stderr)")
        XCTAssertTrue(result.stdout.contains("HTTP:200") || result.stdout.contains("HTTP:301"), result.stdout)
        // 确认 DNS 优选选出了 github.com 的预设 IP
        let cached = DNSOptimizer.shared.cachedResolution(for: "github.com")
        XCTAssertNotNil(cached?.chosen)
    }

    func testSafeModeTunnelDoesNotMITM() throws {
        var config = AppConfig()
        config.mode = .safe
        config.httpsPort = proxyPort
        config.httpPort = proxyPort + 1
        try ProxyEngine.shared.start(config: config)

        let result = curl([
            "-sS", "-x", "http://127.0.0.1:\(proxyPort)",
            "-o", "/dev/null", "-w", "HTTP:%{http_code}", "https://github.com/"
        ], timeout: 25)
        XCTAssertEqual(result.exitCode, 0, "curl 失败：\(result.stderr)")
        XCTAssertTrue(result.stdout.contains("HTTP:200") || result.stdout.contains("HTTP:301"), result.stdout)
    }
}
