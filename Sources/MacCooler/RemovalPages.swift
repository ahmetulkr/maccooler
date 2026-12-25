import MacCoolerCore
import SwiftUI

/// The floating bar that sums up a selection.
struct ActionBar<Buttons: View>: View {
    let bytes: UInt64
    let count: Int
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading) {
                Text(bytes.size).font(.title3.weight(.semibold)).monospacedDigit()
                Text(L("\(count) öğe seçili")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            buttons
        }
        .controlSize(.large)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .frame(maxWidth: 804)
        .padding(.horizontal, 28).padding(.bottom, 16)
    }
}

struct FailureList: View {
    let failures: [(title: String, reason: String)]
    var body: some View {
        ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
            Text("\(failure.title): \(failure.reason)").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct TrashReport: View {
    let report: RemovalReport
    let close: () -> Void

    var body: some View {
        Card {
            Finding(icon: report.removed.isEmpty ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                    tint: report.removed.isEmpty ? .orange : .green,
                    title: report.removed.isEmpty ? L("Hiçbir şey taşınmadı") : L("\(report.trashed.size) Çöp Kutusu'na taşındı"),
                    text: report.removed.isEmpty ? L("Nedeni aşağıda yazıyor.")
                        : L("Fikrini değiştirirsen Finder'da Geri Koy de. Alan, Çöp Kutusu boşaltılınca açılır.")) {
                HStack {
                    Button(L("Çöp Kutusu'nu Aç")) { Model.openTrash() }
                    Button(L("Kapat"), action: close)
                }
            }
            FailureList(failures: report.failures)
        }
    }
}

private struct RevealButton: View {
    let path: String
    var body: some View {
        Button(L("Finder'da Göster"), systemImage: "magnifyingglass") { Model.reveal(path) }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help(path)
    }
}

private func shortPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

private func toggle(_ id: String, in set: Binding<Set<String>>) -> Binding<Bool> {
    Binding(get: { set.wrappedValue.contains(id) }, set: { on in
        if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
    })
}

// MARK: Apps

struct AppsPage: View {
    enum Order: CaseIterable { case size, name, unused }

    @Environment(Model.self) private var model
    @State private var search = ""
    @State private var order = Order.size
    @State private var removing: InstalledApp?
    @State private var confirmingOrphans = false

    private var store: AppsStore { model.appsStore }
    private var visible: [InstalledApp] {
        store.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }.sorted {
            switch order {
            case .size: $0.bytes > $1.bytes
            case .name: $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            case .unused: ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast)
            }
        }
    }

    var body: some View {
        @Bindable var store = store
        Page(title: L("Uygulamalar"), subtitle: L("Uygulamayı arkasında bıraktığı dosyalarla birlikte kaldırır.")) {
            if let report = store.report { TrashReport(report: report) { store.report = nil } }
            if !store.hasLoaded {
                Card { HStack { ProgressView().controlSize(.small); Text(L("Uygulamalar ölçülüyor")) } }
            } else {
                Card {
                    HStack {
                        TextField(L("Uygulama ara"), text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        Spacer()
                        Picker(L("Sırala"), selection: $order) {
                            Text(L("Boyut")).tag(Order.size)
                            Text(L("Ad")).tag(Order.name)
                            Text(L("En uzun süredir açılmayan")).tag(Order.unused)
                        }
                        .fixedSize()
                    }
                    LazyVStack(spacing: 10) {
                        ForEach(visible) { app in row(app) }
                    }
                    if visible.isEmpty { Text(L("Eşleşen uygulama yok.")).foregroundStyle(.secondary) }
                }
                orphanCard
            }
        }
        .task { if !store.hasLoaded { await store.load() } }
        .sheet(item: $removing) { UninstallSheet(app: $0) }
        .confirmationDialog(L("\(store.selectedOrphans.count) kalıntı Çöp Kutusu'na taşınsın mı?"), isPresented: $confirmingOrphans) {
            Button(L("Çöp Kutusu'na Taşı"), role: .destructive) { Task { await store.removeOrphans() } }
            Button(L("Vazgeç"), role: .cancel) {}
        } message: { Text(L("Bunlar uygulama ayarları ve verileri olabilir. Uygulamayı yeniden kurmayı düşünüyorsan bırak.")) }
    }

    private func row(_ app: InstalledApp) -> some View {
        HStack(spacing: 12) {
            AppIcon(path: app.path)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).lineLimit(1)
                Text(used(app)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(app.bytes.size).monospacedDigit().foregroundStyle(.secondary)
            RevealButton(path: app.path)
            Button(L("Kaldır…")) { removing = app }.disabled(store.isRemoving)
        }
    }

    private func used(_ app: InstalledApp) -> String {
        let version = app.version.isEmpty ? "" : app.version + " · "
        guard let date = app.lastUsed else { return version + L("Son açılış bilinmiyor") }
        return version + L("Son açılış: \(date.formatted(.relative(presentation: .named).locale(appLocale)))")
    }

    @ViewBuilder
    private var orphanCard: some View {
        @Bindable var store = store
        Card(title: L("Kaldırılmış uygulamalardan kalanlar")) {
            if store.orphans.isEmpty {
                Text(L("Sahipsiz dosya bulunamadı.")).foregroundStyle(.secondary)
            } else {
                Text(L("Bu Mac'te karşılığı bulunamayan uygulama dosyaları. Komut satırı araçlarına ait olabilir, seçmeden önce adına bak."))
                    .font(.callout).foregroundStyle(.secondary)
                LazyVStack(spacing: 8) {
                    ForEach(store.orphans) { item in
                        LeftoverRow(item: item, isOn: toggle(item.path, in: $store.selectedOrphans))
                    }
                }
                HStack {
                    Spacer()
                    Button(L("Seçilenleri Taşı…")) { confirmingOrphans = true }
                        .disabled(store.selectedOrphans.isEmpty || store.isRemoving)
                }
            }
            if !model.canReadLibrary {
                Text(L("Tam Disk Erişimi olmadan uygulama kapsayıcılarına bakılmaz, liste eksik olabilir."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct LeftoverRow: View {
    let item: Leftover
    let isOn: Binding<Bool>

    var body: some View {
        HStack {
            Toggle(isOn: isOn) {
                VStack(alignment: .leading, spacing: 1) {
                    Text((item.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(shortPath((item.path as NSString).deletingLastPathComponent)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !item.isExact { Text(L("Adı eşleşiyor")).font(.caption).foregroundStyle(.orange) }
            Spacer()
            Text(item.bytes.size).monospacedDigit().foregroundStyle(.secondary)
            RevealButton(path: item.path)
        }
    }
}

private struct UninstallSheet: View {
    @Environment(Model.self) private var model
    @Environment(\.dismiss) private var dismiss
    let app: InstalledApp
    @State private var leftovers: [Leftover]?
    @State private var chosen: Set<String> = []

    private var total: UInt64 {
        app.bytes + (leftovers ?? []).filter { chosen.contains($0.path) }.reduce(0) { $0 + $1.bytes }
    }

    var body: some View {
        let running = model.appsStore.isRunning(app)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                AppIcon(path: app.path)
                VStack(alignment: .leading) {
                    Text(L("\(app.name) kaldırılsın mı?")).font(.title3.bold())
                    Text(shortPath(app.path)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(app.bytes.size).monospacedDigit()
            }
            if running {
                Label(L("Uygulama açık. Önce uygulamadan çık."), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if app.needsAdmin {
                Label(L("Bu uygulamayı yönetici kurmuş. Finder parolanı sorabilir; Mac Cooler parolayı görmez."), systemImage: "lock.fill")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let leftovers {
                if leftovers.isEmpty {
                    Text(L("Bu uygulamaya ait başka dosya bulunamadı.")).foregroundStyle(.secondary)
                } else {
                    Text(L("Geride kalacak dosyalar. Ayarlarını ve verilerini saklamak istiyorsan işareti kaldır."))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(leftovers) { LeftoverRow(item: $0, isOn: toggle($0.path, in: $chosen)) }
                        }
                        .padding(.trailing, 8)
                    }
                    .frame(maxHeight: 280)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text(L("Kalıntılar aranıyor")) }
            }
            HStack {
                Text(L("Toplam: \(total.size)")).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button(L("Vazgeç"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Çöp Kutusu'na Taşı"), role: .destructive) {
                    dismiss()
                    Task { await model.appsStore.remove(app, with: chosen); await model.refreshStorage() }
                }
                .disabled(running || leftovers == nil)
            }
        }
        .padding(22)
        .frame(width: 580)
        .task {
            let found = await model.appsStore.leftovers(of: app)
            chosen = Set(found.filter(\.isExact).map(\.path))
            leftovers = found
        }
    }
}

// MARK: Files

struct FilesPage: View {
    enum Tab: CaseIterable { case large, copies, models }

    @Environment(Model.self) private var model
    @State private var tab = Tab.large
    @State private var category: FileCategory?
    @State private var confirming = false

    private var store: FilesStore { model.filesStore }

    var body: some View {
        Page(title: L("Büyük Dosyalar"), subtitle: L("Unuttuğun büyük dosyalar, kopyalar ve yapay zekâ modelleri. Hiçbiri kendiliğinden seçilmez.")) {
            if let report = store.report { TrashReport(report: report) { store.report = nil } }
            if let visited = store.visited {
                Card {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(L("\(visited) dosyaya bakıldı")).monospacedDigit()
                        Spacer()
                        Button(L("Durdur")) { store.cancel() }
                    }
                    Text(L("Kopyaları kesin bulmak için dosyaların içeriği okunur, bu birkaç dakika sürebilir."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if !store.hasScanned {
                ContentUnavailableView {
                    Label(L("Henüz taranmadı"), systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text(L("Ev klasörüne bakılır. macOS Masaüstü, Belgeler ve İndirilenler için izin sorabilir. Kitaplık, fotoğraf arşivi ve gizli klasörler taranmaz."))
                } actions: {
                    Button(L("Taramayı Başlat")) { store.start() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
                .frame(maxWidth: .infinity, minHeight: 340)
            } else {
                Picker(L("Tür"), selection: $tab) {
                    Text(L("Büyük (\(store.scan.files.count))")).tag(Tab.large)
                    Text(L("Kopyalar (\(store.scan.duplicates.count))")).tag(Tab.copies)
                    Text(L("Yapay zekâ modelleri (\(store.models.count))")).tag(Tab.models)
                }
                .pickerStyle(.segmented).labelsHidden()
                switch tab {
                case .large: large
                case .copies: copies
                case .models: models
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if store.hasScanned, store.visited == nil {
                ActionBar(bytes: store.selectedBytes, count: store.selectedCount) {
                    Button(L("Yeniden Tara")) { store.start() }
                    Button(store.isRemoving ? L("Taşınıyor…") : L("Çöp Kutusu'na Taşı…")) { confirming = true }
                        .buttonStyle(.borderedProminent).disabled(store.selectedCount == 0)
                }
                .disabled(store.isRemoving)
            }
        }
        .confirmationDialog(L("\(store.selectedBytes.size) Çöp Kutusu'na taşınsın mı?"), isPresented: $confirming) {
            Button(L("Çöp Kutusu'na Taşı"), role: .destructive) {
                Task { await store.remove(); await model.refreshStorage() }
            }
            Button(L("Vazgeç"), role: .cancel) {}
        } message: { Text(L("Bunlar senin dosyaların, kendiliğinden geri gelmez. Çöp Kutusu'nu boşaltana kadar geri koyabilirsin.")) }
    }

    @ViewBuilder
    private var large: some View {
        @Bindable var store = store
        let files = store.scan.files.filter { category == nil || $0.category == category }
        Card(title: L("100 MB'tan büyük dosyalar")) {
            Picker(L("Tür"), selection: $category) {
                Text(L("Hepsi")).tag(FileCategory?.none)
                ForEach(FileCategory.allCases, id: \.self) { Text($0.title).tag(FileCategory?.some($0)) }
            }
            .fixedSize()
            if files.isEmpty { Text(L("Burada bir şey yok.")).foregroundStyle(.secondary) }
            LazyVStack(spacing: 10) {
                ForEach(files) { file in
                    fileRow(file, toggle(file.path, in: $store.selected))
                        .disabled(isLastCopy(file))
                }
            }
        }
    }

    private func isLastCopy(_ file: LargeFile) -> Bool {
        store.scan.duplicates.first { $0.files.contains(file) }.map { !store.canSelect(file, in: $0) } ?? false
    }

    private func fileRow(_ file: LargeFile, _ isOn: Binding<Bool>) -> some View {
        HStack {
            Toggle(isOn: isOn) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    Text(shortPath((file.path as NSString).deletingLastPathComponent) + " · "
                         + file.modified.formatted(.dateTime.day().month().year().locale(appLocale)))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Text(file.bytes.size).monospacedDigit().foregroundStyle(.secondary)
            RevealButton(path: file.path)
        }
    }

    @ViewBuilder
    private var copies: some View {
        @Bindable var store = store
        Card(title: L("İçeriği birebir aynı dosyalar")) {
            if store.scan.duplicates.isEmpty {
                Text(L("Burada bir şey yok.")).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top) {
                    Text(L("Her gruptan en az bir kopya kalır. Finder'da çoğaltılan dosyalar diskte yer paylaşabilir, o zaman daha az alan açılır. Proje klasörlerine bakılmaz."))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("En Eskisi Kalsın")) { store.selectCopies() }.fixedSize()
                }
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(store.scan.duplicates) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(L("\(group.files.count) kopya")).fontWeight(.semibold)
                                Spacer()
                                Text(L("\(group.reclaimable.size) açılabilir")).monospacedDigit().foregroundStyle(.secondary)
                            }
                            ForEach(group.files) { file in
                                fileRow(file, toggle(file.path, in: $store.selected))
                                    .disabled(!store.canSelect(file, in: group))
                            }
                            Divider()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var models: some View {
        @Bindable var store = store
        Card(title: L("İndirilmiş yapay zekâ modelleri")) {
            if store.models.isEmpty {
                Text(L("Ollama, LM Studio ya da Hugging Face modeli bulunamadı.")).foregroundStyle(.secondary)
            }
            ForEach(store.models) { item in
                HStack {
                    Toggle(isOn: toggle(item.id, in: $store.selectedModels)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).lineLimit(1).truncationMode(.middle)
                            Text(item.source).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(item.bytes.size).monospacedDigit().foregroundStyle(.secondary)
                    RevealButton(path: item.paths[0])
                }
            }
        }
    }
}
