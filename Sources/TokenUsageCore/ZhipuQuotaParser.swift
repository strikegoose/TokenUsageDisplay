import Foundation

/// Parses the Zhipu GLM Coding Plan quota envelope returned by
/// `GET https://open.bigmodel.cn/api/monitor/usage/quota/limit`.
///
/// Shared by both GLM cards: the local one (key read from ZCode config) and
/// the minigoose one (key stays on minigoose; only this JSON comes back over
/// SSH). Kept in TokenUsageCore so the self-test executable can cover it.
public struct ZhipuQuotaParser {

    /// One quota window inside the envelope (5-hour rolling / weekly / …).
    public struct Card: Equatable, Sendable {
        public let windowLabel: String
        public let used: Double
        public let total: Double
        public let resetTime: Date?
        public let windowDuration: TimeInterval?

        public init(windowLabel: String, used: Double, total: Double,
                    resetTime: Date?, windowDuration: TimeInterval?) {
            self.windowLabel = windowLabel
            self.used = used
            self.total = total
            self.resetTime = resetTime
            self.windowDuration = windowDuration
        }
    }

    public enum ParseError: LocalizedError, Equatable {
        case apiError(String)
        case noLimits

        public var errorDescription: String? {
            switch self {
            case .apiError(let raw):
                return "API error. Raw: \(raw.prefix(200))"
            case .noLimits:
                return "No quota limits in response"
            }
        }
    }

    private struct QuotaResponse: Decodable {
        let code: Int?
        let data: QuotaData?

        struct QuotaData: Decodable {
            let limits: [Limit]?
            let level: String?
        }

        struct Limit: Decodable {
            let type: String?
            let unit: Int?
            let number: Int?
            let usage: Double?        // total quota
            let currentValue: Double? // used
            let remaining: Double?
            let percentage: Int?      // 0-100
            let nextResetTime: Int64? // epoch ms
        }
    }

    /// Decodes the full envelope into quota windows, preserving the verified
    /// behavior of the original ZhipuProvider (unit 3 → N-hour window, unit 6
    /// → weekly, `currentValue` = used, `usage` = total).
    public static func parse(_ data: Data) throws -> [Card] {
        let decoded: QuotaResponse
        do {
            decoded = try JSONDecoder().decode(QuotaResponse.self, from: data)
        } catch {
            throw ParseError.apiError(String(data: data, encoding: .utf8) ?? "")
        }
        guard decoded.code == 200 else {
            throw ParseError.apiError(String(data: data, encoding: .utf8) ?? "")
        }

        var cards: [Card] = []
        for limit in decoded.data?.limits ?? [] {
            guard let used = limit.currentValue, let total = limit.usage, total > 0 else { continue }
            cards.append(Card(
                windowLabel: limitLabel(for: limit),
                used: used,
                total: total,
                resetTime: parseResetTime(limit.nextResetTime),
                windowDuration: windowDuration(for: limit)
            ))
        }
        guard !cards.isEmpty else { throw ParseError.noLimits }
        return cards
    }

    /// unit=3 → N-hour rolling window (~5h reset); unit=6 → weekly quota.
    private static func limitLabel(for limit: QuotaResponse.Limit) -> String {
        switch limit.unit {
        case 3:
            let hours = limit.number ?? 5
            return "\(hours)小时额度"
        case 6:
            return "周额度"
        default:
            if let number = limit.number {
                return "额度\(number)"
            }
            return "额度"
        }
    }

    private static func windowDuration(for limit: QuotaResponse.Limit) -> TimeInterval? {
        switch limit.unit {
        case 3:
            guard let hours = limit.number, hours > 0 else { return nil }
            return TimeInterval(hours) * 3600
        case 6:
            return 7 * 86400
        default:
            return nil
        }
    }

    private static func parseResetTime(_ epochMs: Int64?) -> Date? {
        guard let epochMs else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000)
    }
}
