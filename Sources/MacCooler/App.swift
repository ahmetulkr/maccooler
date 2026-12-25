import AppKit
import MacCoolerCore
import SwiftUI

@main
struct MacCoolerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: Model

    init() {
        let model = Model()
        _model = State(initialValue: model)
        #if DEBUG
        if Demo.output != nil { Demo.fill(model); return }
        #endif
        model.start()
    }

    var body: some Scene {
        Window("Mac Cooler", id: "main") {
            RootView().environment(model).frame(minWidth: 820, minHeight: 560)
        }
        .defaultSize(width: 1020, height: 720)

        MenuBarExtra {
            MenuPanel().environment(model)
        } label: {
            Image(systemName: model.memory.isBottlenecked ? "memorychip.fill" : "memorychip")
                .accessibilityLabel("Mac Cooler")
        }
        .menuBarExtraStyle(.window)
    }
}

enum Section: String, CaseIterable, Identifiable {
    case overview, performance, memory, cleanup, apps, files, map, system, battery, automation
    var id: Self { self }
    var title: String {
        switch self {
        case .overview: L("Genel Bakış")
        case .performance: L("Performans")
        case .memory: L("Bellek")
        case .cleanup: L("Temizlik")
        case .apps: L("Uygulamalar")
        case .files: L("Büyük Dosyalar")
        case .map: L("Disk Haritası")
        case .system: L("Sistem Alanı")
        case .battery: L("Pil")
        case .automation: L("Otomatik")
        }
    }
    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .performance: "waveform.path.ecg"
        case .memory: "memorychip"
        case .cleanup: "sparkles"
        case .apps: "square.stack.3d.up"
        case .files: "doc.text.magnifyingglass"
        case .map: "square.grid.3x3.square"
        case .system: "internaldrive"
        case .battery: "battery.75percent"
        case .automation: "clock.arrow.2.circlepath"
        }
    }
}

struct RootView: View {
    @Environment(Model.self) private var model
    @AppStorage("section") private var section: Section = .overview

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Section.allCases, selection: Binding(get: { section }, set: { section = $0 ?? section })) {
                Label($0.title, systemImage: $0.icon)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            switch section {
            case .overview: OverviewPage(section: $section)
            case .performance: PerformancePage()
            case .memory: MemoryPage()
            case .cleanup: CleanupPage()
            case .apps: AppsPage()
            case .files: FilesPage()
            case .map: MapPage()
            case .system: SystemPage()
            case .battery: BatteryPage()
            case .automation: AutomationPage()
            }
        }
        .alert("Mac Cooler", isPresented: Binding(
            get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button(L("Tamam")) {}
        } message: { Text(model.notice ?? "") }
    }
}

struct MenuPanel: View {
    @Environment(Model.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            row(L("Bellek"), model.memory.used, model.memory.total, \.memorySize)
            row(L("Disk"), model.storage.capacity - min(model.storage.free, model.storage.capacity),
                model.storage.capacity, \.size)
            LabeledContent(L("Swap"), value: model.memory.swapUsed.memorySize).monospacedDigit()
            if let battery = model.battery {
                LabeledContent(L("Pil"), value: percent(battery.charge)).monospacedDigit()
            }
            Divider()
            HStack {
                Button(L("Mac Cooler'ı Aç")) {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button(L("Çık")) { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private func row(_ name: String, _ used: UInt64, _ total: UInt64, _ format: KeyPath<UInt64, String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent(name, value: "\(used[keyPath: format]) / \(total[keyPath: format])").monospacedDigit()
            ProgressView(value: total == 0 ? 0 : Double(used) / Double(total)).tint(Palette.blue)
        }
    }
}
