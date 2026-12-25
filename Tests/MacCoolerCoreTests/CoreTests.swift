import Foundation
import Testing
@testable import MacCoolerCore

/// A throwaway home folder. No test touches the real one.
private final class Sandbox {
    let home: String
    let policy: CleanupPolicy
    /// Stands in for the real Trash, so tests never put anything there.
    let remover: Remover
    var cleaner: Cleaner { Cleaner(policy: policy, remover: remover) }
    init() throws {
        let raw = NSTemporaryDirectory() + "maccooler-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: raw + "/home", withIntermediateDirectories: true)
        let root = CleanupPolicy.canonical(raw)!
        home = root + "/home"
        policy = CleanupPolicy(home: home, tempSessions: root + "/sessions")
        let bin = root + "/trashed"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        remover = Remover { try FileManager.default.moveItem(atPath: $0, toPath: bin + "/" + UUID().uuidString) }
    }
    deinit { try? FileManager.default.removeItem(atPath: (home as NSString).deletingLastPathComponent) }

    @discardableResult
    func file(_ path: String, age days: Double = 0, size: Int = 2_000_000) throws -> String {
        let full = path.hasPrefix("/") ? path : home + "/" + path
        let folder = (full as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: size).write(to: URL(fileURLWithPath: full))
        let date = Date.now.addingTimeInterval(-days * 86_400)
        for item in [full, folder] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item)
        }
        return full
    }
    var trashedCount: Int {
        let bin = (home as NSString).deletingLastPathComponent + "/trashed"
        return (try? FileManager.default.contentsOfDirectory(atPath: bin).count) ?? -1
    }
    @discardableResult
    func app(_ name: String, _ id: String) throws -> String {
        let path = home + "/Applications/\(name).app"
        try file(path + "/Contents/data")
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
        try info.write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
        return path
    }
    func uninstaller(known: Set<String> = []) -> Uninstaller {
        Uninstaller(home: home, appFolders: [home + "/Applications"], remover: remover) { known.contains($0) }
    }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home + "/" + path) }
    func item(_ kind: CleanupKind, _ path: String) -> CleanupItem {
        CleanupItem(kind: kind, path: path.hasPrefix("/") ? path : home + "/" + path, title: path)
    }
}

private let idle = UsageIndex(names: [], paths: [])

@Test func policyRejectsAnythingOutsideTheAllowlist() throws {
    let box = try Sandbox()
    try box.file("Documents/tez.pdf")
    try box.file("Library/Caches/com.apple.foo/x")
    try box.file("Library/Caches/app/x")
    #expect(box.policy.allows(box.item(.appCache, "Library/Caches/app")))
    #expect(!box.policy.allows(box.item(.appCache, "Library/Caches/com.apple.foo")))
    #expect(!box.policy.allows(box.item(.appCache, "Library/Caches")))
    #expect(!box.policy.allows(box.item(.appCache, "Library/Caches/../../Documents")))
    #expect(!box.policy.allows(box.item(.appCache, "Library/Caches/..")))
    for kind in CleanupKind.allCases {
        #expect(!box.policy.allows(box.item(kind, "Documents")))
        #expect(!box.policy.allows(box.item(kind, box.home)))
        #expect(!box.policy.allows(box.item(kind, "/")))
        #expect(!box.policy.allows(box.item(kind, "/System")))
    }
}

@Test func symlinksAreNeverCleaned() throws {
    let box = try Sandbox()
    try box.file("Documents/keep.txt")
    try box.file("Library/Caches/real/x")
    try FileManager.default.createSymbolicLink(
        atPath: box.home + "/Library/Caches/link", withDestinationPath: box.home + "/Documents")
    try FileManager.default.createSymbolicLink(
        atPath: box.home + "/Library/Logs", withDestinationPath: box.home + "/Documents")
    #expect(!box.policy.allows(box.item(.appCache, "Library/Caches/link")))
    #expect(!box.policy.allows(box.item(.log, "Library/Logs/keep.txt")))
    let report = box.cleaner.clean([box.item(.appCache, "Library/Caches/link")], usage: idle)
    #expect(report.removed.isEmpty && report.failures.count == 1)
    #expect(box.exists("Documents/keep.txt"))
}

@Test func buildOutputNeedsItsProjectMarker() throws {
    let box = try Sandbox()
    try box.file("Developer/web/node_modules/a/index.js")
    try box.file("Developer/web/package.json", size: 10)
    try box.file("Developer/photos/build/holiday.jpg")
    try box.file("Documents/web/node_modules/a.js")
    try box.file("Documents/web/package.json", size: 10)
    let paths = box.policy.candidates().filter { $0.kind == .buildOutput }.map(\.path)
    #expect(paths == [box.home + "/Developer/web/node_modules"])
    #expect(!box.policy.allows(box.item(.buildOutput, "Developer/photos/build")))
}

@Test func scanAndCleanRemoveOnlyWhatIsSelected() async throws {
    let box = try Sandbox()
    try box.file("Library/Caches/old.app/data")
    try box.file("Library/Caches/busy.app/data")
    try box.file("Library/Logs/old/a.log", age: 30)
    try box.file("Library/Logs/new/a.log")
    let usage = UsageIndex(names: ["busy.app"], paths: [])
    let cleaner = box.cleaner
    let items = await cleaner.scan(usage: usage) { _ in }
    #expect(Set(items.map(\.title)) == ["old.app", "busy.app", "old"])
    #expect(items.first { $0.title == "busy.app" }?.inUse == true)
    let report = cleaner.clean(items, usage: usage)
    #expect(report.removed.count == 2 && report.failures.count == 1)
    #expect(!box.exists("Library/Caches/old.app"))
    #expect(box.exists("Library/Caches/busy.app"))
    #expect(box.exists("Library/Logs/new/a.log"))
}

@Test func sessionsInUseOrRecentlyTouchedSurvive() async throws {
    let box = try Sandbox()
    let sessions = box.policy.tempSessions
    try box.file(sessions + "/1/x", age: 10)
    try box.file(sessions + "/2/x", age: 10)
    try box.file(sessions + "/3/x")
    let usage = UsageIndex(names: [], paths: ["--user-data-dir=\(sessions)/2/profile"])
    let items = await box.cleaner.scan(usage: usage) { _ in }
    #expect(Set(items.map(\.title)) == ["1", "2"])
    #expect(items.first { $0.title == "2" }?.inUse == true)

    try box.file(sessions + "/1/y")
    let report = box.cleaner.clean(items, usage: usage)
    #expect(report.removed.isEmpty && report.failures.count == 2)
}

@Test func emptyingTrashSparesFilesAddedAfterTheScan() throws {
    let box = try Sandbox()
    try box.file(".Trash/old.zip")
    let trash = try #require(box.policy.candidates().first { $0.kind == .trash })
    try box.file(".Trash/later.zip")
    _ = box.cleaner.clean([trash], usage: idle)
    #expect(!box.exists(".Trash/old.zip"))
    #expect(box.exists(".Trash/later.zip"))
}

@Test func twoNewestVersionsAreKept() throws {
    let box = try Sandbox()
    for (name, age) in [("1", 30.0), ("2", 20.0), ("3", 10.0)] {
        try box.file(".local/share/claude/versions/\(name)", age: age)
    }
    #expect(box.policy.oldVersions(in: box.home + "/.local/share/claude/versions")
        .map { ($0 as NSString).lastPathComponent } == ["1"])
}

@Test func hardLinksCountOnceAndSymlinksAreNotFollowed() throws {
    let box = try Sandbox()
    let file = try box.file("m/a", size: 4_000_000)
    try FileManager.default.linkItem(atPath: file, toPath: box.home + "/m/b")
    try box.file("other/big", size: 9_000_000)
    try FileManager.default.createSymbolicLink(
        atPath: box.home + "/m/link", withDestinationPath: box.home + "/other")
    let bytes = Disk.measure(box.home + "/m").bytes
    #expect(bytes >= 4_000_000 && bytes < 5_000_000)
}

@Test func headlessBrowsersAreSeparatedFromTheRealOne() {
    let app = "/Applications/Google Chrome.app/Contents/"
    func process(_ pid: pid_t, _ parent: pid_t, _ path: String) -> ProcessRecord {
        ProcessRecord(pid: pid, parent: parent, path: app + path, footprint: 10, started: .now)
    }
    let groups = ProcessTable.group([
        process(10, 1, "MacOS/Google Chrome"), process(11, 10, "Frameworks/Helper.app/Contents/MacOS/Helper"),
        process(20, 1, "MacOS/Google Chrome"), process(21, 20, "Frameworks/Helper.app/Contents/MacOS/Helper"),
    ]) { $0 == 20 ? ["chrome", "--headless=new"] : ["chrome"] }
    #expect(groups.count == 2)
    let hidden = groups.first(where: \.isHeadless)
    #expect(Set(hidden?.pids ?? []) == [20, 21])
    #expect(hidden?.headlessRoots.map(\.pid) == [20])
    #expect(Set(groups.first { !$0.isHeadless }?.pids ?? []) == [10, 11])
}

@Test func argumentParsingStopsBeforeTheEnvironment() {
    let bytes = Array("/bin/x\0\0\0x\0--flag\0SECRET=1\0".utf8)
    #expect(ProcessTable.parseArguments(bytes[...], count: 2) == ["x", "--flag"])
}

@Test func terminateRefusesOrdinaryProcesses() throws {
    let me = try #require(ProcessTable.record(for: getpid()))
    #expect(!ProcessTable.terminateHeadless(me))
}

@Test func liveReadingsAreSane() {
    let memory = MemorySnapshot.read()
    #expect(memory.used > 0 && memory.used < memory.total)
    #expect(Disk.freeSpace() > 0)
    #expect(StorageOverview.read().volumes.contains { $0.role == "Data" && $0.used > 0 })
}

@Test func chromeCloneCountsAsTheInstalledApp() {
    let clone = "/private/var/folders/x/X/com.google.Chrome.code_sign_clone/code_sign_clone.M4HvWW/Google Chrome.app.bundle/Contents/MacOS/Google Chrome"
    let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
    let groups = ProcessTable.group([
        ProcessRecord(pid: 20, parent: 1, path: clone, footprint: 1, started: .now),
        ProcessRecord(pid: 21, parent: 20, path: helper, footprint: 1, started: .now),
    ]) { _ in ["chrome", "--headless"] }
    #expect(groups.count == 1 && groups[0].pids.count == 2)
}

@Test func cachesOfRunningAppsAreInUse() {
    let usage = UsageIndex(names: ["Codex (Renderer)", "Orca", "com.spotify.client"], paths: [])
    func used(_ name: String) -> Bool {
        usage.isUsing(CleanupItem(kind: .appCache, path: "/h/Library/Caches/" + name, title: name))
    }
    #expect(used("Codex") && used("com.openai.codex") && used("com.stablyai.orca") && used("com.spotify.client"))
    #expect(!used("electron") && !used("GeoServices"))
}

@Test func diskTreeTotalsMatchAndSmallFilesFold() async throws {
    let box = try Sandbox()
    try box.file("a/big.mp4", size: 5_000_000)
    try box.file("a/tiny", size: 10_000)
    try box.file("b/deep/x.zip", size: 3_000_000)
    try FileManager.default.createSymbolicLink(atPath: box.home + "/loop", withDestinationPath: box.home)
    let root = try #require(await DiskTree.scan(box.home)).root
    #expect(root.children.map(\.name) == ["a", "b"])
    #expect(root.bytes == root.children.reduce(root.remainder) { $0 + $1.bytes })
    let a = root.children[0]
    #expect(a.children.map(\.name) == ["big.mp4"] && a.remainder >= 10_000)
    #expect(a.bytes == Disk.measure(a.path).bytes)
    #expect(a.category == .media && root.children[1].category == .archive)
}

@Test func unreadableFoldersAreCountedWithoutBreakingTheTree() async throws {
    let box = try Sandbox()
    try box.file("p/locked/x")
    try box.file("p/open/y")
    let locked = box.home + "/p/locked"
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
    let scan = try #require(await DiskTree.scan(box.home))
    #expect(scan.unreadable == 1)
    #expect(scan.root.children.first?.name == "p")
    #expect(scan.root.children.first?.children.map(\.name) == ["open"])
}

@Test func treemapFillsItsBoundsWithoutOverlap() {
    let bounds = CGRect(x: 10, y: 20, width: 600, height: 380)
    let values: [Double] = [50, 30, 10, 5, 3, 1, 1, 0]
    let rects = Treemap.layout(values, in: bounds)
    #expect(rects.count == values.count)
    for (value, rect) in zip(values, rects) {
        #expect(abs(rect.width * rect.height - value / 100 * 600 * 380) < 0.01)
        #expect(bounds.insetBy(dx: -0.01, dy: -0.01).contains(rect) || value == 0)
    }
    for i in rects.indices { for j in rects.indices where j > i {
        let overlap = rects[i].intersection(rects[j])
        #expect(overlap.isNull || overlap.width * overlap.height < 0.01)
    } }
    #expect(Treemap.layout([], in: bounds).isEmpty)
}

@Test func batteryValuesAreParsed() throws {
    let reading = try #require(BatteryReading.parse([
        "CurrentCapacity": 88, "MaxCapacity": 100, "CycleCount": 323, "DesignCycleCount9C": 1000,
        "Voltage": 12149, "Amperage": NSNumber(value: UInt64(bitPattern: -574)), "TimeRemaining": 65535,
    ]))
    #expect(reading.charge == 88 && reading.cycles == 323)
    #expect(abs(reading.watts + 6.97) < 0.01)
    #expect(reading.minutesLeft == nil && reading.temperature == nil)
    #expect(BatteryReading.parse(["BatteryInstalled": false]) == nil)
    for text in ["86%", "%86"] {
        let json = #"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"\#(text)"}}]}"#
        #expect(BatteryHealth.parse(Data(json.utf8)) == BatteryHealth(maximumCapacity: 86, isNormal: true))
    }
    #expect(BatteryHealth.parse(Data()) == BatteryHealth())
}

@Test func batteryAdviceMatchesTheSituation() {
    var battery = BatteryReading()
    battery.charge = 100
    battery.isPluggedIn = true
    func levels(_ capacity: Int) -> [Advice.Level] {
        BatteryAdvisor.advice(battery, health: .init(maximumCapacity: capacity, isNormal: true),
                              lowPowerMode: false, memoryBottleneck: false).map(\.level)
    }
    #expect(levels(86) == [.good, .info])
    #expect(levels(75) == [.warning, .info])
}

@Test func automationTimingRules() {
    let now = Date.now
    #expect(Automation.isCleanupDue(last: nil, everyDays: 7, now: now))
    #expect(!Automation.isCleanupDue(last: now.addingTimeInterval(-6 * 86_400), everyDays: 7, now: now))
    #expect(Automation.isCleanupDue(last: now.addingTimeInterval(-7 * 86_400), everyDays: 7, now: now))

    var gate = AlertGate(sustain: 300, cooldown: 7200)
    let steps: [(TimeInterval, Bool, Bool)] = [
        (0, true, false), (299, true, false), (300, true, true), (400, true, false),
        (500, false, false), (7600, true, false), (7900, true, true),
    ]
    for (time, active, expected) in steps {
        #expect(gate.update(active: active, now: now.addingTimeInterval(time)) == expected)
    }

    func root(_ hours: Double) -> ProcessRecord {
        ProcessRecord(pid: 1, parent: 1, path: "/x", footprint: 0, started: now.addingTimeInterval(-hours * 3600))
    }
    #expect(Automation.staleHeadless([root(1), root(13)], now: now).count == 1)
}

@Test func automaticScanOnlySeesSafeItems() async throws {
    let box = try Sandbox()
    try box.file("Library/Caches/app/x")
    try box.file(".Trash/x.zip")
    try box.file("Developer/web/package.json", size: 10)
    try box.file("Developer/web/node_modules/a.js")
    try box.file(box.policy.tempSessions + "/1/x", age: 10)
    let items = await box.cleaner.scan(usage: idle, safeOnly: true)
    #expect(items.map(\.kind) == [.appCache])
}

@Test func systemProcessesAreProtected() {
    func record(_ path: String, pid: pid_t = 99_999) -> ProcessRecord {
        ProcessRecord(pid: pid, parent: 1, path: path, footprint: 0, started: .now)
    }
    #expect(ProcessTable.isProtected(record("/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow")))
    #expect(ProcessTable.isProtected(record("/usr/libexec/secd")))
    #expect(ProcessTable.isProtected(record("/opt/x", pid: getpid())))
    #expect(!ProcessTable.isProtected(record("/usr/local/bin/node")))
    #expect(!ProcessTable.isProtected(record("/opt/homebrew/bin/node")))
}

@Test func terminateStopsOnlyTheListedProcess() throws {
    // A copy outside /bin, because system paths are protected.
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("sleep-\(UUID().uuidString)")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: copy)
    defer { try? FileManager.default.removeItem(at: copy) }
    let child = Process()
    child.executableURL = copy
    child.arguments = ["60"]
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let real = try #require(ProcessTable.record(for: child.processIdentifier))
    let reused = ProcessRecord(pid: real.pid, parent: real.parent, path: real.path, footprint: 0,
                               started: real.started.addingTimeInterval(-60))
    #expect(!ProcessTable.terminate(reused))
    #expect(child.isRunning)
    #expect(ProcessTable.terminate(real))
    child.waitUntilExit()
    #expect(child.terminationReason == .uncaughtSignal)
}

@Test func onlyMacOSPartsCountAsSystem() {
    func isSystem(_ path: String) -> Bool {
        ProcessTable.isSystem(ProcessRecord(pid: 99_999, parent: 1, path: path, footprint: 0, started: .now))
    }
    #expect(isSystem("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"))
    #expect(!isSystem("/Applications/Deskflow.app/Contents/MacOS/Deskflow"))
    #expect(!isSystem("/usr/local/bin/node"))
}

@Test func breakdownAddsUpToTheVolume() {
    func node(_ path: String, _ bytes: UInt64, _ children: [DiskNode] = []) -> DiskNode {
        DiskNode(path: path, bytes: bytes, isDirectory: true, children: children)
    }
    let root = node("/d", 1_000, [
        node("/d/Users", 600, [node("/d/Users/me", 550)]), node("/d/Applications", 300), node("/d/x", 60),
    ])
    let scan = DiskScan(root: root, unreadable: 2)
    let result = StorageBreakdown(scan: scan, used: 1_200, minimum: 100)
    #expect(result.folders.map(\.name) == ["me", "Applications"])
    #expect(result.folders.reduce(result.small + result.unaccounted) { $0 + $1.bytes } == result.used)
    #expect(result.unaccounted == 200)
    #expect(StorageBreakdown(scan: scan, used: 900, minimum: 100).unaccounted == 0)
}

@Test func translationsCoverTheSameTexts() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Localization")
    func table(_ language: String) throws -> [String: String] {
        let data = try Data(contentsOf: root.appendingPathComponent("\(language).lproj/Localizable.strings"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }
    func placeholders(_ text: String) -> [String] {
        text.matches(of: #/%(?:\d\$)?(@|lld)/#).map { String($0.1) }.sorted()
    }
    let source = try table("tr")
    let languages = try FileManager.default.contentsOfDirectory(atPath: root.path)
        .filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
    #expect(languages.count >= 5)
    for language in languages {
        let translated = try table(language)
        #expect(Set(translated.keys) == Set(source.keys), "\(language)")
        for (key, value) in translated {
            #expect(!value.isEmpty && placeholders(key) == placeholders(value), "\(language): \(key)")
        }
    }
}

@Test func loadAndRatesSurviveCounterResets() {
    typealias Sampler = PerformanceSampler
    #expect(Sampler.load(.init(busy: 10, idle: 10), .init(busy: 40, idle: 20)) == 0.75)
    // The 32-bit counter wrapped around.
    #expect(Sampler.load(.init(busy: .max, idle: 0), .init(busy: 4, idle: 5)) == 0.5)
    #expect(Sampler.load(.init(busy: 1, idle: 1), .init(busy: 1, idle: 1)) == 0)
    let old: [UInt64: Sampler.Transfer] = [1: .init(incoming: 100, outgoing: 50), 2: .init(incoming: 900, outgoing: 0)]
    let new: [UInt64: Sampler.Transfer] = [
        1: .init(incoming: 300, outgoing: 150), 2: .init(incoming: 5, outgoing: 0), 3: .init(incoming: 9_999, outgoing: 9_999)]
    let rate = Sampler.rate(old, new, 2)
    #expect(rate.incoming == 100 && rate.outgoing == 50)
}

@Test func onlyPlausibleProcessorSensorsCount() {
    #expect(TemperatureSensors.hottest([-21.9, 0, 76.5, 72, 300]) == 76.5)
    #expect(TemperatureSensors.hottest([-21.9]) == nil)
    #expect(TemperatureSensors.isProcessor("PMU tdie1") && TemperatureSensors.isProcessor("pACC MTR Temp Sensor2"))
    #expect(!TemperatureSensors.isProcessor("gas gauge battery") && !TemperatureSensors.isProcessor("NAND CH0 temp"))
}

@Test func liveSampleIsSane() async throws {
    let sampler = PerformanceSampler()
    #expect(await sampler.sample() == nil)
    try await Task.sleep(for: .milliseconds(400))
    let sample = try #require(await sampler.sample())
    #expect(sample.cores.count == ProcessInfo.processInfo.processorCount)
    #expect((0...1).contains(sample.cpu) && (0...1).contains(sample.gpu ?? 0))
    #expect(sample.memoryUsed > 0 && sample.memoryUsed <= sample.memoryTotal)
}

// MARK: Wider cleanup

@Test func cleaningGoesToTheTrashUnlessAskedOtherwise() throws {
    let box = try Sandbox()
    try box.file("Library/Caches/one/x")
    try box.file("Library/Caches/two/x")
    try box.file(".gradle/caches/x")
    var report = box.cleaner.clean([box.item(.appCache, "Library/Caches/one")], usage: idle)
    #expect(report.trashed == 0 && report.removed.count == 1 && box.trashedCount == 1)
    report = box.cleaner.clean([box.item(.appCache, "Library/Caches/two")], usage: idle, skipTrash: true)
    #expect(report.removed.count == 1 && box.trashedCount == 1)
    // A costly item still goes to the Trash.
    let gradle = try #require(box.policy.candidates().first { $0.title == "Gradle" })
    #expect(!gradle.isSafe)
    _ = box.cleaner.clean([gradle], usage: idle, skipTrash: true)
    #expect(box.trashedCount == 2 && !box.exists(".gradle/caches"))
}

@Test func accountsAndSecurityAgentsAreNeverOffered() throws {
    let box = try Sandbox()
    for name in ["com.1password.1password", "Bitwarden", "com.crowdstrike.falcon", "CloudKit", "PassKit"] {
        try box.file("Library/Caches/\(name)/x")
        try box.file("Library/Containers/\(name)/Data/Library/Caches/x/y")
    }
    #expect(box.policy.candidates().isEmpty)
}

@Test func onlyNamedFoldersInsideAppsAreOffered() throws {
    let box = try Sandbox()
    let support = "Library/Application Support/"
    try box.file(support + "Chat/Cache/x")
    try box.file(support + "Chat/Code Cache/x")
    try box.file(support + "Chat/Local Storage/x")
    try box.file(support + "Notes/Cache/x")
    try box.file("Library/Containers/com.foo.app/Data/Library/Caches/tmp/x")
    try box.file("Library/Containers/com.foo.app/Data/Documents/keep")
    try box.file("Library/Containers/com.apple.Safari/Data/Library/Caches/tmp/x")
    let titles = Set(box.policy.candidates().map(\.title))
    #expect(titles == ["Chat / Cache", "Chat / Code Cache", "com.foo.app / tmp"])
    #expect(!box.policy.allows(box.item(.appInternal, support + "Chat/Local Storage")))
    #expect(!box.policy.allows(box.item(.appInternal, "Library/Containers/com.foo.app/Data/Documents")))
    let item = try #require(box.policy.candidates().first { $0.title == "Chat / Cache" })
    #expect(UsageIndex(names: ["chat"], paths: []).isUsing(item))
    #expect(UsageIndex(names: [], paths: ["--user-data-dir=\(box.home)/\(support)Chat"]).isUsing(item))
    #expect(!idle.isUsing(item))
}

@Test func dotNetOutputNeedsAProjectFile() throws {
    let box = try Sandbox()
    try box.file("Developer/api/bin/x.dll")
    try box.file("Developer/api/obj/x.dll")
    try box.file("Developer/api/Api.csproj", size: 10)
    try box.file("Developer/scripts/bin/run")
    #expect(box.policy.candidates().map(\.title) == ["api / bin", "api / obj"])
    #expect(!box.policy.allows(box.item(.buildOutput, "Developer/scripts/bin")))
}

@Test func automaticCleaningSkipsCostlyItemsAndDownloads() throws {
    let box = try Sandbox()
    try box.file("Library/Caches/ms-playwright/x")
    try box.file("Library/Caches/plain/x")
    try box.file(".npm/_cacache/x")
    try box.file(".m2/repository/x")
    try box.file("Downloads/old.dmg", age: 60)
    let safe = box.policy.candidates(safeOnly: true)
    #expect(Set(safe.map(\.title)) == ["plain", "npm"] && safe.allSatisfy(\.isSafe))
}

@Test func onlyOldInstallersAreOffered() async throws {
    let box = try Sandbox()
    try box.file("Downloads/old.dmg", age: 60)
    try box.file("Downloads/new.dmg")
    try box.file("Downloads/thesis.zip", age: 60)
    #expect(await box.cleaner.scan(usage: idle).map(\.title) == ["old.dmg"])
}

@Test func catalogEntriesAreHomeRelativeAndDistinct() {
    for entry in Catalog.entries {
        #expect(!entry.path.hasPrefix("/") && !entry.path.contains("..") && entry.path.contains("/"))
        #expect(!entry.note.isEmpty)
    }
    #expect(Catalog.byPath.count == Catalog.entries.count)
}

// MARK: Uninstaller

@Test func uninstallTakesOnlyTheAppsOwnFiles() throws {
    let box = try Sandbox()
    let path = try box.app("Foo", "com.acme.foo")
    try box.app("Foo Pro", "com.acme.foo.pro")
    for file in ["Preferences/com.acme.foo.plist", "Caches/com.acme.foo/x", "Containers/com.acme.foo.helper/x",
                 "Application Support/Foo/x", "Preferences/com.acme.foo.pro.plist", "Caches/com.acme.foobar/x",
                 "Application Support/Other/x"] {
        try box.file("Library/" + file)
    }
    let tool = box.uninstaller()
    let app = try #require(tool.apps().first { $0.path == path })
    let found = tool.leftovers(of: app, among: tool.apps())
    #expect(Set(found.filter(\.isExact).map { ($0.path as NSString).lastPathComponent })
        == ["com.acme.foo.plist", "com.acme.foo", "com.acme.foo.helper"])
    #expect(found.filter { !$0.isExact }.map(\.path) == [box.home + "/Library/Application Support/Foo"])

    // A path the rules did not find is ignored even when asked for.
    let chosen = Set(found.filter(\.isExact).map(\.path) + [box.home + "/Library/Application Support/Other"])
    let report = tool.remove(app, with: chosen, usage: idle)
    #expect(report.removed.count == 4 && report.failures.isEmpty)
    #expect(box.exists("Library/Application Support/Other") && box.exists("Library/Application Support/Foo"))
    #expect(box.exists("Library/Preferences/com.acme.foo.pro.plist") && box.exists("Applications/Foo Pro.app"))
}

@Test func appsThatCannotGoKeepTheirFiles() throws {
    let box = try Sandbox()
    let path = try box.app("Foo", "com.acme.foo")
    try box.app("Safari", "com.apple.Safari")
    try box.file("Library/Caches/com.acme.foo/x")
    struct Refused: Error {}
    let tool = Uninstaller(home: box.home, appFolders: [box.home + "/Applications"],
                           remover: Remover { _ in throw Refused() }) { _ in false }
    let app = try #require(tool.apps().first { $0.path == path })
    let chosen: Set = [box.home + "/Library/Caches/com.acme.foo"]
    #expect(tool.remove(app, with: chosen, usage: idle).removed.isEmpty)
    #expect(box.uninstaller().remove(app, with: chosen, usage: UsageIndex(names: [], paths: [path + "/Contents/MacOS/Foo"])).removed.isEmpty)
    #expect(box.exists("Library/Caches/com.acme.foo/x") && box.exists("Applications/Foo.app"))
    let safari = try #require(tool.apps().first { $0.name == "Safari" })
    #expect(!tool.canRemove(safari))
    #expect(!Uninstaller.isBundleID("../../Documents") && !Uninstaller.isBundleID("a/b.c"))
}

@Test func appsInstalledByAnAdministratorGoThroughFinder() throws {
    let box = try Sandbox()
    let path = try box.app("Foo", "com.acme.foo")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
    struct Asked: LocalizedError { var errorDescription: String? { "Asked" } }
    struct Direct: Error {}
    let tool = Uninstaller(home: box.home, appFolders: [box.home + "/Applications"],
                           remover: Remover(trashAsAdmin: { _ in throw Asked() }) { _ in throw Direct() }) { _ in false }
    let app = try #require(tool.apps().first)
    #expect(app.needsAdmin)
    let report = tool.remove(app, with: [], usage: idle)
    #expect(report.failures.first?.reason.contains("Asked") == true && box.exists("Applications/Foo.app"))
}

@Test func orphansNeedAnUnknownVendor() throws {
    let box = try Sandbox()
    try box.app("Foo", "com.acme.foo")
    for name in ["com.gone.app", "com.acme.other", "com.elsewhere.tool.helper", "com.apple.thing", "com.1password.x", "org.swift.swiftpm", "notes.txt"] {
        try box.file("Library/Caches/\(name)/x")
    }
    let tool = box.uninstaller(known: ["com.elsewhere.tool"])
    #expect(tool.orphans(among: tool.apps(), usage: idle).map(\.owner) == ["com.gone.app"])
    let busy = UsageIndex(names: ["com.gone.app"], paths: [])
    #expect(tool.orphans(among: tool.apps(), usage: busy).isEmpty)
}

// MARK: Large files

@Test func duplicatesMatchByContentAndOneCopyStays() throws {
    let box = try Sandbox()
    try box.file("Movies/a.mov", age: 9, size: 6_000_000)
    try box.file("Downloads/b.mov", size: 6_000_000)
    // Same length, same start and end, different middle.
    let other = try box.file("Downloads/c.mov", size: 6_000_000)
    let handle = try #require(FileHandle(forWritingAtPath: other))
    try handle.seek(toOffset: 3_000_000)
    try handle.write(contentsOf: Data([9]))
    try handle.close()
    try box.file("Library/d.mov", size: 6_000_000)
    try box.file("Developer/app/f.mov", size: 6_000_000)
    try box.file("tool/.git/HEAD", size: 1)
    try box.file("tool/deep/g.mov", size: 6_000_000)
    try box.file("Pictures/Photos.photoslibrary/e.mov", size: 6_000_000)

    let finder = LargeFileFinder(home: box.home, remover: box.remover)
    let scan = finder.scan()
    #expect(scan.duplicates.map { $0.files.map(\.name) } == [["a.mov", "b.mov"]])
    let report = finder.remove(Set(scan.duplicates[0].files.map(\.path)), from: scan, usage: idle)
    #expect(report.removed.count == 1 && report.failures.count == 1)
    #expect(box.exists("Movies/a.mov") != box.exists("Downloads/b.mov"))
}

@Test func filesChangedAfterTheScanStay() throws {
    let box = try Sandbox()
    let path = try box.file("Movies/a.mov", size: 101_000_000)
    let finder = LargeFileFinder(home: box.home, remover: box.remover)
    let scan = finder.scan()
    #expect(scan.files.map(\.path) == [path])
    try box.file("Movies/a.mov", size: 102_000_000)
    #expect(finder.remove([path], from: scan, usage: idle).removed.isEmpty && box.exists("Movies/a.mov"))
    #expect(finder.remove([box.home], from: scan, usage: idle).removed.isEmpty)
}

@Test func sharedModelBlobsSurvive() throws {
    let box = try Sandbox()
    let root = box.home + "/.ollama/models"
    func blob(_ digit: String) throws -> String {
        let hash = String(repeating: digit, count: 64)
        try box.file(root + "/blobs/sha256-" + hash)
        return "sha256:" + hash
    }
    let (a, b, shared) = (try blob("a"), try blob("b"), try blob("c"))
    for (name, own) in [("one", a), ("two", b)] {
        let path = try box.file(root + "/manifests/registry/library/\(name)/latest", size: 1)
        try Data(#"{"config":{"digest":"\#(own)"},"layers":[{"digest":"\#(shared)"}]}"#.utf8).write(to: URL(fileURLWithPath: path))
    }
    let tool = LocalModels(home: box.home, remover: box.remover)
    let models = tool.find()
    #expect(Set(models.map(\.name)) == ["one:latest", "two:latest"])
    let one = try #require(models.first { $0.name == "one:latest" })
    #expect(tool.remove([one.id], usage: idle).removed.count == 2)
    #expect(tool.find().map(\.paths.count) == [3])
    #expect(box.exists(".ollama/models/blobs/sha256-" + String(repeating: "c", count: 64)))
}
