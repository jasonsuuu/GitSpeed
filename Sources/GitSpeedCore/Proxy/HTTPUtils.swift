import Foundation
import NIOHTTP1

enum HTTPUtils {
    static func splitHostPort(_ authority: String, defaultPort: Int) -> (host: String, port: Int) {
        var value = authority.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("[") {
            // IPv6: [::1]:443
            if let end = value.firstIndex(of: "]") {
                let host = String(value[value.index(after: value.startIndex)..<end])
                let rest = value[value.index(after: end)...]
                if rest.hasPrefix(":"), let port = Int(rest.dropFirst()) {
                    return (host, port)
                }
                return (host, defaultPort)
            }
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let port = Int(parts[1]) {
            return (String(parts[0]), port)
        }
        return (value, defaultPort)
    }

    static func headersDictionary(_ headers: HTTPHeaders) -> [String: String] {
        var dict: [String: String] = [:]
        for (name, value) in headers {
            let key = name.lowercased()
            if let existing = dict[key] {
                dict[key] = existing + ", " + value
            } else {
                dict[key] = value
            }
        }
        return dict
    }

    static func pathAndQuery(from uri: String) -> String {
        if uri.hasPrefix("http://") || uri.hasPrefix("https://"), let url = URL(string: uri) {
            let path = url.path.isEmpty ? "/" : url.path
            if let query = url.query, !query.isEmpty {
                return path + "?" + query
            }
            return path
        }
        return uri.isEmpty ? "/" : uri
    }

    static func hostWithoutPort(_ hostHeader: String) -> String {
        splitHostPort(hostHeader, defaultPort: 443).host
    }

    static func absoluteURL(from uri: String, defaultScheme: String, hostHeader: String?) -> String? {
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") {
            return uri
        }
        guard let hostHeader, !hostHeader.isEmpty else { return nil }
        let path = uri.hasPrefix("/") ? uri : "/" + uri
        return "\(defaultScheme)://\(hostHeader)\(path)"
    }
}
