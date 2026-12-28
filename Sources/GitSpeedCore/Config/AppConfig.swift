import Foundation

public enum AppMode: String, Codable, CaseIterable, Identifiable {
    case standard = "default"
    case safe = "safe"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard: return "默认模式"
        case .safe: return "安全模式"
        }
    }

    public var subtitle: String {
        switch self {
        case .standard:
            return "开启请求拦截与 SNI 加速，需要信任本地根证书"
        case .safe:
            return "仅做 DNS 优选与直连隧道，不拦截 HTTPS，无需安装证书"
        }
    }
}

public struct RequestReplaceConfig: Codable, Equatable {
    public var headers: [String: String]?

    public init(headers: [String: String]? = nil) {
        self.headers = headers
    }
}

public struct RuleAction: Codable, Equatable {
    public var redirect: String?
    public var proxy: String?
    public var backup: [String]?
    public var sni: String?
    public var verifyHost: String?
    public var unVerifySsl: Bool?
    public var abort: Bool?
    public var success: Bool?
    public var status: Int?
    public var cacheDays: Int?
    public var options: Bool?
    public var optionsMaxAge: Int?
    public var exclusions: [String]?
    public var requestReplace: RequestReplaceConfig?
    public var script: String?
    public var tampermonkeyScript: String?
    public var desc: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case redirect, proxy, backup, sni, verifyHost, unVerifySsl, abort, success, status
        case cacheDays, options, optionsMaxAge, exclusions, requestReplace, script
        case tampermonkeyScript, desc
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        redirect = try c.decodeIfPresent(String.self, forKey: .redirect)
        proxy = try c.decodeIfPresent(String.self, forKey: .proxy)
        backup = try c.decodeIfPresent([String].self, forKey: .backup)
        sni = try c.decodeIfPresent(String.self, forKey: .sni)
        verifyHost = try c.decodeIfPresent(String.self, forKey: .verifyHost)
        unVerifySsl = try c.decodeIfPresent(Bool.self, forKey: .unVerifySsl)
        abort = RuleAction.decodeFlexibleBool(c, .abort)
        success = RuleAction.decodeFlexibleBool(c, .success)
        status = try c.decodeIfPresent(Int.self, forKey: .status)
        cacheDays = try c.decodeIfPresent(Int.self, forKey: .cacheDays)
        options = try c.decodeIfPresent(Bool.self, forKey: .options)
        optionsMaxAge = try c.decodeIfPresent(Int.self, forKey: .optionsMaxAge)
        exclusions = try c.decodeIfPresent([String].self, forKey: .exclusions)
        requestReplace = try c.decodeIfPresent(RequestReplaceConfig.self, forKey: .requestReplace)
        script = try c.decodeIfPresent(String.self, forKey: .script)
        tampermonkeyScript = try c.decodeIfPresent(String.self, forKey: .tampermonkeyScript)
        desc = try c.decodeIfPresent(String.self, forKey: .desc)
    }

    /// dev-sidecar 的 abort / success 既可以是 bool，也可以是对象。
    private static func decodeFlexibleBool(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool? {
        if let value = try? c.decodeIfPresent(Bool.self, forKey: key) {
            return value
        }
        if let dict = try? c.decodeIfPresent([String: String].self, forKey: key) {
            return !dict.isEmpty
        }
        return nil
    }

    public var summary: String {
        var parts: [String] = []
        if let redirect { parts.append("重定向 → \(redirect)") }
        if let proxy { parts.append("代理 → \(proxy)") }
        if abort == true { parts.append("拦截请求 (\(status ?? 403))") }
        if success == true { parts.append("直接成功 (\(status ?? 200))") }
        if let sni {
            parts.append(sni.isEmpty ? "禁用 SNI" : "SNI → \(sni)")
        }
        if let verifyHost { parts.append("校验 → \(verifyHost)") }
        if unVerifySsl == true { parts.append("忽略证书校验") }
        if options == true { parts.append("OPTIONS 预检") }
        if let cacheDays { parts.append("缓存 \(cacheDays) 天") }
        if let script, !script.isEmpty { parts.append("注入脚本") }
        if let desc, !desc.isEmpty { parts.append(desc) }
        return parts.isEmpty ? "无操作" : parts.joined(separator: " · ")
    }
}

public struct InterceptRule: Codable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var pathPattern: String
    public var action: RuleAction
    public var enabled: Bool = true

    public init(pathPattern: String, action: RuleAction, enabled: Bool = true) {
        self.pathPattern = pathPattern
        self.action = action
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case pathPattern, action, enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pathPattern = try c.decode(String.self, forKey: .pathPattern)
        action = try c.decode(RuleAction.self, forKey: .action)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pathPattern, forKey: .pathPattern)
        try c.encode(action, forKey: .action)
        try c.encode(enabled, forKey: .enabled)
    }
}

public struct InterceptGroup: Codable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var domainPattern: String
    public var rules: [InterceptRule]
    public var enabled: Bool = true

    public init(domainPattern: String, rules: [InterceptRule], enabled: Bool = true) {
        self.domainPattern = domainPattern
        self.rules = rules
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case domainPattern, rules, enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        domainPattern = try c.decode(String.self, forKey: .domainPattern)
        rules = try c.decode([InterceptRule].self, forKey: .rules)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(domainPattern, forKey: .domainPattern)
        try c.encode(rules, forKey: .rules)
        try c.encode(enabled, forKey: .enabled)
    }
}

public struct DNSProviderConfig: Codable, Equatable {
    public var server: String
    public var sni: String?

    public init(server: String, sni: String? = nil) {
        self.server = server
        self.sni = sni
    }
}

public struct DNSConfig: Codable, Equatable {
    public var providers: [String: DNSProviderConfig]
    public var mapping: [String: String]
    public var preSetIpList: [String: [String]]
    public var speedTestEnabled: Bool
    public var speedTestTimeoutMs: Int

    public init(
        providers: [String: DNSProviderConfig] = [:],
        mapping: [String: String] = [:],
        preSetIpList: [String: [String]] = [:],
        speedTestEnabled: Bool = true,
        speedTestTimeoutMs: Int = 1800
    ) {
        self.providers = providers
        self.mapping = mapping
        self.preSetIpList = preSetIpList
        self.speedTestEnabled = speedTestEnabled
        self.speedTestTimeoutMs = speedTestTimeoutMs
    }

    enum CodingKeys: String, CodingKey {
        case providers, mapping, preSetIpList, speedTestEnabled, speedTestTimeoutMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = try c.decodeIfPresent([String: DNSProviderConfig].self, forKey: .providers) ?? [:]
        mapping = try c.decodeIfPresent([String: String].self, forKey: .mapping) ?? [:]
        preSetIpList = try c.decodeIfPresent([String: [String]].self, forKey: .preSetIpList) ?? [:]
        speedTestEnabled = try c.decodeIfPresent(Bool.self, forKey: .speedTestEnabled) ?? true
        speedTestTimeoutMs = try c.decodeIfPresent(Int.self, forKey: .speedTestTimeoutMs) ?? 1800
    }
}

public struct AppConfig: Codable, Equatable {
    public var mode: AppMode = .standard
    public var listenHost: String = "127.0.0.1"
    public var httpsPort: Int = 32181
    public var httpPort: Int = 32180
    public var enableHttpProxy: Bool = false
    public var enableIntercept: Bool = true
    public var enableDnsOptimization: Bool = true
    public var enableSpeedTest: Bool = true
    public var autoRestoreCertOnQuit: Bool = false
    public var autoRestoreCertInSafeMode: Bool = false
    public var bypassDomains: [String] = DefaultConfig.defaultBypassDomains
    public var intercepts: [InterceptGroup] = DefaultConfig.defaultInterceptGroups
    public var dns: DNSConfig = DefaultConfig.defaultDNSConfig

    public init() {}

    enum CodingKeys: String, CodingKey {
        case mode, listenHost, httpsPort, httpPort, enableHttpProxy, enableIntercept
        case enableDnsOptimization, enableSpeedTest, autoRestoreCertOnQuit
        case autoRestoreCertInSafeMode, bypassDomains, intercepts, dns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppConfig()
        mode = try c.decodeIfPresent(AppMode.self, forKey: .mode) ?? defaults.mode
        listenHost = try c.decodeIfPresent(String.self, forKey: .listenHost) ?? defaults.listenHost
        httpsPort = try c.decodeIfPresent(Int.self, forKey: .httpsPort) ?? defaults.httpsPort
        httpPort = try c.decodeIfPresent(Int.self, forKey: .httpPort) ?? defaults.httpPort
        enableHttpProxy = try c.decodeIfPresent(Bool.self, forKey: .enableHttpProxy) ?? defaults.enableHttpProxy
        enableIntercept = try c.decodeIfPresent(Bool.self, forKey: .enableIntercept) ?? defaults.enableIntercept
        enableDnsOptimization = try c.decodeIfPresent(Bool.self, forKey: .enableDnsOptimization) ?? defaults.enableDnsOptimization
        enableSpeedTest = try c.decodeIfPresent(Bool.self, forKey: .enableSpeedTest) ?? defaults.enableSpeedTest
        autoRestoreCertOnQuit = try c.decodeIfPresent(Bool.self, forKey: .autoRestoreCertOnQuit) ?? defaults.autoRestoreCertOnQuit
        autoRestoreCertInSafeMode = try c.decodeIfPresent(Bool.self, forKey: .autoRestoreCertInSafeMode) ?? defaults.autoRestoreCertInSafeMode
        bypassDomains = try c.decodeIfPresent([String].self, forKey: .bypassDomains) ?? defaults.bypassDomains
        intercepts = try c.decodeIfPresent([InterceptGroup].self, forKey: .intercepts) ?? defaults.intercepts
        dns = try c.decodeIfPresent(DNSConfig.self, forKey: .dns) ?? defaults.dns
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encode(listenHost, forKey: .listenHost)
        try c.encode(httpsPort, forKey: .httpsPort)
        try c.encode(httpPort, forKey: .httpPort)
        try c.encode(enableHttpProxy, forKey: .enableHttpProxy)
        try c.encode(enableIntercept, forKey: .enableIntercept)
        try c.encode(enableDnsOptimization, forKey: .enableDnsOptimization)
        try c.encode(enableSpeedTest, forKey: .enableSpeedTest)
        try c.encode(autoRestoreCertOnQuit, forKey: .autoRestoreCertOnQuit)
        try c.encode(autoRestoreCertInSafeMode, forKey: .autoRestoreCertInSafeMode)
        try c.encode(bypassDomains, forKey: .bypassDomains)
        try c.encode(intercepts, forKey: .intercepts)
        try c.encode(dns, forKey: .dns)
    }

    /// 当前是否启用 MITM 拦截（默认模式 + 开启拦截）。
    public var isMitmActive: Bool {
        mode == .standard && enableIntercept
    }

    public var isDnsActive: Bool {
        enableDnsOptimization
    }
}

public enum ConfigStore {
    public static func load() -> AppConfig {
        AppPaths.ensureDirectories()
        guard let data = try? Data(contentsOf: AppPaths.configFile) else {
            return AppConfig()
        }
        do {
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            AppLog.shared.warn("config", "配置文件解析失败，使用默认配置：\(error.localizedDescription)")
            return AppConfig()
        }
    }

    public static func save(_ config: AppConfig) {
        AppPaths.ensureDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(config)
            try data.write(to: AppPaths.configFile, options: .atomic)
        } catch {
            AppLog.shared.error("config", "保存配置失败：\(error.localizedDescription)")
        }
    }
}
