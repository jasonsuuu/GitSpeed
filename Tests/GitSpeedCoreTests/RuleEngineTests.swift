import XCTest
@testable import GitSpeedCore

final class RuleEngineTests: XCTestCase {
    func testDomainMatching() {
        XCTAssertTrue(PatternMatcher.matchDomain("api.github.com", pattern: "api.github.com"))
        XCTAssertFalse(PatternMatcher.matchDomain("xapi.github.com", pattern: "api.github.com"))
        XCTAssertTrue(PatternMatcher.matchDomain("raw.githubusercontent.com", pattern: "*.githubusercontent.com"))
        XCTAssertTrue(PatternMatcher.matchDomain("registry-1.docker.io", pattern: "^(registry-1|index)\\.docker\\.io$"))
        XCTAssertTrue(PatternMatcher.matchDomain("foo.docker.com", pattern: "*docker*"))
    }

    func testDefaultRulesGithubRedirect() {
        let engine = RuleEngine(groups: DefaultConfig.defaultInterceptGroups)
        let resolved = engine.resolve(
            host: "github.com",
            path: "/owner/repo/releases/download/v1.0/app.zip",
            method: "GET",
            requestHeaders: ["host": "github.com"]
        )
        XCTAssertNotNil(resolved)
        if case .redirect(let location, _) = resolved?.terminal {
            XCTAssertEqual(location, "https://ghp.ci/https://github.com/owner/repo/releases/download/v1.0/app.zip")
        } else {
            XCTFail("应命中重定向规则")
        }
    }

    func testDefaultRulesGithubSni() {
        let engine = RuleEngine(groups: DefaultConfig.defaultInterceptGroups)
        let resolved = engine.resolve(
            host: "api.github.com",
            path: "/repos/apple/swift",
            method: "GET",
            requestHeaders: [:]
        )
        XCTAssertEqual(resolved?.sniOverride, .host("baidu.com"))
        XCTAssertNil(resolved?.terminal)
    }

    func testProxyTargetBuild() {
        let engine = RuleEngine(groups: DefaultConfig.defaultInterceptGroups)
        let resolved = engine.resolve(
            host: "ajax.googleapis.com",
            path: "/ajax/libs/jquery/1.12.4/jquery.min.js",
            method: "GET",
            requestHeaders: [:]
        )
        XCTAssertEqual(resolved?.proxyTarget?.host, "ajax.proxy.ustclug.org")
        XCTAssertEqual(resolved?.proxyTarget?.path, "/ajax/libs/jquery/1.12.4/jquery.min.js")
        XCTAssertEqual(resolved?.proxyTarget?.scheme, "https")
    }

    func testOptionsIntercept() {
        let action = RuleAction()
        var a = action
        a.options = true
        let groups = [InterceptGroup(domainPattern: "example.com", rules: [InterceptRule(pathPattern: ".*", action: a)])]
        let engine = RuleEngine(groups: groups)
        let resolved = engine.resolve(
            host: "example.com",
            path: "/x",
            method: "OPTIONS",
            requestHeaders: ["origin": "https://foo.com"]
        )
        if case .options(let status, _) = resolved?.terminal {
            XCTAssertEqual(status, 200)
        } else {
            XCTFail("应命中 OPTIONS 预检")
        }
    }
}
