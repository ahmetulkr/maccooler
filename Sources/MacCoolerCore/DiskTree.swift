import CoreGraphics
import Darwin
import Foundation

public enum FileCategory: Int, CaseIterable, Sendable {
    case media, code, archive, other

    static let extensions: [String: FileCategory] = {
        var map: [String: FileCategory] = [:]
        for name in "mp4 mov m4v mkv avi webm mp3 wav aac flac m4a aiff jpg jpeg png heic gif tiff raw psd webp".split(separator: " ") { map[String(name)] = .media }
        for name in "dylib so a o js ts map json swift dart dll exe jar aar class node py pyc wasm pack swiftmodule pcm bin".split(separator: " ") { map[String(name)] = .code }
        for name in "zip gz tgz xz zst bz2 7z rar tar dmg pkg iso img qcow2 ipa apk aab nupkg xip sparseimage".split(separator: " ") { map[String(name)] = .archive }
        return map
    }()

    public static func of(_ name: String) -> FileCategory {
        extensions[(name as NSString).pathExtension.lowercased()] ?? .other
    }
}

/// Immutable once built. Files below the threshold are folded into `remainder` to keep memory low.
public final class DiskNode: Identifiable, Sendable {
    public let name: String
    public let path: String
    public let bytes: UInt64
    public let isDirectory: Bool
    public let children: [DiskNode]
    public let remainder: UInt64
    /// For a folder, the category holding the most bytes.
    public let category: FileCategory
    public var id: String { path }

    init(path: String, bytes: UInt64, isDirectory: Bool, children: [DiskNode] = [],
         remainder: UInt64 = 0, category: FileCategory = .other) {
        self.path = path
        self.name = (path as NSString).lastPathComponent
        self.bytes = bytes
        self.isDirectory = isDirectory
        self.children = children.sorted { $0.bytes > $1.bytes }
        self.remainder = remainder
        self.category = category
    }
}

public struct DiskScan: Sendable {
    public let root: DiskNode
    public let unreadable: Int
}

public enum DiskTree {
    public static let threshold: UInt64 = 1_000_000

    /// Read-only. Stays on one volume and never follows symlinks.
    public static func scan(
        _ path: String, threshold: UInt64 = threshold,
        progress: @escaping @Sendable (UInt64) -> Void = { _ in }
    ) async -> DiskScan? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        var children: [DiskNode] = []
        var remainder: UInt64 = 0
        var unreadable = 0
        var total: UInt64 = 0
        var rootInfo = stat()
        guard lstat(path, &rootInfo) == 0 else { return nil }
        let device = rootInfo.st_dev

        await withTaskGroup(of: (DiskNode?, UInt64, Int).self) { group in
            var iterator = names.makeIterator()
            func addNext() {
                guard let name = iterator.next() else { return }
                let child = path == "/" ? "/" + name : path + "/" + name
                group.addTask {
                    var info = stat()
                    guard lstat(child, &info) == 0, info.st_dev == device else { return (nil, 0, 0) }
                    return subtree(child, threshold: threshold)
                }
            }
            for _ in 0..<3 { addNext() }
            for await (node, bytes, errors) in group {
                if let node { children.append(node) } else { remainder += bytes }
                total += bytes
                unreadable += errors
                progress(total)
                addNext()
            }
        }
        if Task.isCancelled { return nil }
        return DiskScan(
            root: DiskNode(path: path, bytes: total, isDirectory: true, children: children, remainder: remainder),
            unreadable: unreadable)
    }

    private struct Frame {
        var bytes: UInt64
        var remainder: UInt64 = 0
        var children: [DiskNode] = []
        var byCategory = [UInt64](repeating: 0, count: FileCategory.allCases.count)
    }

    static func subtree(_ path: String, threshold: UInt64) -> (DiskNode?, UInt64, Int) {
        guard let raw = strdup(path) else { return (nil, 0, 1) }
        defer { free(raw) }
        var argv: [UnsafeMutablePointer<CChar>?] = [raw, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return (nil, 0, 1) }
        defer { fts_close(stream) }

        var frames: [Frame] = []
        var seen: Set<UInt64> = []
        var errors = 0
        var result: (DiskNode?, UInt64) = (nil, 0)

        func finish(_ entry: UnsafeMutablePointer<FTSENT>, _ bytes: UInt64, _ frame: Frame?) {
            let path = String(cString: entry.pointee.fts_path)
            var totals = frame?.byCategory ?? []
            let category: FileCategory
            if frame != nil {
                let largest = totals.indices.max { totals[$0] < totals[$1] } ?? 0
                category = totals[largest] > 0 ? FileCategory(rawValue: largest)! : .other
            } else {
                category = .of(path)
                totals = [UInt64](repeating: 0, count: FileCategory.allCases.count)
                totals[category.rawValue] = bytes
            }
            let node = bytes < threshold ? nil : DiskNode(
                path: path, bytes: bytes, isDirectory: frame != nil, children: frame?.children ?? [],
                remainder: frame?.remainder ?? 0, category: category)
            guard !frames.isEmpty else {
                result = (node, bytes)
                return
            }
            for index in totals.indices { frames[frames.count - 1].byCategory[index] += totals[index] }
            frames[frames.count - 1].bytes += bytes
            if let node {
                frames[frames.count - 1].children.append(node)
            } else {
                frames[frames.count - 1].remainder += bytes
            }
        }

        while let entry = fts_read(stream), !Task.isCancelled {
            let info = entry.pointee.fts_statp?.pointee
            let own = UInt64(max(0, info?.st_blocks ?? 0)) * 512
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                frames.append(Frame(bytes: own, remainder: own))
            case FTS_DNR:
                // Reported in place of the closing FTS_DP visit.
                errors += 1
                if let frame = frames.popLast() { finish(entry, frame.bytes, frame) }
            case FTS_DP:
                if let frame = frames.popLast() { finish(entry, frame.bytes, frame) }
            case FTS_ERR, FTS_NS:
                errors += 1
            default:
                if let info, info.st_nlink > 1, !seen.insert(info.st_ino).inserted { continue }
                finish(entry, own, nil)
            }
        }
        return (result.0, result.1, errors)
    }
}

public enum Treemap {
    /// Squarified layout (Bruls, Huizing, van Wijk). `values` must be sorted, largest first.
    public static func layout(_ values: [Double], in bounds: CGRect) -> [CGRect] {
        let total = values.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else {
            return values.map { _ in .zero }
        }
        let scale = Double(bounds.width * bounds.height) / total
        let areas = values.map { $0 * scale }
        var rects: [CGRect] = []
        rects.reserveCapacity(values.count)
        var free = bounds
        var start = 0

        func worst(_ sum: Double, _ largest: Double, _ smallest: Double, _ side: Double) -> Double {
            guard sum > 0, smallest > 0 else { return .infinity }
            return max(side * side * largest / (sum * sum), sum * sum / (side * side * smallest))
        }

        while start < areas.count {
            let side = Double(min(free.width, free.height))
            var end = start + 1
            var sum = areas[start]
            while end < areas.count,
                  worst(sum + areas[end], areas[start], areas[end], side)
                    <= worst(sum, areas[start], areas[end - 1], side) {
                sum += areas[end]
                end += 1
            }
            let thickness = side > 0 ? sum / side : 0
            var offset = 0.0
            let vertical = free.width >= free.height
            for area in areas[start..<end] {
                let length = thickness > 0 ? area / thickness : 0
                rects.append(vertical
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                    : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness))
                offset += length
            }
            if vertical {
                free = CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
            } else {
                free = CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
            }
            start = end
        }
        return rects
    }
}
