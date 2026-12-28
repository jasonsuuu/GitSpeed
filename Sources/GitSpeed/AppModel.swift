import Foundation
import SwiftUI
import AppKit
import GitSpeedCore

enum SidebarPage: String, CaseIterable, Identifiable {
    case dashboard
    case accelerator
    case systemProxy
    case certificate
    case dns
    case logs
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: return "首页"
        case .accelerator: return "加速服务"
        case .systemProxy: return "系统代理"
        case .certificate: return "根证书"
        case .dns: return "DNS 优选"
        case .logs: return "日志"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: return "house.fill"
        case .accelerator: return "bolt.fill"
        case .systemProxy: return "network"
        case .certificate: return "checkmark.shield.fill"
        case .dns: return "globe"
        case .logs: return "doc.text.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var config: AppConfig
    @Published var engineRunning = false
    @Published var engineError: String?
    @Published var certInfo: CAInfo
    @Published var systemProxyStatus: SystemProxyStatus?
    @Published var systemProxyBusy = false
    @Published var certBusy = false
    @Published var restoreAllBusy = false
    @Published var logs: [LogEntry] = []
    @Published var counters = ProxyCounters()
    @Published var dnsTestHost = "github.com"
    @Published var dnsTestResult: DNSResolution?
    @Published var dnsTesting = false
    @Published var recentResolutions: [DNSResolution] = []
    @Published var alertTitle = "提示"
    @Published var alertMessage: String?
    @Published var selectedPage: SidebarPage = .dashboard

    private var logObserverID: UUID?
    private var timer: Timer?
    private var refreshing = false
    private var lastFullRefresh = Date.distantPast

    private init() {
        config = ConfigStore.load()
        AppPaths.ensureDirectories()
        _ = try? CertificateManager.shared.ensureCA()
        certInfo = CertificateManager.shared.caInfo()
        logs = AppLog.shared.snapshot()
        systemProxyStatus = SystemProxyManager.shared.currentStatus()
        if let startPage = ProcessInfo.processInfo.environment["GITSPEED_START_PAGE"],
           let page = SidebarPage(rawValue: startPage) {
            selectedPage = page
        }

        logObserverID = AppLog.shared.addObserver { [weak self] entry in
            DispatchQueue.main.async {
                self?.appendLog(entry)
            }
        }

        Task { await bootstrap() }
        startTimer()
    }

    deinit {
        if let logObserverID {
            AppLog.shared.removeObserver(logObserverID)
        }
        timer?.invalidate()
    }

    // MARK: - Bootstrap & periodic refresh

    private func bootstrap() async {
        let cfg = config
        let result: (String?, Bool) = await Task.detached(priority: .userInitiated) {
            SystemProxyManager.shared.restoreIfNeededOnLaunch()
            do {
                try ProxyEngine.shared.start(config: cfg)
                return (nil, true)
            } catch {
                return (error.localizedDescription, false)
            }
        }.value

        engineRunning = result.1
        engineError = result.0
        refreshStatuses()
    }

    private func startTimer() {
        let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        counters = ProxyStats.shared.snapshot()
        recentResolutions = DNSOptimizer.shared.allRecentResolutions()
        if Date().timeIntervalSince(lastFullRefresh) > 5 {
            refreshStatuses()
        }
    }

    func refreshStatuses() {
        guard !refreshing else { return }
        refreshing = true
        lastFullRefresh = Date()
        Task {
            let snapshot = await Task.detached(priority: .utility) {
                (
                    ProxyStats.shared.snapshot(),
                    DNSOptimizer.shared.allRecentResolutions(),
                    SystemProxyManager.shared.currentStatus(),
                    CertificateManager.shared.caInfo()
                )
            }.value
            self.counters = snapshot.0
            self.recentResolutions = snapshot.1
            self.systemProxyStatus = snapshot.2
            self.certInfo = snapshot.3
            self.refreshing = false
        }
    }

    private func appendLog(_ entry: LogEntry) {
        logs.append(entry)
        if logs.count > 1500 {
            logs.removeFirst(logs.count - 1500)
        }
    }

    // MARK: - Config

    func updateConfig(_ transform: (inout AppConfig) -> Void, needsRestart: Bool = false) {
        var newConfig = config
        transform(&newConfig)
        config = newConfig
        ConfigStore.save(newConfig)
        if needsRestart {
            restartEngine()
        } else {
            ProxyEngine.shared.updateConfig(newConfig)
        }
    }

    func setMode(_ mode: AppMode) {
        guard config.mode != mode else { return }
        let autoRestore = config.autoRestoreCertInSafeMode
        updateConfig { $0.mode = mode }
        if mode == .safe, autoRestore, certInfo.trusted || certInfo.certInSystemKeychain {
            restoreCertificate()
        }
    }

    func applyNetworkSettings(host: String, httpsPort: Int, httpPort: Int) {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        updateConfig({
            $0.listenHost = h.isEmpty ? "127.0.0.1" : h
            $0.httpsPort = max(1, min(65535, httpsPort))
            $0.httpPort = max(1, min(65535, httpPort))
        }, needsRestart: true)
    }

    func restartEngine() {
        let cfg = config
        engineRunning = false
        Task {
            let result: (String?, Bool) = await Task.detached(priority: .userInitiated) {
                do {
                    try ProxyEngine.shared.start(config: cfg)
                    return (nil, true)
                } catch {
                    return (error.localizedDescription, false)
                }
            }.value
            engineRunning = result.1
            engineError = result.0
            if result.1 {
                // 端口变更后重新应用系统代理
                if systemProxyStatus?.enabledByUs == true {
                    setSystemProxy(true)
                }
            } else if let err = result.0 {
                showAlert("代理服务启动失败", err)
                // 代理启动失败时不能让系统代理继续指向失效端口，否则整机网络会中断
                if systemProxyStatus?.enabledByUs == true {
                    setSystemProxy(false)
                }
            }
            refreshStatuses()
        }
    }

    func reloadConfigFromDisk() {
        let loaded = ConfigStore.load()
        config = loaded
        ProxyEngine.shared.updateConfig(loaded)
        restartEngine()
        AppLog.shared.info("config", "已从磁盘重新加载配置")
    }

    func resetConfig() {
        let fresh = AppConfig()
        config = fresh
        ConfigStore.save(fresh)
        restartEngine()
        AppLog.shared.info("config", "已恢复默认配置")
    }

    // MARK: - System proxy

    func setSystemProxy(_ enabled: Bool) {
        guard !systemProxyBusy else { return }
        systemProxyBusy = true
        let cfg = config
        Task {
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    if enabled {
                        if !ProxyEngine.shared.isRunning {
                            try ProxyEngine.shared.start(config: cfg)
                        }
                        try SystemProxyManager.shared.enable(config: cfg)
                    } else {
                        try SystemProxyManager.shared.restore()
                    }
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            systemProxyBusy = false
            if case .failure(let error) = result {
                let msg = error.localizedDescription
                if !msg.contains("取消") {
                    showAlert("系统代理操作失败", msg)
                }
            }
            engineRunning = ProxyEngine.shared.isRunning
            refreshStatuses()
        }
    }

    func applyBypassDomains(_ domains: [String]) {
        updateConfig { $0.bypassDomains = domains }
        if systemProxyStatus?.enabledByUs == true {
            setSystemProxy(true)
        }
    }

    // MARK: - Certificate

    func installCertificate() {
        guard !certBusy else { return }
        certBusy = true
        Task {
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try CertificateManager.shared.installTrust()
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            certBusy = false
            if case .failure(let error) = result {
                if !error.localizedDescription.contains("取消") {
                    showAlert("安装根证书失败", error.localizedDescription)
                }
            } else {
                ProxyEngine.shared.refreshCertReady()
            }
            refreshStatuses()
        }
    }

    func restoreCertificate() {
        guard !certBusy else { return }
        certBusy = true
        Task {
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try CertificateManager.shared.restoreTrust()
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            certBusy = false
            if case .failure(let error) = result {
                if !error.localizedDescription.contains("取消") {
                    showAlert("还原根证书失败", error.localizedDescription)
                }
            }
            refreshStatuses()
        }
    }

    // MARK: - One-click restore

    /// 一键还原：停止代理服务、还原并强制清理系统代理、清空 DNS 缓存、还原根证书信任。
    func restoreAll() {
        guard !restoreAllBusy else { return }
        restoreAllBusy = true
        let cfg = config
        Task {
            let summary = await Task.detached(priority: .userInitiated) { () -> String in
                ProxyEngine.shared.stop()
                SystemProxyManager.shared.cleanAll(ports: [cfg.httpsPort, cfg.httpPort])
                DNSOptimizer.shared.invalidate()

                var certMessage = "未安装"
                do {
                    try CertificateManager.shared.restoreTrust()
                    certMessage = "已还原"
                } catch {
                    certMessage = "还原失败：\(error.localizedDescription)"
                }
                ProxyEngine.shared.refreshCertReady()
                _ = ProcessRunner.run("/usr/bin/dscacheutil", arguments: ["-flushcache"])
                return "系统代理已清理，代理服务已停止，DNS 缓存已清空，根证书\(certMessage)"
            }.value
            restoreAllBusy = false
            engineRunning = ProxyEngine.shared.isRunning
            refreshStatuses()
            AppLog.shared.info("restore", "一键还原完成：\(summary)")
            showAlert("一键还原完成", "\(summary)\n\n如需继续使用，请在首页重新开启系统代理。")
        }
    }

    func regenerateCertificate() {
        guard !certBusy else { return }
        certBusy = true
        Task {
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try CertificateManager.shared.regenerateCA()
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            certBusy = false
            if case .failure(let error) = result {
                if !error.localizedDescription.contains("取消") {
                    showAlert("重新生成根证书失败", error.localizedDescription)
                }
            } else {
                ProxyEngine.shared.refreshCertReady()
                restartEngine()
                AppLog.shared.info("cert", "已重新生成根证书，请重新安装信任")
            }
            refreshStatuses()
        }
    }

    func exportCertificate() {
        let panel = NSSavePanel()
        panel.title = "导出根证书"
        panel.nameFieldStringValue = "GitSpeed.ca.cer"
        panel.allowsOtherFileTypes = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try CertificateManager.shared.exportCert(to: url)
                AppLog.shared.info("cert", "已导出根证书：\(url.path)")
            } catch {
                Task { @MainActor in
                    self?.showAlert("导出失败", error.localizedDescription)
                }
            }
        }
    }

    // MARK: - DNS test

    func runDNSTest() {
        let host = dnsTestHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        dnsTesting = true
        let dnsConfig = config.dns
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> DNSResolution in
                await withCheckedContinuation { continuation in
                    DNSOptimizer.shared.test(host: host, port: 443, config: dnsConfig) { resolution in
                        continuation.resume(returning: resolution)
                    }
                }
            }.value
            dnsTestResult = result
            dnsTesting = false
            recentResolutions = DNSOptimizer.shared.allRecentResolutions()
        }
    }

    // MARK: - Misc

    func clearLogs() {
        AppLog.shared.clear()
        logs.removeAll()
    }

    func openDataFolder() {
        NSWorkspace.shared.open(AppPaths.baseDir)
    }

    func openLogFile() {
        NSWorkspace.shared.open(AppPaths.logFile)
    }

    func showAlert(_ title: String, _ message: String) {
        alertTitle = title
        alertMessage = message
    }

    func shutdownSync() {
        let needsProxyRestore = (systemProxyStatus?.enabledByUs ?? false) || StateStore.load().systemProxyEnabledByUs
        if needsProxyRestore {
            do {
                try SystemProxyManager.shared.restore()
            } catch {
                AppLog.shared.warn("system-proxy", "退出时还原系统代理失败：\(error.localizedDescription)")
                SystemProxyManager.shared.emergencyDisableLocalProxies(ports: [config.httpsPort, config.httpPort])
            }
        }
        if config.autoRestoreCertOnQuit, CertificateManager.shared.caInfo().trusted {
            try? CertificateManager.shared.restoreTrust()
        }
        ProxyEngine.shared.stop()
    }
}
