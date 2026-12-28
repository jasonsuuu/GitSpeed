import Foundation
import NIOCore
import NIOSSL

/// 更详细的错误描述（NIO 的 Error 用 localizedDescription 只会显示 "error 1" 之类的泛化信息）。
func errorDetail(_ error: Error) -> String {
    if let io = error as? IOError {
        return "\(String(describing: io)) (errno: \(io.errnoCode))"
    }
    return String(describing: error)
}

/// 客户端/上游正常断开连接时产生的错误（浏览器关闭页面、TLS 未发送 close_notify 等），不需要当作异常记录。
func isBenignDisconnect(_ error: Error) -> Bool {
    if let io = error as? IOError {
        // EPIPE, ECONNABORTED, ECONNRESET, ENOTCONN, ECANCELED
        return [32, 53, 54, 57, 89].contains(io.errnoCode)
    }
    if let ssl = error as? NIOSSLError {
        switch ssl {
        case .uncleanShutdown, .writeDuringTLSShutdown:
            return true
        default:
            return false
        }
    }
    if error is ChannelError {
        return true
    }
    return false
}
