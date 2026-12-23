import Foundation

/// Compares what a scan could see with what macOS says the data volume holds.
public struct StorageBreakdown: Sendable {
    public let folders: [DiskNode]
    /// Loose files and folders too small to list.
    public let small: UInt64
    public let measured: UInt64
    public let used: UInt64
    public let unreadable: Int
    public let date: Date

    /// Found by subtraction, never measured. Clones and hard links can push `measured` above `used`.
    public var unaccounted: UInt64 { used > measured ? used - measured : 0 }

    public init(scan: DiskScan, used: UInt64, date: Date = .now, minimum: UInt64 = 500_000_000) {
        // "Users" and "private" say little by themselves, so their contents are listed instead.
        let flat = scan.root.children.flatMap { node in
            ["Users", "private"].contains(node.name) ? node.children : [node]
        }
        let listed = flat.filter { $0.bytes >= minimum }.sorted { $0.bytes > $1.bytes }
        folders = listed
        measured = scan.root.bytes
        small = scan.root.bytes - min(scan.root.bytes, listed.reduce(0) { $0 + $1.bytes })
        self.used = used
        unreadable = scan.unreadable
        self.date = date
    }

    public static let dataVolume = "/System/Volumes/Data"

    public static func measure(progress: @escaping @Sendable (UInt64) -> Void) async -> StorageBreakdown? {
        guard let scan = await DiskTree.scan(dataVolume, threshold: 50_000_000, progress: progress) else { return nil }
        // Read afterwards, so the two figures are as close in time as possible.
        return StorageBreakdown(scan: scan, used: StorageOverview.read().used("Data"))
    }
}
