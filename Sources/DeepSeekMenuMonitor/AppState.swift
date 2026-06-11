import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var snapshot = AppSnapshot()
    @Published var apiKeyDraft = ""
    @Published var platformAuthorizationDraft = ""
    @Published var browserTokenReadStatus = ""
    @Published var isSettingsWindowPresented = false
    @Published var refreshInterval: TimeInterval {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: UserDefaultsKeys.refreshInterval)
            restartTimer()
        }
    }

    private let apiClient = DeepSeekAPIClient()
    private var refreshTask: Task<Void, Never>?
    private var apiKey = ""
    private var platformAuthorization = ""
    private var hasLoadedStoredCredentials = false

    init() {
        let savedInterval = UserDefaults.standard.double(forKey: UserDefaultsKeys.refreshInterval)
        self.refreshInterval = savedInterval > 0 ? savedInterval : 300
        restartTimer()
    }

    deinit {
        refreshTask?.cancel()
    }

    var hasAPIKey: Bool {
        !apiKey.isEmpty
    }

    var menuBarTitle: String {
        if !hasAPIKey {
            return "DeepSeek Monitor"
        }

        if snapshot.lastError != nil, snapshot.balance == nil {
            return "DeepSeek 错误"
        }

        let balanceText = primaryBalanceText
        let usageText = todayAmountText

        if !usageText.isEmpty {
            return "DeepSeek \(balanceText) / 今日 \(usageText)"
        }

        return "DeepSeek \(balanceText)"
    }

    var primaryBalanceText: String {
        guard let info = snapshot.balance?.balanceInfos.first else {
            return "刷新中"
        }

        return formatCurrency(info.totalBalanceDecimal, currency: info.currency)
    }

    var todayAmountText: String {
        guard let usage = snapshot.usageSummary else {
            return ""
        }

        return formatCurrency(usage.totalAmount, currency: usage.currency)
    }

    var lastRefreshText: String {
        guard let date = snapshot.lastRefreshAt else {
            return "尚未刷新"
        }

        return Self.timeFormatter.string(from: date)
    }

    // 保存后同步内存态并直接刷新，避免后续刷新为了读取最新值再次访问钥匙串。
    func saveAPIKey() {
        do {
            let trimmedAPIKey = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            try KeychainService.shared.saveAPIKey(trimmedAPIKey)
            apiKey = trimmedAPIKey
            apiKeyDraft = trimmedAPIKey
            hasLoadedStoredCredentials = true
            snapshot.lastError = nil
            Task { await refreshNow(loadStoredCredentials: false) }
        } catch {
            snapshot.lastError = "保存 API Key 失败：\(error.localizedDescription)"
        }
    }

    // Platform Authorization 只用于用量接口，更新后清空旧用量结果再重新请求。
    func savePlatformCredentials() {
        do {
            let trimmedAuthorization = platformAuthorizationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            try KeychainService.shared.savePlatformAuthorization(trimmedAuthorization)
            platformAuthorization = trimmedAuthorization
            platformAuthorizationDraft = trimmedAuthorization
            hasLoadedStoredCredentials = true
            snapshot.usageSummary = nil
            snapshot.usageAvailability = .unknown
            snapshot.lastError = nil
            Task { await refreshNow(loadStoredCredentials: false) }
        } catch {
            snapshot.lastError = "保存 Platform 凭据失败：\(error.localizedDescription)"
        }
    }

    // 内置浏览器的读取由登录态回调触发，这里只负责给用户一个等待中的状态。
    func prepareLoginBrowserAuthorizationCapture() {
        browserTokenReadStatus = "等待内置浏览器登录完成，登录成功后会自动读取。"
    }

    // WKWebView 拿到的是 localStorage.userToken 原始值，先统一解析再写入应用状态。
    func usePlatformAuthorizationFromLoginBrowser(rawToken: String) {
        guard let token = BrowserTokenReader.platformAuthorizationToken(fromRawUserToken: rawToken) else {
            browserTokenReadStatus = "读取失败：当前页面未找到 localStorage.userToken，请确认已登录并停留在 platform.deepseek.com。"
            return
        }

        applyPlatformAuthorization(token, source: "内置浏览器")
    }

    func failReadingPlatformAuthorizationFromLoginBrowser(_ error: Error) {
        browserTokenReadStatus = "读取失败：\(error.localizedDescription)"
        snapshot.lastError = error.localizedDescription
    }

    // 只在明确需要时读钥匙串，避免应用启动或定时刷新时弹出系统密码验证。
    func loadStoredCredentialsIfNeeded(force: Bool = false) {
        guard force || !hasLoadedStoredCredentials else { return }

        apiKey = KeychainService.shared.readAPIKey() ?? ""
        platformAuthorization = KeychainService.shared.readPlatformAuthorization() ?? ""
        apiKeyDraft = apiKey
        platformAuthorizationDraft = platformAuthorization
        hasLoadedStoredCredentials = true
    }

    private func applyPlatformAuthorization(_ token: String, source: String) {
        platformAuthorization = token
        platformAuthorizationDraft = token
        hasLoadedStoredCredentials = true
        browserTokenReadStatus = "已读取（\(source)）：\(Self.maskToken(token))，长度 \(token.count)"
        snapshot.usageSummary = nil
        snapshot.usageAvailability = .unknown
        snapshot.lastError = nil
        Task { await refreshNow(loadStoredCredentials: false) }
    }

    private static func maskToken(_ token: String) -> String {
        guard token.count > 16 else { return "<短 token>" }
        return "\(token.prefix(8))...\(token.suffix(8))"
    }

    func clearAPIKey() {
        do {
            try KeychainService.shared.deleteAPIKey()
            apiKey = ""
            apiKeyDraft = ""
            hasLoadedStoredCredentials = true
            snapshot = AppSnapshot()
        } catch {
            snapshot.lastError = "删除 API Key 失败：\(error.localizedDescription)"
        }
    }

    func clearPlatformCredentials() {
        do {
            try KeychainService.shared.deletePlatformAuthorization()
            platformAuthorization = ""
            platformAuthorizationDraft = ""
            hasLoadedStoredCredentials = true
            snapshot.usageSummary = nil
            snapshot.usageAvailability = .unknown
        } catch {
            snapshot.lastError = "删除 Platform 凭据失败：\(error.localizedDescription)"
        }
    }

    func showSettingsWindow() {
        isSettingsWindowPresented = true
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    // 默认使用内存中的凭据刷新余额和用量，减少对钥匙串的重复访问。
    func refreshNow(loadStoredCredentials: Bool = false) async {
        if loadStoredCredentials {
            loadStoredCredentialsIfNeeded()
        }

        guard !apiKey.isEmpty else {
            snapshot.lastError = DeepSeekAPIError.missingAPIKey.localizedDescription
            return
        }

        do {
            let balance = try await apiClient.fetchBalance(apiKey: apiKey)
            let (usage, availability) = await apiClient.fetchOfficialUsageIfAvailable(
                apiKey: apiKey,
                platformAuthorization: platformAuthorization
            )

            snapshot.balance = balance
            snapshot.usageSummary = usage
            snapshot.usageAvailability = availability
            snapshot.lastRefreshAt = Date()
            snapshot.lastError = nil
        } catch {
            snapshot.lastError = error.localizedDescription
            snapshot.lastRefreshAt = Date()
        }
    }

    // 定时刷新只在凭据已经加载且 API Key 存在后运行，避免冷启动阶段误触发刷新。
    func restartTimer() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled {
                let interval = UInt64(max(self.refreshInterval, 60) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: interval)
                if !Task.isCancelled, self.hasLoadedStoredCredentials, !self.apiKey.isEmpty {
                    await self.refreshNow(loadStoredCredentials: false)
                }
            }
        }
    }

    func formatCurrency(_ value: Decimal, currency: String) -> String {
        let number = value as NSDecimalNumber
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency.uppercased()

        if currency.uppercased() == "CNY" {
            formatter.currencySymbol = "¥"
        }

        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: number) ?? "\(currency) \(number)"
    }

    func formatInteger(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private enum UserDefaultsKeys {
        static let refreshInterval = "refreshInterval"
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
