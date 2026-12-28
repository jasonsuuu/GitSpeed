import Foundation
import NIO
import NIOHTTP1
import NIOPosix
import NIOSSL

/// 为每个被 MITM 的 host 启动一个本地 TLS 假服务器（仅监听 127.0.0.1 随机端口），
/// 负责用动态签发的域名证书与客户端完成 TLS 握手，再交给 MITMHandler 处理 HTTP 请求。
final class FakeTLSServerCenter {
    private let group: EventLoopGroup
    private weak var engine: ProxyEngine?
    private let lock = NSLock()
    private var closed = false

    private struct Entry {
        var channel: Channel
        var port: Int
        var lastUsed: Date
    }

    private var entries: [String: Entry] = [:]
    private var pending: [String: EventLoopFuture<Int>] = [:]
    private let maxEntries = 80

    init(group: EventLoopGroup, engine: ProxyEngine) {
        self.group = group
        self.engine = engine
    }

    func port(for host: String, targetPort: Int, on eventLoop: EventLoop) -> EventLoopFuture<Int> {
        let hostKey = CertificateManager.normalizeHost(host)
        let key = "\(hostKey):\(targetPort)"

        lock.lock()
        if let entry = entries[key], entry.channel.isActive {
            entries[key]?.lastUsed = Date()
            lock.unlock()
            return eventLoop.makeSucceededFuture(entry.port)
        }
        if let existing = pending[key] {
            lock.unlock()
            return existing.hop(to: eventLoop)
        }
        let promise = group.next().makePromise(of: Int.self)
        pending[key] = promise.futureResult
        lock.unlock()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                guard let self, let engine = self.engine else { throw ProxyEngineError.notRunning }
                let context = try CertificateManager.shared.serverContext(for: hostKey)

                let bootstrap = ServerBootstrap(group: self.group)
                    .serverChannelOption(ChannelOptions.backlog, value: 128)
                    .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                    .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                    .childChannelInitializer { channel in
                        do {
                            let ssl = try NIOSSLServerHandler(context: context)
                            return channel.pipeline.addHandlers([
                                ssl,
                                ByteToMessageHandler(HTTPRequestDecoder()),
                                HTTPResponseEncoder(),
                                MITMHandler(engine: engine, targetHost: hostKey, targetPort: targetPort)
                            ])
                        } catch {
                            return channel.eventLoop.makeFailedFuture(error)
                        }
                    }

                let channel = try bootstrap.bind(host: "127.0.0.1", port: 0).wait()
                let port = channel.localAddress?.port ?? 0

                self.lock.lock()
                if self.closed {
                    self.pending.removeValue(forKey: key)
                    self.lock.unlock()
                    try? channel.close().wait()
                    throw ProxyEngineError.notRunning
                }
                self.entries[key] = Entry(channel: channel, port: port, lastUsed: Date())
                self.pending.removeValue(forKey: key)
                var evictKey: String?
                if self.entries.count > self.maxEntries {
                    evictKey = self.entries.min { $0.value.lastUsed < $1.value.lastUsed }?.key
                }
                let evictChannel = evictKey.flatMap { self.entries.removeValue(forKey: $0)?.channel }
                self.lock.unlock()

                if let evictChannel {
                    evictChannel.close(promise: nil)
                }
                promise.succeed(port)
            } catch {
                self?.lock.lock()
                self?.pending.removeValue(forKey: key)
                self?.lock.unlock()
                promise.fail(error)
            }
        }
        return promise.futureResult.hop(to: eventLoop)
    }

    func shutdown() {
        lock.lock()
        closed = true
        let channels = entries.values.map { $0.channel }
        entries.removeAll()
        let pendingFutures = Array(pending.values)
        pending.removeAll()
        lock.unlock()
        for future in pendingFutures {
            future.whenFailure { _ in }
        }
        for channel in channels {
            channel.close(promise: nil)
        }
    }
}
