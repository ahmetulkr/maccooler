import AppKit
import MacCoolerCore
import SwiftUI

extension FileCategory {
    var title: String {
        switch self {
        case .media: L("Medya")
        case .code: L("Kod ve kitaplık")
        case .archive: L("Arşiv ve disk imajı")
        case .other: L("Diğer")
        }
    }
    var color: Color {
        switch self {
        case .media: Palette.blue
        case .code: Palette.orange
        case .archive: Palette.aqua
        case .other: Color(nsColor: .systemGray)
        }
    }
}

struct MapPage: View {
    @Environment(Model.self) private var model
    @State private var hovered: DiskNode?

    var body: some View {
        Page(title: L("Disk Haritası"), subtitle: L("Her kutu bir dosya ya da klasör. Kutu ne kadar büyükse o kadar yer kaplıyor.")) {
            HStack {
                Button(L("Ev Klasörü")) { model.scanTree(NSHomeDirectory()) }
                Button(L("Tüm Disk")) { model.scanTree("/System/Volumes/Data") }
                Button(L("Klasör Seç…"), action: chooseFolder)
                Spacer()
                if model.isScanningTree {
                    ProgressView().controlSize(.small)
                    Text(model.treeProgress.size).monospacedDigit().foregroundStyle(.secondary)
                    Button(L("Durdur")) { model.cancelTree() }
                }
            }
            if let node = model.treePath.last {
                breadcrumb
                Card {
                    TreemapView(node: node, hovered: $hovered, open: open)
                        .frame(height: 380)
                    HStack(spacing: 16) {
                        ForEach(FileCategory.allCases, id: \.self) { category in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 3).fill(category.color).frame(width: 11, height: 11)
                                Text(category.title)
                            }
                        }
                    }
                    .font(.callout)
                    Text(hovered.map { "\($0.bytes.size)   \($0.path)" }
                         ?? L("Ayrıntı için kutunun üstüne gel, içine girmek için tıkla. Kapalı klasörler en çok yer tutan türün rengindedir."))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                contents(node)
                if model.treeUnreadable > 0 {
                    Text(L("\(model.treeUnreadable) klasör izin olmadığı için okunamadı, toplamlara dahil değil."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if !model.isScanningTree {
                ContentUnavailableView(L("Taranacak yeri seç"), systemImage: "square.grid.3x3.square",
                                       description: Text(L("Tarama yalnızca okur. macOS bazı klasörler için izin sorabilir.")))
                    .frame(maxWidth: .infinity, minHeight: 320)
            }
        }
    }

    private var breadcrumb: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(model.treePath.enumerated()), id: \.element.id) { index, node in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                    Button(node.name) {
                        model.treePath.removeSubrange((index + 1)...)
                        hovered = nil
                    }
                    .buttonStyle(.borderless)
                    .disabled(index == model.treePath.count - 1)
                }
            }
        }
    }

    private func contents(_ node: DiskNode) -> some View {
        Card(title: "\(node.name): \(node.bytes.size)") {
            ForEach(node.children.prefix(25)) { child in
                HStack(spacing: 10) {
                    Image(systemName: child.isDirectory ? "folder.fill" : "doc.fill")
                        .foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                    if child.isDirectory && !child.children.isEmpty {
                        Button(child.name) { open(child) }.buttonStyle(.link)
                    } else {
                        Text(child.name)
                    }
                    Spacer()
                    Text((Double(child.bytes) / Double(max(1, node.bytes)))
                        .formatted(.percent.precision(.fractionLength(0)).locale(appLocale)))
                        .foregroundStyle(.secondary)
                    Text(child.bytes.size).monospacedDigit().frame(width: 84, alignment: .trailing)
                    Button(L("Finder'da Göster"), systemImage: "magnifyingglass") { Model.reveal(child.path) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help(child.path)
                }
                .lineLimit(1)
            }
            let rest = node.children.dropFirst(25).reduce(node.remainder) { $0 + $1.bytes }
            if rest > 0 {
                HStack {
                    Text(L("Küçük dosyalar ve kalanlar"))
                    Spacer()
                    Text(rest.size).monospacedDigit()
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    private func open(_ node: DiskNode) {
        guard node.isDirectory, !node.children.isEmpty else { return }
        model.treePath.append(node)
        hovered = nil
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L("Tara")
        if panel.runModal() == .OK, let url = panel.url { model.scanTree(url.path) }
    }
}

private struct TreemapView: View {
    let node: DiskNode
    @Binding var hovered: DiskNode?
    let open: (DiskNode) -> Void
    @State private var tiles: [Tile] = []

    struct Tile {
        let rect: CGRect
        let node: DiskNode
        /// The direct child of the shown folder that a click opens.
        let top: DiskNode
        let isLeaf: Bool
    }

    var body: some View {
        // Read here, not only inside the Canvas renderer, so changes trigger a redraw.
        let tiles = tiles, hovered = hovered
        GeometryReader { proxy in
            Canvas { context, _ in
                for tile in tiles { draw(tile, in: context) }
                if let hovered, let tile = tiles.last(where: { $0.node === hovered }) {
                    context.stroke(Path(tile.rect.insetBy(dx: 1, dy: 1)), with: .color(.primary), lineWidth: 2)
                }
            }
            .contentShape(.rect)
            .onContinuousHover { phase in
                if case .active(let point) = phase { self.hovered = tile(at: point)?.node } else { self.hovered = nil }
            }
            .onTapGesture { point in
                if let top = tile(at: point)?.top { open(top) }
            }
            .onChange(of: proxy.size, initial: true) { _, size in rebuild(size) }
            .onChange(of: ObjectIdentifier(node)) { rebuild(proxy.size) }
            .accessibilityLabel(L("\(node.name) disk haritası. İçerik aşağıda liste olarak da var."))
        }
        .contextMenu {
            if let hovered { Button(L("Finder'da Göster")) { Model.reveal(hovered.path) } }
        }
    }

    private func tile(at point: CGPoint) -> Tile? { tiles.last { $0.rect.contains(point) } }

    private func draw(_ tile: Tile, in context: GraphicsContext) {
        let rect = tile.rect.insetBy(dx: 0.75, dy: 0.75)
        guard rect.width > 0, rect.height > 0 else { return }
        let shape = Path(roundedRect: rect, cornerRadius: min(4, rect.width / 4, rect.height / 4))
        if tile.isLeaf {
            context.fill(shape, with: .color(tile.node.category.color))
        } else {
            context.fill(shape, with: .color(.primary.opacity(0.09)))
        }
        guard tile.rect.width > 56, rect.height > 16 else { return }
        var clipped = context
        clipped.clip(to: Path(rect.insetBy(dx: 4, dy: 0)))
        let label = Text(tile.node.name).font(.system(size: 11, weight: tile.isLeaf ? .regular : .semibold))
            .foregroundStyle(tile.isLeaf ? Color.black.opacity(0.85) : Color.primary)
        clipped.draw(label, at: CGPoint(x: rect.minX + 5, y: rect.minY + 2), anchor: .topLeading)
    }

    private func rebuild(_ size: CGSize) {
        var result: [Tile] = []
        func place(_ parent: DiskNode, _ rect: CGRect, _ top: DiskNode?, _ depth: Int) {
            let values = parent.children.map { Double($0.bytes) } + [Double(parent.remainder)]
            // The remainder goes last and stays blank: it is many small files, not one item.
            for (child, frame) in zip(parent.children, Treemap.layout(values, in: rect)) {
                guard frame.width >= 3, frame.height >= 3 else { continue }
                // Checked as plain numbers: CGRect.height turns a negative height positive.
                let header: CGFloat = frame.width > 56 ? 18 : 3
                let width = frame.width - 6, height = frame.height - header - 3
                let nests = depth < 5 && !child.children.isEmpty && width > 24 && height > 14
                result.append(Tile(rect: frame, node: child, top: top ?? child, isLeaf: !nests))
                if nests {
                    let inner = CGRect(x: frame.minX + 3, y: frame.minY + header, width: width, height: height)
                    place(child, inner, top ?? child, depth + 1)
                }
            }
        }
        place(node, CGRect(origin: .zero, size: size), nil, 0)
        tiles = result
    }
}
