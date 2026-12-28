import Foundation
import CryptoKit
import NIOSSL

public struct CAInfo: Equatable {
    public let exists: Bool
    public let subject: String
    public let sha1: String
    public let sha256: String
    public let notAfter: String
    public let trusted: Bool
    public let certInSystemKeychain: Bool
    public let certInLoginKeychain: Bool
    public let certPath: String
    public let keyPath: String
}

public enum CertificateError: LocalizedError {
    case opensslFailed(String)
    case commandFailed(String)
    case userCancelled
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .opensslFailed(let msg): return "OpenSSL 执行失败：\(msg)"
        case .commandFailed(let msg): return "命令执行失败：\(msg)"
        case .userCancelled: return "已取消管理员授权"
        case .verificationFailed(let msg): return "校验失败：\(msg)"
        }
    }
}

/// 本地根证书与动态域名证书管理。根证书安装与还原都通过系统钥匙串完成，可随时一键还原。
public final class CertificateManager {
    public static let shared = CertificateManager()

    public let caCommonName = "GitSpeed Local CA"
    private let openssl: String
    private let lock = NSLock()
    private var contextCache: [String: NIOSSLContext] = [:]
    private let generateQueue = DispatchQueue(label: "git-speed.cert-generate")

    private init() {
        openssl = ProcessRunner.which("openssl") ?? "/usr/bin/openssl"
    }

    // MARK: - Root CA

    /// 确保证书目录下存在根证书，不存在则自动生成。
    @discardableResult
    public func ensureCA() throws -> Bool {
        AppPaths.ensureDirectories()
        let fm = FileManager.default
        if fm.fileExists(atPath: AppPaths.caCertPEM.path),
           fm.fileExists(atPath: AppPaths.caKeyPEM.path) {
            if !fm.fileExists(atPath: AppPaths.caCertDER.path) {
                try exportDER()
            }
            return false
        }
        try generateCA()
        return true
    }

    private func generateCA() throws {
        AppPaths.ensureDirectories()
        let fm = FileManager.default
        try? fm.removeItem(at: AppPaths.caCertPEM)
        try? fm.removeItem(at: AppPaths.caKeyPEM)
        try? fm.removeItem(at: AppPaths.caCertDER)

        let cnf = AppPaths.caDir.appendingPathComponent("ca.cnf")
        let cnfContent = """
        [req]
        distinguished_name = dn
        x509_extensions = v3_ca
        prompt = no

        [dn]
        CN = \(caCommonName)
        O = GitSpeed

        [v3_ca]
        basicConstraints = critical,CA:TRUE,pathlen:0
        keyUsage = critical,keyCertSign,cRLSign
        subjectKeyIdentifier = hash
        """
        try cnfContent.write(to: cnf, atomically: true, encoding: .utf8)

        var r = ProcessRunner.run(openssl, arguments: [
            "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", AppPaths.caKeyPEM.path
        ])
        guard r.exitCode == 0 else { throw CertificateError.opensslFailed(r.combinedOutput) }

        r = ProcessRunner.run(openssl, arguments: [
            "req", "-x509", "-new", "-key", AppPaths.caKeyPEM.path,
            "-sha256", "-days", "3650", "-config", cnf.path, "-out", AppPaths.caCertPEM.path
        ])
        guard r.exitCode == 0 else { throw CertificateError.opensslFailed(r.combinedOutput) }

        try exportDER()
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AppPaths.caKeyPEM.path)
        AppLog.shared.info("cert", "已生成本地根证书 \(caCommonName)")
    }

    private func exportDER() throws {
        let r = ProcessRunner.run(openssl, arguments: [
            "x509", "-in", AppPaths.caCertPEM.path, "-outform", "der", "-out", AppPaths.caCertDER.path
        ])
        guard r.exitCode == 0 else { throw CertificateError.opensslFailed(r.combinedOutput) }
    }

    public func caInfo() -> CAInfo {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: AppPaths.caCertPEM.path) && fm.fileExists(atPath: AppPaths.caCertDER.path)
        guard exists, let der = try? Data(contentsOf: AppPaths.caCertDER) else {
            return CAInfo(
                exists: false, subject: "", sha1: "", sha256: "", notAfter: "",
                trusted: false, certInSystemKeychain: false, certInLoginKeychain: false,
                certPath: AppPaths.caCertPEM.path, keyPath: AppPaths.caKeyPEM.path
            )
        }

        let sha1 = Self.hex(Insecure.SHA1.hash(data: der))
        let sha256 = Self.hex(SHA256.hash(data: der))

        var subject = caCommonName
        var notAfter = ""
        let info = ProcessRunner.run(openssl, arguments: ["x509", "-in", AppPaths.caCertPEM.path, "-noout", "-subject", "-enddate"])
        for line in info.stdout.split(separator: "\n") {
            let text = String(line)
            if text.hasPrefix("subject=") {
                subject = String(text.dropFirst("subject=".count)).trimmingCharacters(in: .whitespaces)
            } else if text.hasPrefix("notAfter=") {
                notAfter = String(text.dropFirst("notAfter=".count)).trimmingCharacters(in: .whitespaces)
            }
        }

        let inSystem = isCertInKeychain(sha1: sha1, keychain: "/Library/Keychains/System.keychain")
        let inLogin = isCertInKeychain(sha1: sha1, keychain: loginKeychainPath())
        let trusted = (inSystem || inLogin) && (isVerifyCertTrusted() || isAdminTrustSettingsContaining(sha1: sha1))

        return CAInfo(
            exists: true, subject: subject, sha1: sha1, sha256: sha256, notAfter: notAfter,
            trusted: trusted, certInSystemKeychain: inSystem, certInLoginKeychain: inLogin,
            certPath: AppPaths.caCertPEM.path, keyPath: AppPaths.caKeyPEM.path
        )
    }

    private func loginKeychainPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Keychains/login.keychain-db"
    }

    private func isCertInKeychain(sha1: String, keychain: String) -> Bool {
        let r = ProcessRunner.run("/usr/bin/security", arguments: ["find-certificate", "-a", "-Z", keychain])
        guard r.exitCode == 0 else { return false }
        return r.stdout.lowercased().contains(sha1.lowercased())
    }

    private func isAdminTrustSettingsContaining(sha1: String) -> Bool {
        let r = ProcessRunner.run("/usr/bin/security", arguments: ["dump-trust-settings", "-d"])
        guard r.exitCode == 0 else { return false }
        if r.stdout.contains("No Trust Settings") { return false }
        // 兼容不同系统版本输出的指纹格式（可能带冒号或空格）
        let normalized = r.stdout.lowercased()
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
        return normalized.contains(sha1.lowercased())
    }

    private func isVerifyCertTrusted() -> Bool {
        guard FileManager.default.fileExists(atPath: AppPaths.caCertPEM.path) else { return false }
        let r = ProcessRunner.run("/usr/bin/security", arguments: ["verify-cert", "-c", AppPaths.caCertPEM.path, "-p", "ssl"])
        let out = r.combinedOutput.lowercased()
        if out.contains("cssmerr") || out.contains("not trusted") || out.contains("failed") {
            return false
        }
        return out.contains("success") || r.exitCode == 0
    }

    /// 安装并信任根证书。优先写入当前用户的信任设置（无需管理员权限），
    /// 避免在 macOS 上以管理员脚本调用 SecTrustSettingsSetTrustSettings 时出现“无用户交互”的授权失败。
    public func installTrust() throws {
        _ = try ensureCA()
        let info = caInfo()
        if info.trusted { return }

        let userResult = ProcessRunner.run("/usr/bin/security", arguments: [
            "add-trusted-cert", "-r", "trustRoot", "-k", loginKeychainPath(), AppPaths.caCertDER.path
        ])
        if userResult.exitCode != 0 {
            // 回退：尝试管理员域信任设置
            let der = ProcessRunner.shellQuote(AppPaths.caCertDER.path)
            let script = "/usr/bin/security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain \(der)"
            let adminResult = ProcessRunner.runAsAdmin(shellScript: script)
            if adminResult.exitCode != 0 {
                let output = adminResult.combinedOutput
                if output.contains("User canceled") || output.contains("-128") {
                    throw CertificateError.userCancelled
                }
                throw CertificateError.commandFailed(output.isEmpty ? userResult.combinedOutput : output)
            }
        }
        let after = caInfo()
        guard after.trusted else {
            throw CertificateError.verificationFailed("证书已写入，但信任状态校验未通过")
        }
        AppLog.shared.info("cert", "根证书已安装并设为受信任（当前用户信任设置）")
    }

    /// 一键还原根证书：移除用户信任设置并删除登录钥匙串中的证书；
    /// 如存在历史管理员域信任/系统钥匙串证书，也会一并清理。
    public func restoreTrust() throws {
        guard FileManager.default.fileExists(atPath: AppPaths.caCertPEM.path) else { return }
        let info = caInfo()
        guard info.exists else { return }

        let userTrusted = isVerifyCertTrusted()
        let inSystem = info.certInSystemKeychain
        let inLogin = info.certInLoginKeychain
        let adminTrust = isAdminTrustSettingsContaining(sha1: info.sha1)
        if !inSystem && !inLogin && !userTrusted && !adminTrust { return }

        // 1. 移除当前用户信任设置（无需管理员权限）
        if userTrusted || inLogin {
            _ = ProcessRunner.run("/usr/bin/security", arguments: ["remove-trusted-cert", AppPaths.caCertDER.path])
        }

        // 2. 从登录钥匙串删除证书
        if inLogin {
            let r = ProcessRunner.run("/usr/bin/security", arguments: [
                "delete-certificate", "-Z", info.sha1, loginKeychainPath()
            ])
            if r.exitCode != 0 {
                _ = ProcessRunner.run("/usr/bin/security", arguments: [
                    "delete-certificate", "-c", caCommonName, loginKeychainPath()
                ])
            }
        }

        // 3. 清理管理员域信任 / 系统钥匙串中的旧安装（需要管理员授权）
        if inSystem || adminTrust {
            let der = ProcessRunner.shellQuote(AppPaths.caCertDER.path)
            let script = [
                "/usr/bin/security remove-trusted-cert -d \(der) >/dev/null 2>&1 || true",
                "/usr/bin/security delete-certificate -Z \(info.sha1) /Library/Keychains/System.keychain >/dev/null 2>&1 || /usr/bin/security delete-certificate -c \(ProcessRunner.shellQuote(caCommonName)) /Library/Keychains/System.keychain >/dev/null 2>&1 || true"
            ].joined(separator: "; ")
            let result = ProcessRunner.runAsAdmin(shellScript: script)
            if result.exitCode != 0 {
                let output = result.combinedOutput
                if output.contains("User canceled") || output.contains("-128") {
                    throw CertificateError.userCancelled
                }
                throw CertificateError.commandFailed(output)
            }
        }

        let after = caInfo()
        guard !after.certInSystemKeychain, !after.certInLoginKeychain, !after.trusted else {
            throw CertificateError.verificationFailed("根证书仍存在于钥匙串或信任设置中")
        }
        AppLog.shared.info("cert", "根证书已还原（移除信任并删除证书）")
    }

    /// 重新生成根证书：如已安装会先还原旧证书，再生成新的根证书（需要重新安装信任）。
    public func regenerateCA() throws {
        if caInfo().exists {
            try restoreTrust()
        }
        clearLeafCache()
        let fm = FileManager.default
        try? fm.removeItem(at: AppPaths.caCertPEM)
        try? fm.removeItem(at: AppPaths.caKeyPEM)
        try? fm.removeItem(at: AppPaths.caCertDER)
        try? fm.removeItem(at: AppPaths.leafDir)
        AppPaths.ensureDirectories()
        try generateCA()
    }

    /// 删除全部根证书文件（不触碰系统钥匙串，调用方应先还原信任）。
    public func deleteCAFiles() {
        clearLeafCache()
        let fm = FileManager.default
        try? fm.removeItem(at: AppPaths.caCertPEM)
        try? fm.removeItem(at: AppPaths.caKeyPEM)
        try? fm.removeItem(at: AppPaths.caCertDER)
        try? fm.removeItem(at: AppPaths.leafDir)
        AppPaths.ensureDirectories()
    }

    public func exportCert(to url: URL) throws {
        _ = try ensureCA()
        let ext = url.pathExtension.lowercased()
        if ext == "cer" || ext == "der" {
            try Data(contentsOf: AppPaths.caCertDER).write(to: url, options: .atomic)
        } else {
            try Data(contentsOf: AppPaths.caCertPEM).write(to: url, options: .atomic)
        }
    }

    // MARK: - Leaf certificates

    public func clearLeafCache() {
        lock.lock()
        contextCache.removeAll()
        lock.unlock()
    }

    public func serverContext(for host: String) throws -> NIOSSLContext {
        let normalized = Self.normalizeHost(host)
        lock.lock()
        if let cached = contextCache[normalized] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        return try generateQueue.sync {
            lock.lock()
            if let cached = contextCache[normalized] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            _ = try ensureCA()
            let context = try buildServerContext(host: normalized)
            lock.lock()
            contextCache[normalized] = context
            lock.unlock()
            return context
        }
    }

    private func buildServerContext(host: String) throws -> NIOSSLContext {
        let fm = FileManager.default
        let safeName = Self.safeFileName(host)
        let base = AppPaths.leafDir.appendingPathComponent(safeName)
        let certURL = base.appendingPathExtension("crt")
        let keyURL = base.appendingPathExtension("key")

        var needGenerate = true
        if fm.fileExists(atPath: certURL.path), fm.fileExists(atPath: keyURL.path) {
            let check = ProcessRunner.run(openssl, arguments: ["x509", "-in", certURL.path, "-noout", "-checkend", "3600"])
            if check.exitCode == 0 { needGenerate = false }
        }

        if needGenerate {
            let cnfURL = base.appendingPathExtension("cnf")
            let isIP = Self.isIPAddress(host)
            let altLine = isIP ? "IP.1 = \(host)" : "DNS.1 = \(host)"
            let cnf = """
            [req]
            distinguished_name = dn
            prompt = no

            [dn]
            CN = \(host)
            O = GitSpeed

            [v3_leaf]
            basicConstraints = critical,CA:FALSE
            keyUsage = critical,digitalSignature,keyEncipherment
            extendedKeyUsage = serverAuth
            subjectAltName = @alt

            [alt]
            \(altLine)
            """
            try cnf.write(to: cnfURL, atomically: true, encoding: .utf8)
            let csrURL = base.appendingPathExtension("csr")

            var r = ProcessRunner.run(openssl, arguments: [
                "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", keyURL.path
            ])
            guard r.exitCode == 0 else { throw CertificateError.opensslFailed(r.combinedOutput) }

            r = ProcessRunner.run(openssl, arguments: [
                "req", "-new", "-key", keyURL.path, "-config", cnfURL.path, "-out", csrURL.path
            ])
            guard r.exitCode == 0 else { throw CertificateError.opensslFailed(r.combinedOutput) }

            r = ProcessRunner.run(openssl, arguments: [
                "x509", "-req", "-in", csrURL.path,
                "-CA", AppPaths.caCertPEM.path, "-CAkey", AppPaths.caKeyPEM.path,
                "-CAcreateserial", "-out", certURL.path, "-days", "365", "-sha256",
                "-extfile", cnfURL.path, "-extensions", "v3_leaf"
            ])
            guard r.exitCode == 0 else { throw CertificateError.opensslFailed(r.combinedOutput) }

            try? fm.removeItem(at: csrURL)
            try? fm.removeItem(at: cnfURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        }

        let certs = try NIOSSLCertificate.fromPEMFile(certURL.path)
        let key = try NIOSSLPrivateKey(file: keyURL.path, format: .pem)
        var tlsConfig = TLSConfiguration.makeServerConfiguration(
            certificateChain: certs.map { .certificate($0) },
            privateKey: .privateKey(key)
        )
        tlsConfig.minimumTLSVersion = .tlsv12
        tlsConfig.certificateVerification = .none
        return try NIOSSLContext(configuration: tlsConfig)
    }

    // MARK: - Helpers

    public static func normalizeHost(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("["), let end = h.firstIndex(of: "]") {
            h = String(h[h.index(after: h.startIndex)..<end])
        } else if h.filter({ $0 == ":" }).count == 1, let idx = h.lastIndex(of: ":") {
            // 去掉 host:port
            let portPart = h[h.index(after: idx)...]
            if !portPart.isEmpty, portPart.allSatisfy({ $0.isNumber }) {
                h = String(h[..<idx])
            }
        }
        return h
    }

    private static func safeFileName(_ host: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        let cleaned = host.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let base = String(cleaned).prefix(64)
        let hash = Insecure.SHA1.hash(data: Data(host.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(base)_\(hash)"
    }

    private static func isIPAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return true }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, host, &v6) == 1
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
