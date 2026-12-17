import SwiftUI
import TokenUsageCore

struct MiniGooseSummaryView: View {
    let status: MiniGooseStatus
    let hostName: String
    let shortName: String

    private var text: String {
        if status.lastError != nil {
            if let age = status.lastSuccessAge, age < 600 {
                return "\(hostName)失联 · \(Int(age / 60)) 分钟前有数据"
            }
            return "\(hostName)失联"
        }
        guard let metrics = status.metrics else {
            return status.isFetching ? "\(hostName)连接中" : "\(hostName)等待数据"
        }

        let cpu = percent(metrics.cpuUsagePercent)
        let memory = percent(metrics.memoryUsedPercent)
        let health: String
        if let value = metrics.healthStatus, !value.isEmpty {
            if let failures = metrics.healthFailures, failures > 0 {
                health = "健康 \(value)(\(failures))"
            } else {
                health = "健康 \(value)"
            }
        } else {
            health = "健康 --"
        }
        return "\(hostName) C\(cpu) · M\(memory) · \(health)"
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundColor(status.severity == .ok ? .secondary : Color(nsColor: .systemOrange))
            .lineLimit(1)
            .help(status.lastError ?? "\(hostName)只读 SSH 指标")
    }

    private func percent(_ value: Double?) -> String {
        guard let value else { return "--" }
        return String(format: "%.0f%%", min(100, max(0, value)))
    }
}

struct MiniGooseStatusCardView: View {
    let status: MiniGooseStatus
    let hostName: String
    let showsExternalDisk: Bool
    let healthTitle: String
    let onRefresh: () -> Void

    private var metrics: MiniGooseMetrics? {
        status.metrics
    }

    private var cpuHistory: [Double] {
        status.history.compactMap(\.metrics.cpuUsagePercent)
    }

    private var memoryHistory: [Double] {
        status.history.compactMap(\.metrics.memoryUsedPercent)
    }

    private var rxHistory: [Double] {
        status.history.compactMap { sample in
            sample.metrics.rxBytesPerSecond.map(Double.init)
        }
    }

    private var txHistory: [Double] {
        status.history.compactMap { sample in
            sample.metrics.txBytesPerSecond.map(Double.init)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            header

            HStack(spacing: 6) {
                compactTile(
                    title: "CPU",
                    value: "\(percent(metrics?.cpuUsagePercent)) · L \(loadText)",
                    help: "load \(loadText)",
                    progress: metrics?.cpuUsagePercent.map { $0 / 100 },
                    trend: chartView(.cpu)
                )
                compactTile(
                    title: "内存",
                    value: "\(bytes(metrics?.appMemoryUsedBytes ?? metrics?.memoryUsedBytes)) / \(bytes(metrics?.memoryTotalBytes)) · S \(bytes(metrics?.swapUsedBytes))",
                    help: memoryDetail.map { "Activity Monitor 口径；\($0)" } ?? "Activity Monitor 口径",
                    progress: metrics?.memoryUsedPercent.map { $0 / 100 },
                    trend: chartView(.memory)
                )
            }

            HStack(spacing: 6) {
                compactTile(
                    title: showsExternalDisk ? "内盘" : "磁盘",
                    value: "\(percent(metrics?.diskUsedPercent)) · \(bytes(metrics?.diskAvailableBytes))",
                    help: "剩余 \(bytes(metrics?.diskAvailableBytes))",
                    progress: metrics?.diskUsedPercent.map { $0 / 100 }
                )
                if showsExternalDisk {
                    compactTile(
                        title: "外盘",
                        value: externalDiskCompactText,
                        help: "剩余 \(bytes(metrics?.externalDiskAvailableBytes))",
                        progress: metrics?.externalDiskUsedPercent.map { $0 / 100 }
                    )
                }
            }

            compactTile(
                title: "网络",
                value: "\(metrics?.networkInterface ?? "--") ↓\(rate(metrics?.rxBytesPerSecond)) ↑\(rate(metrics?.txBytesPerSecond)) · \(pingText)",
                help: "外网 \(pingText)",
                progress: nil,
                trend: chartView(.network)
            )

            HStack(alignment: .firstTextBaseline) {
                Text(healthText)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("开机 \(duration(metrics?.uptimeSeconds)) · \(footerText)")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(hostName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer()
            if status.lastError != nil {
                Label("失联", systemImage: "wifi.exclamationmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: .systemRed), in: RoundedRectangle(cornerRadius: 4))
            } else if status.severity != .ok {
                Label("注意", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: .systemYellow), in: RoundedRectangle(cornerRadius: 4))
            } else {
                Label("正常", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
            Button(action: onRefresh) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .rotationEffect(.degrees(status.isFetching ? 360 : 0))
                    .animation(
                        status.isFetching ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                        value: status.isFetching
                    )
            }
            .buttonStyle(.plain)
            .disabled(status.isFetching)
        }
    }

    private func compactTile(
        title: String,
        value: String,
        help: String,
        progress: Double?,
        trend: AnyView? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Spacer()
                Text(value)
                    .font(.system(size: 10, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            if let progress {
                MiniGooseProgressBar(percentage: progress)
            }
            if let trend {
                trend
            }
        }
        .padding(6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
        .help(help)
    }

    private enum MiniGooseMetricChart {
        case cpu
        case memory
        case network
    }

    private func chartView(_ chart: MiniGooseMetricChart) -> AnyView {
        switch chart {
        case .cpu:
            return AnyView(MiniGooseSparkline(
                values: cpuHistory,
                maxValue: 100,
                color: Color(nsColor: .systemGreen)
            ))
        case .memory:
            return AnyView(MiniGooseSparkline(
                values: memoryHistory,
                maxValue: 100,
                color: Color(nsColor: .systemPurple)
            ))
        case .network:
            return AnyView(MiniGooseDualSparkline(rxValues: rxHistory, txValues: txHistory))
        }
    }

    private var memoryDetail: String? {
        guard let app = metrics?.appMemoryUsedBytes,
              let top = metrics?.memoryUsedBytes,
              top != app else { return nil }
        return "含缓存 \(bytes(top))"
    }

    private var externalDiskCompactText: String {
        guard metrics?.externalDiskUsedPercent != nil || metrics?.externalDiskAvailableBytes != nil else {
            return "未挂载"
        }
        return "\(percent(metrics?.externalDiskUsedPercent)) · \(bytes(metrics?.externalDiskAvailableBytes))"
    }

    private var loadText: String {
        guard let one = metrics?.load1 else { return "--" }
        let five = metrics?.load5.map { String(format: "%.2f", $0) } ?? "--"
        let fifteen = metrics?.load15.map { String(format: "%.2f", $0) } ?? "--"
        return String(format: "%.2f/%@/%@", one, five, fifteen)
    }

    private var pingText: String {
        guard let ping = metrics?.publicPingMilliseconds else { return "不通" }
        return String(format: "%.0fms", ping)
    }

    private var healthText: String {
        if status.lastError != nil {
            return "\(healthTitle)：未知（SSH 失败）"
        }
        guard let value = metrics?.healthStatus, !value.isEmpty else {
            return "\(healthTitle)：--"
        }
        var text = "\(healthTitle)：\(value)"
        if let failures = metrics?.healthFailures {
            text += "（失败 \(failures)）"
        }
        if let age = metrics?.healthAgeSeconds {
            text += " · \(duration(age))"
        }
        return text
    }

    private var footerText: String {
        if let error = status.lastError {
            return "刷新失败：\(error)"
        }
        guard let date = status.lastSuccessAt else {
            return status.isFetching ? "正在采集…" : "尚未采集"
        }
        return "上次成功 \(FormattingHelpers.formatRelativeTime(from: date))"
    }

    private var statusColor: Color {
        switch status.severity {
        case .ok: return Color(nsColor: .systemGreen)
        case .warning: return Color(nsColor: .systemYellow)
        case .critical: return Color(nsColor: .systemRed)
        }
    }

    private func percent(_ value: Double?) -> String {
        guard let value else { return "--" }
        return String(format: "%.0f%%", min(100, max(0, value)))
    }

    private func bytes(_ value: Int?) -> String {
        guard let value, value >= 0 else { return "--" }
        let byte = Double(value)
        if byte >= 1_073_741_824 {
            return String(format: "%.1fGB", byte / 1_073_741_824)
        }
        if byte >= 1_048_576 {
            return String(format: "%.0fMB", byte / 1_048_576)
        }
        return String(format: "%.0fKB", max(0, byte / 1024))
    }

    private func rate(_ value: Int?) -> String {
        guard let value, value >= 0 else { return "--" }
        let byte = Double(value)
        if byte >= 1_048_576 {
            return String(format: "%.1fMB/s", byte / 1_048_576)
        }
        return String(format: "%.0fKB/s", byte / 1024)
    }

    private func duration(_ seconds: Int?) -> String {
        guard let seconds, seconds >= 0 else { return "--" }
        if seconds < 60 {
            return "\(seconds)秒"
        }
        if seconds < 3600 {
            return "\(seconds / 60)分钟"
        }
        if seconds < 86_400 {
            return "\(seconds / 3600)小时"
        }
        return "\(seconds / 86_400)天"
    }
}

private struct MiniGooseProgressBar: View {
    let percentage: Double

    init(percentage: Double) {
        self.percentage = min(1, max(0, percentage))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.secondary.opacity(0.15))
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.primary.opacity(0.75))
                    .frame(width: geometry.size.width * percentage)
            }
        }
        .frame(height: 4)
    }
}

/// A tiny Activity-Monitor-style trend line. The data comes from the existing
/// successful SSH polls; drawing the curve itself does not increase polling.
private struct MiniGooseSparkline: View {
    let values: [Double]
    let maxValue: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            if values.count < 2 {
                waitingView
            } else {
                canvas(size: geometry.size)
            }
        }
        .frame(height: 18)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.primary.opacity(0.03))
        )
    }

    private var waitingView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.primary.opacity(0.03))
            Text("采样中 \(values.count)/2")
                .font(.system(size: 8))
                .foregroundColor(.secondary)
        }
    }

    private func canvas(size: CGSize) -> some View {
        Canvas { context, _ in
            drawBaseline(in: &context, size: size)
            let points = normalizedPoints(values: values, maxValue: maxValue, size: size)
            let line = Self.pathForTesting(points: points)

            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [color.opacity(0.28), color.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            ))
            context.stroke(line, with: .color(color), lineWidth: 1.3)
        }
    }

    private func drawBaseline(in context: inout GraphicsContext, size: CGSize) {
        var baseline = Path()
        baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
        baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
        context.stroke(baseline, with: .color(.secondary.opacity(0.25)), lineWidth: 0.5)
    }

    private func normalizedPoints(values: [Double], maxValue: Double, size: CGSize) -> [CGPoint] {
        let safeMax = max(maxValue, values.max() ?? 0, 0.0001)
        return values.enumerated().map { index, value in
            CGPoint(
                x: size.width * CGFloat(index) / CGFloat(max(1, values.count - 1)),
                y: size.height * (1 - CGFloat(max(0, min(safeMax, value)) / safeMax))
            )
        }
    }

    fileprivate static func pathForTesting(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)

        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        for index in 1..<(points.count - 1) {
            let current = points[index]
            let next = points[index + 1]
            let midpoint = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
            path.addQuadCurve(to: midpoint, control: current)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }
}

private struct MiniGooseDualSparkline: View {
    let rxValues: [Double]
    let txValues: [Double]

    var body: some View {
        GeometryReader { geometry in
            if min(rxValues.count, txValues.count) < 2 {
                ZStack {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(0.03))
                    Text("采样中 \(min(rxValues.count, txValues.count))/2")
                        .font(.system(size: 8))
                        .foregroundColor(.secondary)
                }
            } else {
                Canvas { context, size in
                    var baseline = Path()
                    baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
                    baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                    context.stroke(baseline, with: .color(.secondary.opacity(0.25)), lineWidth: 0.5)

                    let safeMax = max(
                        rxValues.max() ?? 0,
                        txValues.max() ?? 0,
                        0.0001
                    )
                    draw(
                        rxValues,
                        in: &context,
                        size: size,
                        maxValue: safeMax,
                        color: Color(nsColor: .systemBlue)
                    )
                    draw(
                        txValues,
                        in: &context,
                        size: size,
                        maxValue: safeMax,
                        color: Color(nsColor: .systemOrange)
                    )
                }
            }
        }
        .frame(height: 18)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.primary.opacity(0.03))
        )
    }

    private func draw(
        _ values: [Double],
        in context: inout GraphicsContext,
        size: CGSize,
        maxValue: Double,
        color: Color
    ) {
        let points = values.enumerated().map { index, value in
            CGPoint(
                x: size.width * CGFloat(index) / CGFloat(max(1, values.count - 1)),
                y: size.height * (1 - CGFloat(max(0, min(maxValue, value)) / maxValue))
            )
        }
        let path = MiniGooseSparkline.pathForTesting(points: points)
        context.stroke(path, with: .color(color), lineWidth: 1.2)
    }
}
