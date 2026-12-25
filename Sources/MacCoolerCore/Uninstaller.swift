import AppKit
import Darwin
import Foundation

public struct InstalledApp: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let bundleID: String
    public let version: String
    public var bytes: UInt64 = 0
    public var lastUsed: Date?

    /// Installed by an administrator, so moving it needs a password.
    public var needsAdmin: Bool { access(path, W_OK) != 0 }

    init(path: String, name: String, bundleID: String, version: String = "") {
        self.path = path
        self.name = name
        self.bundleID = bundleID
        self.version = version
    }
}

public struct Leftover: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    /// The bundle ID, or for a name match the app's name.
    public let owner: String
    /// Matched by bundle ID. A name can belong to something else, so those are not preselected.
    public let isExact: Bool
    public var bytes: UInt64 = 0
}

public struct RemovalReport: Sendable {
    public var trashed: UInt64 = 0
    public var removed: Set<String> = []
    public var failures: [(title: String, reason: String)] = []
    public init() {}

    mutating func remove(_ path: String, bytes: UInt64, asAdmin: Bool = false, with remover: Remover) {
        do {
            try (asAdmin ? remover.trashAsAdmin : remover.trash)(path)
            trashed += bytes
            removed.insert(path)
        } catch {
            failures.append(((path as NSString).lastPathComponent, error.localizedDescription))
        }
    }
}

/// Finds third-party apps and the files they leave in the user's Library.
public struct Uninstaller: Sendable {
    let home: String
    let appFolders: [String]
    let remover: Remover
    /// Whether macOS knows an app with this bundle ID anywhere on the disk.
    let isKnown: @Sendable (String) -> Bool

    public init() {
        let home = NSHomeDirectory()
        self.init(home: home, appFolders: ["/Applications", home + "/Applications"], remover: .system) {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
    }

    init(home: String, appFolders: [String], remover: Remover, isKnown: @escaping @Sendable (String) -> Bool) {
        self.home = CleanupPolicy.canonical(home) ?? home
        self.appFolders = appFolders
        self.remover = remover
        self.isKnown = isKnown
    }

    /// Library folders whose entries are named after a bundle ID, and the suffix each adds to it.
    static let folders: [(path: String, suffix: String)] = [
        ("Caches", ""), ("Application Support", ""), ("Containers", ""), ("Application Scripts", ""),
        ("HTTPStorages", ""), ("HTTPStorages", ".binarycookies"), ("Cookies", ".binarycookies"), ("WebKit", ""),
        ("Logs", ""), ("Preferences", ".plist"), ("Saved Application State", ".savedState"), ("LaunchAgents", ".plist"),
    ]
    /// Asking for these without Full Disk Access raises a permission prompt for every app.
    static let guarded: Set<String> = ["Containers", "Application Scripts"]
    /// Below this an orphan is a stray settings file, not worth a decision.
    static let smallestOrphan: UInt64 = 100_000
    /// Command-line tools and shared libraries: macOS knows no app for them, yet they are in use.
    static let tools = ["org.swift.", "com.vercel.", "com.android.", "com.firebase.", "com.segment.", "com.google.", "io.branch."]
    static let namedFolders = ["Application Support", "Caches", "Logs"]

    // MARK: Apps

    public func apps() -> [InstalledApp] {
        var found: [InstalledApp] = []
        func visit(_ folder: String, _ depth: Int) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !name.hasPrefix(".") {
                let path = folder + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                if name.hasSuffix(".app") {
                    if let app = Self.read(path) { found.append(app) }
                } else if depth < 1 { visit(path, depth + 1) }
            }
        }
        for folder in appFolders { visit(folder, 0) }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func read(_ path: String) -> InstalledApp? {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, isBundleID(id) else { return nil }
        return InstalledApp(
            path: path, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
            bundleID: id, version: info["CFBundleShortVersionString"] as? String ?? "")
    }

    /// Letters, digits, dashes and at least one dot: nothing that could climb out of a folder.
    static func isBundleID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+/#) != nil
    }

    /// Apple's apps, and the app itself, are listed nowhere and refused here.
    public func canRemove(_ app: InstalledApp) -> Bool {
        let parent = (app.path as NSString).deletingLastPathComponent
        return !app.bundleID.lowercased().hasPrefix("com.apple.") && app.bundleID != Bundle.main.bundleIdentifier
            && appFolders.contains { parent == $0 || (parent as NSString).deletingLastPathComponent == $0 }
            && CleanupPolicy.canonical(app.path) == app.path && Self.read(app.path)?.bundleID == app.bundleID
    }

    public func measure(_ app: InstalledApp) -> InstalledApp {
        var app = app
        app.bytes = Disk.measure(app.path).bytes
        app.lastUsed = MDItemCreate(nil, app.path as CFString)
            .flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) } as? Date
        return app
    }

    // MARK: Leftovers

    public func leftovers(of app: InstalledApp, among apps: [InstalledApp]) -> [Leftover] {
        guard canRemove(app), !Catalog.isSensitive(app.bundleID), !Catalog.isSensitive(app.name) else { return [] }
        let others = apps.filter { $0.path != app.path }
        // Another copy still uses the same files.
        guard !others.contains(where: { $0.bundleID.lowercased() == app.bundleID.lowercased() }) else { return [] }
        let id = app.bundleID.lowercased()
        // `com.vendor.app.helper` belongs to `com.vendor.app`, unless a closer app is installed.
        let rivals = others.map { $0.bundleID.lowercased() }.filter { $0.hasPrefix(id + ".") }
        var found = entries().compactMap { path, owner -> Leftover? in
            let owner = owner.lowercased()
            guard owner == id || owner.hasPrefix(id + "."),
                  !rivals.contains(where: { owner == $0 || owner.hasPrefix($0 + ".") }) else { return nil }
            return Leftover(path: path, owner: app.bundleID, isExact: true)
        }
        if !others.contains(where: { $0.name.lowercased() == app.name.lowercased() }) {
            for folder in Self.namedFolders {
                let path = home + "/Library/" + folder + "/" + app.name
                if !app.name.lowercased().hasPrefix("com."), !found.contains(where: { $0.path == path }), isPlain(path) {
                    found.append(.init(path: path, owner: app.name, isExact: false))
                }
            }
        }
        return measured(found)
    }

    /// Files named after a bundle ID that no app on this Mac uses any more.
    public func orphans(among apps: [InstalledApp], usage: UsageIndex) -> [Leftover] {
        // Two apps from one vendor often share files, so any installed app protects its whole vendor.
        func vendor(_ id: String) -> String { id.lowercased().split(separator: ".").prefix(2).joined(separator: ".") }
        let vendors = Set(apps.map { vendor($0.bundleID) })
        var known: [String: Bool] = [:]
        let found = entries().compactMap { path, owner -> Leftover? in
            guard owner.split(separator: ".").count >= 3, Self.isBundleID(owner), Self.looksReversed(owner),
                  !path.contains("/LaunchAgents/"), !vendors.contains(vendor(owner)),
                  !Catalog.isSensitive(owner),
                  !Self.tools.contains(where: owner.lowercased().hasPrefix), !usage.isRunning(owner), !usage.isOpen([path]) else { return nil }
            // A helper's ID extends its app's, so every shorter form is looked up too.
            let parts = owner.split(separator: ".").map(String.init)
            let used = (2...parts.count).contains { count in
                let id = parts.prefix(count).joined(separator: ".")
                if let answer = known[id] { return answer }
                let answer = isKnown(id)
                known[id] = answer
                return answer
            }
            return used ? nil : Leftover(path: path, owner: owner, isExact: true)
        }
        return measured(found).filter { $0.bytes >= Self.smallestOrphan }
    }

    static func looksReversed(_ id: String) -> Bool {
        ["com", "org", "net", "io", "co", "app", "dev", "de", "me", "ai", "tv", "us", "uk", "fr", "jp", "tr", "eu", "ru", "cn"]
            .contains(id.lowercased().split(separator: ".").first.map(String.init) ?? "")
    }

    /// Every entry in the known Library folders with the bundle ID its name spells out.
    private func entries() -> [(path: String, owner: String)] {
        let full = CleanupPolicy(home: home).canReadTrash
        return Self.folders.flatMap { folder, suffix -> [(path: String, owner: String)] in
            guard full || !Self.guarded.contains(folder) else { return [] }
            let base = home + "/Library/" + folder
            return ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).compactMap { name in
                guard name.hasSuffix(suffix), suffix.isEmpty == !Self.hasKnownSuffix(name) else { return nil }
                let owner = String(name.dropLast(suffix.count)), path = base + "/" + name
                guard owner.contains("."), !owner.lowercased().hasPrefix("com.apple."), isPlain(path) else { return nil }
                return (path, owner)
            }
        }
    }

    private static func hasKnownSuffix(_ name: String) -> Bool {
        [".binarycookies", ".plist", ".savedState"].contains { name.hasSuffix($0) }
    }

    /// The user's own file or folder, reached without a link.
    private func isPlain(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        var info = stat()
        return CleanupPolicy.canonical(parent) == parent && lstat(path, &info) == 0
            && info.st_mode & S_IFMT != S_IFLNK && info.st_uid == getuid()
    }

    private func measured(_ items: [Leftover]) -> [Leftover] {
        items.map { item in
            var item = item
            item.bytes = Disk.measure(item.path).bytes
            return item
        }.sorted { $0.bytes > $1.bytes }
    }

    // MARK: Removal

    /// Moves the app, then the chosen leftovers, to the Trash. If the app stays, so do its files.
    public func remove(_ app: InstalledApp, with chosen: Set<String>, usage: UsageIndex) -> RemovalReport {
        var report = RemovalReport()
        guard canRemove(app) else {
            report.failures.append((app.name, L("Güvenlik kuralına uymuyor, atlandı")))
            return report
        }
        guard !usage.isOpen([app.path]) else {
            report.failures.append((app.name, L("Hâlâ açık. Uygulamadan çıkıp yeniden dene.")))
            return report
        }
        // Worked out again here: only what the rules match now can go.
        let allowed = leftovers(of: app, among: apps()).filter { chosen.contains($0.path) }
        report.remove(app.path, bytes: app.bytes, asAdmin: app.needsAdmin, with: remover)
        guard report.removed.contains(app.path) else { return report }
        for item in allowed { report.remove(item.path, bytes: item.bytes, with: remover) }
        return report
    }

    public func removeOrphans(_ chosen: Set<String>, usage: UsageIndex) -> RemovalReport {
        var report = RemovalReport()
        for item in orphans(among: apps(), usage: usage) where chosen.contains(item.path) {
            report.remove(item.path, bytes: item.bytes, with: remover)
        }
        return report
    }
}
