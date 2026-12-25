import AppKit
import MacCoolerCore
import SwiftUI

struct BatteryPage: View {
    @Environment(Model.self) private var model

    var body: some View {
        Page(title: L("Pil"), subtitle: L("Pilin durumu ve ömrünü uzatmak için yapabileceklerin.")) {
            if let battery = model.battery {
                HStack(alignment: .top, spacing: 18) {
                    Card {
                        figure(L("Pil sağlığı"), model.batteryHealth?.maximumCapacity.map(percent) ?? "–",
                               L("Yeni haline göre tuttuğu en yüksek kapasite"))
                    }
                    Card { figure(L("Şarj"), percent(battery.charge), status(battery)) }
                }
                Card(title: L("Ayrıntılar")) {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent(L("Döngü sayısı"), value: "\(battery.cycles) / \(battery.designCycles)")
                        ProgressView(value: min(1, Double(battery.cycles) / Double(battery.designCycles)))
                            .tint(Palette.blue).accessibilityHidden(true)
                    }
                    if let normal = model.batteryHealth?.isNormal {
                        LabeledContent(L("Durum"), value: normal ? L("Normal") : L("Servis önerilir"))
                    }
                    if let temperature = battery.temperature {
                        LabeledContent(L("Sıcaklık"), value: "\(Int(temperature.rounded())) °C")
                    }
                    LabeledContent(battery.watts < 0 ? L("Anlık tüketim") : L("Pile giren güç"),
                                   value: abs(battery.watts).formatted(
                                    .number.precision(.fractionLength(1)).locale(appLocale)) + " W")
                }
                .monospacedDigit()
                Card(title: L("Öneriler")) {
                    let advice = BatteryAdvisor.advice(
                        battery, health: model.batteryHealth ?? .init(),
                        lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                        memoryBottleneck: model.memory.isBottlenecked)
                    ForEach(Array(advice.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        Finding(icon: icon(item.level), tint: tint(item.level), title: item.title, text: item.text) {
                            EmptyView()
                        }
                    }
                    Button(L("Pil Ayarlarını Aç")) { Model.openSettings("com.apple.Battery-Settings.extension") }
                }
            } else {
                ContentUnavailableView(L("Bu Mac'te pil bulunamadı"), systemImage: "battery.slash")
            }
        }
        .task { await model.refreshBatteryHealth() }
    }

    private func status(_ battery: BatteryReading) -> String {
        let time = battery.minutesLeft.map { L("\($0 / 60) sa \($0 % 60) dk") }
        if battery.isCharging { return L("Şarj oluyor") + (time.map { L(", dolmasına \($0)") } ?? "") }
        if battery.isPluggedIn { return L("Prizde, şarj olmuyor") }
        return L("Pilde") + (time.map { L(", yaklaşık \($0) kaldı") } ?? "")
    }

    private func figure(_ title: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(value).font(.system(size: 34, weight: .semibold, design: .rounded))
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func icon(_ level: Advice.Level) -> String {
        switch level {
        case .good: "checkmark.circle.fill"
        case .info: "lightbulb.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    private func tint(_ level: Advice.Level) -> Color {
        switch level {
        case .good: .green
        case .info: .blue
        case .warning: .orange
        }
    }
}

struct AutomationPage: View {
    @Environment(Model.self) private var model
    @AppStorage(AutoKey.clean) private var clean = false
    @AppStorage(AutoKey.skipTrash) private var skipTrash = false
    @AppStorage(AutoKey.days) private var days = 7
    @AppStorage(AutoKey.headless) private var headless = false
    @AppStorage(AutoKey.alerts) private var alerts = false

    var body: some View {
        @Bindable var pilot = model.pilot
        Page(title: L("Otomatik"), subtitle: L("Mac Cooler açıkken, pencere kapalı olsa da çalışır.")) {
            Card {
                setting(L("Oturum açınca başlat"), pilot.isInstalled
                        ? L("Pencere açılmaz, yalnızca menü çubuğunda durur.")
                        : L("Önce Mac Cooler'ı Uygulamalar klasörüne taşı ve oradan aç."),
                        Binding(get: { pilot.opensAtLogin }, set: { pilot.setOpensAtLogin($0) }))
                    .disabled(!pilot.isInstalled && !pilot.opensAtLogin)
                Divider()
                setting(L("Önbellekleri düzenli temizle"),
                        L("Yalnızca \"Güvenle silinebilir\" grubu Çöp Kutusu'na taşınır. Açık uygulamalar atlanır. İlk temizlik hemen yapılır."),
                        $clean)
                if clean {
                    Picker(L("Sıklık"), selection: $days) {
                        Text(L("Her gün")).tag(1)
                        Text(L("Haftada bir")).tag(7)
                        Text(L("Ayda bir")).tag(30)
                    }
                    .pickerStyle(.segmented).frame(maxWidth: 360)
                }
                Divider()
                setting(L("Önbellekleri Çöp Kutusu'na atmadan sil"),
                        L("Yer hemen açılır ama geri alınamaz. Elle ve düzenli temizlikte yalnızca \"Güvenle silinebilir\" grubu için geçerlidir."),
                        $skipTrash)
                Divider()
                setting(L("Unutulmuş gizli tarayıcıları kapat"),
                        L("12 saatten uzun süredir penceresiz çalışanlar kapatılır. Uzun süren otomasyonların varsa kapalı tut."),
                        $headless)
                Divider()
                setting(L("Beni uyar"),
                        L("Bellek 5 dakika boyunca yetmezse ya da boş disk %10'un altına inerse bildirim gelir."),
                        Binding(get: { alerts }, set: { on in
                            guard on else { alerts = false; return }
                            Task { alerts = await pilot.requestAlerts() }
                        }))
            }
            Card(title: L("Yapılanlar")) {
                if pilot.log.isEmpty {
                    Text(L("Henüz otomatik işlem yapılmadı.")).foregroundStyle(.secondary)
                }
                ForEach(Array(pilot.log.enumerated()), id: \.offset) { Text($0.element).monospacedDigit() }
            }
            Text(L("Açık uygulamalar kendiliğinden kapatılmaz: kaydedilmemiş işin kaybolabilir. Derleme çıktıları ve Çöp Kutusu da otomatik temizliğe girmez."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert(L("Otomatik"), isPresented: Binding(
            get: { pilot.problem != nil }, set: { if !$0 { pilot.problem = nil } })) {
            Button(L("Tamam")) {}
        } message: { Text(pilot.problem ?? "") }
    }

    private func setting(_ title: String, _ note: String, _ isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}
