import Foundation
import NIO
import NIOHTTP1
import NIOPosix
import NIOSSL
import Security

public enum ProxyEngineError: LocalizedError {
    case bindFailed(String)
    case notRunning

    public var errorDescription: String? {
        switch self {
        case .bindFailed(let msg): return "监听端口失败：\(msg)"
        case .notRunning: return "代理服务未启动"
        }
    }
}

/// 本地代理引擎：监听 HTTP/HTTPS 代理端口，按规则做 MITM 拦截加速或直连隧道（DNS 优选）。
public final class ProxyEngine {
    public static let shared = ProxyEngine()

    private let stateLock = NSLock()
    private var runtime: ProxyRuntimeConfig?
    private var ruleEngine: RuleEngine?
    private var running = false
    private var group: MultiThreadedEventLoopGroup?
    private var serverChannels: [Channel] = []
    private var fakeCenter: FakeTLSServerCenter?
    private var boundPorts: [Int] = []

    private var verifiedContext: NIOSSLContext?
    private var unverifiedContext: NIOSSLContext?

    private init() {}

    // MARK: - Lifecycle

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    public func currentRuntime() -> ProxyRuntimeConfig? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return runtime
    }

    public func currentRules() -> RuleEngine? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ruleEngine
    }

    public func start(config: AppConfig) throws {
        stop()
        let rt = ProxyRuntimeConfig(config: config, certReady: FileManager.default.fileExists(atPath: AppPaths.caCertPEM.path))
        let group = MultiThreadedEventLoopGroup(numberOfThreads: max(2, min(4, System.coreCount)))
        let center = FakeTLSServerCenter(group: group, engine: self)
        stateLock.lock()
        self.group = group
        self.fakeCenter = center
        self.runtime = rt
        self.ruleEngine = RuleEngine(groups: rt.interceptGroups)
        stateLock.unlock()

        var channels: [Channel] = []
        var ports: [Int] = []
        do {
            let httpsChannel = try bind(port: rt.httpsPort, group: group)
            channels.append(httpsChannel)
            ports.append(rt.httpsPort)

            if rt.httpPort != rt.httpsPort {
                do {
                    let httpChannel = try bind(port: rt.httpPort, group: group)
                    channels.append(httpChannel)
                    ports.append(rt.httpPort)
                } catch {
                    AppLog.shared.warn("proxy", "HTTP 代理端口 \(rt.httpPort) 监听失败（忽略）：\(error.localizedDescription)")
                }
            }
        } catch {
            group.shutdownGracefully { _ in }
            stateLock.lock()
            self.group = nil
            self.fakeCenter = nil
            self.running = false
            stateLock.unlock()
            throw ProxyEngineError.bindFailed("\(rt.listenHost):\(rt.httpsPort) - \(error.localizedDescription)")
        }

        stateLock.lock()
        serverChannels = channels
        boundPorts = ports
        running = true
        stateLock.unlock()

        AppLog.shared.info("proxy", "代理服务已启动：\(rt.listenHost):\(rt.httpsPort)（HTTP \(rt.httpPort)），模式：\(rt.mode.title)")
    }

    public func stop() {
        stateLock.lock()
        let wasRunning = running
        let channels = serverChannels
        let center = fakeCenter
        let group = group
        running = false
        serverChannels = []
        boundPorts = []
        fakeCenter = nil
        self.group = nil
        runtime = nil
        ruleEngine = nil
        stateLock.unlock()

        guard wasRunning || group != nil else { return }
        center?.shutdown()
        for channel in channels {
            channel.close(promise: nil)
        }
        if let group {
            try? group.syncShutdownGracefully()
        }
        AppLog.shared.info("proxy", "代理服务已停止")
    }

    /// 热更新配置（规则、模式、DNS 等）；端口变更请调用 start()。
    public func updateConfig(_ config: AppConfig) {
        let rt = ProxyRuntimeConfig(config: config, certReady: FileManager.default.fileExists(atPath: AppPaths.caCertPEM.path))
        let engine = RuleEngine(groups: rt.interceptGroups)
        stateLock.lock()
        runtime = rt
        ruleEngine = engine
        stateLock.unlock()
    }

    public func refreshCertReady() {
        stateLock.lock()
        runtime?.certReady = FileManager.default.fileExists(atPath: AppPaths.caCertPEM.path)
        stateLock.unlock()
    }

    private func bind(port: Int, group: EventLoopGroup) throws -> Channel {
        let rt = currentRuntime()
        let host = rt?.listenHost ?? "127.0.0.1"
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [weak self] channel in
                guard let self else { return channel.eventLoop.makeSucceededVoidFuture() }
                return channel.pipeline.addHandler(FrontProxyHandler(engine: self))
            }
        return try bootstrap.bind(host: host, port: port).wait()
    }

    // MARK: - Decisions

    public func shouldMITM(host: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let runtime, let ruleEngine else { return false }
        guard runtime.mode == .standard, runtime.enableIntercept, runtime.certReady else { return false }
        return ruleEngine.hasRules(for: host)
    }

    /// 返回按优先级排序的候选 IP 列表（延迟最低的存活 IP 在最前），供连接失败时依次重试。
    public func candidateIPs(for host: String, port: Int, on eventLoop: EventLoop) -> EventLoopFuture<[String]> {
        stateLock.lock()
        let runtime = self.runtime
        stateLock.unlock()

        guard let runtime, runtime.enableDnsOptimization else {
            return eventLoop.makeSucceededFuture([host])
        }

        let promise = eventLoop.makePromise(of: [String].self)
        DNSOptimizer.shared.resolve(
            host: host,
            port: port,
            config: runtime.dns,
            speedTestEnabled: runtime.enableSpeedTest
        ) { resolution in
            let sorted = resolution.candidates.sorted { a, b in
                switch (a.latencyMs, b.latencyMs) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return false
                }
            }
            // 只重试测速阶段确认存活的 IP；若没有测速结果（例如关闭测速），则按原始候选顺序尝试
            let alive = sorted.filter { $0.latencyMs != nil }
            let pool = alive.isEmpty ? sorted : alive
            var ips: [String] = []
            for candidate in pool where !ips.contains(candidate.ip) {
                ips.append(candidate.ip)
            }
            if ips.isEmpty {
                // DNS 没有解析到可用 IP 时，回退为让 NIO 直接按域名连接
                ips = [host]
            }
            promise.succeed(ips)
        }
        return promise.futureResult
    }

    public func resolutionInfo(host: String) -> DNSResolution? {
        DNSOptimizer.shared.cachedResolution(for: host)
    }

    // MARK: - Fake TLS server center

    public func fakeServerPort(for host: String, targetPort: Int, on eventLoop: EventLoop) -> EventLoopFuture<Int> {
        stateLock.lock()
        let center = fakeCenter
        stateLock.unlock()
        guard let center else {
            return eventLoop.makeFailedFuture(ProxyEngineError.notRunning)
        }
        return center.port(for: host, targetPort: targetPort, on: eventLoop)
    }

    // MARK: - Upstream TLS

    public func makeClientSSLHandler(sni: String?, verifyHost: String, unVerifySsl: Bool) throws -> NIOSSLClientHandler {
        if unVerifySsl {
            let ctx = try getUnverifiedContext()
            return try NIOSSLClientHandler(context: ctx, serverHostname: sni)
        } else {
            let ctx = try getVerifiedContext()
            let host = verifyHost
            return try NIOSSLClientHandler(
                context: ctx,
                serverHostname: sni,
                customVerificationCallback: { chain, promise in
                    let ok = ProxyEngine.verifyCertificateChain(chain, hostname: host)
                    promise.succeed(ok ? .certificateVerified : .failed)
                }
            )
        }
    }

    private func getVerifiedContext() throws -> NIOSSLContext {
        stateLock.lock()
        if let ctx = verifiedContext {
            stateLock.unlock()
            return ctx
        }
        stateLock.unlock()

        var tlsConfig = TLSConfiguration.makeClientConfiguration()
        tlsConfig.minimumTLSVersion = .tlsv12
        // 关闭 NIOSSL 基于 SNI 的内置主机名校验，由 customVerificationCallback 按真实目标域名校验，
        // 这样 SNI 伪装（如 github.com → baidu.com）时证书仍按 github.com 校验。
        tlsConfig.certificateVerification = .noHostnameVerification
        let ctx = try NIOSSLContext(configuration: tlsConfig)

        stateLock.lock()
        verifiedContext = ctx
        stateLock.unlock()
        return ctx
    }

    private func getUnverifiedContext() throws -> NIOSSLContext {
        stateLock.lock()
        if let ctx = unverifiedContext {
            stateLock.unlock()
            return ctx
        }
        stateLock.unlock()

        var tlsConfig = TLSConfiguration.makeClientConfiguration()
        tlsConfig.minimumTLSVersion = .tlsv12
        tlsConfig.certificateVerification = .none
        let ctx = try NIOSSLContext(configuration: tlsConfig)

        stateLock.lock()
        unverifiedContext = ctx
        stateLock.unlock()
        return ctx
    }

    static func verifyCertificateChain(_ chain: [NIOSSLCertificate], hostname: String) -> Bool {
        var secCerts: [SecCertificate] = []
        for cert in chain {
            guard let der = try? cert.toDERBytes(),
                  let sec = SecCertificateCreateWithData(nil, Data(der) as CFData) else { continue }
            secCerts.append(sec)
        }
        guard !secCerts.isEmpty else { return false }
        let policy = SecPolicyCreateSSL(true, hostname as CFString)
        var trust: SecTrust?
        let status = SecTrustCreateWithCertificates(secCerts as CFArray, policy, &trust)
        guard status == errSecSuccess, let trust else { return false }
        SecTrustSetNetworkFetchAllowed(trust, false)
        return SecTrustEvaluateWithError(trust, nil)
    }
}
