import Foundation

public final class ProjectRegistryService: Sendable {
    public let homeDirectory: URL
    public let storageURL: URL
    private let lock = NSLock()

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        storageURL: URL? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.storageURL = storageURL ?? homeDirectory
            .appendingPathComponent(".ai-env/projects.json")
    }

    public func load() -> ProjectRegistryData {
        lock.lock()
        defer { lock.unlock() }
        return loadUnlocked()
    }

    public func save(_ data: ProjectRegistryData) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveUnlocked(data)
    }

    @discardableResult
    public func registerProject(at url: URL) throws -> ProjectRegistryData {
        lock.lock()
        defer { lock.unlock() }

        let stdPath = normalizePath(url.path)
        var data = loadUnlocked()

        if !data.registeredPaths.contains(stdPath) {
            data.registeredPaths.append(stdPath)
        }
        data.hiddenPaths.removeAll { normalizePath($0) == stdPath }

        try saveUnlocked(data)
        return data
    }

    @discardableResult
    public func removeProject(
        path: String,
        suppressWorkspaceDiscovery: Bool = true
    ) throws -> ProjectRegistryData {
        lock.lock()
        defer { lock.unlock() }

        let stdPath = normalizePath(path)
        var data = loadUnlocked()

        data.registeredPaths.removeAll { $0 == path || normalizePath($0) == stdPath }
        if suppressWorkspaceDiscovery && !data.hiddenPaths.contains(where: { normalizePath($0) == stdPath }) {
            data.hiddenPaths.append(stdPath)
        }

        try saveUnlocked(data)
        return data
    }

    public func goalProfile(for projectPath: String) -> ProjectGoalProfile? {
        lock.lock()
        defer { lock.unlock() }

        let data = loadUnlocked()
        if let direct = data.goalProfiles[projectPath] {
            return direct
        }
        let stdPath = normalizePath(projectPath)
        return data.goalProfiles[stdPath]
    }

    public func saveGoalProfile(_ profile: ProjectGoalProfile) throws {
        lock.lock()
        defer { lock.unlock() }

        var data = loadUnlocked()
        let stdPath = normalizePath(profile.projectPath)
        var normalizedProfile = profile
        normalizedProfile.projectPath = stdPath
        normalizedProfile.updatedAt = Date()
        data.goalProfiles[stdPath] = normalizedProfile
        try saveUnlocked(data)
    }

    // MARK: - Private

    private func loadUnlocked() -> ProjectRegistryData {
        guard FileManager.default.fileExists(atPath: storageURL.path),
              let raw = try? PathUtilities.safeReadData(at: storageURL) else {
            return .empty
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(ProjectRegistryData.self, from: raw)) ?? .empty
    }

    private func saveUnlocked(_ data: ProjectRegistryData) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(data)
        try PathUtilities.atomicWrite(data: encoded, to: storageURL, followSymlinks: false)
    }

    private func normalizePath(_ rawPath: String) -> String {
        PathUtilities.expandTilde(rawPath, homeDirectory: homeDirectory).standardizedFileURL.path
    }
}
