import MacCoolerCore
import SwiftUI

struct OverviewPage: View {
    @Environment(Model.self) private var model
    @Binding var section: Section

    private var freeShare: Double {
        model.storage.capacity == 0 ? 1 : Double(model.storage.free) / Double(model.storage.capacity)
    }

    var body: some View {
        Page(title: "Genel Bakış", subtitle: "Bu Mac'i şu anda neyin yavaşlattığı ve ne yapılabileceği.") {
            HStack(alignment: .top, spacing: 18) {
                Card {
                    figure("Kullanılan swap", model.memory.swapUsed.memorySize,
                           "\(model.memory.total.memorySize) RAM yetmeyince SSD'ye taşan bellek")
                }
                Card {
                    figure("Boş disk alanı", model.storage.capacity == 0 ? "–" : model.storage.free.size,
                           "Toplam \(model.storage.capacity.size)")
                }
            }
            Card(title: "Bulgular") {
                if model.memory.isBottlenecked {
                    Finding(icon: "exclamationmark.triangle.fill", tint: .orange, title: "Bellek darboğazı var",
                            text: "macOS belleği SSD'ye taşıyor. Çok bellek tutan uygulamaları kapatmak en etkili çözüm.") {
                        Button("Belleği İncele") { section = .memory }
                    }
                } else {
                    Finding(icon: "checkmark.circle.fill", tint: .green, title: "Bellek rahat",
                            text: "Swap kullanımı düşük, bellek baskısı normal.") { EmptyView() }
                }
                if let hidden = model.headless {
                    Divider()
                    Finding(icon: "eye.slash.fill", tint: .orange,
                            title: "\(hidden.headlessRoots.count) gizli tarayıcı açık",
                            text: "\(hidden.name) arka planda penceresiz çalışıyor, \(hidden.footprint.memorySize) bellek tutuyor. Dock'tan \(hidden.name) açılmasını da engelleyebilir.") {
                        Button("İncele") { section = .memory }
                    }
                }
                if model.storage.capacity > 0, freeShare < 0.10 {
                    Divider()
                    Finding(icon: "exclamationmark.triangle.fill", tint: .orange, title: "Disk neredeyse dolu",
                            text: "Boş alan %\(Int(freeShare * 100)). Swap ve güncellemeler için yer kalmıyor.") {
                        Button("Temizliğe Git") { section = .cleanup }
                    }
                }
                if model.storage.preparedUpdate {
                    Divider()
                    Finding(icon: "arrow.down.circle.fill", tint: .blue, title: "Hazırlanmış macOS güncellemesi var",
                            text: "İndirilen dosyalar sistem alanında bekliyor.") {
                        Button("Ayrıntılar") { section = .system }
                    }
                }
                if model.uptimeDays >= 14 {
                    Divider()
                    Finding(icon: "clock.fill", tint: .blue, title: "\(model.uptimeDays) gündür yeniden başlatılmadı",
                            text: "Yeniden başlatmak swap'ı ve takılı kalan süreçleri temizler.") { EmptyView() }
                }
            }
        }
    }

    private func figure(_ title: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(value).font(.system(size: 34, weight: .semibold, design: .rounded))
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Lists what each background process is running, since names like "node" say little.
private struct StopSheet: View {
    struct Row: Identifiable {
        let record: ProcessRecord
        let command: String
        let folder: String?
        var id: pid_t { record.pid }
    }

    let usage: AppUsage
    @Environment(Model.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(usage.name) süreçlerini kapat").font(.headline)
            Text("Arka plan süreçleri sormadan kapanır; kaydedilmemiş iş kaybolabilir. Bazılarını açan uygulama yeniden başlatabilir.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(rows) { row in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.command).lineLimit(2).truncationMode(.middle).help(row.command)
                                Text(detail(row)).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text(row.record.footprint.memorySize).monospacedDigit()
                            Button("Kapat") {
                                model.stop([row.record])
                                rows.removeAll { $0.id == row.id }
                                if rows.isEmpty { dismiss() }
                            }
                            .accessibilityLabel("\(row.command) sürecini kapat")
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Spacer()
                Button("Vazgeç", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Hepsini Kapat", role: .destructive) {
                    model.stop(rows.map(\.record))
                    dismiss()
                }
                .disabled(rows.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 580)
        .onAppear {
            rows = model.stoppable(usage).map { record in
                let arguments = ProcessTable.arguments(of: record.pid).dropFirst().joined(separator: " ")
                return Row(record: record, command: arguments.isEmpty ? usage.name : arguments,
                           folder: ProcessTable.workingDirectory(of: record.pid))
            }
        }
    }

    private func detail(_ row: Row) -> String {
        let folder = row.folder.map { ($0 as NSString).abbreviatingWithTildeInPath }
        return ["PID \(row.record.pid)", folder].compactMap { $0 }.joined(separator: " · ")
    }
}

struct MemoryPage: View {
    @Environment(Model.self) private var model
    @State private var quitting: AppUsage?
    @State private var stopping: AppUsage?
    @State private var confirmHeadless = false

    var body: some View {
        let memory = model.memory
        Page(title: "Bellek", subtitle: memory.isBottlenecked
             ? "Bellek yetmiyor: \(memory.swapUsed.memorySize) SSD'ye taşmış durumda."
             : "Bellek şu anda yeterli.") {
            Card(title: "\(memory.total.memorySize) belleğin \(memory.used.memorySize) kadarı kullanılıyor") {
                SegmentedUsage(segments: [
                    .init(name: "Uygulamalar", bytes: memory.app, color: Palette.blue, note: "Sıkıştırılmadan duran uygulama verisi"),
                    .init(name: "Sistem", bytes: memory.wired, color: Palette.orange, note: "macOS çekirdeği, boşaltılamaz"),
                    .init(name: "Sıkıştırılmış", bytes: memory.compressed, color: Palette.aqua, note: "Yer açmak için sıkıştırılan veri"),
                    .init(name: "Önbellek", bytes: memory.cached, color: Palette.yellow, note: "Gerekince kendiliğinden boşalır"),
                    .init(name: "Boş", bytes: memory.free, color: Palette.empty),
                ], format: \.memorySize)
            }
            if let hidden = model.headless {
                Card {
                    Finding(icon: "eye.slash.fill", tint: .orange,
                            title: "\(hidden.headlessRoots.count) gizli \(hidden.name)",
                            text: "Otomasyon araçlarının açtığı penceresiz tarayıcılar. Toplam \(hidden.footprint.memorySize). En eskisi: \(oldest(hidden)).") {
                        Button("Kapat…") { confirmHeadless = true }
                    }
                }
            }
            Card(title: "En çok bellek kullananlar") {
                let visible = model.apps.filter { !$0.isHeadless }
                let system = visible.filter(model.isSystem)
                let top = visible.filter { !model.isSystem($0) }.prefix(12)
                let largest = max(1, top.first?.footprint ?? 1)
                ForEach(Array(top)) { app in
                    HStack(spacing: 12) {
                        AppIcon(path: app.appPath)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(app.name).lineLimit(1)
                                if app.pids.count > 1 {
                                    Text("\(app.pids.count) süreç").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(app.footprint.memorySize).monospacedDigit()
                            }
                            Capsule().fill(Palette.empty).frame(height: 4).overlay(alignment: .leading) {
                                GeometryReader { proxy in
                                    Capsule().fill(Palette.blue)
                                        .frame(width: proxy.size.width * Double(app.footprint) / Double(largest))
                                }
                            }
                            .accessibilityHidden(true)
                        }
                        let quits = !model.quittable(app).isEmpty
                        let closable = quits || !model.stoppable(app).isEmpty
                        Button(quits ? "Kapat" : "Kapat…") {
                            if quits { quitting = app } else { stopping = app }
                        }
                        .opacity(closable ? 1 : 0)
                        .disabled(!closable)
                        .accessibilityHidden(!closable)
                        .accessibilityLabel("\(app.name) uygulamasını kapat")
                    }
                }
                if !system.isEmpty {
                    Divider()
                    HStack {
                        Label("Sistem", systemImage: "gearshape")
                        Text("\(system.reduce(0) { $0 + $1.pids.count }) süreç, gizli")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(system.reduce(UInt64(0)) { $0 + $1.footprint }.memorySize).monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
                }
                Text("Sıkıştırılan ve swap'a taşan bellek dahildir. Diğer kullanıcılara ait süreçler listelenmez. macOS'in kendi süreçleri Sistem altında toplanır.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("\(quitting?.name ?? "") kapatılsın mı?", isPresented: Binding(
            get: { quitting != nil }, set: { if !$0 { quitting = nil } }), presenting: quitting) { app in
            Button("Kapat") { model.quit(app) }
            Button("Vazgeç", role: .cancel) {}
        } message: { _ in Text("Normal kapatma isteği gönderilir. Kaydedilmemiş iş varsa uygulama sorar.") }
        .sheet(item: $stopping) { StopSheet(usage: $0) }
        .confirmationDialog("Gizli tarayıcılar kapatılsın mı?", isPresented: $confirmHeadless) {
            Button("Hepsini Kapat", role: .destructive) { model.closeHeadless() }
            Button("Vazgeç", role: .cancel) {}
        } message: { Text("Bunları kullanan bir otomasyon ya da yapay zekâ aracı çalışıyorsa işi yarıda kalır. Normal tarayıcı pencerelerin etkilenmez.") }
    }

    private func oldest(_ app: AppUsage) -> String {
        guard let date = app.headlessRoots.map(\.started).min() else { return "–" }
        return date.formatted(.relative(presentation: .named).locale(Locale(identifier: "tr_TR")))
    }
}

extension CleanupKind {
    var title: String {
        switch self {
        case .appCache: "Uygulama önbellekleri"
        case .packageCache: "Paket yöneticisi önbellekleri"
        case .log: "Eski günlükler"
        case .buildOutput: "Proje derleme çıktıları"
        case .tempSession: "Eski Claude Code oturum dosyaları"
        case .oldVersion: "Eski araç sürümleri"
        case .trash: "Çöp Kutusu"
        }
    }
    var note: String {
        switch self {
        case .appCache: "Uygulamalar gerektiğinde yeniden oluşturur."
        case .packageCache: "Paketler gerektiğinde yeniden indirilir."
        case .log: "7 günden uzun süredir değişmeyen kayıtlar."
        case .buildOutput: "Yeniden derlemek ya da yüklemek zaman alır. build klasöründe hazır APK/IPA olabilir."
        case .tempSession: "3 gündür değişmeyen geçici klasörler. İçinde saklamak istediğin çıktı olabilir."
        case .oldVersion: "En yeni iki sürüm dışında kalanlar."
        case .trash: "Kalıcı olarak silinir, geri alınamaz."
        }
    }
}

struct CleanupPage: View {
    @Environment(Model.self) private var model
    @State private var confirming = false

    var body: some View {
        Page(title: "Temizlik", subtitle: "Tarama hiçbir şey silmez. Neyin gideceğini sen seçersin.") {
            if let progress = model.scanProgress {
                Card {
                    ProgressView(value: progress) { Text("Klasörler ölçülüyor") }
                }
            } else if !model.hasScanned {
                ContentUnavailableView {
                    Label("Henüz taranmadı", systemImage: "sparkles")
                } description: {
                    Text("Önbellek, günlük, derleme çıktısı ve eski geçici dosyalar aranır.")
                } actions: {
                    Button("Taramayı Başlat") { Task { await model.scan() } }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
                .frame(maxWidth: .infinity, minHeight: 340)
            } else {
                if let report = model.report { reportCard(report) }
                if model.items.isEmpty {
                    ContentUnavailableView("Temizlenecek bir şey kalmadı", systemImage: "checkmark.circle")
                }
                group("Güvenle silinebilir", kinds: CleanupKind.allCases.filter(\.isSafe))
                group("Gözden geçir", kinds: CleanupKind.allCases.filter { !$0.isSafe })
                if !model.canReadTrash {
                    Card {
                        Finding(icon: "lock.fill", tint: .blue, title: "Çöp Kutusu okunamadı",
                                text: "Boyutunu görmek ve buradan boşaltmak için Mac Cooler'a Tam Disk Erişimi ver, sonra uygulamayı yeniden aç.") {
                            Button("Ayarları Aç") {
                                Model.openSettings("com.apple.preference.security?Privacy_AllFiles")
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.hasScanned, model.scanProgress == nil { actionBar }
        }
        .confirmationDialog("\(model.selectedBytes.size) temizlensin mi?", isPresented: $confirming) {
            Button("Temizle", role: .destructive) { Task { await model.cleanSelected() } }
            Button("Vazgeç", role: .cancel) {}
        } message: { Text(confirmation) }
    }

    private var confirmation: String {
        let permanent = model.selectedItems.filter { $0.kind.deletesPermanently }.reduce(0) { $0 + $1.bytes }
        let trashed = model.selectedBytes - permanent
        var parts: [String] = []
        if permanent > 0 { parts.append("\(permanent.size) kalıcı olarak silinir.") }
        if trashed > 0 { parts.append("\(trashed.size) Çöp Kutusu'na taşınır; alan, kutu boşaltılınca açılır.") }
        return parts.joined(separator: " ")
    }

    private var actionBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading) {
                Text(model.selectedBytes.size).font(.title3.weight(.semibold)).monospacedDigit()
                Text("\(model.selectedItems.count) öğe seçili").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Yeniden Tara") { Task { await model.scan() } }
            Button(model.isCleaning ? "Temizleniyor…" : "Temizle…") { confirming = true }
                .buttonStyle(.borderedProminent)
                .disabled(model.selectedItems.isEmpty)
        }
        .controlSize(.large)
        .disabled(model.isCleaning)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .frame(maxWidth: 804)
        .padding(.horizontal, 28).padding(.bottom, 16)
    }

    private func reportCard(_ report: CleanupReport) -> some View {
        Card {
            Finding(icon: "checkmark.circle.fill", tint: .green, title: "\(report.deleted.size) silindi",
                    text: report.trashed > 0
                        ? "\(report.trashed.size) Çöp Kutusu'na taşındı. Boş alan: \(model.storage.free.size)."
                        : "Boş alan: \(model.storage.free.size).") {
                Button("Kapat") { model.report = nil }
            }
            ForEach(Array(report.failures.enumerated()), id: \.offset) { _, failure in
                Text("\(failure.title): \(failure.reason)").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, kinds: [CleanupKind]) -> some View {
        let visible = kinds.filter { kind in model.items.contains { $0.kind == kind } }
        if !visible.isEmpty {
            Card(title: title) {
                ForEach(visible, id: \.self) { kind in
                    KindRow(kind: kind, items: model.items.filter { $0.kind == kind })
                }
            }
        }
    }
}

private struct KindRow: View {
    @Environment(Model.self) private var model
    let kind: CleanupKind
    let items: [CleanupItem]
    @State private var expanded = false

    private var available: [CleanupItem] { items.filter { !$0.inUse } }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(spacing: 8) {
                ForEach(items) { item in
                    HStack {
                        Toggle(isOn: binding(item)) { Text(item.title).lineLimit(1).truncationMode(.middle) }
                            .disabled(item.inUse)
                        if item.inUse {
                            Text("Kullanımda").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(item.bytes.size).monospacedDigit().foregroundStyle(.secondary)
                        Button("Finder'da Göster", systemImage: "magnifyingglass") { Model.reveal(item.path) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help(item.path)
                    }
                }
            }
            .padding(.leading, 22).padding(.vertical, 8)
        } label: {
            HStack {
                Toggle(isOn: Binding(
                    get: { !available.isEmpty && available.allSatisfy { model.selected.contains($0.id) } },
                    set: { on in
                        let ids = available.map(\.id)
                        if on { model.selected.formUnion(ids) } else { model.selected.subtract(ids) }
                    })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title)
                        Text(kind.note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(available.isEmpty)
                Spacer()
                Text(items.reduce(0) { $0 + $1.bytes }.size).monospacedDigit()
            }
            .padding(.vertical, 4)
        }
    }

    private func binding(_ item: CleanupItem) -> Binding<Bool> {
        Binding(get: { model.selected.contains(item.id) }, set: { on in
            if on { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
        })
    }
}

/// Shows where the data volume's space goes, including the part that could not be read.
private struct BreakdownCard: View {
    @Environment(Model.self) private var model

    var body: some View {
        Card(title: "Uygulamalar, dosyalar ve araçlar: döküm") {
            HStack {
                if let progress = model.breakdownProgress {
                    ProgressView().controlSize(.small)
                    Text("Ölçülüyor: \(progress.size)").monospacedDigit().foregroundStyle(.secondary)
                } else if let result = model.breakdown {
                    Text("Ölçüm: \(result.date.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                } else {
                    Text("Hangi klasör ne kadar yer tutuyor? Kısa sürer, yalnızca okur.").foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.breakdown == nil ? "Ölç" : "Yeniden Ölç") { Task { await model.measureBreakdown() } }
                    .disabled(model.breakdownProgress != nil)
            }
            if let result = model.breakdown {
                ForEach(result.folders) { folder in
                    DisclosureGroup {
                        ForEach(folder.children.prefix(10)) { child in
                            line(child.name, child.bytes, path: child.path).font(.callout).padding(.leading, 12)
                        }
                    } label: {
                        line(title(folder), folder.bytes, path: folder.path)
                    }
                }
                line("Küçük klasörler ve kalanlar", result.small)
                Divider()
                line("Ölçülen", result.measured).fontWeight(.semibold)
                if result.unaccounted > 0 {
                    line("Okunamayan ya da açıklanamayan", result.unaccounted).foregroundStyle(.orange)
                }
                line("macOS'in bildirdiği dolu alan", result.used).fontWeight(.semibold)
                if result.measured > result.used {
                    Text("Ölçülen daha büyük: APFS kopyaları diskte tek yer tutar ama her kopya ayrı sayılır.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if result.unreadable > 0 {
                    HStack {
                        Text("\(result.unreadable) klasör okunamadı. Çoğunu görmek için Mac Cooler'a Tam Disk Erişimi ver, uygulamayı kapatıp aç ve yeniden ölç.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("İzin Ayarları") {
                            Model.openSettings("com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
                        }
                    }
                }
            }
        }
    }

    private func line(_ name: String, _ bytes: UInt64, path: String? = nil) -> some View {
        HStack {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(bytes.size).monospacedDigit()
            if let path {
                Button("Finder'da Göster", systemImage: "magnifyingglass") { Model.reveal(path) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(path)
            }
        }
    }

    private func title(_ node: DiskNode) -> String {
        let path = node.path.replacingOccurrences(of: StorageBreakdown.dataVolume, with: "")
        switch path {
        case NSHomeDirectory(): return "Ev klasörün"
        case "/Applications": return "Uygulamalar"
        case "/Library": return "Ortak uygulama dosyaları (/Library)"
        case "/usr": return "Geliştirme araçları (/usr/local)"
        case "/opt": return "Homebrew ve benzerleri (/opt)"
        case "/private/tmp": return "Geçici dosyalar (/tmp)"
        case "/private/var": return "Sistem verileri (/var)"
        case "/System": return "macOS ek dosyaları"
        default: return path
        }
    }
}

struct SystemPage: View {
    @Environment(Model.self) private var model

    var body: some View {
        let storage = model.storage
        let data = storage.used("Data"), system = storage.used("System"), vm = storage.used("VM")
        let boot = storage.used("Preboot") + storage.used("Recovery")
        Page(title: "Sistem Alanı", subtitle: "macOS'un kapladığı yer ve onu küçültmenin güvenli yolları.") {
            Card {
                SegmentedUsage(segments: [
                    .init(name: "Uygulamalar, dosyalar ve araçlar", bytes: data, color: Palette.blue, note: "Dökümü aşağıda"),
                    .init(name: "macOS", bytes: system, color: Palette.orange, note: "Mühürlü birim, küçültülemez"),
                    .init(name: "Önyükleme ve güncelleme", bytes: boot, color: Palette.aqua, note: "Bekleyen güncelleme burada durur"),
                    .init(name: "Swap", bytes: vm, color: Palette.yellow, note: "Bellek yetmeyince büyür"),
                    .init(name: "Boş", bytes: storage.free, color: Palette.empty),
                ], format: \.size)
            }
            BreakdownCard()
            Card(title: "Sistem alanını küçült") {
                if storage.preparedUpdate {
                    Finding(icon: "arrow.down.circle.fill", tint: .blue, title: "Güncellemeyi tamamla",
                            text: "Hazırlanmış bir macOS güncellemesi bekliyor. Kurulum bitince macOS geçici dosyalarını kendisi kaldırır. Önce yedek al.") {
                        Button("Yazılım Güncelleme") {
                            Model.openSettings("com.apple.Software-Update-Settings.extension")
                        }
                    }
                    Divider()
                }
                Finding(icon: "arrow.clockwise.circle.fill", tint: .blue, title: "Yeniden başlat",
                        text: "Swap dosyaları (\(vm.size)) sıfırlanır. Son başlatma: \(model.uptimeDays) gün önce.") { EmptyView() }
                Divider()
                Finding(icon: "clock.arrow.circlepath", tint: .blue, title: "Yerel Time Machine anlık görüntüleri: \(storage.timeMachineSnapshots)",
                        text: storage.timeMachineSnapshots == 0 ? "Yer kaplayan görüntü yok." : "macOS yer gerektiğinde bunları kendisi siler.") { EmptyView() }
                Text("Mac Cooler sistem birimlerindeki dosyaları silmez. Elle silmek Mac'in açılmasını engelleyebilir.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card(title: "Büyük alanlar") {
                if model.isMeasuringAreas {
                    ProgressView("Ölçülüyor").controlSize(.small)
                } else if model.largeAreas.isEmpty {
                    HStack {
                        Text("SDK, emülatör, simülatör ve ortak uygulama dosyalarını ölç.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Ölç") { Task { await model.measureAreas() } }
                    }
                }
                ForEach(model.largeAreas) { area in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(area.title)
                            Text(area.advice).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(area.bytes.size).monospacedDigit()
                        Button("Finder'da Göster", systemImage: "magnifyingglass") { Model.reveal(area.path) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help(area.path)
                    }
                }
            }
        }
        .task { await model.refreshStorage() }
    }
}
