import AppKit
import SwiftUI

enum Palette {
    static let blue = dynamic(0x257DE0, 0x338CED)
    static let orange = dynamic(0xF47230, 0xE76624)
    static let aqua = dynamic(0x00B894, 0x00A888)
    static let yellow = dynamic(0xF2A600, 0xD28E05)
    static let empty = Color.primary.opacity(0.10)

    private static func dynamic(_ light: Int, _ dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        })
    }
}

struct Segment: Identifiable {
    var id: String { name }
    let name: String
    let bytes: UInt64
    let color: Color
    var note = ""
}

/// One stacked bar plus a legend that doubles as its table.
struct SegmentedUsage: View {
    let segments: [Segment]
    let format: (UInt64) -> String
    @State private var hovered: String?

    private var total: Double { max(1, segments.reduce(0) { $0 + Double($1.bytes) }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { proxy in
                let width = proxy.size.width - CGFloat(max(0, segments.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(segments) { segment in
                        Rectangle()
                            .fill(segment.color)
                            .opacity(hovered == nil || hovered == segment.id ? 1 : 0.35)
                            .frame(width: max(0, width * Double(segment.bytes) / total))
                            .onHover { hovered = $0 ? segment.id : nil }
                            .help("\(segment.name): \(format(segment.bytes))")
                    }
                }
            }
            .frame(height: 22)
            .clipShape(.rect(cornerRadius: 6))
            .accessibilityHidden(true)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                ForEach(segments) { segment in
                    GridRow {
                        RoundedRectangle(cornerRadius: 3).fill(segment.color).frame(width: 11, height: 11)
                        Text(segment.name)
                        Text(segment.note).foregroundStyle(.secondary).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(format(segment.bytes)).monospacedDigit().gridColumnAlignment(.trailing)
                    }
                    .fontWeight(hovered == segment.id ? .semibold : .regular)
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.callout)
        }
    }
}

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title { Text(title).font(.headline) }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.07)) }
    }
}

/// A finding with what to do about it.
struct Finding<Action: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let text: String
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(tint).frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            action.fixedSize()
        }
        .padding(.vertical, 4)
    }
}

struct Page<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.largeTitle.bold())
                    Text(subtitle).foregroundStyle(.secondary)
                }
                content
            }
            .padding(28)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

struct AppIcon: View {
    let path: String?
    var body: some View {
        Group {
            if let path {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
            } else {
                Image(systemName: "terminal").foregroundStyle(.secondary)
            }
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }
}
