import Foundation
import LocalAuthentication
import Security

enum DeepSeekAPIError: LocalizedError {
    case missingAPIKey
    case httpStatus(Int, String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先设置 DeepSeek API Key。"
        case let .httpStatus(code, body):
            return "DeepSeek API 请求失败：HTTP \(code)。\(body)"
        case let .decoding(message):
            return "解析 DeepSeek API 响应失败：\(message)"
        }
    }
}

final class KeychainService {
    static let shared = KeychainService()

    private let service = "DeepSeekMenuMonitor"
    private let apiKeyAccount = "DeepSeekAPIKey"
    private let platformAuthorizationAccount = "DeepSeekPlatformAuthorization"
    private let platformCookieAccount = "DeepSeekPlatformCookie"

    private init() {}

    func saveAPIKey(_ apiKey: String) throws {
        try saveSecret(apiKey, account: apiKeyAccount)
    }

    func readAPIKey() -> String? {
        readSecret(account: apiKeyAccount)
    }

    func deleteAPIKey() throws {
        try deleteSecret(account: apiKeyAccount)
    }

    func savePlatformAuthorization(_ authorization: String) throws {
        try saveSecret(authorization, account: platformAuthorizationAccount)
    }

    func readPlatformAuthorization() -> String? {
        readSecret(account: platformAuthorizationAccount)
    }

    func deletePlatformAuthorization() throws {
        try deleteSecret(account: platformAuthorizationAccount)
    }

    func savePlatformCookie(_ cookie: String) throws {
        try saveSecret(cookie, account: platformCookieAccount)
    }

    func readPlatformCookie() -> String? {
        readSecret(account: platformCookieAccount)
    }

    func deletePlatformCookie() throws {
        try deleteSecret(account: platformCookieAccount)
    }

    private func saveSecret(_ value: String, account: String) throws {
        let data = Data(value.utf8)

        try? deleteSecret(account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    // 使用静默查询读取钥匙串；如果系统需要认证，直接返回 nil，避免弹出 macOS 密码框。
    private func readSecret(account: String) -> String? {
        let context = LAContext()
        context.interactionNotAllowed = true

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            return nil
        }

        return value
    }

    private func deleteSecret(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

final class DeepSeekAPIClient {
    private let baseURL: URL
    private let platformBaseURL: URL
    private let urlSession: URLSession

    init(
        baseURL: URL = URL(string: "https://api.deepseek.com")!,
        platformBaseURL: URL = URL(string: "https://platform.deepseek.com")!,
        urlSession: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.platformBaseURL = platformBaseURL
        self.urlSession = urlSession
    }

    // 官方余额接口只依赖 API Key，用来判断账户余额与可用状态。
    func fetchBalance(apiKey: String) async throws -> DeepSeekBalanceResponse {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DeepSeekAPIError.missingAPIKey
        }

        let url = baseURL.appendingPathComponent("user/balance")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await urlSession.data(for: request)
        try validateHTTPResponse(response, data: data)

        do {
            return try JSONDecoder().decode(DeepSeekBalanceResponse.self, from: data)
        } catch {
            throw DeepSeekAPIError.decoding(error.localizedDescription)
        }
    }

    // 用量需要同时请求 amount 和 cost 两个接口，再合并成 UI 可直接展示的摘要。
    func fetchOfficialUsageIfAvailable(
        apiKey: String,
        platformAuthorization: String?,
        date: Date = Date()
    ) async -> (UsageSummary?, UsageAvailability) {
        do {
            let calendar = Calendar.current
            let year = calendar.component(.year, from: date)
            let month = calendar.component(.month, from: date)

            async let amountJSON = fetchPlatformUsageJSON(
                apiKey: apiKey,
                platformAuthorization: platformAuthorization,
                kind: "amount",
                year: year,
                month: month
            )
            async let costJSON = fetchPlatformUsageJSON(
                apiKey: apiKey,
                platformAuthorization: platformAuthorization,
                kind: "cost",
                year: year,
                month: month
            )

            let summary = try await buildUsageSummary(
                amountJSON: amountJSON,
                costJSON: costJSON,
                currentDate: date
            )

            return (summary, .available)
        } catch {
            return (nil, .unavailable(reason: "用量接口请求失败：\(error.localizedDescription)"))
        }
    }

    // Platform 接口接受浏览器登录态 token；没有填写时退回 API Key 的 Bearer 形式。
    private func fetchPlatformUsageJSON(
        apiKey: String,
        platformAuthorization: String?,
        kind: String,
        year: Int,
        month: Int
    ) async throws -> Any {
        var components = URLComponents(url: platformBaseURL.appendingPathComponent("api/v0/usage/\(kind)"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "month", value: "\(month)"),
            URLQueryItem(name: "year", value: "\(year)")
        ]

        guard let url = components?.url else {
            throw DeepSeekAPIError.decoding("用量接口 URL 生成失败")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(normalizedAuthorization(platformAuthorization) ?? "Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 DeepSeekMenuMonitor/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://platform.deepseek.com/usage", forHTTPHeaderField: "Referer")

        let (data, response) = try await urlSession.data(for: request)
        try validateHTTPResponse(response, data: data)

        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw DeepSeekAPIError.decoding("用量接口返回非 JSON：\(body.prefix(160))")
        }
    }

    // 用户可以填完整的 Bearer，也可以只填 token；这里统一成请求头需要的格式。
    private func normalizedAuthorization(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        if raw.lowercased().hasPrefix("bearer ") {
            return raw
        }

        return "Bearer \(raw)"
    }

    // DeepSeek 用量接口把 token 数和费用拆在不同响应里，这里按模型和日期合并。
    private func buildUsageSummary(amountJSON: Any, costJSON: Any, currentDate: Date) throws -> UsageSummary {
        let amountPayload = try extractUsagePayload(from: amountJSON)
        let costPayload = try extractUsagePayload(from: costJSON)

        let calendar = Calendar.current
        let todayKey = dayKey(currentDate)
        let currency = "CNY"

        var models: [String: (input: Int, output: Int, total: Int, requests: Int, amount: Decimal)] = [:]
        var daily: [String: (date: Date, tokens: Int, amount: Decimal)] = [:]

        for record in amountPayload.total {
            let model = stringValue(record, keys: ["model"]) ?? "Unknown"
            let tokens = tokenBreakdown(from: record)

            var item = models[model] ?? (0, 0, 0, 0, 0)
            item.input += tokens.input
            item.output += tokens.output
            item.total += tokens.total
            item.requests += tokens.requests
            models[model] = item
        }

        for record in costPayload.total {
            let model = stringValue(record, keys: ["model"]) ?? "Unknown"
            let amount = usageCost(from: record)

            var item = models[model] ?? (0, 0, 0, 0, 0)
            item.amount += amount
            models[model] = item
        }

        for dayRecord in amountPayload.days {
            guard let date = recordDate(dayRecord), let records = dayRecord["data"] as? [[String: Any]] else { continue }
            let key = dayKey(date)
            var day = daily[key] ?? (calendar.startOfDay(for: date), 0, 0)
            day.tokens += records.reduce(0) { partial, record in
                partial + tokenBreakdown(from: record).total
            }
            daily[key] = day
        }

        for dayRecord in costPayload.days {
            guard let date = recordDate(dayRecord), let records = dayRecord["data"] as? [[String: Any]] else { continue }
            let key = dayKey(date)
            var day = daily[key] ?? (calendar.startOfDay(for: date), 0, 0)
            day.amount += records.reduce(Decimal(0)) { partial, record in
                partial + usageCost(from: record)
            }
            daily[key] = day
        }

        let todayTokens = daily[todayKey]?.tokens ?? 0
        let todayAmount = daily[todayKey]?.amount ?? 0
        let monthTokens = daily.values.reduce(0) { $0 + $1.tokens }
        let monthAmount = daily.values.reduce(Decimal(0)) { $0 + $1.amount }

        let modelUsages = models
            .filter { _, value in value.total > 0 || value.amount > 0 }
            .map { key, value in
                ModelUsage(
                    model: displayModelName(key),
                    inputTokens: value.input,
                    outputTokens: value.output,
                    totalTokens: value.total,
                    requestCount: value.requests,
                    amount: value.amount,
                    currency: currency
                )
            }
            .sorted { lhs, rhs in
                if lhs.amount == rhs.amount {
                    return lhs.totalTokens > rhs.totalTokens
                }
                return lhs.amount > rhs.amount
            }

        let dailyUsages = lastSevenDays(from: currentDate).map { date in
            let key = dayKey(date)
            let value = daily[key]
            return DailyUsage(
                date: date,
                label: shortDayLabel(date),
                totalTokens: value?.tokens ?? 0,
                amount: value?.amount ?? 0
            )
        }

        return UsageSummary(
            date: currentDate,
            todayTokens: todayTokens,
            todayAmount: todayAmount,
            monthTokens: monthTokens,
            monthAmount: monthAmount,
            currency: currency,
            modelUsages: modelUsages,
            dailyUsages: dailyUsages
        )
    }

    // biz_data 线上可能返回对象或数组，两种结构都兼容成统一的 total/days 视图。
    private func extractUsagePayload(from json: Any) throws -> (total: [[String: Any]], days: [[String: Any]]) {
        guard let root = json as? [String: Any],
              let data = root["data"] as? [String: Any],
              let rawBizData = data["biz_data"] else {
            throw DeepSeekAPIError.decoding("用量接口缺少 data.biz_data")
        }

        let bizData: [String: Any]?
        if let dict = rawBizData as? [String: Any] {
            bizData = dict
        } else if let array = rawBizData as? [[String: Any]] {
            bizData = array.first
        } else {
            bizData = nil
        }

        guard let payload = bizData else {
            throw DeepSeekAPIError.decoding("用量接口 biz_data 结构不符合预期")
        }

        return (
            total: payload["total"] as? [[String: Any]] ?? [],
            days: payload["days"] as? [[String: Any]] ?? []
        )
    }

    // 输入 token 包含普通 prompt、缓存命中和缓存未命中，输出 token 使用 RESPONSE_TOKEN。
    private func tokenBreakdown(from record: [String: Any]) -> (input: Int, output: Int, total: Int, requests: Int) {
        let promptToken = usageInt(from: record, type: "PROMPT_TOKEN")
        let cacheHit = usageInt(from: record, type: "PROMPT_CACHE_HIT_TOKEN")
        let cacheMiss = usageInt(from: record, type: "PROMPT_CACHE_MISS_TOKEN")
        let response = usageInt(from: record, type: "RESPONSE_TOKEN")
        let requests = usageInt(from: record, type: "REQUEST")
        let input = promptToken + cacheHit + cacheMiss
        return (input, response, input + response, requests)
    }

    private func usageCost(from record: [String: Any]) -> Decimal {
        usageEntries(from: record).reduce(Decimal(0)) { partial, usage in
            guard stringValue(usage, keys: ["type"]) != "REQUEST" else { return partial }
            return partial + decimalValue(usage, keys: ["amount"])
        }
    }

    private func usageInt(from record: [String: Any], type: String) -> Int {
        guard let usage = usageEntries(from: record).first(where: { stringValue($0, keys: ["type"]) == type }) else {
            return 0
        }
        return intValue(usage, keys: ["amount"])
    }

    private func usageEntries(from record: [String: Any]) -> [[String: Any]] {
        record["usage"] as? [[String: Any]] ?? []
    }

    private func displayModelName(_ raw: String) -> String {
        switch raw {
        case "deepseek-v4-pro":
            return "V4 Pro"
        case "deepseek-v4-flash":
            return "V4 Flash"
        default:
            return raw
        }
    }

    private func flattenUsageRecords(_ json: Any) -> [[String: Any]] {
        if let array = json as? [[String: Any]] {
            return array.flatMap { flattenUsageRecords($0) }
        }

        guard let dict = json as? [String: Any] else {
            return []
        }

        let preferredKeys = ["data", "items", "list", "records", "result", "usage", "usages", "rows"]
        for key in preferredKeys {
            if let nested = dict[key] {
                let records = flattenUsageRecords(nested)
                if !records.isEmpty { return records }
            }
        }

        let hasMetric = stringValue(dict, keys: ["model", "model_name", "modelName", "name"]) != nil
            || intValue(dict, keys: ["input_tokens", "prompt_tokens", "output_tokens", "completion_tokens", "total_tokens", "tokens", "amount", "total"]) > 0
            || decimalValue(dict, keys: ["cost", "amount", "total_cost", "fee", "value"]) > 0

        if hasMetric {
            return [dict]
        }

        return dict.values.flatMap { flattenUsageRecords($0) }
    }

    private func stringValue(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
            if let value = dict[key] as? NSNumber {
                return value.stringValue
            }
        }
        return nil
    }

    private func intValue(_ dict: [String: Any], keys: [String]) -> Int {
        for key in keys {
            if let value = dict[key] as? Int { return value }
            if let value = dict[key] as? NSNumber { return value.intValue }
            if let value = dict[key] as? String, let double = Double(value.replacingOccurrences(of: ",", with: "")) {
                return Int(double)
            }
        }
        return 0
    }

    private func decimalValue(_ dict: [String: Any], keys: [String]) -> Decimal {
        for key in keys {
            if let value = dict[key] as? Decimal { return value }
            if let value = dict[key] as? NSNumber { return value.decimalValue }
            if let value = dict[key] as? String {
                let normalized = value
                    .replacingOccurrences(of: ",", with: "")
                    .replacingOccurrences(of: "¥", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let decimal = Decimal(string: normalized) {
                    return decimal
                }
            }
        }
        return 0
    }

    private func detectCurrency(in records: [[String: Any]]) -> String? {
        for record in records {
            if let currency = stringValue(record, keys: ["currency", "currency_code", "currencyCode"]), !currency.isEmpty {
                return currency.uppercased()
            }
        }
        return nil
    }

    private func recordDate(_ record: [String: Any]) -> Date? {
        guard let raw = stringValue(record, keys: ["date", "day", "created_at", "createdAt", "time", "timestamp"]) else {
            return nil
        }

        if let seconds = TimeInterval(raw), seconds > 0 {
            return Date(timeIntervalSince1970: seconds > 10_000_000_000 ? seconds / 1000 : seconds)
        }

        for formatter in Self.dateFormatters {
            if let date = formatter.date(from: raw) {
                return date
            }
        }

        return nil
    }

    private func lastSevenDays(from date: Date) -> [Date] {
        let calendar = Calendar.current
        return (0..<7).reversed().compactMap {
            calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: date))
        }
    }

    private func dayKey(_ date: Date) -> String {
        Self.dayKeyFormatter.string(from: date)
    }

    private func shortDayLabel(_ date: Date) -> String {
        Self.shortDayFormatter.string(from: date)
    }

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter
    }()

    private static let dateFormatters: [DateFormatter] = {
        let patterns = [
            "yyyy-MM-dd",
            "yyyy/MM/dd",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        ]
        return patterns.map {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = $0
            return formatter
        }
    }()

    private func validateHTTPResponse(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw DeepSeekAPIError.httpStatus(httpResponse.statusCode, body)
        }
    }
}
