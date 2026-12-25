import CryptoKit
import Darwin
import Foundation

public struct LargeFile: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public let path: String
    public let bytes: UInt64
    public let modified: Date
    let length: Int64
    let inode: UInt64
    public var name: String { (path as NSString).lastPathComponent }
    public var category: FileCategory { .of(path) }
}

/// Files with identical contents, oldest first.
public struct DuplicateGroup: Identifiable, Sendable {
    public var id: String { files[0].path }
    public let files: [LargeFile]
    public init(files: [LargeFile]) { self.files = files }
    /// What removing every copy but one would free.
    public var reclaimable: UInt64 { files.dropFirst().reduce(0) { $0 + $1.bytes } }
}

public struct LargeFileScan: Sendable {
    public var files: [LargeFile] = []
    public var duplicates: [DuplicateGroup] = []
    public init() {}
}

/// Looks through the user's own folders. Library, hidden folders, app and photo libraries,
/// and build output are left out. Duplicates inside projects are not reported.
public struct LargeFileFinder: Sendable {
    public static let largeSize: UInt64 = 100_000_000
    static let duplicateSize: UInt64 = 5_000_000
    static let packages: Set<String> = [
        "app", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "aplibrary", "logicx", "band",
        "bundle", "framework", "xcodeproj", "xcarchive", "sparsebundle", "utm", "pvm", "vmwarevm", "lrdata", "backupdb",
    ]
    let home: String
    let remover: Remover

    public init() { self.init(home: NSHomeDirectory(), remover: .system) }
    init(home: String, remover: Remover) {
        self.home = CleanupPolicy.canonical(home) ?? home
        self.remover = remover
    }

    public func scan(progress: @escaping @Sendable (Int) -> Void = { _ in }) -> LargeFileScan {
        var found: [LargeFile] = [], comparable: [LargeFile] = [], visited = 0, project: String?
        guard let raw = strdup(home) else { return .init() }
        defer { free(raw) }
        var argv: [UnsafeMutablePointer<CChar>?] = [raw, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return .init() }
        defer { fts_close(stream) }
        var seen: Set<UInt64> = []
        while let entry = fts_read(stream), !Task.isCancelled {
            let level = entry.pointee.fts_level
            switch Int32(entry.pointee.fts_info) {
            case FTS_D where level > 0:
                let path = String(cString: entry.pointee.fts_path), name = (path as NSString).lastPathComponent
                if !Self.enters(name, level: Int(level)) { fts_set(stream, entry, FTS_SKIP); continue }
                if let current = project, path.hasPrefix(current + "/") { continue }
                let isProject = level == 1 && CleanupPolicy.projectRoots.contains(name)
                    || FileManager.default.fileExists(atPath: path + "/.git")
                project = isProject ? path : nil
            case FTS_F:
                visited += 1
                if visited % 5_000 == 0 { progress(visited) }
                guard let info = entry.pointee.fts_statp?.pointee else { continue }
                let bytes = UInt64(max(0, info.st_blocks)) * 512
                guard bytes >= Self.duplicateSize else { continue }
                let path = String(cString: entry.pointee.fts_path)
                guard let file = Self.file(path, info), info.st_nlink == 1 || seen.insert(file.inode).inserted
                else { continue }
                found.append(file)
                // Projects hold the same file in several places on purpose.
                if project.map({ !path.hasPrefix($0 + "/") }) ?? true { comparable.append(file) }
            default: break
            }
        }
        var result = LargeFileScan()
        result.files = found.filter { $0.bytes >= Self.largeSize }.sorted { $0.bytes > $1.bytes }
        result.duplicates = Self.duplicates(in: comparable)
        return result
    }

    static func enters(_ name: String, level: Int) -> Bool {
        !name.hasPrefix(".") && !(level == 1 && (name == "Library" || name == "Applications"))
            && CleanupPolicy.markers[name] == nil && !packages.contains((name as NSString).pathExtension.lowercased())
    }

    /// Nil for anything but the user's own, fully downloaded file: reading an iCloud placeholder would fetch it.
    static func file(_ path: String, _ info: stat) -> LargeFile? {
        let dataless: UInt32 = 0x4000_0000
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_flags & dataless == 0,
              !(path as NSString).lastPathComponent.hasPrefix(".") else { return nil }
        return LargeFile(
            path: path, bytes: UInt64(max(0, info.st_blocks)) * 512,
            modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)),
            length: info.st_size, inode: info.st_ino)
    }

    static func current(_ path: String) -> LargeFile? {
        var info = stat()
        return lstat(path, &info) == 0 ? file(path, info) : nil
    }

    // MARK: Duplicates

    /// Same length first, then the first and last 64 KB, then every byte.
    static func duplicates(in files: [LargeFile]) -> [DuplicateGroup] {
        func split(_ groups: [[LargeFile]], by key: (LargeFile) -> String?) -> [[LargeFile]] {
            groups.flatMap { group in
                Dictionary(grouping: group.compactMap { file in key(file).map { ($0, file) } }, by: \.0)
                    .values.map { $0.map(\.1) }.filter { $0.count > 1 }
            }
        }
        let sized = Dictionary(grouping: files, by: \.length).values.filter { $0.count > 1 }.map { $0 }
        let sampled = split(sized) { digest($0, whole: false) }
        return split(sampled) { digest($0, whole: true) }
            .map { DuplicateGroup(files: $0.sorted { ($0.modified, $0.path) < ($1.modified, $1.path) }) }
            .sorted { $0.reclaimable > $1.reclaimable }
    }

    static func digest(_ file: LargeFile, whole: Bool) -> String? {
        guard !Task.isCancelled, let handle = FileHandle(forReadingAtPath: file.path) else { return nil }
        defer { try? handle.close() }
        // Reading gigabytes must not push useful data out of the disk cache.
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        var hash = SHA256(), read: Int64 = 0
        do {
            if whole {
                while !Task.isCancelled {
                    let count = try autoreleasepool { () -> Int in
                        let chunk = try handle.read(upToCount: 4 << 20) ?? Data()
                        hash.update(data: chunk)
                        return chunk.count
                    }
                    if count == 0 { break }
                    read += Int64(count)
                }
                guard read == file.length else { return nil }
            } else {
                hash.update(data: try handle.read(upToCount: 65_536) ?? Data())
                try handle.seek(toOffset: UInt64(max(0, file.length - 65_536)))
                hash.update(data: try handle.read(upToCount: 65_536) ?? Data())
            }
        } catch { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Removal

    /// Moves files to the Trash. A file that changed since the scan stays, and so does the last copy of a duplicate.
    public func remove(_ chosen: Set<String>, from scan: LargeFileScan, usage: UsageIndex) -> RemovalReport {
        var report = RemovalReport()
        var files: [String: LargeFile] = [:]
        for file in scan.files + scan.duplicates.flatMap(\.files) { files[file.path] = file }
        for path in chosen.sorted() {
            guard let file = files[path] else { continue }
            guard path.hasPrefix(home + "/"), CleanupPolicy.canonical(path) == path, Self.current(path) == file else {
                report.failures.append((file.name, L("Taramadan sonra değişti, atlandı")))
                continue
            }
            guard !usage.isOpen([path]) else {
                report.failures.append((file.name, L("Şu anda kullanılıyor, atlandı")))
                continue
            }
            if let group = scan.duplicates.first(where: { $0.files.contains(file) }),
               !group.files.contains(where: { $0.path != path && Self.current($0.path) == $0 }) {
                report.failures.append((file.name, L("Kalan son kopya, atlandı")))
                continue
            }
            report.remove(path, bytes: file.bytes, with: remover)
        }
        return report
    }
}

/// A language model downloaded by Ollama, LM Studio or Hugging Face tools.
public struct LocalModel: Identifiable, Sendable {
    public var id: String { source + paths[0] }
    public let name: String
    public let source: String
    /// Everything that belongs to this model alone.
    public let paths: [String]
    public var bytes: UInt64 = 0
}

public struct LocalModels: Sendable {
    let home: String
    let remover: Remover

    public init() { self.init(home: NSHomeDirectory(), remover: .system) }
    init(home: String, remover: Remover) {
        self.home = CleanupPolicy.canonical(home) ?? home
        self.remover = remover
    }

    public func find() -> [LocalModel] {
        (ollama() + lmStudio() + huggingFace()).map { model in
            var model = model
            model.bytes = model.paths.reduce(0) { $0 + Disk.measure($1).bytes }
            return model
        }.sorted { $0.bytes > $1.bytes }
    }

    private func children(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted().map { folder + "/" + $0 }
            .filter { CleanupPolicy.canonical($0) == $0 }
    }
    private func tail(_ path: String, _ count: Int) -> String {
        path.split(separator: "/").suffix(count).joined(separator: "/")
    }

    /// Ollama's models share blobs. A model owns only the blobs no other manifest names.
    private func ollama() -> [LocalModel] {
        struct Manifest: Decodable {
            struct Layer: Decodable { let digest: String }
            let config: Layer?
            let layers: [Layer]
        }
        let root = home + "/.ollama/models"
        var manifests: [(path: String, blobs: Set<String>)] = []
        // manifests/<registry>/<namespace>/<model>/<tag>
        for path in children(root + "/manifests").flatMap(children).flatMap(children).flatMap(children) {
            // One unreadable manifest hides which blobs are shared, so nothing is offered.
            guard let data = FileManager.default.contents(atPath: path),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return [] }
            let digests = manifest.layers.map(\.digest) + [manifest.config?.digest].compactMap { $0 }
            guard digests.allSatisfy({ $0.wholeMatch(of: #/sha256:[0-9a-f]{64}/#) != nil }) else { return [] }
            manifests.append((path, Set(digests.map { $0.replacingOccurrences(of: ":", with: "-") })))
        }
        return manifests.map { manifest in
            let shared = manifests.filter { $0.path != manifest.path }.reduce(into: Set<String>()) { $0.formUnion($1.blobs) }
            let own = manifest.blobs.subtracting(shared).sorted().map { root + "/blobs/" + $0 }
                .filter { FileManager.default.fileExists(atPath: $0) }
            return LocalModel(name: tail(manifest.path, 2).replacingOccurrences(of: "/", with: ":"),
                              source: "Ollama", paths: [manifest.path] + own)
        }
    }

    private func lmStudio() -> [LocalModel] {
        [home + "/.lmstudio/models", home + "/.cache/lm-studio/models"].flatMap(children).flatMap(children)
            .map { LocalModel(name: tail($0, 2), source: "LM Studio", paths: [$0]) }
    }

    private func huggingFace() -> [LocalModel] {
        children(home + "/.cache/huggingface/hub").filter { ($0 as NSString).lastPathComponent.hasPrefix("models--") }
            .map { LocalModel(name: tail($0, 1).dropFirst(8).replacingOccurrences(of: "--", with: "/"),
                              source: "Hugging Face", paths: [$0]) }
    }

    public func remove(_ chosen: Set<String>, usage: UsageIndex) -> RemovalReport {
        var report = RemovalReport()
        for id in chosen.sorted() {
            // Looked up again for each one: removing a model can change what the next one shares.
            guard let model = find().first(where: { $0.id == id }) else { continue }
            guard !usage.isOpen(model.paths) else {
                report.failures.append((model.name, L("Şu anda kullanılıyor, atlandı")))
                continue
            }
            for path in model.paths { report.remove(path, bytes: Disk.measure(path).bytes, with: remover) }
        }
        return report
    }
}
