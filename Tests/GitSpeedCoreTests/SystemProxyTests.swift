import XCTest
@testable import GitSpeedCore

final class SystemProxyTests: XCTestCase {
    func testParseServiceOrder() {
        let sample = """
        An asterisk (*) denotes that a network service is disabled.
        (1) Thunderbolt Bridge
        (Hardware Port: Thunderbolt Bridge, Device: bridge0)

        (2) Wi-Fi
        (Hardware Port: Wi-Fi, Device: en0)

        (3) iPhone USB
        (Hardware Port: iPhone USB, Device: en5)
        """
        let services = SystemProxyManager.parseServiceOrder(sample)
        XCTAssertEqual(services.count, 3)
        XCTAssertEqual(services[0].name, "Thunderbolt Bridge")
        XCTAssertEqual(services[0].device, "bridge0")
        XCTAssertEqual(services[1].name, "Wi-Fi")
        XCTAssertEqual(services[1].device, "en0")
        XCTAssertEqual(services[2].name, "iPhone USB")
        XCTAssertEqual(services[2].device, "en5")
    }

    func testActiveServiceMatchesDefaultRoute() throws {
        let route = ProcessRunner.run("/sbin/route", arguments: ["-n", "get", "default"])
        var device: String?
        for line in route.stdout.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("interface:") {
                device = text.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces)
                break
            }
        }
        guard let device else { throw XCTSkip("当前没有默认路由") }
        let service = SystemProxyManager.shared.activeService()
        XCTAssertNotNil(service)
        let order = ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-listnetworkserviceorder"]).stdout
        let services = SystemProxyManager.parseServiceOrder(order)
        if let matched = services.first(where: { $0.device == device }) {
            XCTAssertEqual(service, matched.name, "应匹配默认路由设备 \(device) 对应的网络服务")
        }
    }
}
