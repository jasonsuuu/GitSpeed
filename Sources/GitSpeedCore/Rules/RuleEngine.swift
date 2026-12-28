import Foundation

public enum PatternMatcher {
    private static let cacheLock = NSLock()
    private static var regexCache: [String: NSRegularExpression] = [:]

    public static func regex(_ pattern: String) -> NSRegularExpression? {
        cacheLock.lock()
        if let cached = regexCache[pattern] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let compiled = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        cacheLock.lock()
        regexCache[pattern] = compiled
        cacheLock.unlock()
        return compiled
    }

    /// 域名匹配：支持精确域名、`*.example.com`、`*example*` 通配符，以及以 `^` 开头的正则。
    public static func matchDomain(_ host: String, pattern: String) -> Bool {
        let host = host.lowercased()
        let raw = pattern.trimmingCharacters(in: .whitespaces)
        if raw == ".*" || raw == "*" || raw == "true" { return true }

        var pat = raw
        if pat.hasPrefix(".") {
            pat = "*" + pat
        }

        if pat.hasPrefix("^") {
            guard let re = regex(pat) else { return false }
            let range = NSRange(host.startIndex..., in: host)
            return re.firstMatch(in: host, range: range) != nil
        }

        if pat.contains("*") || pat.contains("?") {
            var out = "^"
            for ch in pat {
                switch ch {
                case "*": out += ".*"
                case "?": out += "."
                case ".", "+", "(", ")", "[", "]", "{", "}", "^", "$", "|", "\\":
                    out += "\\\(ch)"
                default: out.append(ch)
                }
            }
            out += "$"
            guard let re = regex(out) else { return false }
            let range = NSRange(host.startIndex..., in: host)
            return re.firstMatch(in: host, range: range) != nil
        }

        return host == pat.lowercased()
    }

    public static func pathMatchResult(path: String, pattern: String) -> NSTextCheckingResult? {
        if pattern == ".*" || pattern == "*" || pattern == "true" {
            let re = regex(".*")!
            let range = NSRange(path.startIndex..., in: path)
            return re.firstMatch(in: path, range: range)
        }
        var pat = pattern
        if let first = pat.first, first == "*" || first == "?" || first == "+" {
            pat = "." + pat
        }
        guard let re = regex(pat) else { return nil }
        let range = NSRange(path.startIndex..., in: path)
        return re.firstMatch(in: path, range: range)
    }

    public static func matchesPath(path: String, pattern: String) -> Bool {
        pathMatchResult(path: path, pattern: pattern) != nil
    }
}

public enum SniOverride: Equatable {
    case disabled
    case host(String)
}

public enum TerminalResponse {
    case options(status: Int, headers: [(String, String)])
    case success(status: Int, body: String, headers: [(String, String)])
    case abort(status: Int, body: String, headers: [(String, String)])
    case redirect(location: String, headers: [(String, String)])
}

public struct ProxyTarget: Equatable {
    public var scheme: String
    public var host: String
    public var port: Int
    public var path: String
}

public struct ResolvedRules {
    public var matched: [InterceptRule] = []
    public var terminal: TerminalResponse?
    public var proxyTarget: ProxyTarget?
    public var sniOverride: SniOverride?
    public var verifyHost: String?
    public var unVerifySsl: Bool = false
    public var requestHeaders: [String: String] = [:]
    public var labels: [String] = []
}

public final class RuleEngine {
    private let groups: [InterceptGroup]

    public init(groups: [InterceptGroup]) {
        self.groups = groups.filter { $0.enabled }
    }

    public func hasRules(for host: String) -> Bool {
        groups.contains { group in
            group.enabled && PatternMatcher.matchDomain(host, pattern: group.domainPattern) && group.rules.contains { $0.enabled }
        }
    }

    public func resolve(
        host: String,
        path: String,
        method: String,
        requestHeaders: [String: String],
        scheme: String = "https"
    ) -> ResolvedRules? {
        var matchedRules: [(rule: InterceptRule, path: NSTextCheckingResult, host: NSTextCheckingResult?)] = []

        for group in groups where group.enabled {
            guard PatternMatcher.matchDomain(host, pattern: group.domainPattern) else { continue }
            var hostResult: NSTextCheckingResult?
            if group.domainPattern.contains("*") && !group.domainPattern.hasPrefix("^") {
                let rePattern = "^\(PatternMatcher.escapedDomainPattern(group.domainPattern))$"
                if let re = PatternMatcher.regex(rePattern) {
                    let range = NSRange(host.startIndex..., in: host)
                    hostResult = re.firstMatch(in: host, range: range)
                }
            }
            for rule in group.rules where rule.enabled {
                if let exclusions = rule.action.exclusions, !exclusions.isEmpty {
                    if exclusions.contains(where: { PatternMatcher.matchesPath(path: path, pattern: $0) }) {
                        continue
                    }
                }
                if let result = PatternMatcher.pathMatchResult(path: path, pattern: rule.pathPattern) {
                    matchedRules.append((rule, result, hostResult))
                }
            }
        }

        guard !matchedRules.isEmpty else { return nil }

        var resolved = ResolvedRules()
        resolved.matched = matchedRules.map { $0.rule }

        let origin = requestHeaders["origin"]

        // 1. OPTIONS 预检
        if method.uppercased() == "OPTIONS", let origin {
            if let rule = matchedRules.first(where: { $0.rule.action.options == true })?.rule {
                let allowHeaders = requestHeaders["access-control-request-headers"] ?? "*"
                let allowMethods = requestHeaders["access-control-request-method"] ?? "GET,POST,PUT,DELETE,HEAD,OPTIONS,PATCH"
                let maxAge = rule.action.optionsMaxAge ?? 2592000
                var headers: [(String, String)] = [
                    ("DS-Interceptor", "options"),
                    ("Access-Control-Allow-Origin", origin),
                    ("Access-Control-Allow-Headers", allowHeaders),
                    ("Access-Control-Allow-Methods", allowMethods),
                    ("Access-Control-Max-Age", "\(maxAge)"),
                    ("Vary", "Origin")
                ]
                headers.append(("Access-Control-Allow-Credentials", "true"))
                resolved.terminal = .options(status: 200, headers: headers)
                resolved.labels.append("options")
                return resolved
            }
        }

        // 2. success
        if let rule = matchedRules.first(where: { $0.rule.action.success == true })?.rule {
            let status = rule.action.status ?? 200
            let body = "GitSpeed \(status): Request success.\n\n  This request is matched by success intercept.\n"
            var headers: [(String, String)] = [("Content-Type", "text/plain; charset=utf-8"), ("DS-Interceptor", "success")]
            if let origin {
                headers.append(("Access-Control-Allow-Origin", origin))
                headers.append(("Access-Control-Allow-Credentials", "true"))
            }
            resolved.terminal = .success(status: status, body: status == 204 ? "" : body, headers: headers)
            resolved.labels.append("success")
            return resolved
        }

        // 3. abort
        if let rule = matchedRules.first(where: { $0.rule.action.abort == true })?.rule {
            let status = rule.action.status ?? 403
            let body = "GitSpeed \(status): Request abort.\n\n  This request is matched by abort intercept.\n"
            var headers: [(String, String)] = [("Content-Type", "text/plain; charset=utf-8"), ("DS-Interceptor", "abort")]
            if let origin {
                headers.append(("Access-Control-Allow-Origin", origin))
                headers.append(("Access-Control-Allow-Credentials", "true"))
            }
            resolved.terminal = .abort(status: status, body: body, headers: headers)
            resolved.labels.append("abort")
            return resolved
        }

        // 4. redirect
        if let entry = matchedRules.first(where: { $0.rule.action.redirect != nil }) {
            let rule = entry.rule
            let redirectConf = rule.action.redirect!
            let target = RuleEngine.buildTargetUrl(
                host: host,
                path: path,
                scheme: scheme,
                urlConf: redirectConf,
                pathResult: entry.path,
                hostResult: entry.host
            )
            var headers: [(String, String)] = [("Location", target), ("DS-Interceptor", "redirect")]
            if let origin {
                headers.append(("Access-Control-Allow-Origin", origin))
                headers.append(("Access-Control-Allow-Credentials", "true"))
            }
            resolved.terminal = .redirect(location: target, headers: headers)
            resolved.labels.append("redirect")
            return resolved
        }

        // 5. proxy
        if let entry = matchedRules.first(where: { $0.rule.action.proxy != nil }) {
            let proxyConf = entry.rule.action.proxy!
            let target = RuleEngine.buildTargetUrl(
                host: host,
                path: path,
                scheme: scheme,
                urlConf: proxyConf,
                pathResult: entry.path,
                hostResult: entry.host
            )
            if let url = URL(string: target), let targetHost = url.host {
                let targetScheme = url.scheme ?? scheme
                let targetPort = url.port ?? (targetScheme == "https" ? 443 : 80)
                let targetPath = url.path.isEmpty ? "/" : url.path + (url.query.map { "?\($0)" } ?? "")
                resolved.proxyTarget = ProxyTarget(scheme: targetScheme, host: targetHost, port: targetPort, path: targetPath)
                resolved.labels.append("proxy: \(targetHost)")
            }
        }

        // 6. sni / verifyHost / unVerifySsl
        for entry in matchedRules {
            let a = entry.rule.action
            if let sni = a.sni {
                resolved.sniOverride = sni.isEmpty ? .disabled : .host(sni)
            }
            if let verifyHost = a.verifyHost {
                resolved.verifyHost = verifyHost
            }
            if a.unVerifySsl == true {
                resolved.unVerifySsl = true
            }
            if let replace = a.requestReplace, let headers = replace.headers {
                for (k, v) in headers {
                    resolved.requestHeaders[k.lowercased()] = v
                }
            }
        }

        if let sniOverride = resolved.sniOverride {
            switch sniOverride {
            case .disabled: resolved.labels.append("sni: (disabled)")
            case .host(let h): resolved.labels.append("sni: \(h)")
            }
        }
        if resolved.unVerifySsl { resolved.labels.append("unVerifySsl") }

        return resolved
    }

    /// 按 dev-sidecar 规则构造重定向/代理目标 URL。
    public static func buildTargetUrl(
        host: String,
        path: String,
        scheme: String,
        urlConf: String,
        pathResult: NSTextCheckingResult?,
        hostResult: NSTextCheckingResult?
    ) -> String {
        var targetUrl: String
        if urlConf.hasPrefix("http://") || urlConf.hasPrefix("https://") {
            targetUrl = urlConf
        } else {
            var uri = path
            if uri.hasPrefix("http://") || uri.hasPrefix("https://"),
               let url = URL(string: uri) {
                uri = url.path + (url.query.map { "?\($0)" } ?? "")
            }
            targetUrl = urlConf + uri
        }

        targetUrl = targetUrl.replacingOccurrences(of: "${host}", with: host)

        if targetUrl.contains("${") {
            targetUrl = replacePlaceholders(targetUrl, source: path, result: pathResult, prefix: "p")
            if let hostResult {
                targetUrl = replacePlaceholders(targetUrl, source: host, result: hostResult, prefix: "h")
            }
            if let regex = try? NSRegularExpression(pattern: "\\$\\{[^}]+\\}") {
                let range = NSRange(targetUrl.startIndex..., in: targetUrl)
                targetUrl = regex.stringByReplacingMatches(in: targetUrl, range: range, withTemplate: "")
            }
        }

        if !targetUrl.hasPrefix("http://") && !targetUrl.hasPrefix("https://") {
            targetUrl = "\(scheme)://\(targetUrl)"
        }
        return targetUrl
    }

    private static func replacePlaceholders(
        _ url: String,
        source: String,
        result: NSTextCheckingResult?,
        prefix: String
    ) -> String {
        guard let result else { return url }
        var out = url
        let ns = source as NSString
        for i in 0..<result.numberOfRanges {
            let token = "${\(prefix)[\(i)]}"
            guard out.contains(token) else { continue }
            let r = result.range(at: i)
            let value = r.location == NSNotFound ? "" : ns.substring(with: r)
            out = out.replacingOccurrences(of: token, with: value)
        }
        return out
    }
}

extension PatternMatcher {
    /// 将域名通配符模式转成正则主体（供反向引用使用）。
    static func escapedDomainPattern(_ pattern: String) -> String {
        var out = ""
        for ch in pattern {
            switch ch {
            case "*": out += ".*"
            case "?": out += "."
            case ".", "+", "(", ")", "[", "]", "{", "}", "^", "$", "|", "\\":
                out += "\\\(ch)"
            default: out.append(ch)
            }
        }
        return out
    }
}
