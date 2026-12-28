import Foundation

public struct DNSCandidate: Identifiable, Equatable {
    public var id: String { ip }
    public let ip: String
    public let latencyMs: Double?
    public let source: String
    public let error: String?

    public init(ip: String, latencyMs: Double?, source: String, error: String? = nil) {
        self.ip = ip
        self.latencyMs = latencyMs
        self.source = source
        self.error = error
    }
}

public struct DNSResolution: Equatable {
    public let host: String
    public let source: String
    public let candidates: [DNSCandidate]
    public let chosen: String?
    public let error: String?
    public let timestamp: Date

    public var summary: String {
        if let chosen {
            return "\(source) → \(chosen)"
        }
        return error ?? "无可用 IP"
    }
}

/// DNS 优选：预设 IP / DoH 解析 → TCP 延迟测速 → 选择最快 IP，并做短期缓存。
public final class DNSOptimizer {
    public static let shared = DNSOptimizer()

    private struct CacheEntry {
        let resolution: DNSResolution
        let expiresAt: Date
    }

    private let lock = NSLock()
    private var cache: [String: CacheEntry] = [:]
    private var lastResults: [String: DNSResolution] = [:]
    private let session: URLSession
    private let queue = DispatchQueue(label: "git-speed.dns", qos: .userInitiated, attributes: .concurrent)

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [
            "HTTPEnable": 0,
            "HTTPSEnable": 0,
            "SOCKSEnable": 0
        ] as [AnyHashable: Any]
        config.timeoutIntervalForRequest = 3.5
        config.timeoutIntervalForResource = 5
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        session = URLSession(configuration: config)
    }

    public func cachedResolution(for host: String) -> DNSResolution? {
        lock.lock()
        defer { lock.unlock() }
        return lastResults[host.lowercased()]
    }

    public func allRecentResolutions() -> [DNSResolution] {
        lock.lock()
        defer { lock.unlock() }
        return lastResults.values.sorted { $0.host < $1.host }
    }

    public func invalidate(host: String? = nil) {
        lock.lock()
        if let host {
            cache.removeValue(forKey: host.lowercased())
        } else {
            cache.removeAll()
        }
        lock.unlock()
    }

    /// 某个候选 IP 实际连接成功后，将其提升为缓存中的首选 IP，避免后续请求继续使用失败的 IP。
    public func promote(host: String, ip: String) {
        let key = host.lowercased()
        guard !Self.isIPAddress(key) else { return }
        lock.lock()
        if let res = lastResults[key] {
            let updated = DNSResolution(
                host: res.host,
                source: res.source,
                candidates: res.candidates,
                chosen: ip,
                error: nil,
                timestamp: res.timestamp
            )
            lastResults[key] = updated
            cache[key] = CacheEntry(resolution: updated, expiresAt: Date().addingTimeInterval(120))
        }
        lock.unlock()
    }

    /// 供代理转发使用：返回最快 IP。
    public func resolve(
        host: String,
        port: Int,
        config: DNSConfig,
        speedTestEnabled: Bool,
        completion: @escaping (DNSResolution) -> Void
    ) {
        let key = host.lowercased()
        if Self.isIPAddress(key) {
            let res = DNSResolution(host: key, source: "IP", candidates: [DNSCandidate(ip: key, latencyMs: 0, source: "IP")], chosen: key, error: nil, timestamp: Date())
            completion(res)
            return
        }

        lock.lock()
        if let entry = cache[key], entry.expiresAt > Date() {
            lock.unlock()
            completion(entry.resolution)
            return
        }
        lock.unlock()

        resolveFresh(host: key, port: port, config: config, speedTestEnabled: speedTestEnabled) { [weak self] resolution in
            guard let self else { return }
            self.lock.lock()
            self.lastResults[key] = resolution
            if resolution.chosen != nil {
                self.cache[key] = CacheEntry(resolution: resolution, expiresAt: Date().addingTimeInterval(120))
            }
            self.lock.unlock()
            completion(resolution)
        }
    }

    /// 供界面「DNS 优选」页面手动测速，总是重新解析。
    public func test(host: String, port: Int, config: DNSConfig, completion: @escaping (DNSResolution) -> Void) {
        let key = host.lowercased()
        resolveFresh(host: key, port: port, config: config, speedTestEnabled: true) { [weak self] resolution in
            guard let self else { return }
            self.lock.lock()
            self.lastResults[key] = resolution
            if resolution.chosen != nil {
                self.cache[key] = CacheEntry(resolution: resolution, expiresAt: Date().addingTimeInterval(120))
            }
            self.lock.unlock()
            completion(resolution)
        }
    }

    private func resolveFresh(
        host: String,
        port: Int,
        config: DNSConfig,
        speedTestEnabled: Bool,
        completion: @escaping (DNSResolution) -> Void
    ) {
        if Self.isIPAddress(host) {
            completion(DNSResolution(host: host, source: "IP", candidates: [DNSCandidate(ip: host, latencyMs: 0, source: "IP")], chosen: host, error: nil, timestamp: Date()))
            return
        }

        let group = DispatchGroup()
        var candidates: [DNSCandidate] = []
        var sourceLabel = "系统DNS"
        let candidatesLock = NSLock()

        // 1. 预设 IP
        if let preset = matchHostList(config.preSetIpList, host: host), !preset.isEmpty {
            sourceLabel = "预设IP"
            let items = preset.map { DNSCandidate(ip: $0, latencyMs: nil, source: "预设IP") }
            candidates.append(contentsOf: items)
        }

        // 2. 指定 DNS 提供方（DoH）
        let mappedProvider = matchHostMap(config.mapping, host: host).flatMap { config.providers[$0] }
        if candidates.isEmpty, let provider = mappedProvider {
            sourceLabel = provider.server
            group.enter()
            queryDoH(host: host, provider: provider) { ips in
                if ips.isEmpty {
                    // DoH 失败或返回空结果时回退系统 DNS，避免域名直接解析失败
                    Self.systemResolveIPv4(host: host) { sysIPs in
                        candidatesLock.lock()
                        candidates.append(contentsOf: sysIPs.map { DNSCandidate(ip: $0, latencyMs: nil, source: "系统DNS") })
                        candidatesLock.unlock()
                        group.leave()
                    }
                } else {
                    candidatesLock.lock()
                    candidates.append(contentsOf: ips.map { DNSCandidate(ip: $0, latencyMs: nil, source: provider.server) })
                    candidatesLock.unlock()
                    group.leave()
                }
            }
        }

        // 3. 系统 DNS
        if candidates.isEmpty {
            group.enter()
            Self.systemResolveIPv4(host: host) { ips in
                candidatesLock.lock()
                candidates.append(contentsOf: ips.map { DNSCandidate(ip: $0, latencyMs: nil, source: "系统DNS") })
                candidatesLock.unlock()
                group.leave()
            }
        }

        group.notify(queue: queue) {
            candidatesLock.lock()
            var list = candidates
            candidatesLock.unlock()

            // 去重
            var seen = Set<String>()
            list = list.filter { seen.insert($0.ip).inserted }
            guard !list.isEmpty else {
                completion(DNSResolution(host: host, source: sourceLabel, candidates: [], chosen: nil, error: "DNS 解析失败", timestamp: Date()))
                return
            }

            if !speedTestEnabled {
                let chosen = list[0].ip
                completion(DNSResolution(host: host, source: sourceLabel, candidates: list, chosen: chosen, error: nil, timestamp: Date()))
                return
            }

            self.measure(list: list, port: port, timeoutMs: config.speedTestTimeoutMs) { tested in
                let sorted = tested.sorted { a, b in
                    switch (a.latencyMs, b.latencyMs) {
                    case let (x?, y?): return x < y
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: return false
                    }
                }
                if let best = sorted.first(where: { $0.latencyMs != nil }) {
                    completion(DNSResolution(host: host, source: sourceLabel, candidates: sorted, chosen: best.ip, error: nil, timestamp: Date()))
                } else if sourceLabel == "预设IP" {
                    // 预设 IP 全部失败，回退系统 DNS 再测速
                    Self.systemResolveIPv4(host: host) { sysIPs in
                        let sysCandidates = sysIPs.map { DNSCandidate(ip: $0, latencyMs: nil, source: "系统DNS") }
                        guard !sysCandidates.isEmpty else {
                            completion(DNSResolution(host: host, source: sourceLabel, candidates: sorted, chosen: sorted.first?.ip, error: nil, timestamp: Date()))
                            return
                        }
                        self.measure(list: sysCandidates, port: port, timeoutMs: config.speedTestTimeoutMs) { testedSys in
                            let bestSys = testedSys.filter { $0.latencyMs != nil }.sorted { ($0.latencyMs ?? 0) < ($1.latencyMs ?? 0) }.first
                            let all = sorted + testedSys
                            completion(DNSResolution(host: host, source: bestSys?.source ?? "系统DNS", candidates: all, chosen: bestSys?.ip ?? sorted.first?.ip, error: nil, timestamp: Date()))
                        }
                    }
                } else {
                    completion(DNSResolution(host: host, source: sourceLabel, candidates: sorted, chosen: sorted.first?.ip, error: nil, timestamp: Date()))
                }
            }
        }
    }

    private func measure(list: [DNSCandidate], port: Int, timeoutMs: Int, completion: @escaping ([DNSCandidate]) -> Void) {
        let group = DispatchGroup()
        var results = [DNSCandidate?](repeating: nil, count: list.count)
        let resultsLock = NSLock()
        for (idx, item) in list.enumerated() {
            group.enter()
            queue.async {
                let latency = Self.tcpConnectLatency(ip: item.ip, port: port, timeoutMs: timeoutMs)
                let candidate = DNSCandidate(
                    ip: item.ip,
                    latencyMs: latency,
                    source: item.source,
                    error: latency == nil ? "连接超时" : nil
                )
                resultsLock.lock()
                results[idx] = candidate
                resultsLock.unlock()
                group.leave()
            }
        }
        group.notify(queue: queue) {
            completion(results.compactMap { $0 })
        }
    }

    // MARK: - DoH

    private func queryDoH(host: String, provider: DNSProviderConfig, completion: @escaping ([String]) -> Void) {
        var server = provider.server
        if !server.hasPrefix("http://") && !server.hasPrefix("https://") {
            server = "https://\(server)/dns-query"
        }
        var separator = "?"
        if server.contains("?") { separator = "&" }
        let urlString = "\(server)\(separator)name=\(host)&type=A"
        guard let url = URL(string: urlString) else {
            completion([])
            return
        }
        var request = URLRequest(url: url)
        request.setValue("application/dns-json", forHTTPHeaderField: "accept")
        request.timeoutInterval = 3.5

        session.dataTask(with: request) { data, _, _ in
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let answers = json["Answer"] as? [[String: Any]] else {
                completion([])
                return
            }
            var ips: [String] = []
            for ans in answers {
                if let type = ans["type"] as? Int, type == 1, let ip = ans["data"] as? String, Self.isIPAddress(ip) {
                    ips.append(ip)
                }
            }
            completion(ips)
        }.resume()
    }

    // MARK: - System DNS

    public static func systemResolveIPv4(host: String, completion: @escaping ([String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(host, nil, &hints, &result)
            guard status == 0, let first = result else {
                completion([])
                return
            }
            defer { freeaddrinfo(first) }
            var ips: [String] = []
            var ptr: UnsafeMutablePointer<addrinfo>? = first
            while let current = ptr {
                if let sa = current.pointee.ai_addr {
                    var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &addr.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: buffer)
                        if !ips.contains(ip) { ips.append(ip) }
                    }
                }
                ptr = current.pointee.ai_next
            }
            completion(ips)
        }
    }

    // MARK: - TCP latency

    public static func tcpConnectLatency(ip: String, port: Int, timeoutMs: Int) -> Double? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let start = DispatchTime.now()
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if rc == 0 {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
            return elapsed
        }
        if errno != EINPROGRESS {
            return nil
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollResult = poll(&pfd, 1, Int32(timeoutMs))
        guard pollResult > 0 else { return nil }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0, soError == 0 else {
            return nil
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        return elapsed
    }

    // MARK: - Matching helpers

    public static func isIPAddress(_ value: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, value, &v4) == 1 { return true }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, value, &v6) == 1
    }

    public func matchHostList(_ map: [String: [String]], host: String) -> [String]? {
        // 精确匹配优先，其次通配符/正则
        if let exact = map[host] { return exact }
        for (pattern, value) in map where PatternMatcher.matchDomain(host, pattern: pattern) {
            return value
        }
        return nil
    }

    public func matchHostMap(_ map: [String: String], host: String) -> String? {
        if let exact = map[host] { return exact }
        for (pattern, value) in map where PatternMatcher.matchDomain(host, pattern: pattern) {
            return value
        }
        return nil
    }
}
