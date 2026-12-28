import Foundation

public enum AppPaths {
    public static var baseDir: URL {
        if let custom = ProcessInfo.processInfo.environment["GITSPEED_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".git-speed", isDirectory: true)
    }

    public static var configFile: URL { baseDir.appendingPathComponent("config.json") }
    public static var stateFile: URL { baseDir.appendingPathComponent("state.json") }
    public static var caDir: URL { baseDir.appendingPathComponent("ca", isDirectory: true) }
    public static var caCertPEM: URL { caDir.appendingPathComponent("git-speed.ca.crt") }
    public static var caKeyPEM: URL { caDir.appendingPathComponent("git-speed.ca.key.pem") }
    public static var caCertDER: URL { caDir.appendingPathComponent("git-speed.ca.cer") }
    public static var leafDir: URL { caDir.appendingPathComponent("leaves", isDirectory: true) }
    public static var logsDir: URL { baseDir.appendingPathComponent("logs", isDirectory: true) }
    public static var logFile: URL { logsDir.appendingPathComponent("app.log") }

    public static func ensureDirectories() {
        let fm = FileManager.default
        for url in [baseDir, caDir, leafDir, logsDir] {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
