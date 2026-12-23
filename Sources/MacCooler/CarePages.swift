import AppKit
import MacCoolerCore
import SwiftUI

struct BatteryPage: View {
    @Environment(Model.self) private var model

    var body: some View {
        Page(title: "Pil", subtitle: "Pilin durumu ve ömrünü uzatmak için yapabileceklerin.") {
            if let battery = model.battery {
                HStack(alignment: .top, spacing: 18) {
                    Card {
                        figure("Pil sağlığı", model.batteryHealth?.maximumCapacity.map { "%\($0)" } ?? "–",
                               "Yeni haline göre tuttuğu en yüksek kapasite")
                    }
                    Card { figure("Şarj", "%\(battery.charge)", status(battery)) }
                }
                Card(title: "Ayrıntılar") {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Döngü sayısı", value: "\(battery.cycles) / \(battery.designCycles)")
                        ProgressView(value: min(1, Double(battery.cycles) / Double(battery.designCycles)))
                            .tint(Palette.blue).accessibilityHidden(true)
                    }
                    if let normal = model.batteryHealth?.isNormal {
                        LabeledContent("Durum", value: normal ? "Normal" : "Servis önerilir")
                    }
                    if let temperature = battery.temperature {
                        LabeledContent("Sıcaklık", value: "\(Int(temperature.rounded())) °C")
                    }
                    LabeledContent(battery.watts < 0 ? "Anlık tüketim" : "Pile giren güç",
                                   value: abs(battery.watts).formatted(
                                    .number.precision(.fractionLength(1)).locale(Locale(identifier: "tr_TR"))) + " W")
                }
                .monospacedDigit()
                Card(title: "Öneriler") {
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
                    Button("Pil Ayarlarını Aç") { Model.openSettings("com.apple.Battery-Settings.extension") }
                }
            } else {
                ContentUnavailableView("Bu Mac'te pil bulunamadı", systemImage: "battery.slash")
            }
        }
        .task { await model.refreshBatteryHealth() }
    }

    private func status(_ battery: BatteryReading) -> String {
        let time = battery.minutesLeft.map { "\($0 / 60) sa \($0 % 60) dk" }
        if battery.isCharging { return "Şarj oluyor" + (time.map { ", dolmasına \($0)" } ?? "") }
        if battery.isPluggedIn { return "Prizde, şarj olmuyor" }
        return "Pilde" + (time.map { ", yaklaşık \($0) kaldı" } ?? "")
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
    @AppStorage(AutoKey.days) private var days = 7
    @AppStorage(AutoKey.headless) private var headless = false
    @AppStorage(AutoKey.alerts) private var alerts = false

    var body: some View {
        @Bindable var pilot = model.pilot
        Page(title: "Otomatik", subtitle: "Mac Cooler açıkken, pencere kapalı olsa da çalışır.") {
            Card {
                setting("Oturum açınca başlat", pilot.isInstalled
                        ? "Pencere açılmaz, yalnızca menü çubuğunda durur."
                        : "Önce Mac Cooler'ı Uygulamalar klasörüne taşı ve oradan aç.",
                        Binding(get: { pilot.opensAtLogin }, set: { pilot.setOpensAtLogin($0) }))
                    .disabled(!pilot.isInstalled && !pilot.opensAtLogin)
                Divider()
                setting("Önbellekleri düzenli temizle",
                        "Yalnızca \"Güvenle silinebilir\" grubu, kalıcı olarak silinir. Açık uygulamalar atlanır. İlk temizlik hemen yapılır.",
                        $clean)
                if clean {
                    Picker("Sıklık", selection: $days) {
                        Text("Her gün").tag(1)
                        Text("Haftada bir").tag(7)
                        Text("Ayda bir").tag(30)
                    }
                    .pickerStyle(.segmented).frame(maxWidth: 360)
                }
                Divider()
                setting("Unutulmuş gizli tarayıcıları kapat",
                        "12 saatten uzun süredir penceresiz çalışanlar kapatılır. Uzun süren otomasyonların varsa kapalı tut.",
                        $headless)
                Divider()
                setting("Beni uyar",
                        "Bellek 5 dakika boyunca yetmezse ya da boş disk %10'un altına inerse bildirim gelir.",
                        Binding(get: { alerts }, set: { on in
                            guard on else { alerts = false; return }
                            Task { alerts = await pilot.requestAlerts() }
                        }))
            }
            Card(title: "Yapılanlar") {
                if pilot.log.isEmpty {
                    Text("Henüz otomatik işlem yapılmadı.").foregroundStyle(.secondary)
                }
                ForEach(Array(pilot.log.enumerated()), id: \.offset) { Text($0.element).monospacedDigit() }
            }
            Text("Açık uygulamalar kendiliğinden kapatılmaz: kaydedilmemiş işin kaybolabilir. Derleme çıktıları ve Çöp Kutusu da otomatik temizliğe girmez.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert("Otomatik", isPresented: Binding(
            get: { pilot.problem != nil }, set: { if !$0 { pilot.problem = nil } })) {
            Button("Tamam") {}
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
