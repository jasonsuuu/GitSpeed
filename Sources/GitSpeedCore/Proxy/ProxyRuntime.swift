import Foundation
import NIOCore
import NIOHTTP1

public struct ProxyRuntimeConfig {
    public var mode: AppMode
    public var enableIntercept: Bool
    public var enableDnsOptimization: Bool
    public var enableSpeedTest: Bool
    public var listenHost: String
    public var httpsPort: Int
    public var httpPort: Int
    public var enableHttpProxy: Bool
    public var interceptGroups: [InterceptGroup]
    public var dns: DNSConfig
    public var certReady: Bool

    public init(config: AppConfig, certReady: Bool) {
        mode = config.mode
        enableIntercept = config.enableIntercept
        enableDnsOptimization = config.enableDnsOptimization
        enableSpeedTest = config.enableSpeedTest
        listenHost = config.listenHost
        httpsPort = config.httpsPort
        httpPort = config.httpPort
        enableHttpProxy = config.enableHttpProxy
        interceptGroups = config.intercepts
        dns = config.dns
        self.certReady = certReady
    }
}

public struct ProxyRequestInfo {
    public var method: String
    public var host: String
    public var path: String
    public var labels: [String]
    public var upstreamHost: String
    public var upstreamIP: String
    public var startTime: DispatchTime
    public var responseBytes: Int
    public var status: Int?
}

public enum HTTPResponseFactory {
    public static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 301: return "Moved Permanently"
        case 302: return "Found"
        case 304: return "Not Modified"
        case 307: return "Temporary Redirect"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 502: return "Bad Gateway"
        case 504: return "Gateway Timeout"
        default: return "Status"
        }
    }

    public static func makeResponseHead(
        status: Int,
        headers: [(String, String)],
        contentLength: Int?,
        keepAlive: Bool
    ) -> HTTPResponseHead {
        var h = HTTPHeaders()
        for (k, v) in headers {
            h.add(name: k, value: v)
        }
        if let contentLength {
            h.replaceOrAdd(name: "Content-Length", value: "\(contentLength)")
        }
        h.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")
        return HTTPResponseHead(version: .http1_1, status: HTTPResponseStatus(statusCode: status, reasonPhrase: reasonPhrase(for: status)), headers: h)
    }

    public static func rawResponse(status: Int, headers: [(String, String)], body: String) -> ByteBuffer {
        var h = headers
        h.append(("Content-Length", "\(body.utf8.count)"))
        h.append(("Connection", "close"))
        var text = "HTTP/1.1 \(status) \(reasonPhrase(for: status))\r\n"
        for (k, v) in h {
            text += "\(k): \(v)\r\n"
        }
        text += "\r\n"
        text += body
        var buffer = ByteBufferAllocator().buffer(capacity: text.utf8.count)
        buffer.writeString(text)
        return buffer
    }

    public static func rawError(status: Int, message: String) -> ByteBuffer {
        rawResponse(
            status: status,
            headers: [("Content-Type", "text/plain; charset=utf-8"), ("DS-Error", "git-speed")],
            body: "GitSpeed \(status): \(message)\n"
        )
    }
}

public final class ProxyLogger {
    public static func logRequest(_ info: ProxyRequestInfo) {
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - info.startTime.uptimeNanoseconds) / 1_000_000
        let status = info.status.map { "\($0)" } ?? "-"
        let labels = info.labels.isEmpty ? "" : " [\(info.labels.joined(separator: ", "))]"
        let up: String
        if info.upstreamIP.isEmpty || info.upstreamIP == info.upstreamHost {
            up = info.upstreamHost
        } else {
            up = "\(info.upstreamHost)@\(info.upstreamIP)"
        }
        AppLog.shared.info(
            "proxy",
            "\(info.method) \(info.host)\(info.path) → \(status) · \(up) · \(String(format: "%.0f", elapsed))ms · \(info.responseBytes)B\(labels)"
        )
    }
}
