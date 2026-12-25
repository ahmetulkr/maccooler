#if DEBUG
import AppKit
@testable import MacCoolerCore
import SwiftUI

/// Made-up data for the README screenshots; see scripts/screenshots.sh. Not part of release builds.
@MainActor
enum Demo {
    static let output = ProcessInfo.processInfo.environment["MACCOOLER_SHOT"]

    static func fill(_ model: Model) {
        let gb: UInt64 = 1_000_000_000, mb: UInt64 = 1_048_576
        model.isDemo = true

        var memory = MemorySnapshot()
        memory.total = 16 * 1024 * mb
        memory.app = 6_900 * mb
        memory.wired = 2_100 * mb
        memory.compressed = 3_300 * mb
        memory.cached = 3_400 * mb
        memory.free = memory.total - memory.used - memory.cached
        memory.swapUsed = 5_200 * mb
        memory.bootDate = .now.addingTimeInterval(-17 * 86_400)
        model.memory = memory

        var pid: pid_t = 900_000
        func processes(_ path: String, _ sizes: [UInt64]) -> [ProcessRecord] {
            sizes.map { size in
                pid += 1
                return ProcessRecord(pid: pid, parent: 1, path: path, footprint: size * mb, started: .now)
            }
        }
        let records = processes("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [900, 640, 410, 380])
            + processes("/Applications/Xcode.app/Contents/MacOS/Xcode", [1_480])
            + processes("/opt/homebrew/bin/node", [520, 310, 140])
            + processes("/opt/homebrew/bin/postgres", [96, 60, 42])
            + processes("/usr/local/bin/esbuild", [87])
            + processes("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", [64, 210, 180, 150])
        model.apps = ProcessTable.group(records, arguments: { _ in [] })

        var storage = StorageOverview()
        storage.capacity = 494 * gb
        storage.free = 38 * gb
        storage.preparedUpdate = true
        storage.volumes = [("Data", 412), ("System", 14), ("Preboot", 19), ("Recovery", 3), ("VM", 8)].map {
            Volume(id: $0.0, name: $0.0, role: $0.0, used: $0.1 * gb)
        }
        model.storage = storage

        func item(_ kind: CleanupKind, _ title: String, _ megabytes: UInt64) -> CleanupItem {
            var item = CleanupItem(kind: kind, path: "/demo/\(kind.rawValue)/\(title)", title: title)
            item.bytes = megabytes * 1_000_000
            return item
        }
        model.items = [
            item(.appCache, "Tarayıcı", 2_840), item(.appCache, "Müzik", 910), item(.packageCache, "npm", 3_120),
            item(.packageCache, "Gradle", 4_450), item(.log, "Eski günlükler", 260),
            item(.buildOutput, "web/node_modules", 1_730), item(.buildOutput, "api/target", 5_900),
            item(.tempSession, "Oturum 1", 1_400), item(.oldVersion, "Claude Code", 620),
        ]
        model.items += [
            CleanupItem(Catalog.byPath["Library/Developer/Xcode/DerivedData"]!, home: "/demo"),
            CleanupItem(Catalog.byPath["go/pkg/mod"]!, home: "/demo"),
        ].map { var item = $0; item.bytes = item.isSafe ? 7_300_000_000 : 2_150_000_000; return item }
        model.items += [item(.appInternal, "Chat / Code Cache", 640), item(.installer, "Installer.dmg", 1_260)]
        model.selected = Set(model.items.filter(\.isSafe).map(\.id))
        model.hasScanned = true

        func app(_ name: String, _ icon: String, _ megabytes: UInt64, _ days: Double) -> InstalledApp {
            var app = InstalledApp(path: "/System/Applications/\(icon).app", name: name, bundleID: "demo." + name, version: "2.1")
            app.bytes = megabytes * 1_000_000
            app.lastUsed = .now.addingTimeInterval(-days * 86_400)
            return app
        }
        // Made-up names with icons every Mac has.
        model.appsStore.apps = [
            app("Board Games", "Chess", 940, 212), app("Route Planner", "Maps", 2_310, 9),
            app("Song Studio", "Music", 1_120, 1), app("Radio Box", "Podcasts", 760, 64),
            app("Chart Desk", "Stocks", 410, 131), app("Page Reader", "Books", 580, 38),
        ]
        let left: [(String, UInt64)] = [("Containers/com.example.editor", 1_480), ("Caches/com.example.player", 320),
                                   ("HTTPStorages/com.example.player", 12)]
        model.appsStore.orphans = left.map {
            var item = Leftover(path: "/demo/Library/" + $0.0, owner: "", isExact: true)
            item.bytes = $0.1 * 1_000_000
            return item
        }
        model.appsStore.hasLoaded = true

        func large(_ path: String, _ gigabytes: Double, _ days: Double) -> LargeFile {
            LargeFile(path: NSHomeDirectory() + "/" + path, bytes: UInt64(gigabytes * 1e9),
                      modified: .now.addingTimeInterval(-days * 86_400), length: 0, inode: 0)
        }
        let copies = [large("Movies/holiday.mp4", 3.8, 400), large("Downloads/holiday copy.mp4", 3.8, 90)]
        model.filesStore.scan.files = [
            large("Movies/concert.mov", 24, 510), large("Downloads/backup.tar", 14.2, 320),
            large("Documents/project-export.zip", 6.1, 140), copies[0], copies[1],
            large("Downloads/ubuntu.iso", 3.1, 260), large("Desktop/recording.mov", 1.4, 75),
        ]
        model.filesStore.scan.duplicates = [DuplicateGroup(files: copies)]
        model.filesStore.models = [LocalModel(name: "llama:8b", source: "Ollama", paths: ["/demo"], bytes: 4_900_000_000)]
        model.filesStore.selected = [copies[1].path]
        model.filesStore.hasScanned = true

        func file(_ path: String, _ gigabytes: Double) -> DiskNode {
            DiskNode(path: path, bytes: UInt64(gigabytes * 1e9), isDirectory: false, category: .of(path))
        }
        func folder(_ path: String, _ children: [DiskNode], rest: Double = 0) -> DiskNode {
            let remainder = UInt64(rest * 1e9)
            return DiskNode(path: path, bytes: children.reduce(remainder) { $0 + $1.bytes }, isDirectory: true,
                            children: children, remainder: remainder, category: children.first?.category ?? .other)
        }
        func home(_ root: String) -> DiskNode {
            folder(root, [
                folder(root + "/Movies", [
                    file(root + "/Movies/holiday.mp4", 38), file(root + "/Movies/concert.mov", 24),
                    file(root + "/Movies/keynote.mp4", 11), file(root + "/Movies/clip.mov", 6)], rest: 2),
                folder(root + "/Developer", [
                    folder(root + "/Developer/web", [file(root + "/Developer/web/app.js", 9), file(root + "/Developer/web/map.json", 5)], rest: 1),
                    folder(root + "/Developer/api", [file(root + "/Developer/api/server.o", 12), file(root + "/Developer/api/lib.a", 7)], rest: 1),
                    folder(root + "/Developer/mobile", [file(root + "/Developer/mobile/app.dart", 8), file(root + "/Developer/mobile/release.apk", 4)])], rest: 1),
                folder(root + "/Library", [
                    file(root + "/Library/simulator.img", 21), file(root + "/Library/sdk.jar", 13), file(root + "/Library/index.db", 9)], rest: 6),
                folder(root + "/Downloads", [
                    file(root + "/Downloads/installer.dmg", 14), file(root + "/Downloads/archive.zip", 9), file(root + "/Downloads/backup.tar", 6)], rest: 1),
                folder(root + "/Pictures", [file(root + "/Pictures/album.heic", 16), file(root + "/Pictures/scan.tiff", 5)], rest: 2),
            ], rest: 3)
        }
        model.treePath = [home("/Users/demo")]
        let root = folder(StorageBreakdown.dataVolume, [
            folder(StorageBreakdown.dataVolume + "/Users", [home(StorageBreakdown.dataVolume + NSHomeDirectory())]),
            file(StorageBreakdown.dataVolume + "/Applications", 61), file(StorageBreakdown.dataVolume + "/Library", 32),
            file(StorageBreakdown.dataVolume + "/usr", 18), file(StorageBreakdown.dataVolume + "/opt", 9),
            folder(StorageBreakdown.dataVolume + "/private", [file(StorageBreakdown.dataVolume + "/private/var", 12)]),
        ], rest: 1.4)
        model.breakdown = StorageBreakdown(scan: DiskScan(root: root, unreadable: 0), used: 412 * gb)

        model.performance.samples = (0...60).map { second in
            let t = Double(second)
            func wave(_ base: Double, _ size: Double, _ speed: Double) -> Double {
                base + size * (sin(t * speed) * 0.6 + sin(t * speed * 2.7 + 1) * 0.4)
            }
            var sample = PerformanceSample()
            sample.date = .now.addingTimeInterval(t - 60)
            sample.cores = (0..<8).map { min(1, max(0.02, wave($0 < 4 ? 0.55 : 0.32, 0.3, 0.17 + Double($0) * 0.05))) }
            sample.cpu = sample.cores.reduce(0, +) / 8
            sample.gpu = max(0, wave(0.3, 0.2, 0.21))
            sample.memoryUsed = memory.used + UInt64(max(0, wave(200, 180, 0.08))) * mb
            sample.memoryTotal = memory.total
            sample.temperature = wave(68, 9, 0.09)
            sample.diskRead = max(0, wave(42e6, 40e6, 0.4))
            sample.diskWrite = max(0, wave(18e6, 17e6, 0.31))
            sample.networkIn = max(0, wave(6e6, 5e6, 0.35))
            sample.networkOut = max(0, wave(1.2e6, 1e6, 0.5))
            return sample
        }

        var battery = BatteryReading()
        battery.charge = 76
        battery.cycles = 214
        battery.temperature = 31
        battery.watts = -8.4
        battery.minutesLeft = 412
        model.battery = battery
        model.batteryHealth = BatteryHealth(maximumCapacity: 93, isNormal: true)
    }

    /// Captures only this app's own window, then quits.
    static func capture(to path: String) {
        let dark = ProcessInfo.processInfo.environment["MACCOOLER_DARK"] == "1"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard let window = NSApp.windows.first(where: \.canBecomeMain) else { exit(1) }
            window.setFrame(NSRect(x: 80, y: 60, width: 1_060, height: 760), display: true)
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1.5))
            guard CGPreflightScreenCaptureAccess() else {
                FileHandle.standardError.write(Data("Ekran kaydı izni yok\n".utf8))
                exit(2)
            }
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            tool.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
            try? tool.run()
            tool.waitUntilExit()
            exit(tool.terminationStatus)
        }
    }
}
#endif
