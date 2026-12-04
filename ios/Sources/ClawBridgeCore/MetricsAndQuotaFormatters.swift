import Foundation
import ClawBridgeProtocol

// MARK: - Context Usage Severity

public enum ContextUsageSeverity: String, Codable, Sendable, Equatable {
    case normal = "NORMAL"     // < 60%
    case warning = "WARNING"   // 60% ..< 85%
    case critical = "CRITICAL" // >= 85%
}

// MARK: - Real-Time Session Metrics Formatter (1:1 Port of SessionDetailScreen.kt & MetricsAndCacheAuditTest.kt)

public enum MetricsFormatter {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Formats TPS (`>= 100.0` -> `"142"`, `< 100.0` -> `"88.4"`), using HALF_UP rounding to match Android `String.format`.
    public static func formatTpsValue(_ tps: Double) -> String {
        if tps >= 100.0 {
            let rounded = Int(tps.rounded(.toNearestOrAwayFromZero))
            return "\(rounded)"
        } else {
            let scaled = (tps * 10.0).rounded(.toNearestOrAwayFromZero) / 10.0
            return String(format: "%.1f", locale: posixLocale, scaled)
        }
    }

    /// Formats compact token counts (`>= 1M` -> `"1.25M"`, `>= 1k` -> `"1.3k"`, else `"640"`).
    public static func formatCompactTokens(_ tokens: Int64) -> String {
        let v = max(0, tokens)
        if v >= 1_000_000 {
            let scaled = (Double(v) / 10_000.0).rounded(.toNearestOrAwayFromZero) / 100.0
            return String(format: "%.2fM", locale: posixLocale, scaled)
        } else if v >= 1_000 {
            let scaled = (Double(v) / 100.0).rounded(.toNearestOrAwayFromZero) / 10.0
            return String(format: "%.1fk", locale: posixLocale, scaled)
        } else {
            return "\(v)"
        }
    }

    /// Formats TTFT latency (`>= 10_000ms` -> `"12.3s"`, `>= 1_000ms` -> `"9.21s"`, `< 1_000ms` -> `"640ms"`).
    public static func formatLatencyMs(_ ms: Int64) -> String {
        let v = max(0, ms)
        if v >= 10_000 {
            let scaled = (Double(v) / 100.0).rounded(.toNearestOrAwayFromZero) / 10.0
            return String(format: "%.1fs", locale: posixLocale, scaled)
        } else if v >= 1_000 {
            let scaled = (Double(v) / 10.0).rounded(.toNearestOrAwayFromZero) / 100.0
            return String(format: "%.2fs", locale: posixLocale, scaled)
        } else {
            return "\(v)ms"
        }
    }

    /// Formats USD cost estimation (`>= $1` -> `"$46.78"`, `>= $0.01` -> `"$0.023"`, `> $0` -> `"$0.0045"`, else `"$0.00"`).
    public static func formatUsdShort(_ usd: Double) -> String {
        let v = max(0.0, usd)
        if v >= 1.0 {
            return String(format: "$%.2f", locale: posixLocale, v)
        } else if v >= 0.01 {
            return String(format: "$%.3f", locale: posixLocale, v)
        } else if v > 0.0 {
            return String(format: "$%.4f", locale: posixLocale, v)
        } else {
            return "$0.00"
        }
    }

    /// Primary collapsed metrics bar hero speed text (`"≈142 t/s"`, `"生成中..."`, `"E2E 96.4 t/s"`, or `"统计"`).
    public static func formatHeroSpeed(_ metrics: SessionMetricsState) -> String {
        let isGenerating = metrics.state == "generating"
        if let decode = metrics.decodeTps {
            let prefix = metrics.decodeTpsEstimated ? "≈" : ""
            return "\(prefix)\(formatTpsValue(decode)) t/s"
        } else if isGenerating {
            return "生成中..."
        } else if let e2e = metrics.e2eTps {
            let prefix = metrics.e2eTpsEstimated ? "≈" : ""
            return "E2E \(prefix)\(formatTpsValue(e2e)) t/s"
        } else {
            return "统计"
        }
    }

    /// Collapsed bar output tokens label (`"≈1.3k tok"`), or `nil` when hidden.
    public static func formatOutputTokensBadge(_ metrics: SessionMetricsState) -> String? {
        let isGenerating = metrics.state == "generating"
        guard metrics.outputTokens > 0 || isGenerating else { return nil }
        let prefix = metrics.outputTokensEstimated ? "≈" : ""
        return "\(prefix)\(formatCompactTokens(metrics.outputTokens)) tok"
    }

    /// Collapsed bar current-turn cost label (`"预估 ≈$0.023"`), or `nil` when hidden.
    public static func formatReplyCostBadge(_ metrics: SessionMetricsState) -> String? {
        guard let replyCost = metrics.estCostReply,
              (replyCost > 0.0 || metrics.outputTokens > 0) else {
            return nil
        }
        let prefix = metrics.costEstimated ? "≈" : ""
        return "预估 \(prefix)\(formatUsdShort(replyCost))"
    }

    public static func formatTtftCell(_ metrics: SessionMetricsState) -> String {
        guard let ms = metrics.ttftMs else { return "--" }
        let prefix = metrics.ttftEstimated ? "≈" : ""
        return "\(prefix)\(formatLatencyMs(ms))"
    }

    public static func formatE2eTpsCell(_ metrics: SessionMetricsState) -> String {
        guard let tps = metrics.e2eTps else { return "--" }
        let prefix = metrics.e2eTpsEstimated ? "≈" : ""
        return "\(prefix)\(formatTpsValue(tps)) t/s"
    }

    /// Returns `nil` when `cacheHitPct == nil` so Codex/unsupported engines cleanly hide the cache cell.
    public static func formatCacheHitCell(_ metrics: SessionMetricsState) -> String? {
        guard let hit = metrics.cacheHitPct else { return nil }
        return String(format: "%.1f%%", locale: posixLocale, hit)
    }

    public static func formatContextUsage(_ metrics: SessionMetricsState) -> (
        detailText: String,
        progressFraction: Double,
        severity: ContextUsageSeverity
    )? {
        guard let rawPct = metrics.contextPct else { return nil }
        let clampedPct = min(100.0, max(0.0, rawPct))
        let severity: ContextUsageSeverity = {
            if clampedPct >= 85.0 { return .critical }
            if clampedPct >= 60.0 { return .warning }
            return .normal
        }()
        let pctStr = String(format: "%.1f%%", locale: posixLocale, clampedPct)
        let detail: String
        if let used = metrics.contextUsed, let maxTok = metrics.contextMax, maxTok > 0 {
            detail = "\(formatCompactTokens(used)) / \(formatCompactTokens(maxTok)) · \(pctStr)"
        } else {
            detail = pctStr
        }
        return (detail, clampedPct / 100.0, severity)
    }

    public static func formatSessionCostSummary(_ metrics: SessionMetricsState) -> String {
        let costStr = metrics.estCostSession.map { formatUsdShort($0) } ?? "--"
        return "本会话累计预估 \(costStr)"
    }

    public static func pricingDisclaimer(_ metrics: SessionMetricsState) -> String {
        metrics.priceDefaulted ? "按公开 API 单价估算(默认)" : "按公开 API 单价估算"
    }

    /// Guards that metrics belong to the currently open session and are enabled & displayable.
    public static func shouldDisplayMetrics(_ metrics: SessionMetricsState?, forSessionId activeSessionId: String) -> Bool {
        guard let m = metrics else { return false }
        guard m.sessionId.isEmpty || m.sessionId == activeSessionId else { return false }
        return m.hasDisplayableMetrics
    }
}

// MARK: - Quota Four-Card Presentation Formatter

public enum QuotaFormatter {
    public static func formatSyncTimestamp(_ tsMs: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0))
    }

    /// Formats the sync timestamp or `>15m` stale warning banner (`ClawBridgeScreens.kt:816-864`).
    public static func formatSyncStatusBanner(
        quota: QuotaDashboardState,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> (text: String, isWarning: Bool)? {
        guard let fetchedAt = quota.fetchedAt else { return nil }
        let timeStr = formatSyncTimestamp(fetchedAt)
        let stale = quota.isStale(nowMs: nowMs)
        if stale {
            return ("非实时数据（超过 15 分钟未刷新）· 数据时间：\(timeStr)", true)
        } else if quota.fromCache {
            return ("本地缓存数据 · 数据时间：\(timeStr)", true)
        } else {
            return ("配额同步于 \(timeStr) · \(quota.planName)", false)
        }
    }

    /// Formats DSH account balance string (`"¥128.50 · $10.00"`, `ClawBridgeScreens.kt:1306`).
    public static func formatDshAvailableBalance(_ dsh: DshQuota) -> String {
        var result = ""
        if let cny = dsh.cnyBalance?.trimmingCharacters(in: .whitespacesAndNewlines), !cny.isEmpty {
            result += cny.hasPrefix("¥") ? cny : "¥\(cny)"
        }
        if let usd = dsh.usdBalance?.trimmingCharacters(in: .whitespacesAndNewlines),
           !usd.isEmpty,
           usd != "0.00",
           usd != "$0.00" {
            if !result.isEmpty { result += " · " }
            result += usd.hasPrefix("$") ? usd : "$\(usd)"
        }
        return result.isEmpty ? "¥0.00" : result
    }

    /// Formats quota window reset countdown (`"重置时间：2小时15分后 (05-12 19:30)"`).
    public static func formatResetCountdown(
        resetAt: Int64?,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> String {
        guard let resetAt, resetAt > 0 else {
            return "重置时间：按滚动窗口恢复"
        }
        let diffMs = resetAt - nowMs
        if diffMs <= 0 {
            return "重置时间：即将刷新"
        }
        let totalMins = diffMs / 60_000
        let days = totalMins / (24 * 60)
        let hours = (totalMins % (24 * 60)) / 60
        let mins = totalMins % 60

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm"
        let clockStr = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(resetAt) / 1000.0))

        if days > 0 {
            return "重置时间：\(days)天\(hours)小时后 (\(clockStr))"
        } else if hours > 0 {
            return "重置时间：\(hours)小时\(mins)分后 (\(clockStr))"
        } else {
            return "重置时间：\(max(1, mins))分钟后 (\(clockStr))"
        }
    }
}
