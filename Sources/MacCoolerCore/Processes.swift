import Darwin
import Foundation

public struct ProcessRecord: Sendable {
    public let pid: pid_t
    public let parent: pid_t
    public let path: String
    public let footprint: UInt64
    public let started: Date

    public init(pid: pid_t, parent: pid_t, path: String, footprint: UInt64, started: Date) {
        self.pid = pid
        self.parent = parent
        self.path = path
        self.footprint = footprint
        self.started = started
    }

    /// Outermost `.app` bundle containing the executable, so helpers count toward their app.
    public var appPath: String? {
        // Chrome keeps a hard-linked copy of its executable in "<id>.code_sign_clone/…/Name.app.bundle",
        // and the kernel may report either path for the same process.
        if path.contains(".code_sign_clone/"), let end = path.range(of: ".app.bundle/") {
            let name = (String(path[..<end.lowerBound]) as NSString).lastPathComponent
            return "/Applications/\(name).app"
        }
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<path.index(before: range.upperBound)])
    }
}

public struct AppUsage: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let appPath: String?
    public var footprint: UInt64
    public var pids: [pid_t]
    public var records: [ProcessRecord] = []
    /// Root processes of invisible, automation-driven browsers.
    public var headlessRoots: [ProcessRecord] = []
    public var isHeadless: Bool { !headlessRoots.isEmpty }
}

public enum ProcessTable {
    /// Processes of the current user; macOS does not expose footprints of other users' processes.
    public static func snapshot() -> [ProcessRecord] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        return pids.prefix(count).compactMap(record(for:))
    }

    public static func record(for pid: pid_t) -> ProcessRecord? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid() else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return ProcessRecord(
            pid: pid, parent: pid_t(info.pbi_ppid), path: String(cString: buffer),
            footprint: status == 0 ? usage.ri_phys_footprint : 0,
            started: Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)))
    }

    public static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        return parseArguments(buffer[4..<size], count: argc)
    }

    /// Layout: executable path, NUL padding, then `count` NUL-terminated arguments.
    /// Anything after that is the environment, which is never read.
    static func parseArguments(_ bytes: ArraySlice<UInt8>, count: Int) -> [String] {
        var index = bytes.firstIndex(of: 0) ?? bytes.endIndex
        while index < bytes.endIndex, bytes[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < count, index < bytes.endIndex {
            let end = bytes[index...].firstIndex(of: 0) ?? bytes.endIndex
            result.append(String(decoding: bytes[index..<end], as: UTF8.self))
            index = min(end + 1, bytes.endIndex)
        }
        return result
    }

    public static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func isHeadless(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0 == "--headless" || $0.hasPrefix("--headless=") }
    }

    public static func group(
        _ records: [ProcessRecord],
        arguments: (pid_t) -> [String] = ProcessTable.arguments(of:)
    ) -> [AppUsage] {
        let byPID = Dictionary(records.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var headlessCache: [pid_t: Bool] = [:]
        var groups: [String: AppUsage] = [:]

        for record in records {
            var root = record
            var visited: Set<pid_t> = [record.pid]
            while let app = record.appPath, let parent = byPID[root.parent],
                  parent.appPath == app, visited.insert(parent.pid).inserted {
                root = parent
            }
            var headless = false
            if record.appPath != nil {
                if let known = headlessCache[root.pid] {
                    headless = known
                } else {
                    headless = isHeadless(arguments(root.pid))
                    headlessCache[root.pid] = headless
                }
            }
            let base = record.appPath ?? record.path
            let id = headless ? "headless:" + base : base
            let name = ((base as NSString).lastPathComponent as NSString).deletingPathExtension
            var group = groups[id] ?? AppUsage(
                id: id, name: name, appPath: record.appPath, footprint: 0, pids: [])
            group.footprint += record.footprint
            group.pids.append(record.pid)
            group.records.append(record)
            if headless, root.pid == record.pid { group.headlessRoots.append(record) }
            groups[id] = group
        }
        return groups.values.sorted { $0.footprint > $1.footprint }
    }

    /// Parts of macOS are never signalled: ending loginwindow, for example, logs the user out.
    public static func isProtected(_ record: ProcessRecord) -> Bool {
        if record.pid <= 1 || record.pid == getpid() { return true }
        return isSystem(record)
    }

    /// Whether the executable ships with macOS.
    public static func isSystem(_ record: ProcessRecord) -> Bool {
        if record.path.hasPrefix("/usr/local/") { return false }
        return ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { record.path.hasPrefix($0) }
    }

    /// Whether the PID still belongs to the process that was listed.
    public static func isSame(_ target: ProcessRecord) -> Bool {
        guard let current = record(for: target.pid) else { return false }
        return current.path == target.path && current.started == target.started
    }

    public static func terminate(_ target: ProcessRecord) -> Bool {
        guard !isProtected(target), isSame(target) else { return false }
        return kill(target.pid, SIGTERM) == 0
    }

    /// Re-reads the process first: a PID may have been reused since the list was shown.
    public static func terminateHeadless(_ target: ProcessRecord) -> Bool {
        guard let current = record(for: target.pid), current.appPath == target.appPath,
              current.started == target.started, isHeadless(arguments(of: target.pid))
        else { return false }
        return kill(target.pid, SIGTERM) == 0
    }
}
