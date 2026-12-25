import Foundation

/// A folder the app knows by name. Nothing else inside its parent is ever offered.
struct CatalogEntry: Sendable {
    let kind: CleanupKind
    /// Relative to the home folder.
    let path: String
    let title: String
    /// Safe: rebuilt without the user noticing. Otherwise something has to be downloaded or built again.
    let isSafe: Bool
    let note: String
    /// Apps that must be closed first.
    var apps: [String] = []
}

enum Catalog {
    static let entries: [CatalogEntry] = {
        let again = L("İndirilen paketler. Gerektiğinde yeniden indirilir.")
        let slower = L("Silersen sonraki derleme paketleri yeniden indirir, internet gerekir.")
        let editor = L("Düzenleyicinin geçici dosyaları. Ayarların ve eklentilerin kalır.")
        var list: [CatalogEntry] = [
            .init(kind: .packageCache, path: ".npm/_cacache", title: "npm", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".npm/_npx", title: "npx", isSafe: false,
                  note: L("npx ile çalıştırılan araçlar. Sonraki kullanımda yeniden indirilir.")),
            .init(kind: .packageCache, path: ".bun/install/cache", title: "Bun", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".yarn/berry/cache", title: "Yarn", isSafe: true, note: again),
            .init(kind: .packageCache, path: "Library/pnpm/store", title: "pnpm", isSafe: false,
                  note: L("Projeler bu dosyaları paylaşır, bu yüzden göründüğünden az yer açılabilir.")),
            .init(kind: .packageCache, path: ".local/share/NuGet/http-cache", title: "NuGet", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".gradle/caches", title: "Gradle", isSafe: false, note: slower),
            .init(kind: .packageCache, path: ".m2/repository", title: "Maven", isSafe: false,
                  note: L("Yalnızca bu Mac'te derleyip kurduğun paketler de burada olabilir, onlar yeniden indirilemez.")),
            .init(kind: .packageCache, path: ".ivy2/cache", title: "Ivy", isSafe: false, note: slower),
            .init(kind: .packageCache, path: ".cargo/registry/cache", title: "Cargo", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".cargo/registry/src", title: L("Cargo kaynak kodları"), isSafe: true, note: again),
            .init(kind: .packageCache, path: ".cargo/git/db", title: L("Cargo git depoları"), isSafe: false, note: slower),
            .init(kind: .packageCache, path: "go/pkg/mod", title: L("Go modülleri"), isSafe: false, note: slower),
            .init(kind: .packageCache, path: ".pub-cache/hosted", title: L("Dart ve Flutter paketleri"), isSafe: false, note: slower),
            .init(kind: .packageCache, path: ".composer/cache", title: "Composer", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".hex/packages", title: "Hex", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".cocoapods/repos", title: "CocoaPods", isSafe: false,
                  note: L("Genel depo kendiliğinden geri gelir. Elle eklediğin özel depoları yeniden eklemen gerekir.")),
            .init(kind: .packageCache, path: ".cache/pip", title: "pip", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".cache/uv", title: "uv", isSafe: true, note: again),
            .init(kind: .packageCache, path: ".cache/pre-commit", title: "pre-commit", isSafe: false, note: slower),

            .init(kind: .developer, path: "Library/Developer/Xcode/DerivedData", title: "Xcode DerivedData", isSafe: true,
                  note: L("Derleme çıktısı ve dizin. Sonraki derleme daha uzun sürer."), apps: ["xcode", "xcodebuild"]),
            .init(kind: .developer, path: "Library/Developer/Xcode/iOS DeviceSupport", title: L("iOS aygıt destek dosyaları"),
                  isSafe: false, note: L("Aygıtını yeniden bağlayınca Xcode tekrar kopyalar."), apps: ["xcode"]),
            .init(kind: .developer, path: "Library/Developer/Xcode/watchOS DeviceSupport", title: L("watchOS aygıt destek dosyaları"),
                  isSafe: false, note: L("Aygıtını yeniden bağlayınca Xcode tekrar kopyalar."), apps: ["xcode"]),
            .init(kind: .developer, path: "Library/Developer/Xcode/Archives", title: L("Xcode arşivleri"), isSafe: false,
                  note: L("Yayınladığın sürümlerin çökme raporlarını okumak için gerekir. Yeniden oluşmaz."), apps: ["xcode"]),
            .init(kind: .developer, path: "Library/Developer/CoreSimulator/Caches", title: L("Simülatör önbelleği"), isSafe: true,
                  note: L("Simülatörler ilk açılışta yeniden oluşturur."), apps: ["simulator", "xcode"]),
            .init(kind: .developer, path: ".android/cache", title: L("Android araç önbelleği"), isSafe: true, note: again,
                  apps: ["android studio", "studio"]),
            .init(kind: .developer, path: ".android/build-cache", title: L("Android derleme önbelleği"), isSafe: true,
                  note: L("Derleme çıktısı. Sonraki derleme daha uzun sürer.")),
            .init(kind: .developer, path: ".cache/node-gyp", title: "node-gyp", isSafe: true, note: again),
            .init(kind: .developer, path: ".cache/electron", title: "Electron", isSafe: true, note: again),
            .init(kind: .developer, path: ".cache/puppeteer", title: "Puppeteer", isSafe: false,
                  note: L("Test tarayıcıları. Yeniden indirilene kadar testler çalışmaz.")),
            .init(kind: .developer, path: ".cache/opencode", title: "opencode", isSafe: false, note: again, apps: ["opencode"]),
            .init(kind: .developer, path: ".cache/codex-runtimes", title: L("Codex çalışma ortamları"), isSafe: false,
                  note: L("Codex gerektiğinde yeniden indirir."), apps: ["codex", "com.openai.codex"]),
        ]
        for (folder, title, apps) in [
            ("Code", "VS Code", ["visual studio code", "com.microsoft.vscode"]), ("Cursor", "Cursor", ["cursor"]),
            ("Windsurf", "Windsurf", ["windsurf"]), ("Antigravity", "Antigravity", ["antigravity"]),
        ] {
            for name in ["CachedData", "CachedExtensionVSIXs", "logs"] {
                list.append(.init(kind: .developer, path: "Library/Application Support/\(folder)/\(name)",
                                  title: "\(title) / \(name)", isSafe: true, note: editor, apps: apps))
            }
        }
        return list
    }()

    static let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })

    /// Folders in ~/Library/Caches whose loss is noticeable.
    static let costlyCaches: [String: String] = {
        let browsers = L("Test tarayıcıları. Yeniden indirilene kadar testler çalışmaz.")
        return [
            "dotslash": L("İndirilmiş komut satırı araçları. Gerektiğinde yeniden indirilir."),
            "ms-playwright": browsers, "ms-playwright-go": browsers, "cypress": browsers,
            "cocoapods": L("Silersen sonraki derleme paketleri yeniden indirir, internet gerekir."),
            "jetbrains": L("Projeler ilk açılışta yeniden dizine eklenir, bu uzun sürebilir."),
            "com.spotify.client": L("Çevrimdışı dinlemek için indirdiklerin de gidebilir."),
        ]
    }()

    /// What Chromium-based apps keep next to their data and rebuild on their own.
    static let electronCaches: Set<String> = [
        "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "ShaderCache",
    ]

    /// Accounts, passwords, sync state and company security agents. Never offered, whatever the rule.
    static func isSensitive(_ name: String) -> Bool {
        let name = name.lowercased()
        return sensitiveWords.contains { name.contains($0) } || securityVendors.contains { name.hasPrefix($0) }
    }
    static let sensitiveWords = [
        "account", "appleid", "authkit", "authentication", "authorization", "identityservice", "keychain", "passkit",
        "1password", "agilebits", "bitwarden", "lastpass", "dashlane", "keepass", "authy", "yubico", "protonpass",
        "icloud", "cloudkit", "familycircle", "screentime", "inputmethod",
    ]
    static let securityVendors = [
        "com.crowdstrike", "com.sentinelone", "com.sentinel-labs", "com.eset", "com.jamf", "com.paloaltonetworks",
        "com.cisco.anyconnect", "com.cisco.secureclient", "com.microsoft.wdav", "com.microsoft.intune",
    ]
}

/// How things leave the disk. Tests replace it so that they never touch the real Trash.
public struct Remover: Sendable {
    let trash: @Sendable (String) throws -> Void
    /// For apps an administrator installed.
    let trashAsAdmin: @Sendable (String) throws -> Void

    init(trashAsAdmin: (@Sendable (String) throws -> Void)? = nil, trash: @escaping @Sendable (String) throws -> Void) {
        self.trash = trash
        self.trashAsAdmin = trashAsAdmin ?? trash
    }

    public static let system = Remover(trashAsAdmin: askFinder) { path in
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
    }

    struct FinderRefused: LocalizedError {
        var errorDescription: String? {
            L("Finder taşıyamadı ya da izin verilmedi. Uygulamayı Finder'dan Çöp Kutusu'na sürükleyebilirsin.")
        }
    }

    /// Finder asks for the administrator password itself; this app never sees it.
    static let script = """
        on run argv
            with timeout of 300 seconds
                tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)
            end timeout
        end run
        """
    private static let askFinder: @Sendable (String) throws -> Void = { path in
        _ = StorageOverview.run("/usr/bin/osascript", ["-e", script, path])
        var info = stat()
        if lstat(path, &info) == 0 { throw FinderRefused() }
    }
}
