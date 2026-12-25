<div align="center">

<img src="docs/icon.png" alt="" width="112">

# Mac Cooler

Shows what is slowing your Mac down and what is filling its disk.<br>Written in SwiftUI, no third-party dependencies, makes no network connections.

![macOS 26+](https://img.shields.io/badge/macOS-26%2B-257DE0) ![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F47230) [![MIT](https://img.shields.io/badge/license-MIT-00B894)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/overview-dark.png">
  <img src="docs/en/overview-light.png" alt="Overview screen" width="820">
</picture>

</div>

## What it does

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/performance-dark.png">
  <img src="docs/en/performance-light.png" alt="Performance" width="100%">
</picture>

**Performance**<br>Live 60-second graphs of CPU, temperature, memory, GPU, disk and network, plus every core. No admin password needed. Samples only while the page is on screen.

<table>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/memory-dark.png">
  <img src="docs/en/memory-light.png" alt="Memory" width="100%">
</picture>

**Memory**<br>Lists the biggest memory users. For background processes such as <code>node</code> it shows the command and folder, so you can close the right one.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/cleanup-dark.png">
  <img src="docs/en/cleanup-light.png" alt="Cleanup" width="100%">
</picture>

**Cleanup**<br>Finds caches, old logs, developer tool files, build output and old installers. Each item says what deleting it costs, and only what apps rebuild on their own is preselected.

</td>
</tr>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/apps-dark.png">
  <img src="docs/en/apps-light.png" alt="Apps" width="100%">
</picture>

**Apps**<br>Uninstalls an app together with the files it leaves behind, and finds files left by apps you already removed.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/files-dark.png">
  <img src="docs/en/files-light.png" alt="Large Files" width="100%">
</picture>

**Large Files**<br>Files over 100 MB, exact duplicates, and models from Ollama, LM Studio and Hugging Face. One copy of a duplicate always stays.

</td>
</tr>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/map-dark.png">
  <img src="docs/en/map-light.png" alt="Disk map" width="100%">
</picture>

**Disk map**<br>Draws folders as boxes sized by the space they take. Read-only.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/en/system-dark.png">
  <img src="docs/en/system-light.png" alt="System storage" width="100%">
</picture>

**System storage**<br>Breaks down used space, and shows the part it could not read on its own line.

</td>
</tr>
</table>

The **Battery** page shows health, cycles and temperature. The **Automation** page sets up regular cleanup and alerts, all off until you turn them on. A small summary sits in the menu bar.

<sub>The data in the screenshots is made up.</sub>

## Install

Requires macOS 26 and Swift 6.2 (Xcode 26). There is no prebuilt download; build it from source:

```sh
git clone https://github.com/ahmetulkr/maccooler.git
cd maccooler
./scripts/build-app.sh
open "dist/Mac Cooler.app"
```

Move the app to `/Applications` if you want it to open at login.

**Full Disk Access** is optional. It lets the app measure the Trash, protected folders and other apps' containers: System Settings > Privacy & Security > Full Disk Access. The app is signed ad hoc, so you may need to grant it again after rebuilding.

## Languages

English, Turkish, German, French and Spanish. The app follows the language of macOS. To change it for Mac Cooler only: System Settings > General > Language & Region > Applications.

To add a language, copy `Localization/en.lproj`, translate the values and open a pull request. Corrections are welcome too.

## Safety rules

**Deleting**
- Cleanup only removes paths matching the allowlist in `CleanupPolicy` and `Catalog`. The rule is applied during the scan and again right before deletion.
- Everything goes to the **Trash**, so you can put it back. Two exceptions are permanent: emptying the Trash, and caches if you turn on "Delete caches without using the Trash".
- Accounts, passwords, iCloud state and company security agents are never offered.
- Uninstalling matches files by bundle ID. Files that only share the app's name are listed but not selected. Apple's apps cannot be removed.
- Duplicates are compared byte for byte (SHA-256), and a file that changed since the scan is skipped.
- Symlinks, other users' files, `com.apple.*` caches and system volumes are out of scope.
- Items used by a running process are skipped.

**Closing processes**
- macOS's own background processes are grouped under one row and cannot be closed.
- Windowed apps get a normal quit request and can ask about unsaved work. Background processes close without asking.
- Before closing, the app checks that the PID still belongs to the same process.

**Why is there no "free up RAM" button?** `purge` only drops the disk cache. It does not return memory held by apps.

**Where does the temperature come from?** macOS has no public API for it, so the app reads Apple Silicon's own sensors through undocumented IOKit functions and shows the hottest processor sensor. A future macOS version could break this; the rest of the app would keep working.

## Development

```sh
swift test                  # tests
./scripts/screenshots.sh    # images in docs/, needs screen recording permission
```

| Folder | Contents |
|---|---|
| `Sources/MacCoolerCore` | Measurement, cleanup rules, processes |
| `Sources/MacCooler` | SwiftUI interface |
| `Localization` | Translations |
| `Tests` | Core tests |

[Issues](https://github.com/ahmetulkr/maccooler/issues) and pull requests are welcome. Please add a test when changing the deletion rules.

## License

[MIT](LICENSE)
