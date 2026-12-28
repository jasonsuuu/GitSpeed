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
        // 只有备份对应的服务与当前活动服务一致时才复用，避免沿用旧服务（例如 Thunderbolt Bridge）的过期备份
        let alreadyEnabled = state.systemProxyEnabledByUs && state.systemProxyBackup?.service == service
        var backup = alreadyEnabled ? state.systemProxyBackup : nil
        lock.unlock()

        if backup == nil {
            let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
            let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
            let bypass = parseBypass(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getproxybypassdomains", service]).stdout)
            // 如果当前代理已经指向本机，说明是之前遗留的本应用设置，不能把它当成原始配置备份
            let secureIsOurs = secure.enabled && Self.isLocalhost(secure.server)
            let webIsOurs = web.enabled && Self.isLocalhost(web.server)
            backup = SystemProxyBackup(
                service: service,
                webEnabled: webIsOurs ? false : web.enabled,
                webServer: webIsOurs ? "" : web.server,
                webPort: webIsOurs ? 0 : web.port,
                secureEnabled: secureIsOurs ? false : secure.enabled,
                secureServer: secureIsOurs ? "" : secure.server,
                securePort: secureIsOurs ? 0 : secure.port,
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
            commands.append(contentsOf: restoreCommands(for: service, backup: backup))
        } else if enabledByUs {
            // 历史状态中备份的服务与当前活动服务不一致：恢复旧服务上的备份，同时关闭当前服务上的本机代理
            if let backup, backup.service != service {
                let services = listServices()
                if services.contains(backup.service) {
                    commands.append(contentsOf: restoreCommands(for: backup.service, backup: backup))
                }
            }
            let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
            let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
            if secure.enabled && Self.isLocalhost(secure.server) {
                commands.append("/usr/sbin/networksetup -setsecurewebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
            if web.enabled && Self.isLocalhost(web.server) {
                commands.append("/usr/sbin/networksetup -setwebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
        } else {
            // 没有开启记录时，仅当当前代理确实指向本机才清理
            let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
            let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
            guard (secure.enabled && Self.isLocalhost(secure.server)) || (web.enabled && Self.isLocalhost(web.server)) else { return }
            commands.append("/usr/sbin/networksetup -setsecurewebproxystate \(ProcessRunner.shellQuote(service)) off")
            commands.append("/usr/sbin/networksetup -setwebproxystate \(ProcessRunner.shellQuote(service)) off")
        }

        if !commands.isEmpty {
            try runCommands(commands)
        }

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
            emergencyDisableLocalProxies()
        }
    }

    /// 兜底清理：遍历所有网络服务，关闭指向本应用端口的系统代理，避免网络因代理进程退出而中断。
    public func emergencyDisableLocalProxies(ports: Set<Int> = [32181, 32180]) {
        var commands: [String] = []
        for service in listServices() {
            let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
            let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
            if secure.enabled && Self.isLocalhost(secure.server) && ports.contains(secure.port) {
                commands.append("/usr/sbin/networksetup -setsecurewebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
            if web.enabled && Self.isLocalhost(web.server) && ports.contains(web.port) {
                commands.append("/usr/sbin/networksetup -setwebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
        }
        guard !commands.isEmpty else { return }
        do {
            try runCommands(commands)
            AppLog.shared.info("system-proxy", "已兜底关闭残留的本机代理")
        } catch {
            AppLog.shared.warn("system-proxy", "兜底关闭本机代理失败：\(error.localizedDescription)")
        }
    }

    /// 一键还原系统代理：先按备份恢复原始配置，再扫描所有网络服务强制关闭指向本应用的代理，并清空状态。
    public func cleanAll(ports: Set<Int>) {
        lock.lock()
        let backup = state.systemProxyBackup
        lock.unlock()

        var allPorts = ports
        if let backup {
            if backup.securePort > 0 { allPorts.insert(backup.securePort) }
            if backup.webPort > 0 { allPorts.insert(backup.webPort) }
        }

        // 1. 尝试按备份恢复原始代理设置
        do {
            try restore()
        } catch {
            AppLog.shared.warn("system-proxy", "按备份还原失败，继续强制清理：\(error.localizedDescription)")
        }

        // 2. 扫描所有网络服务，强制关闭任何指向本应用端口的代理
        var commands: [String] = []
        for service in listServices() {
            let secure = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getsecurewebproxy", service]).stdout)
            let web = parseProxy(ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-getwebproxy", service]).stdout)
            if secure.enabled && Self.isLocalhost(secure.server) && allPorts.contains(secure.port) {
                commands.append("/usr/sbin/networksetup -setsecurewebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
            if web.enabled && Self.isLocalhost(web.server) && allPorts.contains(web.port) {
                commands.append("/usr/sbin/networksetup -setwebproxystate \(ProcessRunner.shellQuote(service)) off")
            }
        }
        if !commands.isEmpty {
            do {
                try runCommands(commands)
                AppLog.shared.info("system-proxy", "一键还原：已强制关闭残留的本机代理（\(commands.count) 项）")
            } catch {
                AppLog.shared.warn("system-proxy", "一键还原：强制关闭本机代理失败：\(error.localizedDescription)")
            }
        }

        // 3. 无论前面是否成功，清空本应用的状态记录
        lock.lock()
        state.systemProxyBackup = nil
        state.systemProxyEnabledByUs = false
        StateStore.save(state)
        lock.unlock()
    }

    private func restoreCommands(for service: String, backup: SystemProxyBackup) -> [String] {
        var commands: [String] = []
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
        return commands
    }

    private func listServices() -> [String] {
        let output = ProcessRunner.run("/usr/sbin/networksetup", arguments: ["-listallnetworkservices"]).stdout
        return output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("An asterisk") }
            .map { $0.hasPrefix("*") ? String($0.dropFirst()).trimmingCharacters(in: .whitespaces) : $0 }
    }

    private static func isLocalhost(_ server: String) -> Bool {
        let s = server.lowercased()
        return s == "127.0.0.1" || s == "localhost" || s == "::1"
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
                // 不同 macOS 版本输出可能是 "Enabled: Yes" 或 "Enabled: 1"
                let value = line.replacingOccurrences(of: "Enabled:", with: "").trimmingCharacters(in: .whitespaces).lowercased()
                enabled = value == "yes" || value == "1" || value == "true"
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
