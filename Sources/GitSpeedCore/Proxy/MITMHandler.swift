import Foundation
import NIO
import NIOHTTP1
import NIOSSL

/// 处理经过假 TLS 服务器解密后的 HTTP/1.1 请求：应用拦截规则、连接上游（可选 SNI 改写 / 代理目标 / 忽略证书校验），并双向转发。
final class MITMHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private enum State {
        case idle
        case preparing
        case forwarding
        case closing
    }

    private let engine: ProxyEngine
    private let targetHost: String
    private let targetPort: Int

    private var state: State = .idle
    private var clientContext: ChannelHandlerContext?
    private var pendingHead: HTTPRequestHead?
    private var pendingParts: [HTTPServerRequestPart] = []
    private var currentInfo: ProxyRequestInfo?
    private var clientWantsClose = false
    private var currentRequestIsHead = false
    private var upstreamWillCloseAfterResponse = false

    private var upstreamChannel: Channel?
    private var upstreamKey: String = ""

    private struct UpstreamAttempt {
        var host: String
        var port: Int
        var scheme: String
        var sni: String?
        var verifyHost: String
        var unVerifySsl: Bool
        var key: String
        var candidates: [String]
        var index: Int
    }
    private var pendingUpstream: UpstreamAttempt?

    init(engine: ProxyEngine, targetHost: String, targetPort: Int) {
        self.engine = engine
        self.targetHost = targetHost
        self.targetPort = targetPort
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        switch part {
        case .head(let head):
            guard state == .idle else {
                context.close(promise: nil)
                return
            }
            beginRequest(context: context, head: head)

        case .body(let buffer):
            switch state {
            case .preparing:
                pendingParts.append(.body(buffer))
            case .forwarding:
                if let upstream = upstreamChannel {
                    ProxyStats.shared.increment(\.bytesIn, by: buffer.readableBytes)
                    upstream.writeAndFlush(NIOAny(HTTPClientRequestPart.body(.byteBuffer(buffer))), promise: nil)
                }
            default:
                break
            }

        case .end(let trailers):
            switch state {
            case .preparing:
                pendingParts.append(.end(trailers))
            case .forwarding:
                if let upstream = upstreamChannel {
                    upstream.writeAndFlush(NIOAny(HTTPClientRequestPart.end(trailers)), promise: nil)
                }
            default:
                break
            }
        }
    }

    // MARK: - Request handling

    private func beginRequest(context: ChannelHandlerContext, head: HTTPRequestHead) {
        clientContext = context
        let headers = HTTPUtils.headersDictionary(head.headers)
        let hostHeader = headers["host"] ?? targetHost
        let hostname = CertificateManager.normalizeHost(HTTPUtils.splitHostPort(hostHeader, defaultPort: targetPort).host)
        let path = HTTPUtils.pathAndQuery(from: head.uri)
        let method = head.method.rawValue

        let resolved = engine.currentRules()?.resolve(
            host: hostname,
            path: path,
            method: method,
            requestHeaders: headers,
            scheme: "https"
        )

        let start = DispatchTime.now()
        ProxyStats.shared.increment(\.totalRequests)

        var info = ProxyRequestInfo(
            method: method,
            host: hostname,
            path: path,
            labels: resolved?.labels ?? [],
            upstreamHost: hostname,
            upstreamIP: "",
            startTime: start,
            responseBytes: 0,
            status: nil
        )

        // 终结型规则：直接返回响应
        if let terminal = resolved?.terminal {
            currentInfo = info
            state = .closing
            respondTerminal(context: context, terminal: terminal, info: info)
            return
        }

        ProxyStats.shared.increment(\.intercepted)

        let proxyTarget = resolved?.proxyTarget
        let upstreamHost = proxyTarget?.host ?? hostname
        let upstreamPort = proxyTarget?.port ?? targetPort
        let upstreamScheme = proxyTarget?.scheme ?? "https"
        let requestPath = proxyTarget?.path ?? path

        var sni: String? = upstreamHost
        if let override = resolved?.sniOverride {
            switch override {
            case .disabled: sni = nil
            case .host(let h): sni = h
            }
        }
        let verifyHost = resolved?.verifyHost ?? upstreamHost
        let unVerifySsl = resolved?.unVerifySsl ?? false

        var newHead = head
        newHead.uri = requestPath
        if let proxyTarget {
            var hostValue = proxyTarget.host
            let defaultPort = proxyTarget.scheme == "https" ? 443 : 80
            if proxyTarget.port != defaultPort {
                hostValue += ":\(proxyTarget.port)"
            }
            newHead.headers.replaceOrAdd(name: "Host", value: hostValue)
        }
        if let reqHeaders = resolved?.requestHeaders {
            for (key, value) in reqHeaders {
                if value == "[remove]" || value.isEmpty {
                    newHead.headers.remove(name: key)
                } else {
                    newHead.headers.replaceOrAdd(name: key, value: value)
                }
            }
        }

        info.upstreamHost = upstreamHost
        currentInfo = info
        pendingHead = newHead
        pendingParts = []
        clientWantsClose = shouldCloseClient(head: head, headers: headers)
        currentRequestIsHead = method.uppercased() == "HEAD"
        upstreamWillCloseAfterResponse = false
        state = .preparing

        // 暂停读取，待上游连接就绪后恢复，避免请求体在事件循环中无限堆积
        context.channel.setOption(ChannelOptions.autoRead, value: false).whenFailure { _ in }

        let key = "\(upstreamScheme)://\(upstreamHost):\(upstreamPort)|sni=\(sni ?? "-")|verify=\(verifyHost)|unverify=\(unVerifySsl)"

        // 复用同一目标的上游长连接
        if let existing = upstreamChannel, existing.isActive, upstreamKey == key {
            if let cached = DNSOptimizer.shared.cachedResolution(for: upstreamHost), let ip = cached.chosen {
                currentInfo?.upstreamIP = ip
            }
            sendPendingToUpstream()
            state = .forwarding
            context.channel.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in }
            return
        }

        closeUpstream()

        engine.candidateIPs(for: upstreamHost, port: upstreamPort, on: context.eventLoop).whenComplete { [weak self] result in
            guard let self else { return }
            guard self.state == .preparing else { return }
            switch result {
            case .failure(let error):
                self.failClient(context: context, status: 502, message: "DNS 解析失败：\(errorDetail(error))")
            case .success(let ips):
                guard let firstIP = ips.first else {
                    self.failClient(context: context, status: 502, message: "DNS 解析失败：\(upstreamHost)")
                    return
                }
                self.currentInfo?.upstreamIP = firstIP
                self.pendingUpstream = UpstreamAttempt(
                    host: upstreamHost,
                    port: upstreamPort,
                    scheme: upstreamScheme,
                    sni: sni,
                    verifyHost: verifyHost,
                    unVerifySsl: unVerifySsl,
                    key: key,
                    candidates: ips,
                    index: 0
                )
                self.connectUpstream(context: context, ip: firstIP)
            }
        }
    }

    private func connectUpstream(context: ChannelHandlerContext, ip: String) {
        guard let attempt = pendingUpstream else {
            failClient(context: context, status: 502, message: "上游连接状态异常")
            return
        }
        let host = attempt.host
        let port = attempt.port
        let scheme = attempt.scheme
        let sni = attempt.sni
        let verifyHost = attempt.verifyHost
        let unVerifySsl = attempt.unVerifySsl
        let key = attempt.key

        let bootstrap = ClientBootstrap(group: context.eventLoop)
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .channelInitializer { [weak self] channel in
                guard let self else { return channel.eventLoop.makeSucceededVoidFuture() }
                do {
                    var handlers: [ChannelHandler] = []
                    if scheme == "https" {
                        let ssl = try self.engine.makeClientSSLHandler(
                            sni: sni,
                            verifyHost: verifyHost,
                            unVerifySsl: unVerifySsl
                        )
                        handlers.append(ssl)
                    }
                    handlers.append(HTTPRequestEncoder())
                    handlers.append(ByteToMessageHandler(HTTPResponseDecoder()))
                    handlers.append(UpstreamResponseHandler(owner: self))
                    return channel.pipeline.addHandlers(handlers)
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }

        bootstrap.connect(host: ip, port: port).whenComplete { [weak self] result in
            guard let self else { return }
            guard self.state == .preparing else {
                if case .success(let channel) = result {
                    channel.close(promise: nil)
                }
                return
            }
            switch result {
            case .failure(let error):
                AppLog.shared.warn("proxy", "连接上游失败 \(host)(\(ip)):\(port) - \(errorDetail(error))")
                DNSOptimizer.shared.invalidate(host: host)
                if var current = self.pendingUpstream, current.index + 1 < current.candidates.count {
                    current.index += 1
                    self.pendingUpstream = current
                    let nextIP = current.candidates[current.index]
                    AppLog.shared.info("proxy", "切换候选 IP 重试 \(host): \(nextIP)")
                    self.currentInfo?.upstreamIP = nextIP
                    self.connectUpstream(context: context, ip: nextIP)
                } else {
                    self.pendingUpstream = nil
                    self.failClient(context: context, status: 502, message: "连接上游失败：\(host):\(port)")
                }
            case .success(let channel):
                self.upstreamChannel = channel
                self.upstreamKey = key
                self.pendingUpstream = nil
                DNSOptimizer.shared.promote(host: host, ip: ip)
                self.sendPendingToUpstream()
                self.state = .forwarding
                context.channel.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in }
            }
        }
    }

    private func sendPendingToUpstream() {
        guard let upstream = upstreamChannel else { return }
        if let head = pendingHead {
            upstream.writeAndFlush(NIOAny(HTTPClientRequestPart.head(head)), promise: nil)
            pendingHead = nil
        }
        for part in pendingParts {
            switch part {
            case .head(let head):
                upstream.writeAndFlush(NIOAny(HTTPClientRequestPart.head(head)), promise: nil)
            case .body(let buffer):
                upstream.writeAndFlush(NIOAny(HTTPClientRequestPart.body(.byteBuffer(buffer))), promise: nil)
            case .end(let trailers):
                upstream.writeAndFlush(NIOAny(HTTPClientRequestPart.end(trailers)), promise: nil)
            }
        }
        pendingParts.removeAll()
    }

    private func shouldCloseClient(head: HTTPRequestHead, headers: [String: String]) -> Bool {
        if let connection = headers["connection"]?.lowercased() { // headers 为自定义字典，值为 String
            if connection.contains("close") { return true }
            if connection.contains("keep-alive") { return false }
        }
        return head.version.major == 1 && head.version.minor == 0
    }

    // MARK: - Responses

    private func respondTerminal(context: ChannelHandlerContext, terminal: TerminalResponse, info: ProxyRequestInfo) {
        var status = 200
        var headers: [(String, String)] = []
        var body = ""

        switch terminal {
        case .options(let s, let h):
            status = s
            headers = h
        case .success(let s, let b, let h):
            status = s
            headers = h
            body = b
        case .abort(let s, let b, let h):
            status = s
            headers = h
            body = b
            ProxyStats.shared.increment(\.blocked)
        case .redirect(let location, let h):
            status = 302
            headers = h
            body = "Redirecting to \(location)\n"
        }

        var logged = info
        logged.status = status
        ProxyLogger.logRequest(logged)

        let responseHead = HTTPResponseFactory.makeResponseHead(
            status: status,
            headers: headers,
            contentLength: body.utf8.count,
            keepAlive: false
        )
        context.write(NIOAny(HTTPServerResponsePart.head(responseHead)), promise: nil)
        if !body.isEmpty {
            var buffer = context.channel.allocator.buffer(capacity: body.utf8.count)
            buffer.writeString(body)
            context.write(NIOAny(HTTPServerResponsePart.body(.byteBuffer(buffer))), promise: nil)
        }
        context.writeAndFlush(NIOAny(HTTPServerResponsePart.end(nil))).whenComplete { _ in
            context.close(promise: nil)
        }
    }

    private func failClient(context: ChannelHandlerContext, status: Int, message: String) {
        guard state != .closing else { return }
        state = .closing
        ProxyStats.shared.increment(\.failed)
        if var info = currentInfo {
            info.status = status
            ProxyLogger.logRequest(info)
        }
        currentInfo = nil
        closeUpstream()

        let body = "GitSpeed \(status): \(message)\n"
        let responseHead = HTTPResponseFactory.makeResponseHead(
            status: status,
            headers: [("Content-Type", "text/plain; charset=utf-8")],
            contentLength: body.utf8.count,
            keepAlive: false
        )
        context.write(NIOAny(HTTPServerResponsePart.head(responseHead)), promise: nil)
        var buffer = context.channel.allocator.buffer(capacity: body.utf8.count)
        buffer.writeString(body)
        context.write(NIOAny(HTTPServerResponsePart.body(.byteBuffer(buffer))), promise: nil)
        context.writeAndFlush(NIOAny(HTTPServerResponsePart.end(nil))).whenComplete { _ in
            context.close(promise: nil)
        }
    }

    // MARK: - Upstream events (same event loop)

    func handleUpstreamPart(_ part: HTTPClientResponsePart, from channel: Channel) {
        guard channel === upstreamChannel else { return }
        guard state == .forwarding else { return }
        guard let clientContext else { return }

        switch part {
        case .head(let head):
            currentInfo?.status = Int(head.status.code)
            let connection = head.headers["connection"].first?.lowercased() ?? ""
            if connection.contains("close") || (head.version.major == 1 && head.version.minor == 0 && !connection.contains("keep-alive")) {
                upstreamWillCloseAfterResponse = true
            }
            clientContext.writeAndFlush(NIOAny(HTTPServerResponsePart.head(head)), promise: nil)

            // HEAD 响应没有响应体，NIO 的响应解码器无法得知请求方法，这里直接收尾并关闭上游连接
            if currentRequestIsHead {
                let closeClient = clientWantsClose
                clientContext.writeAndFlush(NIOAny(HTTPServerResponsePart.end(nil))).whenComplete { [weak self] _ in
                    guard let self else { return }
                    if let info = self.currentInfo {
                        ProxyLogger.logRequest(info)
                    }
                    self.currentInfo = nil
                    self.pendingHead = nil
                    self.pendingParts.removeAll()
                    self.upstreamWillCloseAfterResponse = false
                    self.closeUpstream()
                    if closeClient {
                        self.state = .closing
                        clientContext.close(promise: nil)
                    } else {
                        self.state = .idle
                    }
                }
            }

        case .body(let buffer):
            let bytes = buffer.readableBytes
            currentInfo?.responseBytes += bytes
            ProxyStats.shared.increment(\.bytesOut, by: bytes)
            clientContext.writeAndFlush(NIOAny(HTTPServerResponsePart.body(.byteBuffer(buffer))), promise: nil)

        case .end(let trailers):
            let closeClient = clientWantsClose
            let closeUpstreamAfter = upstreamWillCloseAfterResponse || closeClient
            clientContext.writeAndFlush(NIOAny(HTTPServerResponsePart.end(trailers))).whenComplete { [weak self] _ in
                guard let self else { return }
                if let info = self.currentInfo {
                    ProxyLogger.logRequest(info)
                }
                self.currentInfo = nil
                self.pendingHead = nil
                self.pendingParts.removeAll()
                self.upstreamWillCloseAfterResponse = false
                if closeUpstreamAfter {
                    self.closeUpstream()
                }
                if closeClient {
                    self.state = .closing
                    clientContext.close(promise: nil)
                } else {
                    self.state = .idle
                }
            }
        }
    }

    func upstreamClosed(channel: Channel) {
        guard channel === upstreamChannel else { return }
        upstreamChannel = nil
        upstreamKey = ""
        guard state == .forwarding else { return }
        if currentInfo?.status == nil {
            if let clientContext {
                failClient(context: clientContext, status: 502, message: "上游连接已断开")
            }
        } else if let clientContext {
            AppLog.shared.warn("proxy", "上游响应中断：\(currentInfo?.host ?? "")")
            if let info = currentInfo {
                ProxyLogger.logRequest(info)
            }
            currentInfo = nil
            state = .closing
            clientContext.close(promise: nil)
        }
    }

    func upstreamFailed(channel: Channel, error: Error) {
        guard channel === upstreamChannel else { return }
        upstreamChannel = nil
        upstreamKey = ""
        guard state == .forwarding else { return }
        let detail = errorDetail(error)
        if isBenignDisconnect(error) {
            AppLog.shared.debug("proxy", "上游连接已断开：\(detail)")
        } else {
            AppLog.shared.warn("proxy", "上游连接错误：\(detail)")
        }
        if currentInfo?.status == nil {
            if let clientContext {
                failClient(context: clientContext, status: 502, message: "上游连接失败：\(detail)")
            }
        } else if let clientContext {
            if let info = currentInfo {
                ProxyLogger.logRequest(info)
            }
            currentInfo = nil
            state = .closing
            clientContext.close(promise: nil)
        }
    }

    private func closeUpstream() {
        let channel = upstreamChannel
        upstreamChannel = nil
        upstreamKey = ""
        pendingUpstream = nil
        channel?.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        closeUpstream()
        if state == .forwarding, let info = currentInfo, info.status == nil {
            ProxyLogger.logRequest(info)
        }
        currentInfo = nil
        state = .closing
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        // 已经主动关闭连接（如返回 502/拦截响应后）产生的 TLS/IO 错误无需记录
        if state != .closing, !isBenignDisconnect(error) {
            AppLog.shared.debug("proxy", "MITM 连接错误：\(errorDetail(error))")
        }
        closeUpstream()
        context.close(promise: nil)
    }
}

/// 上游响应回传：把上游的 HTTP 响应事件交给 MITMHandler 转发给客户端。
final class UpstreamResponseHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPClientResponsePart

    private weak var owner: MITMHandler?

    init(owner: MITMHandler) {
        self.owner = owner
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        owner?.handleUpstreamPart(part, from: context.channel)
    }

    func channelInactive(context: ChannelHandlerContext) {
        owner?.upstreamClosed(channel: context.channel)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        owner?.upstreamFailed(channel: context.channel, error: error)
        context.close(promise: nil)
    }
}
