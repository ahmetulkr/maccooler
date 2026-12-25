import AppKit
import MacCoolerCore
import Observation
import ServiceManagement
import UserNotifications

enum AutoKey {
    static let clean = "autoClean", days = "autoCleanDays", lastClean = "autoCleanLast"
    static let headless = "autoCloseHeadless", alerts = "autoAlerts", skipTrash = "skipTrash", log = "autoLog"
}

/// Everything the app does without being asked. Each part is off until the user turns it on.
@MainActor @Observable
final class AutoPilot: NSObject, UNUserNotificationCenterDelegate {
    var log: [String] = UserDefaults.standard.stringArray(forKey: AutoKey.log) ?? []
    var opensAtLogin = SMAppService.mainApp.status == .enabled
    var problem: String?

    @ObservationIgnored private var memoryGate = AlertGate(sustain: 5 * 60, cooldown: 2 * 3_600)
    @ObservationIgnored private var diskGate = AlertGate(sustain: 0, cooldown: 24 * 3_600)
    @ObservationIgnored private var headlessAttempts: Set<pid_t> = []

    var isInstalled: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
            || Bundle.main.bundlePath.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    func tick(_ model: Model) async {
        let settings = UserDefaults.standard
        if settings.bool(forKey: AutoKey.headless), let hidden = model.headless {
            let stale = Automation.staleHeadless(hidden.headlessRoots)
                .filter { headlessAttempts.insert($0.pid).inserted }
            let closed = stale.filter(ProcessTable.terminateHeadless).count
            if closed > 0 { record(L("\(closed) unutulmuş gizli tarayıcı kapatıldı")) }
        }
        if settings.bool(forKey: AutoKey.alerts) { alert(model) }
        if settings.bool(forKey: AutoKey.clean) {
            let days = settings.object(forKey: AutoKey.days) as? Int ?? 7
            let last = settings.object(forKey: AutoKey.lastClean) as? Date
            if Automation.isCleanupDue(last: last, everyDays: days),
               let report = await model.cleanSafeItems() {
                settings.set(Date.now, forKey: AutoKey.lastClean)
                let skipped = report.failures.isEmpty ? "" : L(", \(report.failures.count) öğe atlandı")
                record(L("\((report.deleted + report.trashed).size) önbellek temizlendi\(skipped)"))
            }
        }
    }

    private func alert(_ model: Model) {
        if memoryGate.update(active: model.memory.isBottlenecked) {
            let top = model.apps.first { !model.quittable($0).isEmpty }
            let hint = top.map { L(" En çok kullanan: \($0.name), \($0.footprint.memorySize).") } ?? ""
            notify(L("Bellek yetmiyor"), L("Kullanmadığın uygulamaları kapat.\(hint)"))
        }
        let free = Disk.freeSpace(), capacity = model.storage.capacity
        if diskGate.update(active: capacity > 0 && free < capacity / 10) {
            notify(L("Disk dolmak üzere"), L("\(free.size) boş alan kaldı."))
        }
    }

    private func record(_ text: String) {
        let time = Date.now.formatted(.dateTime.day().month().hour().minute().locale(appLocale))
        log = Array(([time + ": " + text] + log).prefix(20))
        UserDefaults.standard.set(log, forKey: AutoKey.log)
    }

    // MARK: Permissions

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            problem = L("Girişte açılma ayarlanamadı: \(error.localizedDescription)")
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        if on, SMAppService.mainApp.status == .requiresApproval {
            problem = L("macOS onay istiyor: Sistem Ayarları > Genel > Açılış Öğeleri'nden Mac Cooler'a izin ver.")
        }
    }

    /// Returns whether notifications can be shown.
    func requestAlerts() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        if !granted { problem = L("Bildirim izni yok. Sistem Ayarları > Bildirimler'den Mac Cooler'a izin ver.") }
        return granted
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.add(UNNotificationRequest(identifier: title, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner] }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// When macOS opens the app at login, only the menu bar icon should appear.
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let path = Demo.output { Demo.capture(to: path); return }
        #endif
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
                == OSType(keyAELaunchedAsLogInItem)
        if atLogin {
            DispatchQueue.main.async { NSApp.windows.filter(\.canBecomeMain).forEach { $0.close() } }
        }
    }
}
