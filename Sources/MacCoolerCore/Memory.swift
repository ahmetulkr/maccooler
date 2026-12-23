import Darwin
import Foundation

public enum MemoryPressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4
}

public struct MemorySnapshot: Sendable {
    public var total: UInt64 = 0
    public var app: UInt64 = 0
    public var wired: UInt64 = 0
    public var compressed: UInt64 = 0
    public var cached: UInt64 = 0
    public var free: UInt64 = 0
    public var swapUsed: UInt64 = 0
    public var pressure: MemoryPressure = .normal
    public var bootDate: Date = .now

    public init() {}

    public var used: UInt64 { app + wired + compressed }

    /// macOS can report "normal" pressure while leaning heavily on swap, so both signals count.
    public var isBottlenecked: Bool {
        pressure != .normal || (total > 0 && swapUsed > total / 4)
    }

    public static func read() -> MemorySnapshot {
        var snapshot = MemorySnapshot()
        snapshot.total = ProcessInfo.processInfo.physicalMemory

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = UInt64(getpagesize())
            let anonymous = UInt64(stats.internal_page_count)
            let purgeable = UInt64(stats.purgeable_count)
            snapshot.app = (anonymous > purgeable ? anonymous - purgeable : 0) * page
            snapshot.wired = UInt64(stats.wire_count) * page
            snapshot.compressed = UInt64(stats.compressor_page_count) * page
            snapshot.cached = (UInt64(stats.external_page_count) + purgeable) * page
            let accounted = snapshot.used + snapshot.cached
            snapshot.free = snapshot.total > accounted ? snapshot.total - accounted : 0
        }

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            snapshot.swapUsed = swap.xsu_used
        }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            snapshot.pressure = MemoryPressure(rawValue: Int(level)) ?? .normal
        }
        var boot = timeval()
        size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 {
            snapshot.bootDate = Date(timeIntervalSince1970: TimeInterval(boot.tv_sec))
        }
        return snapshot
    }
}
