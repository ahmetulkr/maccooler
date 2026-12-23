import Foundation
import IOKit

public struct BatteryReading: Sendable {
    public var charge = 0
    public var isCharging = false
    public var isPluggedIn = false
    public var cycles = 0
    public var designCycles = 1000
    /// Celsius; not every Mac reports it.
    public var temperature: Double?
    /// Negative while discharging.
    public var watts = 0.0
    public var minutesLeft: Int?

    public init() {}

    /// Nil on Macs without a battery.
    public static func read() -> BatteryReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var raw: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let values = raw?.takeRetainedValue() as? [String: Any] else { return nil }
        return parse(values)
    }

    static func parse(_ values: [String: Any]) -> BatteryReading? {
        guard values["BatteryInstalled"] as? Bool ?? true else { return nil }
        func integer(_ key: String) -> Int? { (values[key] as? NSNumber).map { Int($0.int64Value) } }
        var reading = BatteryReading()
        let maximum = max(1, integer("MaxCapacity") ?? 100)
        reading.charge = min(100, (integer("CurrentCapacity") ?? 0) * 100 / maximum)
        reading.isCharging = values["IsCharging"] as? Bool ?? false
        reading.isPluggedIn = values["ExternalConnected"] as? Bool ?? false
        reading.cycles = integer("CycleCount") ?? 0
        if let design = integer("DesignCycleCount9C"), design > 0 { reading.designCycles = design }
        if let value = integer("Temperature"), value > 0 { reading.temperature = Double(value) / 100 }
        reading.watts = Double(integer("Voltage") ?? 0) * Double(integer("Amperage") ?? 0) / 1_000_000
        if let minutes = integer("TimeRemaining"), minutes > 0, minutes < 65_535 { reading.minutesLeft = minutes }
        return reading
    }
}

/// Apple's own health figures, the same ones System Settings shows.
public struct BatteryHealth: Sendable, Equatable {
    public var maximumCapacity: Int?
    public var isNormal: Bool?

    public init(maximumCapacity: Int? = nil, isNormal: Bool? = nil) {
        self.maximumCapacity = maximumCapacity
        self.isNormal = isNormal
    }

    public static func read() -> BatteryHealth {
        parse(StorageOverview.run("/usr/sbin/system_profiler", ["-json", "SPPowerDataType"]))
    }

    static func parse(_ data: Data) -> BatteryHealth {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPPowerDataType"] as? [[String: Any]],
              let info = sections.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return BatteryHealth() }
        // Written "86%" or "%86" depending on the system language.
        let digits = (info["sppower_battery_health_maximum_capacity"] as? String)?.filter(\.isNumber)
        let condition = info["sppower_battery_health"] as? String
        return BatteryHealth(
            maximumCapacity: digits.flatMap { Int($0) },
            isNormal: condition.map { ["good", "normal"].contains($0.lowercased()) })
    }
}

public struct Advice: Identifiable, Sendable {
    public enum Level: Sendable { case good, info, warning }
    public var id: String { title }
    public let level: Level
    public let title: String
    public let text: String
}

public enum BatteryAdvisor {
    public static func advice(
        _ battery: BatteryReading, health: BatteryHealth, lowPowerMode: Bool, memoryBottleneck: Bool
    ) -> [Advice] {
        var result: [Advice] = []
        if health.isNormal == false || (health.maximumCapacity ?? 100) < 80 {
            result.append(.init(level: .warning, title: L("Pil servise ihtiyaç duyabilir"),
                text: L("Kapasite ya da durum normalin altında. Apple yetkili servisinde kontrol ettir.")))
        } else if let capacity = health.maximumCapacity {
            result.append(.init(level: .good, title: L("Pil sağlığı normal"),
                text: L("Yeni haline göre \(percent(capacity)) kapasite tutuyor. %80'in altına inmeden değişim genelde gerekmez.")))
        }
        if battery.cycles >= battery.designCycles {
            result.append(.init(level: .warning, title: L("Tasarım döngüsü doldu"),
                text: L("\(battery.cycles) döngü tamamlandı. Pil çalışmaya devam eder ama süresi kısalır.")))
        }
        if let temperature = battery.temperature, temperature >= 35 {
            result.append(.init(level: .warning, title: L("Pil sıcak"),
                text: L("Sıcaklık pili en çok yıpratan etken. Mac'i sert ve serin bir yüzeye koy, ağır işleri azalt.")))
        }
        if battery.isPluggedIn, battery.charge >= 95 {
            result.append(.init(level: .info, title: L("Sürekli %100'de tutma"),
                text: L("Mac hep prizdeyse Pil ayarlarından şarj sınırını %80'e çek ya da Optimize Edilmiş Pil Şarjı'nı aç.")))
        }
        if !battery.isPluggedIn, battery.charge <= 20 {
            result.append(.init(level: .info, title: L("Şarja tak"),
                text: L("Pili sık sık sıfıra kadar boşaltmak ömrünü kısaltır.")))
        }
        if !battery.isPluggedIn, !lowPowerMode {
            result.append(.init(level: .info, title: L("Düşük Güç Modu kapalı"),
                text: L("Pildeyken açmak süreyi uzatır. Ağır işlerde Mac biraz yavaşlar.")))
        }
        if memoryBottleneck {
            result.append(.init(level: .info, title: L("Bellek darboğazı pili de yoruyor"),
                text: L("Veriyi sıkıştırmak ve SSD'ye taşımak ek enerji harcar. Kullanmadığın uygulamaları kapat.")))
        }
        return result
    }
}
