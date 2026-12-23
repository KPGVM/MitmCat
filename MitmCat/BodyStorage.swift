import Foundation

/// Files with complete message bodies, written by the tunnel into the shared folder.
enum BodyStorage {
    // Must match PacketTunnelProvider.
    static let appGroupID = "group.sb.moe.mitmcat"
    private static let directoryName = "bodies"

    /// Nil when the build has no App Group entitlement.
    static var sharedDirectory: URL? = {
        #if canImport(Darwin)
        return FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(directoryName, isDirectory: true)
        #else
        return nil
        #endif
    }()

    /// Bodies of favorites, kept outside the folder that the tunnel trims.
    static var favoritesDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("MitmCat", isDirectory: true)
            .appendingPathComponent("favorite-bodies", isDirectory: true)
    }()

    static func fileURL(named name: String) -> URL? {
        guard isValid(name) else { return nil }
        return [favoritesDirectory, sharedDirectory]
            .compactMap { $0?.appendingPathComponent(name) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func pin(_ capture: Capture) {
        guard let sharedDirectory else { return }
        let fm = FileManager.default
        for name in capture.bodyFileNames where isValid(name) {
            let target = favoritesDirectory.appendingPathComponent(name)
            guard !fm.fileExists(atPath: target.path) else { continue }
            try? fm.createDirectory(at: favoritesDirectory, withIntermediateDirectories: true)
            try? fm.copyItem(at: sharedDirectory.appendingPathComponent(name), to: target)
        }
    }

    static func unpin(_ capture: Capture) {
        for name in capture.bodyFileNames where isValid(name) {
            try? FileManager.default.removeItem(at: favoritesDirectory.appendingPathComponent(name))
        }
    }

    static func deleteShared(names: Set<String>) {
        guard let sharedDirectory else { return }
        for name in names where isValid(name) {
            try? FileManager.default.removeItem(at: sharedDirectory.appendingPathComponent(name))
        }
    }

    private static func isValid(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/")
    }
}
