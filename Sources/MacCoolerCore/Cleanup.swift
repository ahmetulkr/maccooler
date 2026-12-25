import Darwin
import Foundation

public enum CleanupKind: String, CaseIterable, Sendable {
    case appCache, appInternal, packageCache, developer, log
    case buildOutput, installer, tempSession, oldVersion, trash

    /// The default for the kind; the catalog can mark a single item as costly.
    var isSafe: Bool { self == .appCache || self == .appInternal || self == .log }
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
    /// The app rebuilds it on its own. Only these items are preselected or cleaned automatically.
    public let isSafe: Bool
    public let note: String
    /// For build output: when the project itself last changed.
    public var lastWorked: Date?
    /// Names and folders that show the owning app is running.
    let owners: [String]
    let ownerPath: String?

    public init(kind: CleanupKind, path: String, title: String, isSafe: Bool? = nil, note: String = "",
                owners: [String] = [], ownerPath: String? = nil) {
        self.kind = kind
        self.path = path
        self.title = title
        self.isSafe = isSafe ?? kind.isSafe
        self.note = note
        self.owners = owners
        self.ownerPath = ownerPath
    }

    init(_ entry: CatalogEntry, home: String) {
        self.init(kind: entry.kind, path: home + "/" + entry.path, title: entry.title,
                  isSafe: entry.isSafe, note: entry.note, owners: entry.apps)
    }

    public var isActiveProject: Bool {
        lastWorked.map { Date.now.timeIntervalSince($0) < 14 * 86_400 } ?? false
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
        if item.kind == .appCache, isRunning((item.path as NSString).lastPathComponent) { return true }
        if item.owners.contains(where: isRunning) { return true }
        // `/tmp` is a symlink to `/private/tmp`; processes may use either spelling.
        var spellings = [item.path] + [item.ownerPath].compactMap { $0 }
        if item.path.hasPrefix("/private/tmp/") {
            spellings.append(String(item.path.dropFirst("/private".count)))
        }
        return isOpen(spellings)
    }

    /// Whether an app known by its folder name or bundle ID is running.
    func isRunning(_ name: String) -> Bool {
        let name = name.lowercased()
        var candidates = name == "google" ? ["google chrome", "com.google.chrome"] : [name]
        // `com.vendor.app` also counts as running when a process is simply called `app`.
        if let last = name.split(separator: ".").last, last.count >= 4 { candidates.append(String(last)) }
        return candidates.contains { candidate in
            names.contains {
                $0 == candidate || $0.hasPrefix(candidate + ".") || $0.hasPrefix(candidate + " ")
                    || candidate.hasPrefix($0 + ".")
            }
        }
    }

    func isOpen(_ spellings: [String]) -> Bool {
        paths.contains { path in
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

    public static let installerAge: TimeInterval = 14 * 86_400

    /// A folder counts as build output only next to one of its project files.
    static let markers: [String: [String]] = [
        "node_modules": ["package.json"], ".next": ["package.json"], ".nuxt": ["package.json"],
        ".turbo": ["package.json"], ".parcel-cache": ["package.json"], ".svelte-kit": ["package.json"],
        ".angular": ["package.json"], ".build": ["Package.swift"], "target": ["Cargo.toml", "pom.xml"],
        "build": ["pubspec.yaml", "build.gradle", "build.gradle.kts"], ".dart_tool": ["pubspec.yaml"],
        ".gradle": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
        "Pods": ["Podfile"], ".venv": ["pyproject.toml", "requirements.txt"],
        "venv": ["pyproject.toml", "requirements.txt"],
        "bin": ["*.csproj", "*.fsproj", "*.vbproj"], "obj": ["*.csproj", "*.fsproj", "*.vbproj"],
    ]

    /// Whether a folder holding these entries is the project that writes `name`.
    static func isBuildOutput(_ name: String, beside entries: [String]) -> Bool {
        (markers[name] ?? []).contains { marker in
            marker.hasPrefix("*") ? entries.contains { $0.hasSuffix(marker.dropFirst()) } : entries.contains(marker)
        }
    }
    static let installers: Set<String> = ["dmg", "pkg", "mpkg", "xip"]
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
            return parent == home + "/Library/Caches" && isThirdParty(name)
        case .appInternal:
            return isElectronCache(path) || isContainerCache(path)
        case .log:
            return parent == home + "/Library/Logs" && !Catalog.isSensitive(name)
        case .packageCache, .developer:
            guard path.hasPrefix(home + "/") else { return false }
            return Catalog.byPath[String(path.dropFirst(home.count + 1))]?.kind == item.kind
        case .installer:
            return parent == home + "/Downloads" && info.st_mode & S_IFMT == S_IFREG
                && Self.installers.contains((name as NSString).pathExtension.lowercased())
        case .oldVersion:
            return Self.versionFolders.contains { parent == home + "/" + $0.0 }
        case .tempSession:
            return parent == tempSessions
        case .trash:
            return path == home + "/.Trash"
        case .buildOutput:
            guard Self.markers[name] != nil,
                  Self.projectRoots.contains(where: { path.hasPrefix(home + "/" + $0 + "/") })
            else { return false }
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
            return Self.isBuildOutput(name, beside: entries)
        }
    }

    private func isThirdParty(_ name: String) -> Bool {
        !name.lowercased().hasPrefix("com.apple.") && !Catalog.isSensitive(name)
    }

    /// ~/Library/Application Support/<app>/<cache>, only when the app keeps Chromium's own layout.
    private func isElectronCache(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init), base = home.split(separator: "/").count
        guard path.hasPrefix(home + "/Library/Application Support/"), parts.count == base + 4 else { return false }
        let folder = (path as NSString).deletingLastPathComponent
        return Catalog.electronCaches.contains(parts[base + 3]) && isThirdParty(parts[base + 2])
            && FileManager.default.fileExists(atPath: folder + "/Code Cache")
            && FileManager.default.fileExists(atPath: folder + "/Local Storage")
    }

    /// ~/Library/Containers/<id>/Data/Library/Caches/<item>
    private func isContainerCache(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init), base = home.split(separator: "/").count
        guard path.hasPrefix(home + "/Library/Containers/"), parts.count == base + 7 else { return false }
        return Array(parts[(base + 3)..<(base + 6)]) == ["Data", "Library", "Caches"]
            && isThirdParty(parts[base + 2]) && isThirdParty(parts[base + 6])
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
            let cost = Catalog.costlyCaches[name.lowercased()]
            items.append(.init(kind: .appCache, path: home + "/Library/Caches/" + name, title: name,
                               isSafe: cost == nil, note: cost ?? ""))
        }
        items += Catalog.entries.map { CleanupItem($0, home: home) }
        let support = home + "/Library/Application Support/"
        for app in children(support) where isThirdParty(app) {
            for name in Catalog.electronCaches.sorted() {
                items.append(.init(kind: .appInternal, path: support + app + "/" + name, title: "\(app) / \(name)",
                                   owners: [app], ownerPath: support + app))
            }
        }
        // Without Full Disk Access every container would raise its own permission prompt.
        if canReadTrash {
            let containers = home + "/Library/Containers/"
            for id in children(containers) where isThirdParty(id) {
                let caches = containers + id + "/Data/Library/Caches/"
                for name in children(caches) {
                    items.append(.init(kind: .appInternal, path: caches + name, title: "\(id) / \(name)",
                                       owners: [id], ownerPath: containers + id))
                }
            }
        }
        for name in children(home + "/Library/Logs") {
            items.append(.init(kind: .log, path: home + "/Library/Logs/" + name, title: name))
        }
        if safeOnly { return items.filter { $0.isSafe && allows($0) } }
        for name in children(home + "/Downloads")
        where Self.installers.contains((name as NSString).pathExtension.lowercased()) {
            items.append(.init(kind: .installer, path: home + "/Downloads/" + name, title: name))
        }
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
            for name in entries.sorted() {
                let path = folder + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                if Self.isBuildOutput(name, beside: entries) {
                    let project = (folder as NSString).lastPathComponent
                    var item = CleanupItem(kind: .buildOutput, path: path, title: "\(project) / \(name)")
                    item.lastWorked = Self.lastWorked(folder, entries)
                    found.append(item)
                } else if !name.hasPrefix("."), Self.markers[name] == nil {
                    visit(path, depth + 1)
                }
            }
        }
        for root in Self.projectRoots { visit(home + "/" + root, 1) }
        return found
    }

    /// The newest change in a project, leaving out what builds write.
    static func lastWorked(_ folder: String, _ entries: [String]) -> Date {
        (entries.filter { markers[$0] == nil && $0 != ".DS_Store" } + [".git/index", ".git/logs/HEAD"]).compactMap { name in
            var info = stat()
            guard lstat(folder + "/" + name, &info) == 0 else { return nil }
            return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        }.max() ?? .distantPast
    }

    func isOldEnough(_ item: CleanupItem, now: Date = .now) -> Bool {
        switch item.kind {
        case .log: now.timeIntervalSince(item.newest) > Self.logAge
        case .tempSession: now.timeIntervalSince(item.newest) > Self.sessionAge
        case .installer: now.timeIntervalSince(item.newest) > Self.installerAge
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
    let remover: Remover
    public init(policy: CleanupPolicy = .init()) { self.init(policy: policy, remover: .system) }
    init(policy: CleanupPolicy, remover: Remover) {
        self.policy = policy
        self.remover = remover
    }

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

    /// Everything goes to the Trash, so it can be put back. `skipTrash` deletes safe items directly;
    /// emptying the Trash is always permanent.
    public func clean(_ items: [CleanupItem], usage: UsageIndex, skipTrash: Bool = false) -> CleanupReport {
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
            if item.kind == .log || item.kind == .tempSession || item.kind == .installer {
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
                } else if skipTrash, item.isSafe {
                    try manager.removeItem(atPath: item.path)
                    report.deleted += item.bytes
                } else {
                    try remover.trash(item.path)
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
        (L("Docker verisi"), "~/Library/Containers/com.docker.docker", L("İmajlar, konteynerler ve veritabanları. Docker açıkken docker system prune ile kullanılmayanı temizle.")),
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
