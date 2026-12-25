import MacCoolerCore
import SwiftUI

struct OverviewPage: View {
    @Environment(Model.self) private var model
    @Binding var section: Section

    private var freeShare: Double {
        model.storage.capacity == 0 ? 1 : Double(model.storage.free) / Double(model.storage.capacity)
    }

    var body: some View {
        Page(title: L("Genel Bakış"), subtitle: L("Bu Mac'i şu anda neyin yavaşlattığı ve ne yapılabileceği.")) {
            HStack(alignment: .top, spacing: 18) {
                Card {
                    figure(L("Kullanılan swap"), model.memory.swapUsed.memorySize,
                           L("\(model.memory.total.memorySize) RAM yetmeyince SSD'ye taşan bellek"))
                }
                Card {
                    figure(L("Boş disk alanı"), model.storage.capacity == 0 ? "–" : model.storage.free.size,
                           L("Toplam \(model.storage.capacity.size)"))
                }
            }
            Card(title: L("Bulgular")) {
                if model.memory.isBottlenecked {
                    Finding(icon: "exclamationmark.triangle.fill", tint: .orange, title: L("Bellek darboğazı var"),
                            text: L("macOS belleği SSD'ye taşıyor. Çok bellek tutan uygulamaları kapatmak en etkili çözüm.")) {
                        Button(L("Belleği İncele")) { section = .memory }
                    }
                } else {
                    Finding(icon: "checkmark.circle.fill", tint: .green, title: L("Bellek rahat"),
                            text: L("Swap kullanımı düşük, bellek baskısı normal.")) { EmptyView() }
                }
                if let hidden = model.headless {
                    Divider()
                    Finding(icon: "eye.slash.fill", tint: .orange,
                            title: L("\(hidden.headlessRoots.count) gizli tarayıcı açık"),
                            text: L("\(hidden.name) arka planda penceresiz çalışıyor, \(hidden.footprint.memorySize) bellek tutuyor. Dock'tan \(hidden.name) açılmasını da engelleyebilir.")) {
                        Button(L("İncele")) { section = .memory }
                    }
                }
                if model.storage.capacity > 0, freeShare < 0.10 {
                    Divider()
                    Finding(icon: "exclamationmark.triangle.fill", tint: .orange, title: L("Disk neredeyse dolu"),
                            text: L("Boş alan \(percent(Int(freeShare * 100))). Swap ve güncellemeler için yer kalmıyor.")) {
                        Button(L("Temizliğe Git")) { section = .cleanup }
                    }
                }
                if model.storage.preparedUpdate {
                    Divider()
                    Finding(icon: "arrow.down.circle.fill", tint: .blue, title: L("Hazırlanmış macOS güncellemesi var"),
                            text: L("İndirilen dosyalar sistem alanında bekliyor.")) {
                        Button(L("Ayrıntılar")) { section = .system }
                    }
                }
                if model.uptimeDays >= 14 {
                    Divider()
                    Finding(icon: "clock.fill", tint: .blue, title: L("\(model.uptimeDays) gündür yeniden başlatılmadı"),
                            text: L("Yeniden başlatmak swap'ı ve takılı kalan süreçleri temizler.")) { EmptyView() }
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
            Text(L("\(usage.name) süreçlerini kapat")).font(.headline)
            Text(L("Arka plan süreçleri sormadan kapanır; kaydedilmemiş iş kaybolabilir. Bazılarını açan uygulama yeniden başlatabilir."))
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
                            Button(L("Kapat")) {
                                model.stop([row.record])
                                rows.removeAll { $0.id == row.id }
                                if rows.isEmpty { dismiss() }
                            }
                            .accessibilityLabel(L("\(row.command) sürecini kapat"))
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Spacer()
                Button(L("Vazgeç"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Hepsini Kapat"), role: .destructive) {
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
        Page(title: L("Bellek"), subtitle: memory.isBottlenecked
             ? L("Bellek yetmiyor: \(memory.swapUsed.memorySize) SSD'ye taşmış durumda.")
             : L("Bellek şu anda yeterli.")) {
            Card(title: L("\(memory.total.memorySize) belleğin \(memory.used.memorySize) kadarı kullanılıyor")) {
                SegmentedUsage(segments: [
                    .init(name: L("Uygulamalar"), bytes: memory.app, color: Palette.blue, note: L("Sıkıştırılmadan duran uygulama verisi")),
                    .init(name: L("Sistem"), bytes: memory.wired, color: Palette.orange, note: L("macOS çekirdeği, boşaltılamaz")),
                    .init(name: L("Sıkıştırılmış"), bytes: memory.compressed, color: Palette.aqua, note: L("Yer açmak için sıkıştırılan veri")),
                    .init(name: L("Önbellek"), bytes: memory.cached, color: Palette.yellow, note: L("Gerekince kendiliğinden boşalır")),
                    .init(name: L("Boş"), bytes: memory.free, color: Palette.empty),
                ], format: \.memorySize)
            }
            if let hidden = model.headless {
                Card {
                    Finding(icon: "eye.slash.fill", tint: .orange,
                            title: L("\(hidden.headlessRoots.count) gizli \(hidden.name)"),
                            text: L("Otomasyon araçlarının açtığı penceresiz tarayıcılar. Toplam \(hidden.footprint.memorySize). En eskisi: \(oldest(hidden)).")) {
                        Button(L("Kapat…")) { confirmHeadless = true }
                    }
                }
            }
            Card(title: L("En çok bellek kullananlar")) {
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
                                    Text(L("\(app.pids.count) süreç")).font(.caption).foregroundStyle(.secondary)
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
                        Button(quits ? L("Kapat") : L("Kapat…")) {
                            if quits { quitting = app } else { stopping = app }
                        }
                        .opacity(closable ? 1 : 0)
                        .disabled(!closable)
                        .accessibilityHidden(!closable)
                        .accessibilityLabel(L("\(app.name) uygulamasını kapat"))
                    }
                }
                if !system.isEmpty {
                    Divider()
                    HStack {
                        Label(L("Sistem"), systemImage: "gearshape")
                        Text(L("\(system.reduce(0) { $0 + $1.pids.count }) süreç, gizli"))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(system.reduce(UInt64(0)) { $0 + $1.footprint }.memorySize).monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
                }
                Text(L("Sıkıştırılan ve swap'a taşan bellek dahildir. Diğer kullanıcılara ait süreçler listelenmez. macOS'in kendi süreçleri Sistem altında toplanır."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(L("\(quitting?.name ?? "") kapatılsın mı?"), isPresented: Binding(
            get: { quitting != nil }, set: { if !$0 { quitting = nil } }), presenting: quitting) { app in
            Button(L("Kapat")) { model.quit(app) }
            Button(L("Vazgeç"), role: .cancel) {}
        } message: { _ in Text(L("Normal kapatma isteği gönderilir. Kaydedilmemiş iş varsa uygulama sorar.")) }
        .sheet(item: $stopping) { StopSheet(usage: $0) }
        .confirmationDialog(L("Gizli tarayıcılar kapatılsın mı?"), isPresented: $confirmHeadless) {
            Button(L("Hepsini Kapat"), role: .destructive) { model.closeHeadless() }
            Button(L("Vazgeç"), role: .cancel) {}
        } message: { Text(L("Bunları kullanan bir otomasyon ya da yapay zekâ aracı çalışıyorsa işi yarıda kalır. Normal tarayıcı pencerelerin etkilenmez.")) }
    }

    private func oldest(_ app: AppUsage) -> String {
        guard let date = app.headlessRoots.map(\.started).min() else { return "–" }
        return date.formatted(.relative(presentation: .named).locale(appLocale))
    }
}

extension CleanupKind {
    var title: String {
        switch self {
        case .appCache: L("Uygulama önbellekleri")
        case .appInternal: L("Uygulama içi önbellekler")
        case .packageCache: L("Paket yöneticisi önbellekleri")
        case .developer: L("Geliştirici araçları")
        case .installer: L("Eski kurulum dosyaları")
        case .log: L("Eski günlükler")
        case .buildOutput: L("Proje derleme çıktıları")
        case .tempSession: L("Eski Claude Code oturum dosyaları")
        case .oldVersion: L("Eski araç sürümleri")
        case .trash: L("Çöp Kutusu")
        }
    }
    var note: String {
        switch self {
        case .appCache: L("Uygulamalar gerektiğinde yeniden oluşturur.")
        case .appInternal: L("Uygulamaların kendi klasöründeki geçici dosyalar. Verilerin ve oturumların kalır.")
        case .packageCache: L("Paketler gerektiğinde yeniden indirilir.")
        case .developer: L("Xcode, Android ve kod düzenleyicilerin geçici dosyaları.")
        case .installer: L("İndirilenler'de 14 günden eski DMG, PKG ve XIP dosyaları.")
        case .log: L("7 günden uzun süredir değişmeyen kayıtlar.")
        case .buildOutput: L("Yeniden derlemek ya da yüklemek zaman alır. build klasöründe hazır APK/IPA olabilir.")
        case .tempSession: L("3 gündür değişmeyen geçici klasörler. İçinde saklamak istediğin çıktı olabilir.")
        case .oldVersion: L("En yeni iki sürüm dışında kalanlar.")
        case .trash: L("Kalıcı olarak silinir, geri alınamaz.")
        }
    }
}

struct CleanupPage: View {
    @Environment(Model.self) private var model
    @State private var confirming = false

    var body: some View {
        Page(title: L("Temizlik"), subtitle: L("Tarama hiçbir şey silmez. Neyin gideceğini sen seçersin.")) {
            if let progress = model.scanProgress {
                Card {
                    ProgressView(value: progress) { Text(L("Klasörler ölçülüyor")) }
                }
            } else if !model.hasScanned {
                ContentUnavailableView {
                    Label(L("Henüz taranmadı"), systemImage: "sparkles")
                } description: {
                    Text(L("Önbellek, günlük, derleme çıktısı, geliştirici araçları ve eski kurulum dosyaları aranır. macOS, İndirilenler için izin sorabilir."))
                } actions: {
                    Button(L("Taramayı Başlat")) { Task { await model.scan() } }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
                .frame(maxWidth: .infinity, minHeight: 340)
            } else {
                if let report = model.report { reportCard(report) }
                if model.items.isEmpty {
                    ContentUnavailableView(L("Temizlenecek bir şey kalmadı"), systemImage: "checkmark.circle")
                }
                group(L("Güvenle silinebilir"), note: L("Uygulamalar bunları kendisi yeniden oluşturur."), isSafe: true)
                group(L("Gözden geçir"), note: L("Kaybolan bir şey olabilir ya da yeniden indirmek gerekir. Kendiliğinden seçilmez."), isSafe: false)
                if !model.canReadTrash {
                    Card {
                        Finding(icon: "lock.fill", tint: .blue, title: L("Çöp Kutusu okunamadı"),
                                text: L("Boyutunu görmek ve buradan boşaltmak için Mac Cooler'a Tam Disk Erişimi ver, sonra uygulamayı yeniden aç.")) {
                            Button(L("Ayarları Aç")) {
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
        .confirmationDialog(L("\(model.selectedBytes.size) temizlensin mi?"), isPresented: $confirming) {
            Button(L("Temizle"), role: .destructive) { Task { await model.cleanSelected() } }
            Button(L("Vazgeç"), role: .cancel) {}
        } message: { Text(confirmation) }
    }

    private var confirmation: String {
        let skipTrash = model.skipsTrash
        let permanent = model.selectedItems.filter { $0.kind == .trash || skipTrash && $0.isSafe }.reduce(0) { $0 + $1.bytes }
        let trashed = model.selectedBytes - permanent
        var parts: [String] = []
        if permanent > 0 { parts.append(L("\(permanent.size) kalıcı olarak silinir.")) }
        if trashed > 0 { parts.append(L("\(trashed.size) Çöp Kutusu'na taşınır; alan, kutu boşaltılınca açılır.")) }
        return parts.joined(separator: " ")
    }

    private var actionBar: some View {
        ActionBar(bytes: model.selectedBytes, count: model.selectedItems.count) {
            Button(L("Yeniden Tara")) { Task { await model.scan() } }
            Button(model.isCleaning ? L("Temizleniyor…") : L("Temizle…")) { confirming = true }
                .buttonStyle(.borderedProminent)
                .disabled(model.selectedItems.isEmpty)
        }
        .disabled(model.isCleaning)
    }

    private func reportCard(_ report: CleanupReport) -> some View {
        Card {
            Finding(icon: "checkmark.circle.fill", tint: .green,
                    title: report.deleted > 0 || report.trashed == 0
                        ? L("\(report.deleted.size) silindi") : L("\(report.trashed.size) Çöp Kutusu'na taşındı"),
                    text: report.trashed == 0 ? L("Boş alan: \(model.storage.free.size).")
                        : report.deleted > 0
                        ? L("\(report.trashed.size) Çöp Kutusu'na taşındı. Boş alan: \(model.storage.free.size).")
                        : L("Fikrini değiştirirsen Finder'da Geri Koy de. Alan, Çöp Kutusu boşaltılınca açılır.")) {
                HStack {
                    if report.trashed > 0 { Button(L("Çöp Kutusu'nu Aç")) { Model.openTrash() } }
                    Button(L("Kapat")) { model.report = nil }
                }
            }
            FailureList(failures: report.failures)
        }
    }

    @ViewBuilder
    private func group(_ title: String, note: String, isSafe: Bool) -> some View {
        let items = model.items.filter { $0.isSafe == isSafe }
        let visible = CleanupKind.allCases.filter { kind in items.contains { $0.kind == kind } }
        if !visible.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(title).font(.headline)
                        Spacer()
                        Text(items.reduce(0) { $0 + $1.bytes }.size).font(.headline).monospacedDigit()
                    }
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(visible, id: \.self) { kind in
                    KindRow(kind: kind, items: items.filter { $0.kind == kind })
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
                        Toggle(isOn: binding(item)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                if let detail = detail(item) {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .disabled(item.inUse)
                        if item.isActiveProject {
                            Text(L("Etkin proje")).font(.caption).foregroundStyle(.orange)
                        }
                        if item.inUse {
                            Text(L("Kullanımda")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(item.bytes.size).monospacedDigit().foregroundStyle(.secondary)
                        Button(L("Finder'da Göster"), systemImage: "magnifyingglass") { Model.reveal(item.path) }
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

    private func detail(_ item: CleanupItem) -> String? {
        if let date = item.lastWorked, date > .distantPast {
            return L("Projedeki son değişiklik: \(date.formatted(.relative(presentation: .named).locale(appLocale)))")
        }
        return item.note.isEmpty ? nil : item.note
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
        Card(title: L("Uygulamalar, dosyalar ve araçlar: döküm")) {
            HStack {
                if let progress = model.breakdownProgress {
                    ProgressView().controlSize(.small)
                    Text(L("Ölçülüyor: \(progress.size)")).monospacedDigit().foregroundStyle(.secondary)
                } else if let result = model.breakdown {
                    Text(L("Ölçüm: \(result.date.formatted(.dateTime.hour().minute().locale(appLocale)))")).foregroundStyle(.secondary)
                } else {
                    Text(L("Hangi klasör ne kadar yer tutuyor? Kısa sürer, yalnızca okur.")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.breakdown == nil ? L("Ölç") : L("Yeniden Ölç")) { Task { await model.measureBreakdown() } }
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
                line(L("Küçük klasörler ve kalanlar"), result.small)
                Divider()
                line(L("Ölçülen"), result.measured).fontWeight(.semibold)
                if result.unaccounted > 0 {
                    line(L("Okunamayan ya da açıklanamayan"), result.unaccounted).foregroundStyle(.orange)
                }
                line(L("macOS'in bildirdiği dolu alan"), result.used).fontWeight(.semibold)
                if result.measured > result.used {
                    Text(L("Ölçülen daha büyük: APFS kopyaları diskte tek yer tutar ama her kopya ayrı sayılır."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if result.unreadable > 0 {
                    HStack {
                        Text(L("\(result.unreadable) klasör okunamadı. Çoğunu görmek için Mac Cooler'a Tam Disk Erişimi ver, uygulamayı kapatıp aç ve yeniden ölç."))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("İzin Ayarları")) {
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
                Button(L("Finder'da Göster"), systemImage: "magnifyingglass") { Model.reveal(path) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(path)
            }
        }
    }

    private func title(_ node: DiskNode) -> String {
        let path = node.path.replacingOccurrences(of: StorageBreakdown.dataVolume, with: "")
        switch path {
        case NSHomeDirectory(): return L("Ev klasörün")
        case "/Applications": return L("Uygulamalar")
        case "/Library": return L("Ortak uygulama dosyaları (/Library)")
        case "/usr": return L("Geliştirme araçları (/usr/local)")
        case "/opt": return L("Homebrew ve benzerleri (/opt)")
        case "/private/tmp": return L("Geçici dosyalar (/tmp)")
        case "/private/var": return L("Sistem verileri (/var)")
        case "/System": return L("macOS ek dosyaları")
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
        Page(title: L("Sistem Alanı"), subtitle: L("macOS'un kapladığı yer ve onu küçültmenin güvenli yolları.")) {
            Card {
                SegmentedUsage(segments: [
                    .init(name: L("Uygulamalar, dosyalar ve araçlar"), bytes: data, color: Palette.blue, note: L("Dökümü aşağıda")),
                    .init(name: "macOS", bytes: system, color: Palette.orange, note: L("Mühürlü birim, küçültülemez")),
                    .init(name: L("Önyükleme ve güncelleme"), bytes: boot, color: Palette.aqua, note: L("Bekleyen güncelleme burada durur")),
                    .init(name: L("Swap"), bytes: vm, color: Palette.yellow, note: L("Bellek yetmeyince büyür")),
                    .init(name: L("Boş"), bytes: storage.free, color: Palette.empty),
                ], format: \.size)
            }
            BreakdownCard()
            Card(title: L("Sistem alanını küçült")) {
                if storage.preparedUpdate {
                    Finding(icon: "arrow.down.circle.fill", tint: .blue, title: L("Güncellemeyi tamamla"),
                            text: L("Hazırlanmış bir macOS güncellemesi bekliyor. Kurulum bitince macOS geçici dosyalarını kendisi kaldırır. Önce yedek al.")) {
                        Button(L("Yazılım Güncelleme")) {
                            Model.openSettings("com.apple.Software-Update-Settings.extension")
                        }
                    }
                    Divider()
                }
                Finding(icon: "arrow.clockwise.circle.fill", tint: .blue, title: L("Yeniden başlat"),
                        text: L("Swap dosyaları (\(vm.size)) sıfırlanır. Son başlatma: \(model.uptimeDays) gün önce.")) { EmptyView() }
                Divider()
                Finding(icon: "clock.arrow.circlepath", tint: .blue, title: L("Yerel Time Machine anlık görüntüleri: \(storage.timeMachineSnapshots)"),
                        text: storage.timeMachineSnapshots == 0 ? L("Yer kaplayan görüntü yok.") : L("macOS yer gerektiğinde bunları kendisi siler.")) { EmptyView() }
                Text(L("Mac Cooler sistem birimlerindeki dosyaları silmez. Elle silmek Mac'in açılmasını engelleyebilir."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card(title: L("Büyük alanlar")) {
                if model.isMeasuringAreas {
                    ProgressView(L("Ölçülüyor")).controlSize(.small)
                } else if model.largeAreas.isEmpty {
                    HStack {
                        Text(L("SDK, emülatör, simülatör ve ortak uygulama dosyalarını ölç.")).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Ölç")) { Task { await model.measureAreas() } }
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
                        Button(L("Finder'da Göster"), systemImage: "magnifyingglass") { Model.reveal(area.path) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help(area.path)
                    }
                }
            }
        }
        .task { await model.refreshStorage() }
    }
}
