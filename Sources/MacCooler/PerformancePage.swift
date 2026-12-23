import AppKit
import Charts
import MacCoolerCore
import Observation
import SwiftUI

/// Samples once a second, only while the Performance page is on screen.
@MainActor @Observable
final class PerformanceMonitor {
    static let span = 60
    var samples: [PerformanceSample] = []
    @ObservationIgnored private let sampler = PerformanceSampler()

    var latest: PerformanceSample? { samples.last }

    func run() async {
        while !Task.isCancelled {
            if NSApp.occlusionState.contains(.visible), let sample = await sampler.sample() {
                // After a pause the old curve no longer connects to the present.
                if let last = samples.last, sample.date.timeIntervalSince(last.date) > 5 { samples = [] }
                samples.append(sample)
                samples.removeAll { sample.date.timeIntervalSince($0.date) > Double(Self.span) + 1 }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

enum Metric: String, CaseIterable, Identifiable {
    case cpu, temperature, memory, gpu, disk, network
    var id: Self { self }

    struct Line: Identifiable {
        let name: String
        let color: Color
        let value: (PerformanceSample) -> Double?
        var id: String { name }
    }

    var title: String {
        switch self {
        case .cpu: L("İşlemci")
        case .temperature: L("Sıcaklık")
        case .memory: L("Bellek")
        case .gpu: L("Grafik işlemci")
        case .disk: L("Disk")
        case .network: L("Ağ")
        }
    }

    var lines: [Line] {
        switch self {
        case .cpu: [Line(name: title, color: Palette.blue) { $0.cpu * 100 }]
        case .temperature: [Line(name: title, color: Palette.blue) { $0.temperature }]
        case .memory: [Line(name: title, color: Palette.blue) {
            $0.memoryTotal == 0 ? nil : Double($0.memoryUsed) / Double($0.memoryTotal) * 100
        }]
        case .gpu: [Line(name: title, color: Palette.blue) { $0.gpu.map { $0 * 100 } }]
        case .disk: [Line(name: L("Okuma"), color: Palette.blue) { $0.diskRead },
                     Line(name: L("Yazma"), color: Palette.orange) { $0.diskWrite }]
        case .network: [Line(name: L("İndirme"), color: Palette.blue) { $0.networkIn },
                        Line(name: L("Yükleme"), color: Palette.orange) { $0.networkOut }]
        }
    }

    func text(_ value: Double) -> String {
        switch self {
        case .cpu, .memory, .gpu: percent(Int(value.rounded()))
        case .temperature: "\(Int(value.rounded())) °C"
        case .disk, .network: UInt64(max(0, value)).size + L("/sn")
        }
    }

    func summary(_ sample: PerformanceSample) -> String {
        let values = lines.compactMap { $0.value(sample) }
        guard !values.isEmpty else { return "–" }
        return text(values.reduce(0, +))
    }

    /// Shares and temperature keep a fixed scale, so the height of a curve always means the same.
    func scale(_ samples: [PerformanceSample]) -> ClosedRange<Double> {
        switch self {
        case .cpu, .memory, .gpu: return 0...100
        case .temperature: return 20...110
        case .disk, .network:
            let highest = samples.flatMap { sample in lines.compactMap { $0.value(sample) } }.max() ?? 0
            var top = 100_000.0
            for step in [2.5, 2, 2].cycled(30) where top < highest { top *= step }
            return 0...top
        }
    }
}

private extension Array {
    func cycled(_ count: Int) -> [Element] { (0..<count).map { self[$0 % self.count] } }
}

struct PerformancePage: View {
    @Environment(Model.self) private var model
    @AppStorage("metric") private var metric: Metric = .cpu

    var body: some View {
        let monitor = model.performance
        Page(title: L("Performans"), subtitle: L("Son 60 saniye, saniyede bir güncellenir.")) {
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 8) {
                    ForEach(Metric.allCases) { item in
                        MetricTile(metric: item, samples: monitor.samples, isSelected: item == metric) { metric = item }
                    }
                }
                .frame(width: 196)
                VStack(spacing: 18) {
                    Card {
                        HStack(alignment: .firstTextBaseline) {
                            Text(metric.title).font(.title2.weight(.semibold))
                            Spacer()
                            Text(monitor.latest.map(metric.summary) ?? "–")
                                .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                        }
                        MetricChart(metric: metric, samples: monitor.samples).frame(height: 230)
                        details(monitor.latest)
                    }
                    if metric == .cpu, let cores = monitor.latest?.cores, !cores.isEmpty {
                        Card(title: L("Çekirdekler")) {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 14) {
                                ForEach(cores.indices, id: \.self) { index in
                                    CoreCell(index: index, samples: monitor.samples)
                                }
                            }
                        }
                    }
                }
            }
        }
        .task { if !model.isDemo { await monitor.run() } }
    }

    @ViewBuilder
    private func details(_ sample: PerformanceSample?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch metric {
            case .cpu:
                row(L("Çip"), Hardware.current.chip)
                if Hardware.current.efficiencyCores > 0 {
                    row(L("Çekirdek"), L("\(Hardware.current.performanceCores) performans, \(Hardware.current.efficiencyCores) verimlilik"))
                } else {
                    row(L("Çekirdek"), "\(Hardware.current.cores)")
                }
                row(L("Sıcaklık"), sample.map(Metric.temperature.summary) ?? "–")
            case .temperature:
                let state = ProcessInfo.processInfo.thermalState
                HStack {
                    Text(L("macOS ısı durumu")).foregroundStyle(.secondary)
                    Spacer()
                    Label(name(state), systemImage: state.rawValue >= 2 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(state.rawValue >= 2 ? .orange : .primary)
                }
                Text(sample != nil && sample?.temperature == nil
                     ? L("Bu Mac'in sıcaklık sensörleri okunamadı.")
                     : L("İşlemcideki en sıcak sensör. Yoğun işte 90 °C üstü görülebilir; macOS gerekirse hızı kendisi düşürür."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .memory:
                row(L("Kullanılan"), sample.map { "\($0.memoryUsed.memorySize) / \($0.memoryTotal.memorySize)" } ?? "–")
                row(L("Swap"), model.memory.swapUsed.memorySize)
            case .gpu:
                if sample != nil, sample?.gpu == nil { Text(L("Grafik işlemci kullanımı okunamadı.")).foregroundStyle(.secondary) }
            case .disk, .network:
                ForEach(metric.lines) { line in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(line.color).frame(width: 11, height: 11)
                        Text(line.name)
                        Spacer()
                        Text(sample.flatMap(line.value).map(metric.text) ?? "–").monospacedDigit()
                    }
                }
            }
        }
        .font(.callout)
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
    }

    private func name(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: L("Normal")
        case .fair: L("Biraz ısındı")
        case .serious: L("Sıcak, hız düşebilir")
        case .critical: L("Çok sıcak, hız düşürülüyor")
        @unknown default: "–"
        }
    }
}

private struct MetricTile: View {
    let metric: Metric
    let samples: [PerformanceSample]
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(metric.title).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(samples.last.map(metric.summary) ?? "–").foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
                .font(.callout)
                Sparkline(samples: samples, scale: metric.scale(samples), lines: metric.lines).frame(height: 30)
            }
            .padding(10)
            .background(isSelected ? AnyShapeStyle(.primary.opacity(0.10)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct CoreCell: View {
    let index: Int
    let samples: [PerformanceSample]

    var body: some View {
        let value: (PerformanceSample) -> Double? = { index < $0.cores.count ? $0.cores[index] * 100 : nil }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(index + 1)").foregroundStyle(.secondary)
                Spacer()
                Text(samples.last.flatMap(value).map(Metric.cpu.text) ?? "–").monospacedDigit()
            }
            .font(.caption)
            Sparkline(samples: samples, scale: 0...100, lines: [.init(name: "", color: Palette.blue, value: value)])
                .frame(height: 34)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A cheap curve without axes; six or more of them redraw every second.
private struct Sparkline: View {
    let samples: [PerformanceSample]
    let scale: ClosedRange<Double>
    let lines: [Metric.Line]

    var body: some View {
        Canvas { context, size in
            guard let end = samples.last?.date else { return }
            for line in lines {
                var path = Path()
                for sample in samples {
                    guard let value = line.value(sample) else { continue }
                    let age = end.timeIntervalSince(sample.date)
                    let share = (value - scale.lowerBound) / (scale.upperBound - scale.lowerBound)
                    let point = CGPoint(x: size.width * (1 - age / Double(PerformanceMonitor.span)),
                                        y: 1 + (size.height - 2) * (1 - min(1, max(0, share))))
                    if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
                }
                if lines.count == 1, let last = path.currentPoint {
                    var area = path
                    area.addLine(to: CGPoint(x: last.x, y: size.height))
                    area.addLine(to: CGPoint(x: path.boundingRect.minX, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .color(line.color.opacity(0.15)))
                }
                context.stroke(path, with: .color(line.color), style: .init(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .background(alignment: .bottom) { Rectangle().fill(Palette.empty).frame(height: 1) }
        .accessibilityHidden(true)
    }
}

private struct MetricChart: View {
    let metric: Metric
    let samples: [PerformanceSample]
    @State private var hovered: Double?

    private func age(_ sample: PerformanceSample) -> Double {
        -(samples.last?.date.timeIntervalSince(sample.date) ?? 0)
    }

    var body: some View {
        let scale = metric.scale(samples), lines = metric.lines
        let marked = hovered.flatMap { x in samples.min { abs(age($0) - x) < abs(age($1) - x) } }
        Chart {
            ForEach(lines) { line in
                ForEach(samples, id: \.date) { sample in
                    if let value = line.value(sample) {
                        if lines.count == 1 {
                            AreaMark(x: .value("s", age(sample)), yStart: .value("0", scale.lowerBound), yEnd: .value(line.name, value))
                                .foregroundStyle(line.color.opacity(0.15))
                        }
                        LineMark(x: .value("s", age(sample)), y: .value(line.name, value), series: .value("", line.name))
                            .foregroundStyle(line.color).lineStyle(.init(lineWidth: 2, lineJoin: .round))
                    }
                }
            }
            if let marked {
                RuleMark(x: .value("s", age(marked))).foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1))
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        tooltip(marked, lines)
                    }
            }
        }
        .chartXScale(domain: -Double(PerformanceMonitor.span)...0)
        .chartYScale(domain: scale)
        .chartXAxis {
            AxisMarks(values: [-60.0, -45, -30, -15, 0]) { mark in
                AxisGridLine().foregroundStyle(Palette.empty)
                AxisValueLabel(anchor: mark.index == 0 ? .topLeading : mark.index == 4 ? .topTrailing : .top) {
                    if let x = mark.as(Double.self) { Text(x == 0 ? L("şimdi") : L("\(Int(-x)) sn")) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: metric == .temperature ? [20, 50, 80, 110] : (0...4).map { scale.upperBound * Double($0) / 4 }) { mark in
                AxisGridLine().foregroundStyle(Palette.empty)
                AxisValueLabel { if let y = mark.as(Double.self) { Text(metric.text(y)) } }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(.rect).onContinuousHover { phase in
                    guard case .active(let point) = phase, let frame = proxy.plotFrame else { hovered = nil; return }
                    hovered = proxy.value(atX: point.x - geometry[frame].minX, as: Double.self)
                }
            }
        }
        .animation(nil, value: samples.last?.date)
        .accessibilityLabel(metric.title)
    }

    private func tooltip(_ sample: PerformanceSample, _ lines: [Metric.Line]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("\(Int(-age(sample).rounded())) sn önce")).foregroundStyle(.secondary)
            ForEach(lines) { line in
                HStack(spacing: 6) {
                    Circle().fill(line.color).frame(width: 7, height: 7)
                    if lines.count > 1 { Text(line.name) }
                    Text(line.value(sample).map(metric.text) ?? "–").monospacedDigit().fontWeight(.semibold)
                }
            }
        }
        .font(.caption).padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
    }
}
