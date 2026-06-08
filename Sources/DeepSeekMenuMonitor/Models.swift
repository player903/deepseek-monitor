import Foundation

struct DeepSeekBalanceResponse: Decodable {
    let isAvailable: Bool
    let balanceInfos: [DeepSeekBalanceInfo]

    enum CodingKeys: String, CodingKey {
        case isAvailable = "is_available"
        case balanceInfos = "balance_infos"
    }
}

struct DeepSeekBalanceInfo: Decodable, Identifiable {
    var id: String { currency }

    let currency: String
    let totalBalance: String
    let grantedBalance: String
    let toppedUpBalance: String

    enum CodingKeys: String, CodingKey {
        case currency
        case totalBalance = "total_balance"
        case grantedBalance = "granted_balance"
        case toppedUpBalance = "topped_up_balance"
    }

    var totalBalanceDecimal: Decimal {
        Decimal(string: totalBalance) ?? 0
    }
}

struct ModelUsage: Identifiable, Hashable {
    let id = UUID()
    let model: String
    let inputTokens: Int
    let outputTokens: Int
    let totalTokens: Int
    let requestCount: Int
    let amount: Decimal
    let currency: String
}

struct DailyUsage: Identifiable, Hashable {
    var id: String { label }
    let date: Date
    let label: String
    let totalTokens: Int
    let amount: Decimal
}

struct UsageSummary {
    let date: Date
    let todayTokens: Int
    let todayAmount: Decimal
    let monthTokens: Int
    let monthAmount: Decimal
    let currency: String
    let modelUsages: [ModelUsage]
    let dailyUsages: [DailyUsage]

    var totalTokens: Int { todayTokens }
    var totalAmount: Decimal { todayAmount }
}

enum UsageAvailability: Equatable {
    case unknown
    case available
    case unavailable(reason: String)
}

struct AppSnapshot {
    var balance: DeepSeekBalanceResponse?
    var usageSummary: UsageSummary?
    var usageAvailability: UsageAvailability = .unknown
    var lastRefreshAt: Date?
    var lastError: String?
}