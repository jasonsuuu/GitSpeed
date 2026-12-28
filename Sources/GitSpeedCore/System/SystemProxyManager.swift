import Foundation

public struct SystemProxyStatus: Equatable {
    public let service: String
    public let secureEnabled: Bool
    public let secureServer: String
    public let securePort: Int
    public let webEnabled: Bool
    public let webServer: String
    public let webPort: Int
    public let bypassDomains: [String]
    public let enabledByUs: Bool
}

public enum SystemProxyError: LocalizedError {
    case noNetworkService
    case commandFailed(String)
    case userCancelled

    public var errorDescription: String? {
        switch self {
        case .noNetworkService: return "未找到可用的网络服务"
        case .commandFailed(let msg): return "系统代理命令执行失败：\(msg)"
        case .userCancelled: return "已取消管理员授权"
        }
    }
}

/// 通过 networksetup 设置 / 还原 macOS 系统代理，并备份原始配置。
public final class SystemProxyManager {
    public static let shared = SystemProxyManager()

    private let lock = NSLock()
    private var state: PersistedState

    private init() {
        state = StateStore.load()
    }

    // MARK: - Query

    public func activeService() -> String? {
        var device: String?
        let route = ProcessRunner.run("/sbin/route", arguments: ["-n", "get", "default"])
        for line in route.stdout.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("interface:") {
                device = text.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces)
                break
            }
        }

        let order = ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-listnetworkserviceorder"])
        let services = SystemProxyManager.parseServiceOrder(order.stdout)
        if let device, let matched = services.first(where: { $0.device == device }) {
            return matched.name
        }

        let all = ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-listallnetworkservices"])
        for rawLine in all.stdout.split(separator: "\n").dropFirst() {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("*") { continue }
            return line
        }
        return services.first?.name
    }

    /// 解析 `networksetup -listnetworkserviceorder` 输出，得到 (服务名, 设备名) 列表。
    static func parseServiceOrder(_ output: String) -> [(name: String, device: String)] {
        var services: [(name: String, device: String)] = []
        var pendingName: String?
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("("), let close = line.firstIndex(of: ")") else { continue }
            let after = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            if line.contains("Hardware Port:") || after.contains("Device:") {
                // 形如 (Hardware Port: Wi-Fi, Device: en0)
                guard let name = pendingName, let devRange = line.range(of: "Device:") else { continue }
                let dev = line[devRange.upperBound...]
                    .replacingOccurrences(of: ")", with: "")
                    .trimmingCharacters(in: .whitespaces)
                services.append((name, dev))
                pendingName = nil
            } else if !after.isEmpty {
                // 形如 (1) Wi-Fi 或 (*) Bluetooth PAN
                pendingName = after
            }
        }
        return services
    }

    public func currentStatus() -> SystemProxyStatus? {
        guard let service = activeService() else { return nil }
        let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
        let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
        let bypass = parseBypass(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getproxybypassdomains", service]).stdout)
        lock.lock()
        let enabledByUs = state.systemProxyEnabledByUs
        lock.unlock()
        return SystemProxyStatus(
            service: service,
            secureEnabled: secure.enabled, secureServer: secure.server, securePort: secure.port,
            webEnabled: web.enabled, webServer: web.server, webPort: web.port,
            bypassDomains: bypass,
            enabledByUs: enabledByUs
        )
    }

    // MARK: - Enable / Restore

    public func enable(config: AppConfig) throws {
        guard let service = activeService() else { throw SystemProxyError.noNetworkService }

        lock.lock()
        let alreadyEnabled = state.systemProxyEnabledByUs && state.systemProxyBackup != nil
        var backup = state.systemProxyBackup
        lock.unlock()

        if !alreadyEnabled || backup == nil {
            let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
            let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
            let bypass = parseBypass(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getproxybypassdomains", service]).stdout)
            backup = SystemProxyBackup(
                service: service,
                webEnabled: web.enabled, webServer: web.server, webPort: web.port,
                secureEnabled: secure.enabled, secureServer: secure.server, securePort: secure.port,
                bypassDomains: bypass
            )
        }
        guard let backup else { throw SystemProxyError.noNetworkService }

        var commands: [String] = []
        commands.append("/usr/sbin/networksetup -setsecurewebproxy \(ProcessRunner.shellQuote(service)) 127.0.0.1 \(config.httpsPort)")
        if config.enableHttpProxy {
            commands.append("/usr/sbin/networksetup -setwebproxy \(ProcessRunner.shellQuote(service)) 127.0.0.1 \(config.httpPort)")
        } else {
            commands.append("/usr/sbin/networksetup -setwebproxystate \(ProcessRunner.shellQuote(service)) off")
        }
        if config.bypassDomains.isEmpty {
            commands.append("/usr/sbin/networksetup -setproxybypassdomains \(ProcessRunner.shellQuote(service)) Empty")
        } else {
            let args = config.bypassDomains.map { ProcessRunner.shellQuote($0) }.joined(separator: " ")
            commands.append("/usr/sbin/networksetup -setproxybypassdomains \(ProcessRunner.shellQuote(service)) \(args)")
        }

        try runCommands(commands)

        lock.lock()
        state.systemProxyBackup = backup
        state.systemProxyEnabledByUs = true
        StateStore.save(state)
        lock.unlock()

        AppLog.shared.info("system-proxy", "系统代理已开启：\(service) → 127.0.0.1:\(config.httpsPort)")
    }

    public func restore() throws {
        guard let service = activeService() else { throw SystemProxyError.noNetworkService }

        lock.lock()
        let enabledByUs = state.systemProxyEnabledByUs
        let backup = state.systemProxyBackup
        lock.unlock()

        var commands: [String] = []
        if enabledByUs, let backup, backup.service == service {
            if backup.secureEnabled, !backup.secureServer.isEmpty {
                commands.append("/usr/sbin/networksetup -setsecurewebproxy \(ProcessRunner.shellQuote(service)) \(ProcessRunner.shellQuote(backup.secureServer)) \(backup.securePort)")
            } else {
                commands.append("/usr/sbin/networksetup -setsecurewebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
            if backup.webEnabled, !backup.webServer.isEmpty {
                commands.append("/usr/sbin/networksetup -setwebproxy \(ProcessRunner.shellQuote(service)) \(ProcessRunner.shellQuote(backup.webServer)) \(backup.webPort)")
            } else {
                commands.append("/usr/sbin/networksetup -setwebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
            if backup.bypassDomains.isEmpty {
                commands.append("/usr/sbin/networksetup -setproxybypassdomains \(ProcessRunner.shellQuote(service)) Empty")
            } else {
                let args = backup.bypassDomains.map { ProcessRunner.shellQuote($0) }.joined(separator: " ")
                commands.append("/usr/sbin/networksetup -setproxybypassdomains \(ProcessRunner.shellQuote(service)) \(args)")
            }
        } else {
            // 没有备份时（例如网络服务发生变化），仅当状态记录为本应用开启过时才关闭本机代理
            guard enabledByUs else { return }
            let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
            let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
            let isOurs: (ProxyParseResult) -> Bool = { result in
                result.enabled && (result.server == "127.0.0.1" || result.server == "localhost")
            }
            guard isOurs(secure) || isOurs(web) else { return }
            commands.append("/usr/sbin/networksetup -setsecurewebproxystate \(ProcessRunner.shellQuote(service)) off")
            commands.append("/usr/sbin/networksetup -setwebproxystate \(ProcessRunner.shellQuote(service)) off")
        }

        try runCommands(commands)

        lock.lock()
        state.systemProxyBackup = nil
        state.systemProxyEnabledByUs = false
        StateStore.save(state)
        lock.unlock()

        AppLog.shared.info("system-proxy", "系统代理已还原")
    }

    /// 若上次异常退出导致系统代理仍指向本机，则还原。
    public func restoreIfNeededOnLaunch() {
        lock.lock()
        let enabled = state.systemProxyEnabledByUs
        lock.unlock()
        guard enabled else { return }
        do {
            try restore()
        } catch {
            AppLog.shared.warn("system-proxy", "启动时还原系统代理失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private struct ProxyParseResult {
        var enabled: Bool
        var server: String
        var port: Int
    }

    private func parseProxy(_ output: String) -> ProxyParseResult {
        var enabled = false
        var server = ""
        var port = 0
        for raw in output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Enabled:") {
                enabled = line.contains("1")
            } else if line.hasPrefix("Server:") {
                server = line.replacingOccurrences(of: "Server:", with: "").trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Port:") {
                port = Int(line.replacingOccurrences(of: "Port:", with: "").trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return ProxyParseResult(enabled: enabled, server: server, port: port)
    }

    private func parseBypass(_ output: String) -> [String] {
        if output.contains("There aren't any bypass domains") { return [] }
        return output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func runCommands(_ commands: [String]) throws {
        // 先尝试直接执行；如遇权限不足则统一通过系统授权框执行
        var needAdmin = false
        for command in commands {
            let result = runShell(command)
            if result.exitCode != 0 {
                let out = result.combinedOutput
                if out.contains("requires admin") || out.contains("admin privileges") || result.exitCode == 14 || out.contains("You must be root") {
                    needAdmin = true
                    break
                }
                throw SystemProxyError.commandFailed(out.isEmpty ? "exit \(result.exitCode)" : out)
            }
        }
        if needAdmin {
            let script = commands.joined(separator: "\n")
            let result = ProcessRunner.runAsAdmin(shellScript: script)
            if result.exitCode != 0 {
                let out = result.combinedOutput
                if out.contains("User canceled") || out.contains("-128") {
                    throw SystemProxyError.userCancelled
                }
                throw SystemProxyError.commandFailed(out)
            }
        }
    }

    private func runShell(_ command: String) -> ProcessResult {
        ProcessRunner.run("/bin/sh", arguments: ["-c", command])
    }
}
