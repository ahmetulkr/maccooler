import Darwin
import Foundation

public enum CleanupKind: String, CaseIterable, Sendable {
    case appCache, packageCache, log, buildOutput, tempSession, oldVersion, trash

    /// Rebuilt automatically, so it is deleted directly. Everything else goes to the Trash,
    /// except the Trash's own contents.
    public var isSafe: Bool { self == .appCache || self == .packageCache || self == .log }
    public var deletesPermanently: Bool { isSafe || self == .trash }
}

public struct CleanupItem: Identifiable, Sendable {
    public var id: String { path }
    public let kind: CleanupKind
    public let path: String
    public let title: String
    public var bytes: UInt64 = 0
    public var newest: Date = .distantPast
    /// A running app or process relies on it, so it is off limits.
    public var inUse = false
    /// For the Trash: only what was there during the scan may be deleted.
    public var children: [String] = []

    public init(kind: CleanupKind, path: String, title: String) {
        self.kind = kind
        self.path = path
        self.title = title
    }
}

/// What is running right now; consulted while scanning and again right before deleting.
public struct UsageIndex: Sendable {
    let names: Set<String>
    let paths: [String]

    public init(names: Set<String>, paths: [String]) {
        self.names = Set(names.map { $0.lowercased() })
        self.paths = paths
    }

    public static func current(bundleIDs: [String]) -> UsageIndex {
        var names = Set(bundleIDs)
        var paths: [String] = []
        for process in ProcessTable.snapshot() {
            names.insert((process.path as NSString).lastPathComponent)
            if let app = process.appPath {
                names.insert(((app as NSString).lastPathComponent as NSString).deletingPathExtension)
            }
            paths.append(process.path)
            if let directory = ProcessTable.workingDirectory(of: process.pid) { paths.append(directory) }
            paths += ProcessTable.arguments(of: process.pid).filter { $0.contains("/") }
        }
        return UsageIndex(names: names, paths: paths)
    }

    func isUsing(_ item: CleanupItem) -> Bool {
        if item.kind == .trash { return false }
        if item.kind == .appCache {
            let folder = (item.path as NSString).lastPathComponent.lowercased()
            var candidates = folder == "google" ? ["google chrome", "com.google.chrome"] : [folder]
            // `com.vendor.app` also counts as running when a process is simply called `app`.
            if let last = folder.split(separator: ".").last, last.count >= 4 {
                candidates.append(String(last))
            }
            for candidate in candidates where names.contains(where: {
                $0 == candidate || $0.hasPrefix(candidate + ".") || $0.hasPrefix(candidate + " ")
                    || candidate.hasPrefix($0 + ".")
            }) { return true }
        }
        // `/tmp` is a symlink to `/private/tmp`; processes may use either spelling.
        var spellings = [item.path]
        if item.path.hasPrefix("/private/tmp/") {
            spellings.append(String(item.path.dropFirst("/private".count)))
        }
        return paths.contains { path in
            spellings.contains { path == $0 || path.hasSuffix("=" + $0) || path.contains($0 + "/") }
        }
    }
}

/// The allowlist. Nothing is removed unless its path matches a rule here, both at scan time
/// and again immediately before removal.
public struct CleanupPolicy: Sendable {
    public let home: String
    public let tempSessions: String
    public static let logAge: TimeInterval = 7 * 86_400
    public static let sessionAge: TimeInterval = 3 * 86_400

    static let markers: [String: String] = [
        "node_modules": "package.json", ".next": "package.json",
        ".build": "Package.swift", "target": "Cargo.toml",
        "build": "pubspec.yaml", ".dart_tool": "pubspec.yaml", "Pods": "Podfile",
    ]
    static let packageCaches: [(String, String)] = [
        (".npm/_cacache", "npm"), (".local/share/NuGet/http-cache", "NuGet"),
        (".gradle/caches", "Gradle"), (".bun/install/cache", "Bun"),
        (".cargo/registry/cache", "Cargo"),
    ]
    static let versionFolders: [(String, String)] = [
        (".local/share/claude/versions", "Claude Code"),
        (".local/share/cursor-agent/versions", "Cursor Agent"),
    ]
    static let projectRoots = ["Developer", "Projects", "Code", "dev"]

    public init(home: String = NSHomeDirectory(),
                tempSessions: String = "/private/tmp/claude-\(getuid())/s") {
        self.home = CleanupPolicy.canonical(home) ?? home
        self.tempSessions = tempSessions
    }

    static func canonical(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public func allows(_ item: CleanupItem) -> Bool {
        let path = item.path
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        guard path.hasPrefix("/"), !name.isEmpty, name != ".", name != "..",
              Self.canonical(parent) == parent else { return false }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK,
              info.st_uid == getuid() else { return false }

        switch item.kind {
        case .appCache:
            return parent == home + "/Library/Caches" && !name.lowercased().hasPrefix("com.apple.")
        case .log:
            return parent == home + "/Library/Logs"
        case .packageCache:
            return Self.packageCaches.contains { path == home + "/" + $0.0 }
        case .oldVersion:
            return Self.versionFolders.contains { parent == home + "/" + $0.0 }
        case .tempSession:
            return parent == tempSessions
        case .trash:
            return path == home + "/.Trash"
        case .buildOutput:
            guard let marker = Self.markers[name],
                  Self.projectRoots.contains(where: { path.hasPrefix(home + "/" + $0 + "/") })
            else { return false }
            return FileManager.default.fileExists(atPath: parent + "/" + marker)
        }
    }

    /// Without Full Disk Access macOS hides the Trash, which must not look like an empty one.
    public var canReadTrash: Bool {
        guard let folder = opendir(home + "/.Trash") else { return errno == ENOENT }
        closedir(folder)
        return true
    }

    // MARK: Discovery

    public func candidates(safeOnly: Bool = false) -> [CleanupItem] {
        var items: [CleanupItem] = []
        func children(_ folder: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
        }
        for name in children(home + "/Library/Caches") {
            items.append(.init(kind: .appCache, path: home + "/Library/Caches/" + name, title: name))
        }
        for (path, title) in Self.packageCaches {
            items.append(.init(kind: .packageCache, path: home + "/" + path, title: title))
        }
        for name in children(home + "/Library/Logs") {
            items.append(.init(kind: .log, path: home + "/Library/Logs/" + name, title: name))
        }
        if safeOnly { return items.filter(allows) }
        for name in children(tempSessions) {
            items.append(.init(kind: .tempSession, path: tempSessions + "/" + name, title: name))
        }
        for (folder, title) in Self.versionFolders {
            for path in oldVersions(in: home + "/" + folder) {
                items.append(.init(
                    kind: .oldVersion, path: path,
                    title: "\(title) \((path as NSString).lastPathComponent)"))
            }
        }
        items += buildOutputs()
        var trash = CleanupItem(kind: .trash, path: home + "/.Trash", title: L("Çöp Kutusu"))
        trash.children = children(trash.path).filter { $0 != ".DS_Store" }
        if !trash.children.isEmpty { items.append(trash) }
        return items.filter(allows)
    }

    /// Everything but the two most recent versions.
    func oldVersions(in folder: String) -> [String] {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { !$0.hasPrefix(".") }.map { folder + "/" + $0 }
            .map { path -> (String, Date) in
                let attributes = try? manager.attributesOfItem(atPath: path)
                return (path, attributes?[.modificationDate] as? Date ?? .now)
            }
            .sorted { $0.1 > $1.1 }.dropFirst(2).map(\.0)
    }

    func buildOutputs(maxDepth: Int = 5) -> [CleanupItem] {
        var found: [CleanupItem] = []
        func visit(_ folder: String, _ depth: Int) {
            guard depth <= maxDepth, !Task.isCancelled,
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: folder)
            else { return }
            let names = Set(entries)
            for name in entries.sorted() {
                let path = folder + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                if let marker = Self.markers[name], names.contains(marker) {
                    let project = (folder as NSString).lastPathComponent
                    found.append(.init(kind: .buildOutput, path: path, title: "\(project) / \(name)"))
                } else if !name.hasPrefix("."), Self.markers[name] == nil {
                    visit(path, depth + 1)
                }
            }
        }
        for root in Self.projectRoots { visit(home + "/" + root, 1) }
        return found
    }

    func isOldEnough(_ item: CleanupItem, now: Date = .now) -> Bool {
        switch item.kind {
        case .log: now.timeIntervalSince(item.newest) > Self.logAge
        case .tempSession: now.timeIntervalSince(item.newest) > Self.sessionAge
        default: true
        }
    }
}

public struct CleanupReport: Sendable {
    public var deleted: UInt64 = 0
    public var trashed: UInt64 = 0
    public var removed: Set<String> = []
    public var failures: [(title: String, reason: String)] = []
    public init() {}
}

public struct Cleaner: Sendable {
    public let policy: CleanupPolicy
    public init(policy: CleanupPolicy = .init()) { self.policy = policy }

    public func scan(
        usage: UsageIndex, safeOnly: Bool = false,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async -> [CleanupItem] {
        let candidates = policy.candidates(safeOnly: safeOnly)
        guard !candidates.isEmpty else { return [] }
        var results: [CleanupItem] = []
        var done = 0
        await withTaskGroup(of: CleanupItem.self) { group in
            var iterator = candidates.makeIterator()
            func addNext() {
                guard let item = iterator.next() else { return }
                group.addTask {
                    var item = item
                    let size = Disk.measure(item.path)
                    item.bytes = size.bytes
                    item.newest = size.newest
                    item.inUse = usage.isUsing(item)
                    return item
                }
            }
            for _ in 0..<3 { addNext() }
            for await item in group {
                results.append(item)
                done += 1
                progress(Double(done) / Double(candidates.count))
                addNext()
            }
        }
        return results
            .filter { $0.bytes >= 1_000_000 && policy.isOldEnough($0) }
            .sorted { $0.bytes > $1.bytes }
    }

    public func clean(_ items: [CleanupItem], usage: UsageIndex) -> CleanupReport {
        var report = CleanupReport()
        let manager = FileManager.default
        // The Trash goes first so items moved there in this same run stay recoverable.
        for item in items.filter({ $0.kind == .trash }) + items.filter({ $0.kind != .trash }) {
            guard policy.allows(item) else {
                report.failures.append((item.title, L("Güvenlik kuralına uymuyor, atlandı")))
                continue
            }
            guard !usage.isUsing(item) else {
                report.failures.append((item.title, L("Şu anda kullanılıyor, atlandı")))
                continue
            }
            if item.kind == .log || item.kind == .tempSession {
                var fresh = item
                fresh.newest = Disk.measure(item.path).newest
                guard policy.isOldEnough(fresh) else {
                    report.failures.append((item.title, L("Taramadan sonra değişti, atlandı")))
                    continue
                }
            }
            do {
                if item.kind == .trash {
                    for name in item.children where !name.contains("/") && name != ".." && name != "." {
                        let path = item.path + "/" + name
                        var info = stat()
                        guard lstat(path, &info) == 0 else { continue }
                        try manager.removeItem(atPath: path)
                    }
                    report.deleted += item.bytes
                } else if item.kind.deletesPermanently {
                    try manager.removeItem(atPath: item.path)
                    report.deleted += item.bytes
                } else {
                    try manager.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                    report.trashed += item.bytes
                }
                report.removed.insert(item.path)
            } catch {
                report.failures.append((item.title, error.localizedDescription))
            }
        }
        return report
    }
}

/// Large areas the app only points at: whether they are needed is the user's call.
public struct LargeArea: Identifiable, Sendable {
    public var id: String { path }
    public let title: String
    public let path: String
    public let advice: String
    public var bytes: UInt64 = 0

    static let known: [(String, String, String)] = [
        (L("Android emülatörleri"), "~/.android/avd", L("Android Studio, Device Manager üzerinden silinir. İçindeki uygulama verisi de gider.")),
        ("Android SDK", "~/Library/Android/sdk", L("Eski NDK ve sistem imajları SDK Manager üzerinden kaldırılır.")),
        (L("iOS simülatörleri"), "~/Library/Developer/CoreSimulator", L("Xcode, Devices and Simulators üzerinden kullanılmayanı sil.")),
        ("Xcode DerivedData", "~/Library/Developer/Xcode/DerivedData", L("Derleme çıktısı. Xcode kapalıyken silinebilir, yeniden oluşur.")),
        (L(".NET (sistem)"), "/usr/local/share/dotnet", L("Eski SDK ve paket sürümleri birikir. Microsoft'un dotnet-core-uninstall aracıyla kaldır.")),
        (L(".NET (kullanıcı)"), "~/.dotnet", L("Sistemdeki .NET ile çift kurulum olabilir. dotnet --info hangisinin kullanıldığını gösterir.")),
        (L("Adobe ortak dosyaları"), "/Library/Application Support/Adobe", L("Adobe kullanmıyorsan Creative Cloud kaldırıcısını çalıştır.")),
        ("Logitech Options+", "/Library/Application Support/Logi", L("Logitech aygıtı kullanmıyorsan uygulamanın kaldırıcısını çalıştır.")),
        (L("Python sürümleri"), "/Library/Frameworks/Python.framework", L("Kullanmadığın eski sürümler kaldırılabilir.")),
        (L("Cursor eklentileri"), "~/.cursor/extensions", L("Eklentilerin eski sürümleri birikmiş olabilir. Cursor içinden kaldır.")),
        ("Flutter SDK", "~/flutter", L("Flutter kullanmıyorsan kaldırılabilir.")),
        ("Steam", "~/Library/Application Support/Steam", L("Oyunları Steam içinden kaldır.")),
        (L("iPhone/iPad yedekleri"), "~/Library/Application Support/MobileSync/Backup", L("Finder, Yedekleri Yönet üzerinden sil.")),
        (L("İndirilenler"), "~/Downloads", L("Eski kurulum dosyalarını gözden geçir.")),
        (L("Filmler"), "~/Movies", L("Büyük videoları harici diske taşı.")),
    ]

    public static func measureAll() async -> [LargeArea] {
        var result: [LargeArea] = []
        await withTaskGroup(of: LargeArea.self) { group in
            var iterator = known.makeIterator()
            func addNext() {
                guard let (title, raw, advice) = iterator.next() else { return }
                group.addTask {
                    let path = (raw as NSString).expandingTildeInPath
                    var area = LargeArea(title: title, path: path, advice: advice)
                    area.bytes = Disk.measure(path).bytes
                    return area
                }
            }
            for _ in 0..<3 { addNext() }
            for await area in group {
                result.append(area)
                addNext()
            }
        }
        return result.filter { $0.bytes > 300_000_000 }.sorted { $0.bytes > $1.bytes }
    }
}
