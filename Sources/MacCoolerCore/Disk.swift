import Darwin
import Foundation

public struct TreeSize: Sendable {
    public var bytes: UInt64 = 0
    public var newest: Date = .distantPast
    public var unreadable = false
}

public enum Disk {
    /// Allocated size of a tree. Never follows symlinks or crosses volumes; hard links count once.
    public static func measure(_ path: String) -> TreeSize {
        var result = TreeSize()
        guard let raw = strdup(path) else { return result }
        defer { free(raw) }
        var argv: [UnsafeMutablePointer<CChar>?] = [raw, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else {
            result.unreadable = true
            return result
        }
        defer { fts_close(stream) }
        var seen: Set<UInt64> = []
        while let entry = fts_read(stream) {
            if Task.isCancelled { break }
            switch Int32(entry.pointee.fts_info) {
            case FTS_DP: continue
            case FTS_DNR, FTS_ERR, FTS_NS:
                result.unreadable = true
                continue
            default: break
            }
            guard let stat = entry.pointee.fts_statp?.pointee else { continue }
            if stat.st_nlink > 1, stat.st_mode & S_IFMT == S_IFREG,
               !seen.insert(stat.st_ino).inserted { continue }
            result.bytes += UInt64(max(0, stat.st_blocks)) * 512
            result.newest = max(
                result.newest, Date(timeIntervalSince1970: TimeInterval(stat.st_mtimespec.tv_sec)))
        }
        return result
    }

    public static func freeSpace() -> UInt64 {
        var stats = statfs()
        guard statfs("/System/Volumes/Data", &stats) == 0 else { return 0 }
        return UInt64(stats.f_bavail) * UInt64(stats.f_bsize)
    }
}

public struct Volume: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let role: String
    public let used: UInt64
}

public struct StorageOverview: Sendable {
    public var capacity: UInt64 = 0
    public var free: UInt64 = 0
    public var volumes: [Volume] = []
    public var preparedUpdate = false
    public var timeMachineSnapshots = 0

    public init() {}

    public func used(_ role: String) -> UInt64 {
        volumes.filter { $0.role == role }.reduce(0) { $0 + $1.used }
    }

    public static func read() -> StorageOverview {
        var overview = StorageOverview()
        if let info = plist("/usr/sbin/diskutil", ["info", "-plist", "/"]),
           let container = info["APFSContainerReference"] as? String,
           let list = plist("/usr/sbin/diskutil", ["apfs", "list", "-plist", container]) {
            overview.parse(list)
        }
        let snapshots = String(
            decoding: run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]), as: UTF8.self)
        overview.preparedUpdate = snapshots.contains("MSUPrepareUpdate")
        overview.timeMachineSnapshots = snapshots.split(separator: "\n")
            .filter { $0.contains("com.apple.TimeMachine") }.count
        return overview
    }

    mutating func parse(_ list: [String: Any]) {
        guard let container = (list["Containers"] as? [[String: Any]])?.first else { return }
        capacity = (container["CapacityCeiling"] as? NSNumber)?.uint64Value ?? 0
        free = (container["CapacityFree"] as? NSNumber)?.uint64Value ?? 0
        volumes = (container["Volumes"] as? [[String: Any]] ?? []).map {
            Volume(
                id: $0["DeviceIdentifier"] as? String ?? UUID().uuidString,
                name: $0["Name"] as? String ?? "",
                role: ($0["Roles"] as? [String])?.first ?? "",
                used: ($0["CapacityInUse"] as? NSNumber)?.uint64Value ?? 0)
        }
    }

    private static func plist(_ tool: String, _ arguments: [String]) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(
            from: run(tool, arguments), format: nil) as? [String: Any]
    }

    static func run(_ tool: String, _ arguments: [String]) -> Data {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return Data() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }
}
