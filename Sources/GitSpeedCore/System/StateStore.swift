import Foundation

public struct SystemProxyBackup: Codable, Equatable {
    public var service: String
    public var webEnabled: Bool
    public var webServer: String
    public var webPort: Int
    public var secureEnabled: Bool
    public var secureServer: String
    public var securePort: Int
    public var bypassDomains: [String]
}

public struct PersistedState: Codable {
    public var systemProxyBackup: SystemProxyBackup?
    public var systemProxyEnabledByUs: Bool = false

    public init() {}
}

public enum StateStore {
    public static func load() -> PersistedState {
        AppPaths.ensureDirectories()
        guard let data = try? Data(contentsOf: AppPaths.stateFile) else {
            return PersistedState()
        }
        return (try? JSONDecoder().decode(PersistedState.self, from: data)) ?? PersistedState()
    }

    public static func save(_ state: PersistedState) {
        AppPaths.ensureDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(state) {
            try? data.write(to: AppPaths.stateFile, options: .atomic)
        }
    }
}
