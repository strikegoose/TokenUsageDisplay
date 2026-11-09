import Foundation

actor ServiceManager {
    static let shared = ServiceManager()

    private var configurations: [ServiceConfiguration] = []
    private var snapshots: [String: UsageData] = [:]  // keyed by config.id
    private var lastErrors: [String: String] = [:]    // keyed by config.id
    /// Config ids whose last failure was an auth/session expiry that only an
    /// interactive re-login can fix (drives the 重新登录 button on cards).
    private var reauthServices: Set<String> = []
    private var lastActiveAt: [String: Date] = [:]    // config.id -> 最近用量变化时间（活跃优先排序）
    private var pollingTask: Task<Void, Never>?
    private var isRefreshing = false

    private var onUpdate: (@Sendable ([UsageData]) async -> Void)?

    // MARK: - Configuration Management

    func loadConfigurations() {
        // Keep disabled configs in memory too: every save writes this list back,
        // so filtering them out here would silently delete them from disk.
        self.configurations = ConfigurationStore.shared.load()
        // Also load any previously saved snapshots (window-suffixed ids included)
        let cached = ConfigurationStore.shared.loadAllCachedSnapshots()
        for config in self.configurations {
            for snapshot in cached where snapshot.serviceId == config.id
                || snapshot.serviceId.hasPrefix("\(config.id)#") {
                snapshots[snapshot.serviceId] = snapshot
            }
        }
    }

    func addConfiguration(_ config: ServiceConfiguration) {
        configurations.append(config)
        ConfigurationStore.shared.save(configurations: configurations)
    }

    func removeConfiguration(_ id: String) {
        configurations.removeAll { $0.id == id }
        for key in snapshots.keys where key == id || key.hasPrefix("\(id)#") {
            snapshots.removeValue(forKey: key)
        }
        lastActiveAt.removeValue(forKey: id)
        lastErrors.removeValue(forKey: id)
        reauthServices.remove(id)
        ConfigurationStore.shared.save(configurations: configurations)
        ConfigurationStore.shared.removeCachedSnapshots(for: id)
    }

    func updateConfiguration(_ config: ServiceConfiguration) {
        if let idx = configurations.firstIndex(where: { $0.id == config.id }) {
            configurations[idx] = config
            ConfigurationStore.shared.save(configurations: configurations)
        }
    }

    func allConfigurations() -> [ServiceConfiguration] {
        configurations
    }

    // MARK: - Snapshot Access

    func currentSnapshots() -> [UsageData] {
        // Recently active services first (most recent usage change wins), then
        // fall back to the fixed enum order for a stable layout. Services that
        // have never shown activity (e.g. an unused ARK) sink to the bottom.
        Array(snapshots.values).sorted { lhs, rhs in
            let lKey = lhs.serviceId.components(separatedBy: "#").first ?? lhs.serviceId
            let rKey = rhs.serviceId.components(separatedBy: "#").first ?? rhs.serviceId
            let lActive = lastActiveAt[lKey] ?? .distantPast
            let rActive = lastActiveAt[rKey] ?? .distantPast
            if lActive != rActive { return lActive > rActive }
            let li = ServiceType.allCases.firstIndex(of: lhs.serviceType) ?? 0
            let ri = ServiceType.allCases.firstIndex(of: rhs.serviceType) ?? 0
            if li != ri { return li < ri }
            return lhs.serviceId < rhs.serviceId
        }
    }

    func snapshot(for id: String) -> UsageData? {
        snapshots[id]
    }

    /// Last fetch error per service config, empty when everything is healthy.
    func allLastErrors() -> [String: String] {
        lastErrors
    }

    /// Config ids currently requiring interactive re-login.
    func allReauthServices() -> Set<String> {
        reauthServices
    }

    // MARK: - Fetching

    func setUpdateHandler(_ handler: @Sendable @escaping ([UsageData]) async -> Void) {
        onUpdate = handler
    }

    func refreshAll() async {
        guard !isRefreshing else {
            // A fetch is already in flight (e.g. the polling timer). Still
            // notify, otherwise callers waiting on this call (manual refresh
            // button) keep their spinner/disabled state forever.
            await onUpdate?(currentSnapshots())
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        await withTaskGroup(of: (String, Result<[UsageData], Error>).self) { group in
            for config in configurations where config.isEnabled {
                group.addTask { [config] in
                    let provider = makeProviderStatic(for: config)
                    do {
                        // API key from file storage, Keychain kept as legacy fallback.
                        // Only DeepSeek needs one; Kimi (OAuth) and ARK (arkcli) manage their own auth.
                        // .zhipuMini carries no local key at all — its provider queries
                        // minigoose over SSH and the key stays there.
                        let apiKey = config.serviceType == .zhipuMini
                            ? ""
                            : self.resolveAPIKey(for: config)
                        if config.serviceType == .deepseek && apiKey.isEmpty {
                            throw ServiceError.notConfigured
                        }
                        let usages = try await provider.fetchUsage(apiKey: apiKey)
                        return (config.id, .success(usages))
                    } catch {
                        return (config.id, .failure(error))
                    }
                }
            }

            for await (id, result) in group {
                switch result {
                case .success(let usages):
                    lastErrors[id] = nil
                    reauthServices.remove(id)
                    // Detect real usage changes (used/total moved) to drive
                    // "recently active first" ordering. A service whose numbers
                    // are still shifting is one the user is actively using.
                    if Self.usageChanged(id: id, new: usages, in: snapshots) {
                        lastActiveAt[id] = Date()
                    }
                    // Drop any legacy unsuffixed snapshot for this config
                    // (single-card era stored snapshots under the bare config id)
                    if !usages.contains(where: { $0.serviceId == id }) {
                        snapshots.removeValue(forKey: id)
                        ConfigurationStore.shared.removeCachedSnapshot(for: id)
                    }
                    // Drop window snapshots that vanished from the response
                    // (e.g. Cursor's API pool card hides itself at 0%)
                    let incomingIds = Set(usages.map(\.serviceId))
                    for key in snapshots.keys where key.hasPrefix("\(id)#") {
                        if !incomingIds.contains(key) {
                            snapshots.removeValue(forKey: key)
                            ConfigurationStore.shared.removeCachedSnapshot(for: key)
                        }
                    }
                    for usage in usages {
                        snapshots[usage.serviceId] = usage
                        ConfigurationStore.shared.cacheSnapshot(usage)
                    }
                case .failure(let error):
                    lastErrors[id] = error.localizedDescription
                    if Self.needsRelogin(error) {
                        reauthServices.insert(id)
                    } else {
                        reauthServices.remove(id)
                    }
                    print("[ServiceManager] Fetch failed for \(id): \(error.localizedDescription)")
                    // Only surface an error placeholder when this service has no
                    // data at all — transient failures must not clobber good snapshots
                    let hasAnySnapshot = snapshots.keys.contains { $0 == id || $0.hasPrefix("\(id)#") }
                    if !hasAnySnapshot {
                        if let cached = ConfigurationStore.shared.loadCachedSnapshot(for: id) {
                            snapshots[id] = cached
                        } else if let config = configurations.first(where: { $0.id == id }) {
                            snapshots[id] = UsageData.errorPlaceholder(
                                serviceId: id,
                                serviceType: config.serviceType,
                                serviceName: config.displayName,
                                error: error.localizedDescription
                            )
                        }
                    }
                }
            }
        }

        let current = currentSnapshots()
        await onUpdate?(current)
    }

    func refreshService(_ id: String) async {
        // Snapshot ids may carry a window suffix ("<configId>#weekly" etc.)
        let configId = id.components(separatedBy: "#").first ?? id
        guard let config = configurations.first(where: { $0.id == configId }) else { return }
        let provider = makeProvider(for: config)
        do {
            let apiKey = config.serviceType == .zhipuMini
                ? ""
                : resolveAPIKey(for: config)
            if config.serviceType == .deepseek && apiKey.isEmpty {
                throw ServiceError.notConfigured
            }
            let usages = try await provider.fetchUsage(apiKey: apiKey)
            if Self.usageChanged(id: configId, new: usages, in: snapshots) {
                lastActiveAt[configId] = Date()
            }
            for usage in usages {
                snapshots[usage.serviceId] = usage
                ConfigurationStore.shared.cacheSnapshot(usage)
            }
            lastErrors[configId] = nil
            reauthServices.remove(configId)
        } catch {
            // Surface the failure instead of swallowing it — the card keeps
            // showing stale data and now tells the user why.
            lastErrors[configId] = error.localizedDescription
            if Self.needsRelogin(error) {
                reauthServices.insert(configId)
            } else {
                reauthServices.remove(configId)
            }
            print("[ServiceManager] Single refresh failed for \(id): \(error)")
        }
        await onUpdate?(currentSnapshots())
    }

    // MARK: - Auto-refresh

    func startPolling(intervalSeconds: TimeInterval) {
        stopPolling()
        let clampedInterval = max(AppSettings.minRefreshInterval, min(intervalSeconds, AppSettings.maxRefreshInterval))
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAll()
                try? await Task.sleep(for: .seconds(clampedInterval))
            }
        }
    }

    func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    // MARK: - Private

    /// True when the error means "the local login session is dead, only an
    /// interactive re-login helps" — Kimi's reauthRequired or arkcli's
    /// authExpired.
    private static func needsRelogin(_ error: Error) -> Bool {
        if case ServiceError.reauthRequired = error { return true }
        if let arkError = error as? ARKCLIError, case .authExpired = arkError { return true }
        return false
    }

    /// DeepSeek keys live in files (Keychain is unreliable for unsigned apps);
    /// Keychain is only consulted as a legacy fallback.
    private nonisolated func resolveAPIKey(for config: ServiceConfiguration) -> String {
        if let fromFile = AutoConfigDetector.readAPIKeyFromFile(for: config), !fromFile.isEmpty {
            return fromFile
        }
        return (try? KeychainManager.shared.read(account: config.keychainAccount)) ?? ""
    }

    private nonisolated func makeProvider(for config: ServiceConfiguration) -> any ServiceProvider {
        switch config.serviceType {
        case .kimi:
            return KimiProvider(config: config)
        case .deepseek:
            return DeepSeekProvider(config: config)
        case .ark:
            return ARKProvider(config: config)
        case .zhipu:
            return ZhipuProvider(config: config)
        case .zhipuMini:
            return ZhipuProvider(config: config)
        case .aliyun:
            return AliyunProvider(config: config)
        case .cursor:
            return CursorProvider(config: config)
        }
    }

    /// True when any incoming card's used/total differs from the stored one.
    /// A change means the user is actively consuming the service (used climbed
    /// for quota-based services, or balance dropped for wallet-based ones).
    private static func usageChanged(id: String, new: [UsageData], in snapshots: [String: UsageData]) -> Bool {
        for card in new {
            if let prev = snapshots[card.serviceId] {
                if prev.usedAmount != card.usedAmount || prev.totalAmount != card.totalAmount {
                    return true
                }
            }
        }
        return false
    }
}

// Non-isolated factory for use outside the actor
private func makeProviderStatic(for config: ServiceConfiguration) -> any ServiceProvider {
    switch config.serviceType {
    case .kimi:
        return KimiProvider(config: config)
    case .deepseek:
        return DeepSeekProvider(config: config)
    case .ark:
        return ARKProvider(config: config)
    case .zhipu:
        return ZhipuProvider(config: config)
    case .zhipuMini:
        return ZhipuProvider(config: config)
    case .aliyun:
        return AliyunProvider(config: config)
    case .cursor:
        return CursorProvider(config: config)
    }
}
