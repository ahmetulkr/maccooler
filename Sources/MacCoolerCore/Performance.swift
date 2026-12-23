import Darwin
import Foundation
import IOKit

public struct PerformanceSample: Sendable {
    public var date = Date.now
    /// Shares from 0 to 1.
    public var cpu = 0.0
    public var cores: [Double] = []
    public var gpu: Double?
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    /// Hottest processor sensor in Celsius; nil when the Mac exposes none.
    public var temperature: Double?
    /// Bytes per second.
    public var diskRead = 0.0
    public var diskWrite = 0.0
    public var networkIn = 0.0
    public var networkOut = 0.0

    public init() {}
}

/// Load and speed come from the difference between two readings, so the first call only sets the baseline.
public actor PerformanceSampler {
    struct Transfer: Equatable {
        var incoming: UInt64 = 0
        var outgoing: UInt64 = 0
    }

    struct Ticks: Equatable {
        var busy: UInt32
        var idle: UInt32
    }

    private struct Baseline {
        let date: Date
        let ticks: [Ticks]
        let disks: [UInt64: Transfer]
        let network: [UInt64: Transfer]
    }

    /// Older baselines would show an average over the gap instead of the present.
    static let longestGap: TimeInterval = 5
    private var previous: Baseline?
    private var sensors: TemperatureSensors?

    public init() {}

    public func sample() -> PerformanceSample? {
        let now = Baseline(date: .now, ticks: Self.ticks(), disks: Self.disks(), network: Self.network())
        defer { previous = now }
        guard let previous else { return nil }
        let elapsed = now.date.timeIntervalSince(previous.date)
        guard elapsed > 0.1, elapsed < Self.longestGap else { return nil }

        var sample = PerformanceSample()
        sample.date = now.date
        if now.ticks.count == previous.ticks.count {
            sample.cores = zip(previous.ticks, now.ticks).map(Self.load)
        }
        sample.cpu = sample.cores.isEmpty ? 0 : sample.cores.reduce(0, +) / Double(sample.cores.count)
        let memory = MemorySnapshot.read()
        sample.memoryUsed = memory.used
        sample.memoryTotal = memory.total
        sample.gpu = Self.gpu()
        let disk = Self.rate(previous.disks, now.disks, elapsed)
        (sample.diskRead, sample.diskWrite) = (disk.incoming, disk.outgoing)
        let network = Self.rate(previous.network, now.network, elapsed)
        (sample.networkIn, sample.networkOut) = (network.incoming, network.outgoing)
        if sensors == nil { sensors = TemperatureSensors() }
        sample.temperature = sensors?.hottest()
        return sample
    }

    /// Tick counters are 32-bit and wrap around.
    static func load(_ old: Ticks, _ new: Ticks) -> Double {
        let busy = Double(new.busy &- old.busy), idle = Double(new.idle &- old.idle)
        return busy + idle > 0 ? busy / (busy + idle) : 0
    }

    /// Devices that just appeared, or whose counters were reset, count from the next reading on.
    static func rate(
        _ old: [UInt64: Transfer], _ new: [UInt64: Transfer], _ seconds: TimeInterval
    ) -> (incoming: Double, outgoing: Double) {
        var incoming = 0.0, outgoing = 0.0
        for (id, value) in new {
            guard let before = old[id] else { continue }
            if value.incoming > before.incoming { incoming += Double(value.incoming - before.incoming) }
            if value.outgoing > before.outgoing { outgoing += Double(value.outgoing - before.outgoing) }
        }
        return (incoming / seconds, outgoing / seconds)
    }

    // MARK: Readings

    private static func ticks() -> [Ticks] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size))
        }
        return (0..<Int(count)).map { core in
            func value(_ state: Int32) -> UInt32 {
                UInt32(bitPattern: info[core * Int(CPU_STATE_MAX) + Int(state)])
            }
            return Ticks(busy: value(CPU_STATE_USER) &+ value(CPU_STATE_SYSTEM) &+ value(CPU_STATE_NICE),
                         idle: value(CPU_STATE_IDLE))
        }
    }

    private static func services(_ name: String, _ body: (io_registry_entry_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS
        else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            body(service)
            IOObjectRelease(service)
        }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> [String: Any]? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
    }

    private static func disks() -> [UInt64: Transfer] {
        var result: [UInt64: Transfer] = [:]
        services("IOBlockStorageDriver") { driver in
            var device: io_registry_entry_t = 0
            if IORegistryEntryGetParentEntry(driver, kIOServicePlane, &device) == KERN_SUCCESS {
                defer { IOObjectRelease(device) }
                // Disk images are stored on a real disk, which already counts their traffic.
                let link = property(device, "Protocol Characteristics")?["Physical Interconnect"] as? String
                if link == "Virtual Interface" { return }
            }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(driver, &id) == KERN_SUCCESS,
                  let values = property(driver, "Statistics") else { return }
            result[id] = Transfer(incoming: (values["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0,
                                  outgoing: (values["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0)
        }
        return result
    }

    private static func gpu() -> Double? {
        var highest: Double?
        services("IOAccelerator") { entry in
            guard let value = property(entry, "PerformanceStatistics")?["Device Utilization %"] as? NSNumber
            else { return }
            highest = max(highest ?? 0, min(1, value.doubleValue / 100))
        }
        return highest
    }

    /// Physical interfaces only: VPN tunnels run over them and would be counted twice.
    private static func network() -> [UInt64: Transfer] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0 else { return [:] }
        var result: [UInt64: Transfer] = [:]
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length > 0 else { return }
                defer { offset += length }
                guard Int32(bytes[offset + 3]) == RTM_IFINFO2,
                      offset + MemoryLayout<if_msghdr2>.size <= size else { continue }
                let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(UInt32(message.ifm_index), &name) != nil,
                      String(cString: name).hasPrefix("en") else { continue }
                result[UInt64(message.ifm_index)] = Transfer(
                    incoming: message.ifm_data.ifi_ibytes, outgoing: message.ifm_data.ifi_obytes)
            }
        }
        return result
    }
}

/// Apple Silicon temperature sensors. macOS has no public API for them, so the IOKit functions are
/// looked up by name and a missing one simply means no temperature. Needs no special rights.
final class TemperatureSensors {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias Match = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias Services = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias Property = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias Event = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias Value = @convention(c) (AnyObject, Int32) -> Double

    private static let temperatureEvent: Int64 = 15
    private let client: AnyObject
    private let sensors: [AnyObject]
    private let event: Event
    private let value: Value

    init?() {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func find<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = find("IOHIDEventSystemClientCreate", as: Create.self),
              let match = find("IOHIDEventSystemClientSetMatching", as: Match.self),
              let services = find("IOHIDEventSystemClientCopyServices", as: Services.self),
              let property = find("IOHIDServiceClientCopyProperty", as: Property.self),
              let event = find("IOHIDServiceClientCopyEvent", as: Event.self),
              let value = find("IOHIDEventGetFloatValue", as: Value.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        // Apple vendor page, temperature sensor usage.
        _ = match(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let all = services(client)?.takeRetainedValue() as? [AnyObject] ?? []
        self.client = client
        self.event = event
        self.value = value
        sensors = all.filter {
            Self.isProcessor(property($0, "Product" as CFString)?.takeRetainedValue() as? String ?? "")
        }
    }

    /// The names differ between chips: "PMU tdie1", "pACC MTR Temp Sensor2".
    static func isProcessor(_ name: String) -> Bool {
        name.contains("tdie") || name.hasPrefix("pACC") || name.hasPrefix("eACC")
    }

    func hottest() -> Double? {
        Self.hottest(sensors.compactMap { sensor in
            event(sensor, Self.temperatureEvent, 0, 0).map {
                value($0.takeRetainedValue(), Int32(Self.temperatureEvent << 16))
            }
        })
    }

    /// Sleeping or unused sensors report nonsense such as -21 or 0.
    static func hottest(_ values: [Double]) -> Double? {
        values.filter { $0 > 5 && $0 < 130 }.max()
    }
}

public struct Hardware: Sendable {
    public let chip: String
    public let performanceCores: Int
    public let efficiencyCores: Int
    public let cores: Int

    public static let current = Hardware(
        chip: text("machdep.cpu.brand_string"),
        performanceCores: number("hw.perflevel0.logicalcpu"),
        efficiencyCores: number("hw.perflevel1.logicalcpu"),
        cores: ProcessInfo.processInfo.processorCount)

    private static func number(_ name: String) -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : 0
    }

    private static func text(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        return sysctlbyname(name, &buffer, &size, nil, 0) == 0 ? String(cString: buffer) : ""
    }
}
