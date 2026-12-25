import AppKit
import MacCoolerCore
import Observation

@MainActor @Observable
final class Model {
    var memory = MemorySnapshot.read()
    var apps: [AppUsage] = []
    var storage = StorageOverview()
    var items: [CleanupItem] = []
    var selected: Set<String> = []
    var largeAreas: [LargeArea] = []
    var scanProgress: Double?
    var hasScanned = false
    var canReadTrash = true
    var isCleaning = false
    var isMeasuringAreas = false
    var breakdown: StorageBreakdown?
    var breakdownProgress: UInt64?
    var report: CleanupReport?
    var notice: String?
    var battery = BatteryReading.read()
    var batteryHealth: BatteryHealth?
    let pilot = AutoPilot()
    let performance = PerformanceMonitor()
    let appsStore = AppsStore()
    let filesStore = FilesStore()
    /// Without Full Disk Access other apps' containers are left alone.
    var canReadLibrary: Bool { CleanupPolicy().canReadTrash }
    var skipsTrash: Bool { UserDefaults.standard.bool(forKey: AutoKey.skipTrash) }
    /// Set only for README screenshots, so real readings never replace the made-up ones.
    @ObservationIgnored var isDemo = false

    /// Folders from the scanned root down to the one on screen.
    var treePath: [DiskNode] = []
    var treeProgress: UInt64 = 0
    var treeUnreadable = 0
    var isScanningTree = false

    @ObservationIgnored private var started = false
    @ObservationIgnored private var storageRead = Date.distantPast
    @ObservationIgnored private var treeTask: Task<Void, Never>?

    var headless: AppUsage? { apps.first(where: \.isHeadless) }
    var selectedItems: [CleanupItem] { items.filter { selected.contains($0.id) && !$0.inUse } }
    var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + $1.bytes } }
    var safeBytes: UInt64 {
        items.filter { $0.isSafe && !$0.inUse }.reduce(0) { $0 + $1.bytes }
    }
    var uptimeDays: Int { Int(Date.now.timeIntervalSince(memory.bootDate) / 86_400) }

    func start() {
        guard !started else { return }
        started = true
        Task {
            while !Task.isCancelled {
                await refreshMemory()
                await pilot.tick(self)
                // Sample slowly while no window is open: the app itself should cost nothing.
                let visible = NSApp?.windows.contains { $0.isVisible && $0.canBecomeMain } ?? false
                if Date.now.timeIntervalSince(storageRead) >= (visible ? 60 : 600) { await refreshStorage() }
                try? await Task.sleep(for: .seconds(visible ? 4 : 30))
            }
        }
    }

    func refreshMemory() async {
        let (memory, apps) = await Task.detached(priority: .utility) {
            (MemorySnapshot.read(), ProcessTable.group(ProcessTable.snapshot()))
        }.value
        self.memory = memory
        self.apps = apps
        battery = BatteryReading.read()
    }

    func refreshStorage() async {
        guard !isDemo else { return }
        storageRead = .now
        storage = await Task.detached(priority: .utility) { StorageOverview.read() }.value
    }

    func scan() async {
        guard scanProgress == nil, !isCleaning else { return }
        scanProgress = 0
        let ids = Self.runningBundleIDs()
        let found = await Task.detached(priority: .userInitiated) { [weak self] in
            let model = self
            let usage = UsageIndex.current(bundleIDs: ids)
            return await Cleaner().scan(usage: usage) { value in
                Task { @MainActor in
                    guard let model, let current = model.scanProgress else { return }
                    model.scanProgress = max(current, value)
                }
            }
        }.value
        items = found
        selected = Set(found.filter { $0.isSafe && !$0.inUse }.map(\.id))
        canReadTrash = CleanupPolicy().canReadTrash
        scanProgress = nil
        hasScanned = true
    }

    func cleanSelected() async {
        let targets = selectedItems
        guard !targets.isEmpty, !isCleaning else { return }
        isCleaning = true
        let ids = Self.runningBundleIDs(), skipTrash = skipsTrash
        let result = await Task.detached(priority: .userInitiated) {
            Cleaner().clean(targets, usage: UsageIndex.current(bundleIDs: ids), skipTrash: skipTrash)
        }.value
        items.removeAll { result.removed.contains($0.id) }
        selected.subtract(result.removed)
        report = result
        isCleaning = false
        await refreshStorage()
    }

    /// Used by automation. Nil when a manual scan or cleanup is under way.
    func cleanSafeItems() async -> CleanupReport? {
        guard scanProgress == nil, !isCleaning else { return nil }
        isCleaning = true
        defer { isCleaning = false }
        let ids = Self.runningBundleIDs(), skipTrash = skipsTrash
        let result = await Task.detached(priority: .utility) {
            let cleaner = Cleaner()
            let found = await cleaner.scan(usage: .current(bundleIDs: ids), safeOnly: true)
            let targets = found.filter { $0.isSafe && !$0.inUse }
            return cleaner.clean(targets, usage: .current(bundleIDs: ids), skipTrash: skipTrash)
        }.value
        items.removeAll { result.removed.contains($0.id) }
        selected.subtract(result.removed)
        await refreshStorage()
        return result
    }

    func refreshBatteryHealth() async {
        guard !isDemo else { return }
        batteryHealth = await Task.detached(priority: .utility) { BatteryHealth.read() }.value
    }

    func measureAreas() async {
        guard !isMeasuringAreas else { return }
        isMeasuringAreas = true
        largeAreas = await Task.detached(priority: .utility) { await LargeArea.measureAll() }.value
        isMeasuringAreas = false
    }

    func measureBreakdown() async {
        guard breakdownProgress == nil else { return }
        breakdownProgress = 0
        let result = await Task.detached(priority: .userInitiated) { [weak self] in
            let model = self
            return await StorageBreakdown.measure { bytes in
                Task { @MainActor in
                    guard let model, let current = model.breakdownProgress else { return }
                    model.breakdownProgress = max(current, bytes)
                }
            }
        }.value
        breakdownProgress = nil
        if let result { breakdown = result }
        await refreshStorage()
    }

    func scanTree(_ path: String) {
        cancelTree()
        treePath = []
        treeProgress = 0
        isScanningTree = true
        treeTask = Task { [weak self] in
            let model = self
            let worker = Task.detached(priority: .userInitiated) {
                await DiskTree.scan(path) { bytes in
                    Task { @MainActor in
                        guard let model else { return }
                        model.treeProgress = max(model.treeProgress, bytes)
                    }
                }
            }
            let scan = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let model else { return }
            model.isScanningTree = false
            guard let scan else { return }
            model.treePath = [scan.root]
            model.treeUnreadable = scan.unreadable
        }
    }

    func cancelTree() {
        treeTask?.cancel()
        treeTask = nil
        isScanningTree = false
    }

    // MARK: Apps

    /// The instances of an app that can be asked to quit normally.
    func quittable(_ usage: AppUsage) -> [NSRunningApplication] {
        guard !usage.isHeadless, usage.appPath != nil else { return [] }
        return usage.pids.compactMap { NSRunningApplication(processIdentifier: $0) }.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != getpid()
                && $0.bundleIdentifier != "com.apple.finder"
        }
    }

    /// macOS's own background parts. Apps such as Safari or Mail, which the user can quit, are not included.
    func isSystem(_ usage: AppUsage) -> Bool {
        usage.records.allSatisfy(ProcessTable.isSystem) && quittable(usage).isEmpty
    }

    func quit(_ usage: AppUsage) {
        // A normal quit request: the app can still ask to save open work.
        let accepted = quittable(usage).map { $0.terminate() }
        if !accepted.contains(true) { notice = L("\(usage.name) kapatma isteğini kabul etmedi.") }
        Task { try? await Task.sleep(for: .seconds(2)); await refreshMemory() }
    }

    /// Background processes with no normal quit; macOS's own are left out.
    func stoppable(_ usage: AppUsage) -> [ProcessRecord] {
        guard !usage.isHeadless, quittable(usage).isEmpty else { return [] }
        return usage.records.filter { !ProcessTable.isProtected($0) }
            .sorted { $0.footprint > $1.footprint }
    }

    func stop(_ records: [ProcessRecord]) {
        // SIGTERM lets a process clean up, but it cannot ask about unsaved work.
        let sent = records.filter(ProcessTable.terminate)
        let refused = records.filter { !sent.map(\.pid).contains($0.pid) && ProcessTable.isSame($0) }
        Task {
            try? await Task.sleep(for: .seconds(2))
            let alive = refused.count + sent.filter(ProcessTable.isSame).count
            if alive > 0 { notice = L("\(alive) süreç kapatma isteğine rağmen hâlâ çalışıyor.") }
            await refreshMemory()
        }
    }

    func closeHeadless() {
        guard let roots = headless?.headlessRoots else { return }
        let closed = roots.filter(ProcessTable.terminateHeadless).count
        notice = L("\(closed)/\(roots.count) gizli tarayıcıya kapatma isteği gönderildi.")
        Task { try? await Task.sleep(for: .seconds(2)); await refreshMemory() }
    }

    static func runningBundleIDs() -> [String] {
        NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
    }

    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func openTrash() {
        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash"))
    }

    static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}

extension UInt64 {
    var size: String {
        Int64(clamping: self).formatted(.byteCount(style: .file).locale(appLocale))
    }
    var memorySize: String {
        Int64(clamping: self).formatted(.byteCount(style: .memory).locale(appLocale))
    }
}
