import AppKit
import MacCoolerCore
import Observation

@MainActor @Observable
final class AppsStore {
    var apps: [InstalledApp] = []
    var orphans: [Leftover] = []
    var selectedOrphans: Set<String> = []
    var isLoading = false
    var hasLoaded = false
    var isRemoving = false
    var report: RemovalReport?

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let ids = Model.runningBundleIDs()
        let (found, orphans) = await Task.detached(priority: .userInitiated) {
            let tool = Uninstaller()
            let all = tool.apps()
            async let orphans = tool.orphans(among: all, usage: .current(bundleIDs: ids))
            var measured: [InstalledApp] = []
            await withTaskGroup(of: InstalledApp.self) { group in
                var iterator = all.filter(tool.canRemove).makeIterator()
                func addNext() {
                    guard let app = iterator.next() else { return }
                    group.addTask { tool.measure(app) }
                }
                for _ in 0..<4 { addNext() }
                for await app in group { measured.append(app); addNext() }
            }
            return (measured, await orphans)
        }.value
        apps = found
        self.orphans = orphans
        selectedOrphans = []
        hasLoaded = true
    }

    func leftovers(of app: InstalledApp) async -> [Leftover] {
        await Task.detached(priority: .userInitiated) {
            let tool = Uninstaller()
            return tool.leftovers(of: app, among: tool.apps())
        }.value
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty
    }

    func remove(_ app: InstalledApp, with chosen: Set<String>) async {
        await perform { Uninstaller().remove(app, with: chosen, usage: $0) }
    }

    func removeOrphans() async {
        let chosen = selectedOrphans
        await perform { Uninstaller().removeOrphans(chosen, usage: $0) }
    }

    private func perform(_ work: @escaping @Sendable (UsageIndex) -> RemovalReport) async {
        guard !isRemoving else { return }
        isRemoving = true
        let ids = Model.runningBundleIDs()
        let result = await Task.detached(priority: .userInitiated) { work(.current(bundleIDs: ids)) }.value
        apps.removeAll { result.removed.contains($0.path) }
        orphans.removeAll { result.removed.contains($0.path) }
        selectedOrphans.subtract(result.removed)
        report = result
        isRemoving = false
    }
}

@MainActor @Observable
final class FilesStore {
    var scan = LargeFileScan()
    var models: [LocalModel] = []
    var selected: Set<String> = []
    var selectedModels: Set<String> = []
    var visited: Int?
    var hasScanned = false
    var isRemoving = false
    var report: RemovalReport?
    @ObservationIgnored private var task: Task<Void, Never>?

    var selectedCount: Int { selected.count + selectedModels.count }
    var selectedBytes: UInt64 {
        var sizes: [String: UInt64] = [:]
        for file in scan.files + scan.duplicates.flatMap(\.files) { sizes[file.path] = file.bytes }
        return selected.reduce(0) { $0 + (sizes[$1] ?? 0) }
            + models.filter { selectedModels.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    func start() {
        guard visited == nil, !isRemoving else { return }
        visited = 0
        task = Task {
            let worker = Task.detached(priority: .userInitiated) {
                let scan = LargeFileFinder().scan { count in
                    Task { @MainActor in
                        guard let current = self.visited else { return }
                        self.visited = max(current, count)
                    }
                }
                return (scan, LocalModels().find())
            }
            let (scan, models) = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            visited = nil
            guard !Task.isCancelled else { return }
            self.scan = scan
            self.models = models
            selected = []
            selectedModels = []
            hasScanned = true
        }
    }

    func cancel() { task?.cancel() }

    /// Marks every copy but the oldest.
    func selectCopies() {
        for group in scan.duplicates {
            selected.remove(group.files[0].path)
            selected.formUnion(group.files.dropFirst().map(\.path))
        }
    }

    /// One copy of each group always stays.
    func canSelect(_ file: LargeFile, in group: DuplicateGroup) -> Bool {
        selected.contains(file.path) || group.files.contains { $0.path != file.path && !selected.contains($0.path) }
    }

    func remove() async {
        guard !isRemoving, selectedCount > 0 else { return }
        isRemoving = true
        let (files, ids, scan, running) = (selected, selectedModels, scan, Model.runningBundleIDs())
        let result = await Task.detached(priority: .userInitiated) {
            let usage = UsageIndex.current(bundleIDs: running)
            var report = LargeFileFinder().remove(files, from: scan, usage: usage)
            let other = LocalModels().remove(ids, usage: usage)
            report.trashed += other.trashed
            report.removed.formUnion(other.removed)
            report.failures += other.failures
            return report
        }.value
        self.scan.files.removeAll { result.removed.contains($0.path) }
        self.scan.duplicates = scan.duplicates.compactMap { group in
            let left = group.files.filter { !result.removed.contains($0.path) }
            return left.count > 1 ? DuplicateGroup(files: left) : nil
        }
        models.removeAll { $0.paths.contains(where: result.removed.contains) }
        selected = []
        selectedModels = []
        report = result
        isRemoving = false
    }
}
