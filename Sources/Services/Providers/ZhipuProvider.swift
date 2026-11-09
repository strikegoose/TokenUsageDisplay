import Foundation
import TokenUsageCore

/// Zhipu GLM Coding Plan provider.
/// Reads the local ZCode API key and queries the same endpoint the official
/// `glm-plan-usage` plugin uses: GET {baseURL}/api/monitor/usage/quota/limit.
///
/// `.zhipuMini` is the minigoose-only GLM account: instead of reading any local
/// key, it SSHes to minigoose, has minigoose query the same endpoint with its
/// own vault key, and only the usage JSON comes back. The key never leaves
/// minigoose.
///
/// Verified response shape:
/// ```json
/// {"code":200,"msg":"操作成功","data":{
///   "limits":[
///     {"type":"CREDIT_LIMIT","unit":3,"number":5,"usage":2000,
///      "currentValue":442,"remaining":1557,"percentage":22,
///      "nextResetTime":1785529141677},
///     {"type":"CREDIT_LIMIT","unit":6,"number":1,"usage":10000,
///      "currentValue":620,"remaining":9379,"percentage":6,
///      "nextResetTime":1786069964998}
///   ],
///   "level":"lite"
/// }}
/// ```
/// Each quota limit becomes its own card, mirroring Kimi's multi-window layout.
struct ZhipuProvider: ServiceProvider, Sendable {
    let config: ServiceConfiguration

    /// Read-only script run on minigoose via the existing SSH alias. It reads
    /// the one GLM variable from the local credentials vault there
    /// (GLM_ANTHROPIC_AUTH_TOKEN) and returns only the quota JSON — no key
    /// ever crosses the SSH boundary. Reads just the one variable (not the
    /// whole vault) to keep the exported surface minimal.
    static let remoteQuotaScript = """
    #!/bin/zsh
    set -u
    VAULT="$HOME/Claude/credentials/ai-providers.env"
    if [ ! -f "$VAULT" ]; then
      echo "minigoose GLM vault missing" >&2
      exit 2
    fi
    GLM_TOKEN=$(grep '^GLM_ANTHROPIC_AUTH_TOKEN=' "$VAULT" | head -1 | cut -d= -f2-)
    if [ -z "$GLM_TOKEN" ]; then
      echo "minigoose GLM key missing in vault" >&2
      exit 3
    fi
    curl -sS --connect-timeout 10 --max-time 20 \
      -H "Authorization: $GLM_TOKEN" \
      "https://open.bigmodel.cn/api/monitor/usage/quota/limit"
    """

    func fetchUsage(apiKey: String) async throws -> [UsageData] {
        if config.serviceType == .zhipuMini {
            return try await fetchRemoteUsage()
        }
        return try await fetchLocalUsage()
    }

    private func fetchLocalUsage() async throws -> [UsageData] {
        // Zhipu authenticates with the raw key (no "Bearer " prefix), unlike DeepSeek.
        guard let key = ZhipuAuthManager.getAPIKey(), !key.isEmpty else {
            throw ServiceError.unknown("未检测到 ZCode 智谱配置，请先在 ZCode 中登录智谱 Coding Plan")
        }

        guard let url = URL(string: "\(ZhipuAuthManager.baseURL)/api/monitor/usage/quota/limit") else {
            throw ServiceError.networkError("Invalid URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ServiceError.networkError("Invalid response")
        }

        switch httpResponse.statusCode {
        case 200: break
        case 401:
            throw ServiceError.unknown("智谱 API Key 无效或已过期，请在 ZCode 中重新登录")
        case 429:
            let retry = httpResponse.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw ServiceError.rateLimited(retryAfter: retry)
        case 500...599:
            throw ServiceError.serverError(httpResponse.statusCode)
        default:
            throw ServiceError.serverError(httpResponse.statusCode)
        }

        return try Self.makeUsageCards(from: data, config: config)
    }

    private func fetchRemoteUsage() async throws -> [UsageData] {
        let output: String
        do {
            output = try ProcessMiniGooseCommandRunner().run(host: "minigoose", script: Self.remoteQuotaScript)
        } catch {
            throw ServiceError.networkError("迷你鹅 SSH 采集失败：\(error.localizedDescription)")
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw ServiceError.networkError("迷你鹅用量查询返回为空")
        }
        do {
            return try Self.makeUsageCards(from: data, config: config)
        } catch {
            throw ServiceError.parseError(error.localizedDescription)
        }
    }

    private static func makeUsageCards(from data: Data, config: ServiceConfiguration) throws -> [UsageData] {
        let cards = try ZhipuQuotaParser.parse(data)
        return cards.enumerated().map { index, card in
            UsageData(
                serviceId: "\(config.id)#limit\(index)",
                serviceType: config.serviceType,
                serviceName: "\(config.displayName)·\(card.windowLabel)",
                usedAmount: card.used,
                totalAmount: card.total,
                unitLabel: "积分",
                isUnlimited: false,
                resetTime: card.resetTime,
                windowDuration: card.windowDuration
            )
        }
    }

    func validateConnection(apiKey: String) async throws -> Bool {
        _ = try await fetchUsage(apiKey: apiKey)
        return true
    }
}
