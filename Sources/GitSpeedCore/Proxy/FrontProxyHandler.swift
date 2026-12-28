import Foundation
import NIO
import NIOHTTP1

/// 代理端口的前置处理器：
/// - CONNECT：命中拦截规则的域名走本地假 TLS 服务器（MITM）；否则按 DNS 优选结果直连隧道。
/// - 普通 HTTP 代理请求：按规则重写后转发，并原样回传响应。
final class FrontProxyHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private enum Mode {
        case readingHead
        case connecting
        case tunneling
        case closed
    }

    private let engine: ProxyEngine
    private var buffer: ByteBuffer
    private var mode: Mode = .readingHead
    private var upstreamChannel: Channel?

    private struct TunnelAttempt {
        var host: String
        var port: Int
        var candidates: [String]
        var index: Int
    }
    private var tunnelAttempt: TunnelAttempt?

    private struct PlainAttempt {
        var host: String
        var port: Int
        var newHead: String
        var info: ProxyRequestInfo
        var candidates: [String]
        var index: Int
    }
    private var plainAttempt: PlainAttempt?

    init(engine: ProxyEngine) {
        self.engine = engine
        self.buffer = ByteBufferAllocator().buffer(capacity: 4096)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var incoming = unwrapInboundIn(data)

        switch mode {
        case .tunneling:
            if let upstream = upstreamChannel {
                ProxyStats.shared.increment(\.bytesIn, by: incoming.readableBytes)
                upstream.writeAndFlush(NIOAny(incoming), promise: nil)
            }
            return
        case .connecting:
            buffer.writeBuffer(&incoming)
            return
        case .closed:
            return
        case .readingHead:
            buffer.writeBuffer(&incoming)
            processHead(context: context)
        }
    }

    private func processHead(context: ChannelHandlerContext) {
        guard mode == .readingHead else { return }
        guard let headEnd = findHeaderEnd(buffer) else {
            if buffer.readableBytes > 128 * 1024 {
                mode = .closed
                sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 400, message: "请求头过大"))
            }
            return
        }

        let headLength = headEnd + 4
        guard let headString = buffer.readString(length: headLength) else { return }
        guard let parsed = parseRequestHead(headString) else {
            mode = .closed
            sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 400, message: "无法解析请求"))
            return
        }

        if parsed.method.uppercased() == "CONNECT" {
            handleConnect(context: context, target: parsed.target)
        } else {
            handlePlainHTTP(context: context, parsed: parsed, headString: headString)
        }
    }

    // MARK: - CONNECT

    private func handleConnect(context: ChannelHandlerContext, target: String) {
        let (host, port) = HTTPUtils.splitHostPort(target, defaultPort: 443)
        let hostname = CertificateManager.normalizeHost(host)
        let start = DispatchTime.now()
        mode = .connecting

        if engine.shouldMITM(host: hostname) {
            engine.fakeServerPort(for: hostname, targetPort: port, on: context.eventLoop).whenComplete { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let localPort):
                    AppLog.shared.debug("proxy", "CONNECT \(hostname):\(port) → MITM")
                    self.connectTunnel(
                        context: context,
                        host: "127.0.0.1",
                        port: localPort,
                        info: ProxyRequestInfo(
                            method: "CONNECT", host: hostname, path: "", labels: ["MITM"],
                            upstreamHost: hostname, upstreamIP: "", startTime: start,
                            responseBytes: 0, status: 200
                        ),
                        countAsTunnel: false,
                        countBytes: false
                    )
                case .failure(let error):
                    AppLog.shared.warn("proxy", "MITM 证书生成失败，回退直连 \(hostname)：\(errorDetail(error))")
                    self.connectDirectTunnel(context: context, host: hostname, port: port, start: start)
                }
            }
        } else {
            connectDirectTunnel(context: context, host: hostname, port: port, start: start)
        }
    }

    private func connectDirectTunnel(context: ChannelHandlerContext, host: String, port: Int, start: DispatchTime) {
        engine.candidateIPs(for: host, port: port, on: context.eventLoop).whenComplete { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.mode = .closed
                ProxyStats.shared.increment(\.totalRequests)
                ProxyStats.shared.increment(\.failed)
                self.sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "DNS 解析失败：\(errorDetail(error))"))
            case .success(let ips):
                guard let firstIP = ips.first else {
                    self.mode = .closed
                    ProxyStats.shared.increment(\.totalRequests)
                    ProxyStats.shared.increment(\.failed)
                    self.sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "DNS 解析失败：\(host)"))
                    return
                }
                self.tunnelAttempt = TunnelAttempt(host: host, port: port, candidates: ips, index: 0)
                AppLog.shared.debug("proxy", "CONNECT \(host):\(port) → 直连 \(firstIP)")
                self.connectTunnel(
                    context: context,
                    host: firstIP,
                    port: port,
                    info: ProxyRequestInfo(
                        method: "CONNECT", host: host, path: ":\(port)", labels: [],
                        upstreamHost: host, upstreamIP: firstIP, startTime: start,
                        responseBytes: 0, status: 200
                    ),
                    countAsTunnel: true,
                    countBytes: true
                )
            }
        }
    }

    private func connectTunnel(
        context: ChannelHandlerContext,
        host: String,
        port: Int,
        info: ProxyRequestInfo,
        countAsTunnel: Bool,
        countBytes: Bool
    ) {
        let clientChannel = context.channel
        let bootstrap = ClientBootstrap(group: context.eventLoop)
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .channelInitializer { channel in
                channel.pipeline.addHandler(TunnelRelayHandler(peer: clientChannel, countBytes: countBytes))
            }

        bootstrap.connect(host: host, port: port).whenComplete { [weak self] result in
            guard let self else { return }
            if self.mode == .closed {
                if case .success(let channel) = result {
                    channel.close(promise: nil)
                }
                return
            }
            switch result {
            case .failure(let error):
                let detail = errorDetail(error)
                if countAsTunnel, var attempt = self.tunnelAttempt {
                    AppLog.shared.warn("proxy", "隧道连接失败 \(attempt.host)(\(host)):\(attempt.port) - \(detail)")
                    DNSOptimizer.shared.invalidate(host: attempt.host)
                    if attempt.index + 1 < attempt.candidates.count {
                        attempt.index += 1
                        self.tunnelAttempt = attempt
                        let nextIP = attempt.candidates[attempt.index]
                        AppLog.shared.info("proxy", "切换候选 IP 重试 \(attempt.host): \(nextIP)")
                        var nextInfo = info
                        nextInfo.upstreamIP = nextIP
                        self.connectTunnel(
                            context: context,
                            host: nextIP,
                            port: attempt.port,
                            info: nextInfo,
                            countAsTunnel: true,
                            countBytes: countBytes
                        )
                    } else {
                        self.tunnelAttempt = nil
                        self.mode = .closed
                        ProxyStats.shared.increment(\.totalRequests)
                        ProxyStats.shared.increment(\.failed)
                        self.sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "连接上游失败：\(attempt.host):\(attempt.port)"))
                    }
                } else {
                    self.mode = .closed
                    ProxyStats.shared.increment(\.totalRequests)
                    ProxyStats.shared.increment(\.failed)
                    AppLog.shared.warn("proxy", "连接本地 MITM 服务失败 \(host):\(port) - \(detail)")
                    self.sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "本地 MITM 服务连接失败"))
                }
            case .success(let channel):
                self.upstreamChannel = channel
                self.mode = .tunneling
                ProxyStats.shared.increment(\.totalRequests)
                if countAsTunnel {
                    self.tunnelAttempt = nil
                    if DNSOptimizer.isIPAddress(host) {
                        DNSOptimizer.shared.promote(host: info.host, ip: host)
                    }
                    ProxyStats.shared.increment(\.tunneled)
                    ProxyLogger.logRequest(info)
                }
                var response = context.channel.allocator.buffer(capacity: 64)
                response.writeString("HTTP/1.1 200 Connection Established\r\n\r\n")
                context.writeAndFlush(self.wrapOutboundOut(response), promise: nil)
                // 转发已经读到的剩余字节（例如客户端提前发送的 TLS ClientHello）
                if self.buffer.readableBytes > 0, var leftover = self.buffer.readSlice(length: self.buffer.readableBytes) {
                    channel.writeAndFlush(NIOAny(leftover), promise: nil)
                }
            }
        }
    }

    // MARK: - Plain HTTP proxy

    private struct ParsedHead {
        var method: String
        var target: String
        var version: String
        var headers: [(String, String)]
        var headerDict: [String: String]
    }

    private func handlePlainHTTP(context: ChannelHandlerContext, parsed: ParsedHead, headString: String) {
        let start = DispatchTime.now()
        let method = parsed.method
        let target = parsed.target
        let hostHeader = parsed.headerDict["host"] ?? ""

        let urlString: String
        if target.hasPrefix("http://") || target.hasPrefix("https://") {
            urlString = target
        } else if !hostHeader.isEmpty {
            urlString = "http://\(hostHeader)\(target.hasPrefix("/") ? target : "/" + target)"
        } else {
            mode = .closed
            sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 400, message: "缺少 Host"))
            return
        }

        guard let url = URL(string: urlString), let hostnameRaw = url.host else {
            mode = .closed
            sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 400, message: "无效的请求地址"))
            return
        }
        let scheme = url.scheme ?? "http"
        let hostname = CertificateManager.normalizeHost(hostnameRaw)
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        var path = url.path.isEmpty ? "/" : url.path
        if let query = url.query, !query.isEmpty {
            path += "?" + query
        }

        let resolved = engine.currentRules()?.resolve(
            host: hostname,
            path: path,
            method: method,
            requestHeaders: parsed.headerDict,
            scheme: scheme
        )

        if let terminal = resolved?.terminal {
            mode = .closed
            ProxyStats.shared.increment(\.totalRequests)
            let response: ByteBuffer
            switch terminal {
            case .options(let status, let headers):
                response = HTTPResponseFactory.rawResponse(status: status, headers: headers, body: "")
                ProxyStats.shared.increment(\.intercepted)
            case .success(let status, let body, let headers):
                response = HTTPResponseFactory.rawResponse(status: status, headers: headers, body: body)
                ProxyStats.shared.increment(\.intercepted)
            case .abort(let status, let body, let headers):
                response = HTTPResponseFactory.rawResponse(status: status, headers: headers, body: body)
                ProxyStats.shared.increment(\.blocked)
            case .redirect(let location, let headers):
                response = HTTPResponseFactory.rawResponse(status: 302, headers: headers, body: "Redirecting to \(location)\n")
                ProxyStats.shared.increment(\.intercepted)
            }
            ProxyLogger.logRequest(ProxyRequestInfo(
                method: method, host: hostname, path: path, labels: resolved?.labels ?? [],
                upstreamHost: hostname, upstreamIP: "", startTime: start, responseBytes: 0, status: 302
            ))
            sendRawAndClose(context: context, response)
            return
        }

        let upstreamScheme = resolved?.proxyTarget?.scheme ?? scheme
        guard upstreamScheme == "http" else {
            mode = .closed
            ProxyStats.shared.increment(\.totalRequests)
            ProxyStats.shared.increment(\.failed)
            sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "HTTP 代理暂不支持 HTTPS 上游目标"))
            return
        }
        let upstreamHost = resolved?.proxyTarget?.host ?? hostname
        let upstreamPort = resolved?.proxyTarget?.port ?? port
        let upstreamPath = resolved?.proxyTarget?.path ?? path

        // 重写请求头
        var lines: [String] = ["\(method) \(upstreamPath) \(parsed.version)"]
        var replaced: [String: String] = resolved?.requestHeaders ?? [:]
        if resolved?.proxyTarget != nil {
            replaced["host"] = upstreamPort == 80 ? upstreamHost : "\(upstreamHost):\(upstreamPort)"
        }
        var seen = Set<String>()
        for (name, value) in parsed.headers {
            let lower = name.lowercased()
            if lower == "proxy-connection" || lower == "proxy-authorization" { continue }
            if let newValue = replaced[lower] {
                seen.insert(lower)
                if newValue == "[remove]" || newValue.isEmpty { continue }
                lines.append("\(name): \(newValue)")
            } else {
                lines.append("\(name): \(value)")
            }
        }
        for (lower, newValue) in replaced where !seen.contains(lower) {
            if newValue == "[remove]" || newValue.isEmpty { continue }
            lines.append("\(lower): \(newValue)")
        }
        lines.append("Connection: close")
        let newHead = lines.joined(separator: "\r\n") + "\r\n\r\n"

        mode = .connecting
        engine.candidateIPs(for: upstreamHost, port: upstreamPort, on: context.eventLoop).whenComplete { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.mode = .closed
                ProxyStats.shared.increment(\.totalRequests)
                ProxyStats.shared.increment(\.failed)
                self.sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "DNS 解析失败：\(errorDetail(error))"))
            case .success(let ips):
                guard let firstIP = ips.first else {
                    self.mode = .closed
                    ProxyStats.shared.increment(\.totalRequests)
                    ProxyStats.shared.increment(\.failed)
                    self.sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "DNS 解析失败：\(upstreamHost)"))
                    return
                }
                self.plainAttempt = PlainAttempt(
                    host: upstreamHost,
                    port: upstreamPort,
                    newHead: newHead,
                    info: ProxyRequestInfo(
                        method: method, host: hostname, path: path, labels: resolved?.labels ?? [],
                        upstreamHost: upstreamHost, upstreamIP: firstIP, startTime: start,
                        responseBytes: 0, status: nil
                    ),
                    candidates: ips,
                    index: 0
                )
                self.connectPlainUpstream(context: context, ip: firstIP)
            }
        }
    }

    private func connectPlainUpstream(context: ChannelHandlerContext, ip: String) {
        guard let attempt = plainAttempt else {
            mode = .closed
            sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "上游连接状态异常"))
            return
        }
        let host = attempt.host
        let port = attempt.port
        let newHead = attempt.newHead
        let info = attempt.info

        let clientChannel = context.channel
        let bootstrap = ClientBootstrap(group: context.eventLoop)
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .channelInitializer { channel in
                channel.pipeline.addHandler(TunnelRelayHandler(peer: clientChannel, countBytes: true))
            }

        bootstrap.connect(host: ip, port: port).whenComplete { [weak self] result in
            guard let self else { return }
            if self.mode == .closed {
                if case .success(let channel) = result {
                    channel.close(promise: nil)
                }
                return
            }
            switch result {
            case .failure(let error):
                AppLog.shared.warn("proxy", "HTTP 上游连接失败 \(host)(\(ip)):\(port) - \(errorDetail(error))")
                DNSOptimizer.shared.invalidate(host: host)
                if var current = self.plainAttempt, current.index + 1 < current.candidates.count {
                    current.index += 1
                    let nextIP = current.candidates[current.index]
                    current.info.upstreamIP = nextIP
                    self.plainAttempt = current
                    AppLog.shared.info("proxy", "切换候选 IP 重试 \(host): \(nextIP)")
                    self.connectPlainUpstream(context: context, ip: nextIP)
                } else {
                    self.plainAttempt = nil
                    self.mode = .closed
                    ProxyStats.shared.increment(\.totalRequests)
                    ProxyStats.shared.increment(\.failed)
                    self.sendRawAndClose(context: context, HTTPResponseFactory.rawError(status: 502, message: "连接上游失败：\(host):\(port)"))
                }
            case .success(let channel):
                self.upstreamChannel = channel
                self.mode = .tunneling
                self.plainAttempt = nil
                DNSOptimizer.shared.promote(host: host, ip: ip)
                ProxyStats.shared.increment(\.totalRequests)
                if info.labels.isEmpty {
                    ProxyStats.shared.increment(\.tunneled)
                } else {
                    ProxyStats.shared.increment(\.intercepted)
                }
                ProxyLogger.logRequest(info)
                var headBuffer = context.channel.allocator.buffer(capacity: newHead.utf8.count)
                headBuffer.writeString(newHead)
                channel.write(NIOAny(headBuffer), promise: nil)
                if self.buffer.readableBytes > 0, var leftover = self.buffer.readSlice(length: self.buffer.readableBytes) {
                    channel.writeAndFlush(NIOAny(leftover), promise: nil)
                } else {
                    channel.flush()
                }
            }
        }
    }

    // MARK: - Helpers

    private func findHeaderEnd(_ buffer: ByteBuffer) -> Int? {
        let bytes = Array(buffer.readableBytesView)
        guard bytes.count >= 4 else { return nil }
        for i in 0...(bytes.count - 4) where bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10 {
            return i
        }
        return nil
    }

    private func parseRequestHead(_ head: String) -> ParsedHead? {
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first, !first.isEmpty else { return nil }
        let parts = first.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return nil }
        let method = parts[0]
        let target = parts[1]
        let version = parts.count >= 3 ? parts[2] : "HTTP/1.1"

        var headers: [(String, String)] = []
        var dict: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            guard let idx = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<idx]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
            headers.append((name, value))
            let lower = name.lowercased()
            if let existing = dict[lower] {
                dict[lower] = existing + ", " + value
            } else {
                dict[lower] = value
            }
        }
        return ParsedHead(method: method, target: target, version: version, headers: headers, headerDict: dict)
    }

    private func sendRawAndClose(context: ChannelHandlerContext, _ buffer: ByteBuffer) {
        context.writeAndFlush(wrapOutboundOut(buffer)).whenComplete { _ in
            context.close(promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        mode = .closed
        tunnelAttempt = nil
        plainAttempt = nil
        upstreamChannel?.close(promise: nil)
        upstreamChannel = nil
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if mode != .closed, !isBenignDisconnect(error) {
            AppLog.shared.debug("proxy", "客户端连接错误：\(errorDetail(error))")
        }
        mode = .closed
        tunnelAttempt = nil
        plainAttempt = nil
        upstreamChannel?.close(promise: nil)
        context.close(promise: nil)
    }
}

/// 双向隧道转发：把上游收到的字节原样写给对端。
final class TunnelRelayHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer

    private weak var peer: Channel?
    private let countBytes: Bool

    init(peer: Channel, countBytes: Bool) {
        self.peer = peer
        self.countBytes = countBytes
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        if countBytes {
            ProxyStats.shared.increment(\.bytesOut, by: buffer.readableBytes)
        }
        peer?.writeAndFlush(NIOAny(buffer), promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        peer?.close(promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        peer?.close(promise: nil)
        context.close(promise: nil)
    }
}
