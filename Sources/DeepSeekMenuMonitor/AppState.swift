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
    private var browserTokenReadTask: Task<Void, Never>?

    init() {
        let savedInterval = UserDefaults.standard.double(forKey: UserDefaultsKeys.refreshInterval)
        self.refreshInterval = savedInterval > 0 ? savedInterval : 300
        self.apiKeyDraft = KeychainService.shared.readAPIKey() ?? ""
        self.platformAuthorizationDraft = KeychainService.shared.readPlatformAuthorization() ?? ""
        restartTimer()
        readPlatformAuthorizationFromBrowserAutomatically()
    }

    deinit {
        refreshTask?.cancel()
        browserTokenReadTask?.cancel()
    }

    var hasAPIKey: Bool {
        !(KeychainService.shared.readAPIKey() ?? "").isEmpty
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

    func saveAPIKey() {
        do {
            try KeychainService.shared.saveAPIKey(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines))
            snapshot.lastError = nil
            Task { await refreshNow() }
        } catch {
            snapshot.lastError = "保存 API Key 失败：\(error.localizedDescription)"
        }
    }

    func savePlatformCredentials() {
        do {
            try KeychainService.shared.savePlatformAuthorization(platformAuthorizationDraft.trimmingCharacters(in: .whitespacesAndNewlines))
            snapshot.usageSummary = nil
            snapshot.usageAvailability = .unknown
            snapshot.lastError = nil
            Task { await refreshNow() }
        } catch {
            snapshot.lastError = "保存 Platform 凭据失败：\(error.localizedDescription)"
        }
    }

    func readPlatformAuthorizationFromBrowser() {
        readPlatformAuthorizationFromBrowserInBackground(isAutomatic: false, allowAppleScriptFallback: true)
    }

    private func readPlatformAuthorizationFromBrowserAutomatically() {
        readPlatformAuthorizationFromBrowserInBackground(isAutomatic: true, allowAppleScriptFallback: false)
    }

    private func readPlatformAuthorizationFromBrowserInBackground(isAutomatic: Bool, allowAppleScriptFallback: Bool) {
        guard browserTokenReadTask == nil else { return }

        if !isAutomatic {
            browserTokenReadStatus = "正在从浏览器读取..."
        }

        browserTokenReadTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Result { try BrowserTokenReader.readPlatformAuthorizationToken(allowAppleScriptFallback: allowAppleScriptFallback) }
            }.value

            guard let self else { return }
            self.browserTokenReadTask = nil

            switch result {
            case let .success(token):
                self.platformAuthorizationDraft = token
                self.browserTokenReadStatus = "已读取：\(Self.maskToken(token))，长度 \(token.count)"
                do {
                    try KeychainService.shared.savePlatformAuthorization(token)
                    self.snapshot.usageSummary = nil
                    self.snapshot.usageAvailability = .unknown
                    self.snapshot.lastError = nil
                    Task { await self.refreshNow() }
                } catch {
                    self.browserTokenReadStatus = "保存失败：\(error.localizedDescription)"
                    self.snapshot.lastError = "保存 Platform 凭据失败：\(error.localizedDescription)"
                }
            case let .failure(error):
                if !isAutomatic {
                    self.browserTokenReadStatus = "读取失败：\(error.localizedDescription)"
                    self.snapshot.lastError = error.localizedDescription
                }
            }
        }
    }

    private static func maskToken(_ token: String) -> String {
        guard token.count > 16 else { return "<短 token>" }
        return "\(token.prefix(8))...\(token.suffix(8))"
    }

    func clearAPIKey() {
        do {
            try KeychainService.shared.deleteAPIKey()
            apiKeyDraft = ""
            snapshot = AppSnapshot()
        } catch {
            snapshot.lastError = "删除 API Key 失败：\(error.localizedDescription)"
        }
    }

    func clearPlatformCredentials() {
        do {
            try KeychainService.shared.deletePlatformAuthorization()
            platformAuthorizationDraft = ""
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

    func refreshNow() async {
        guard let apiKey = KeychainService.shared.readAPIKey(), !apiKey.isEmpty else {
            snapshot.lastError = DeepSeekAPIError.missingAPIKey.localizedDescription
            return
        }

        do {
            let balance = try await apiClient.fetchBalance(apiKey: apiKey)
            let (usage, availability) = await apiClient.fetchOfficialUsageIfAvailable(
                apiKey: apiKey,
                platformAuthorization: KeychainService.shared.readPlatformAuthorization()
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

    func restartTimer() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshNow()

            while !Task.isCancelled {
                let interval = UInt64(max(self.refreshInterval, 60) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: interval)
                if !Task.isCancelled {
                    await self.refreshNow()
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