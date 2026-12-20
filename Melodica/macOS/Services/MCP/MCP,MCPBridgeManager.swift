// MCP,MCPBridgeManager.swift
// Central @MainActor coordinator managing MCP Bridge server lifecycle, secret storage, config, and recovery/activity history.

#if os(macOS)
import Foundation
import Combine
import Security

/// Observable singleton owning the local MCP Bridge HTTP server, credentials, configuration, and history.
@MainActor
final class MCPBridgeManager: ObservableObject {
    static let shared = MCPBridgeManager()

    @Published var config: MCPBridgeConfig = MCPBridgeConfig()
    @Published private(set) var token: String = ""
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var runningPort: UInt16? = nil
    @Published private(set) var lastError: String? = nil
    @Published private(set) var snapshots: [MCPSnapshotItem] = []
    @Published private(set) var activities: [MCPActivityItem] = []

    private(set) weak var libraryVM: LibraryViewModel?
    private(set) weak var playerVM: PlayerViewModel?

    private var server: MCPHTTPServer?
    private var didAutoStart = false
    private var cancellables = Set<AnyCancellable>()

    private struct SecretPayload: Codable {
        let token: String
    }

    private var configURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("mcp_bridge_config.json")
    }

    private var secretURL: URL {
        AppStoragePaths.applicationSupportURL.appendingPathComponent("mcp_bridge_secret.json")
    }

    private init() {
        loadConfig()
        loadOrCreateToken()
        refreshHistory()

        NotificationCenter.default.publisher(for: .appDataDidReset)
            .sink { [weak self] _ in
                self?.handleAppReset()
            }
            .store(in: &cancellables)
    }

    // MARK: - Binding & Auto-Start

    func bind(libraryVM: LibraryViewModel, playerVM: PlayerViewModel) {
        self.libraryVM = libraryVM
        self.playerVM = playerVM
    }

    func startIfConfigured() {
        guard !didAutoStart else { return }
        didAutoStart = true
        if config.autoStartOnLaunch && !isRunning {
            start()
        }
    }

    // MARK: - Server Lifecycle

    func start() {
        lastError = nil
        server?.stop()
        server = nil

        let httpServer = MCPHTTPServer(
            port: config.port,
            requireBearerToken: config.requireBearerToken,
            expectedToken: token,
            toolListProvider: { [weak self] in
                await MainActor.run {
                    guard let self else { return [] }
                    return MCPToolRegistry.visibleToolWireObjects(for: self.config)
                }
            },
            toolCallHandler: { [weak self] name, args in
                await Task { @MainActor [weak self] in
                    guard let self else {
                        return MCPToolCallOutcome.json(.object(["error": .string("MCP Bridge stopped")]), isError: true)
                    }
                    return await MCPToolRegistry.executeTool(name: name, arguments: args, manager: self)
                }.value
            },
            resourceListProvider: { [weak self] in
                await MainActor.run {
                    guard self != nil else { return [] }
                    return MCPToolRegistry.visibleResourceWireObjects()
                }
            },
            resourceReadHandler: { [weak self] uri in
                await Task { @MainActor [weak self] in
                    guard let self else {
                        return .failure(MCPError.executionFailed("MCP Bridge stopped"))
                    }
                    return MCPToolRegistry.readResource(uri: uri, manager: self)
                }.value
            },
            promptListProvider: { [weak self] in
                await MainActor.run {
                    guard self != nil else { return [] }
                    return MCPToolRegistry.visiblePromptWireObjects()
                }
            },
            promptGetHandler: { [weak self] name, args in
                await Task { @MainActor [weak self] in
                    guard self != nil else {
                        return .failure(MCPError.executionFailed("MCP Bridge stopped"))
                    }
                    return MCPToolRegistry.getPrompt(name: name, arguments: args)
                }.value
            },
            stateChangeHandler: { [weak self] running, port, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isRunning = running
                    self.runningPort = port
                    if let error {
                        self.lastError = error
                    } else if running {
                        self.lastError = nil
                    }
                }
            }
        )

        self.server = httpServer
        httpServer.start()
    }

    func stop() {
        server?.stop()
        server = nil
        isRunning = false
        runningPort = nil
    }

    func toggleServer() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func applyPortAndRestart(_ newPort: UInt16) {
        guard newPort >= 1024 else {
            lastError = NSLocalizedString("mcp_error_invalid_port", comment: "")
            return
        }
        config.port = newPort
        saveConfig()
        start()
    }

    // MARK: - Security Policy & Auth

    func makeSecurityPolicy() -> MCPSecurityPolicy {
        let watched = libraryVM?.watchedFolders ?? []
        let hidden = watched.filter { !$0.isVisible }.map { $0.url.path }
        let authorized = watched.map { $0.url.path }
        return MCPSecurityPolicy(
            config: config,
            hiddenWatchedFolders: hidden,
            authorizedWatchedFolders: authorized
        )
    }

    func regenerateToken() {
        let newToken = Self.generateSecureToken()
        token = newToken
        saveToken(newToken)
        server?.updateAuth(requireBearerToken: config.requireBearerToken, expectedToken: newToken)
    }

    func setRequireBearerToken(_ required: Bool) {
        config.requireBearerToken = required
        saveConfig()
        server?.updateAuth(requireBearerToken: required, expectedToken: token)
    }

    // MARK: - Client Config Export

    func makeClientConfigJSON() -> String {
        MCPClientConfigFormatter.makeJSON(
            port: runningPort ?? config.port,
            token: token,
            requireAuth: config.requireBearerToken
        )
    }

    func makeClientConfigTOML() -> String {
        MCPClientConfigFormatter.makeTOML(
            port: runningPort ?? config.port,
            token: token,
            requireAuth: config.requireBearerToken
        )
    }

    func makeClientConfigYAML() -> String {
        MCPClientConfigFormatter.makeYAML(
            port: runningPort ?? config.port,
            token: token,
            requireAuth: config.requireBearerToken
        )
    }

    // MARK: - Recovery & Activity

    func refreshHistory() {
        snapshots = MCPRecoveryStore.shared.loadSnapshots()
        activities = MCPRecoveryStore.shared.loadActivities()
    }

    func restoreSnapshot(_ snapshot: MCPSnapshotItem) async -> Result<Void, Error> {
        guard let libraryVM, let playerVM else {
            return .failure(MCPError.executionFailed("Library or player is unavailable."))
        }
        do {
            try await MCPRecoveryStore.shared.restore(
                snapshot: snapshot,
                libraryVM: libraryVM,
                playerVM: playerVM
            )
            refreshHistory()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func clearSnapshots() {
        MCPRecoveryStore.shared.clearSnapshots()
        refreshHistory()
    }

    func clearActivities() {
        MCPRecoveryStore.shared.clearActivities()
        refreshHistory()
    }

    // MARK: - Persistence

    func saveConfig() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: configURL, options: .atomicWrite)
    }

    private func loadConfig() {
        guard FileManager.default.fileExists(atPath: configURL.path),
              let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode(MCPBridgeConfig.self, from: data) else {
            return
        }
        config = decoded
    }

    private func loadOrCreateToken() {
        if FileManager.default.fileExists(atPath: secretURL.path),
           let data = try? Data(contentsOf: secretURL),
           let decoded = try? JSONDecoder().decode(SecretPayload.self, from: data),
           !decoded.token.isEmpty {
            token = decoded.token
            return
        }
        let fresh = Self.generateSecureToken()
        token = fresh
        saveToken(fresh)
    }

    private func saveToken(_ value: String) {
        let payload = SecretPayload(token: value)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: secretURL, options: .atomicWrite)
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: secretURL.path)
    }

    private static func generateSecureToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return "mlmcp_\(hex)"
    }

    private func handleAppReset() {
        stop()
        config = MCPBridgeConfig()
        try? FileManager.default.removeItem(at: configURL)
        try? FileManager.default.removeItem(at: secretURL)
        MCPRecoveryStore.shared.clearSnapshots()
        MCPRecoveryStore.shared.clearActivities()
        let fresh = Self.generateSecureToken()
        token = fresh
        saveToken(fresh)
        refreshHistory()
    }
}
#endif
