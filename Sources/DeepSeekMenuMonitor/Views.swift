import SwiftUI
import AppKit

struct MenuContentView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        dashboard
            .frame(width: 420)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            balanceHeroCard
            spendSummaryCards
            modelUsageSection
            weeklyChartSection
            errorSection
            footer
        }
        .padding(18)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 28, height: 28)
                .background(.blue.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text("DeepSeek Monitor")
                    .font(.system(size: 17, weight: .semibold))

                HStack(spacing: 6) {
                    Circle()
                        .fill(accountStatusColor)
                        .frame(width: 7, height: 7)
                    Text(accountStatusText)
                    Text("·")
                    Text("\(appState.lastRefreshText)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await appState.refreshNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("立即刷新")

            Button {
                appState.showSettingsWindow()
                openWindow(id: "settings")
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("设置")
        }
    }

    private var balanceHeroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("余额")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(primaryCurrency)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.secondary.opacity(0.12), in: Capsule())
            }

            Text(appState.hasAPIKey ? appState.primaryBalanceText : "未配置")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            if let info = primaryBalanceInfo {
                HStack(spacing: 10) {
                    balancePill(title: "赠金", value: info.grantedBalance)
                    balancePill(title: "充值", value: info.toppedUpBalance)
                }
            } else {
                Text(appState.hasAPIKey ? "等待官方余额接口返回…" : "点击下方设置 API Key 后开始监控")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [Color.blue.opacity(0.16), Color.purple.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 18)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var spendSummaryCards: some View {
        HStack(spacing: 12) {
            metricCard(
                title: "今日花费",
                value: todaySpendText,
                subtitle: todayTokensText,
                systemImage: "calendar"
            )

            metricCard(
                title: "本月花费",
                value: monthSpendText,
                subtitle: monthTokensText,
                systemImage: "chart.line.uptrend.xyaxis"
            )
        }
    }

    private var modelUsageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: "模型使用情况", trailing: usageBadgeText)

            if let usage = appState.snapshot.usageSummary, !usage.modelUsages.isEmpty {
                ForEach(usage.modelUsages) { item in
                    modelUsageRow(item)
                }
            } else {
                placeholderModelRow(
                    icon: "bolt.fill",
                    model: "暂无模型数据",
                    amount: "--",
                    tokens: "-- Tokens",
                    note: usageUnavailableText
                )
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }

    private var weeklyChartSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title: "近 7 日用量", trailing: "Tokens")

            HStack(alignment: .bottom, spacing: 12) {
                ForEach(chartDailyUsages) { item in
                    VStack(spacing: 6) {
                        Text(compactTokenText(item.totalTokens))
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .opacity(item.totalTokens > 0 ? 1 : 0)

                        RoundedRectangle(cornerRadius: 5)
                            .fill(
                                LinearGradient(
                                    colors: [.blue.opacity(0.75), .cyan.opacity(0.45)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 28, height: chartBarHeight(for: item))
                            .opacity(item.totalTokens > 0 ? 0.9 : 0.22)

                        Text(item.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .bottom)

            if appState.snapshot.usageSummary == nil {
                Text(usageUnavailableText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var errorSection: some View {
        if let error = appState.snapshot.lastError {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var footer: some View {
        HStack {
            Link("DeepSeek 控制台", destination: URL(string: "https://platform.deepseek.com/usage")!)
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
        }
        .font(.caption)
    }

    private func balancePill(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }

    private func metricCard(title: String, value: String, subtitle: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: systemImage)
                    .foregroundStyle(.blue)
                Spacer()
            }

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }

    private func sectionHeader(title: String, trailing: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
            Spacer()
            Text(trailing)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.secondary.opacity(0.12), in: Capsule())
        }
    }

    private func modelUsageRow(_ item: ModelUsage) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu.fill")
                .foregroundStyle(.blue)
                .frame(width: 28, height: 28)
                .background(.blue.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text(item.model)
                    .fontWeight(.semibold)
                Text("\(appState.formatInteger(item.totalTokens)) Tokens")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                Text(appState.formatCurrency(item.amount, currency: item.currency))
                    .fontWeight(.semibold)
                Text("入 \(appState.formatInteger(item.inputTokens)) · 出 \(appState.formatInteger(item.outputTokens)) · \(appState.formatInteger(item.requestCount)) 次")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func placeholderModelRow(icon: String, model: String, amount: String, tokens: String, note: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.blue)
                .frame(width: 28, height: 28)
                .background(.blue.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text(model)
                    .fontWeight(.semibold)
                Text(tokens)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                Text(amount)
                    .fontWeight(.semibold)
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private var primaryBalanceInfo: DeepSeekBalanceInfo? {
        appState.snapshot.balance?.balanceInfos.first
    }

    private var primaryCurrency: String {
        primaryBalanceInfo?.currency.uppercased() ?? "CNY"
    }

    private var accountStatusText: String {
        if !appState.hasAPIKey { return "未配置 API Key" }
        guard let balance = appState.snapshot.balance else { return "等待刷新" }
        return balance.isAvailable ? "账户可用" : "账户不可用"
    }

    private var accountStatusColor: Color {
        if !appState.hasAPIKey { return .orange }
        guard let balance = appState.snapshot.balance else { return .secondary }
        return balance.isAvailable ? .green : .red
    }

    private var todaySpendText: String {
        appState.todayAmountText.isEmpty ? "--" : appState.todayAmountText
    }

    private var todayTokensText: String {
        guard let usage = appState.snapshot.usageSummary else {
            return "等待用量接口"
        }
        return "\(appState.formatInteger(usage.totalTokens)) Tokens"
    }

    private var monthSpendText: String {
        guard let usage = appState.snapshot.usageSummary else { return "--" }
        return appState.formatCurrency(usage.monthAmount, currency: usage.currency)
    }

    private var monthTokensText: String {
        guard let usage = appState.snapshot.usageSummary else { return "等待用量接口" }
        return "\(appState.formatInteger(usage.monthTokens)) Tokens"
    }

    private var usageBadgeText: String {
        if let usage = appState.snapshot.usageSummary {
            return "\(usage.modelUsages.count) 个模型"
        }
        return "未获取"
    }

    private var usageUnavailableText: String {
        switch appState.snapshot.usageAvailability {
        case .unknown:
            return "等待用量接口返回，或请在设置中填写 Platform Authorization。"
        case .available:
            return "用量接口已返回，但暂无模型用量数据。"
        case let .unavailable(reason):
            return reason
        }
    }

    private var chartDailyUsages: [DailyUsage] {
        if let usages = appState.snapshot.usageSummary?.dailyUsages, !usages.isEmpty {
            return usages
        }

        return [
            DailyUsage(date: Date(), label: "--", totalTokens: 0, amount: 0),
            DailyUsage(date: Date(), label: "--", totalTokens: 0, amount: 0),
            DailyUsage(date: Date(), label: "--", totalTokens: 0, amount: 0),
            DailyUsage(date: Date(), label: "--", totalTokens: 0, amount: 0),
            DailyUsage(date: Date(), label: "--", totalTokens: 0, amount: 0),
            DailyUsage(date: Date(), label: "--", totalTokens: 0, amount: 0),
            DailyUsage(date: Date(), label: "--", totalTokens: 0, amount: 0)
        ]
    }

    private var maxChartTokens: Int {
        max(chartDailyUsages.map(\.totalTokens).max() ?? 0, 1)
    }

    private func chartBarHeight(for item: DailyUsage) -> CGFloat {
        guard item.totalTokens > 0 else { return 18 }
        let ratio = CGFloat(item.totalTokens) / CGFloat(maxChartTokens)
        return max(18, 92 * ratio)
    }

    private func compactTokenText(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: "%.1fK", Double(value) / 1_000)
        }
        return value == 0 ? "" : "\(value)"
    }
}

struct SettingsWindowView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                apiKeySection
                platformSection
                refreshSection
                actionsSection
                helpSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("DeepSeek Monitor 设置")
                .font(.title2)
                .fontWeight(.semibold)

            Text("配置余额接口与 Platform 用量接口凭据。保存按钮会写入 macOS Keychain；内置浏览器读取后先在本次运行使用。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var apiKeySection: some View {
        settingsCard(title: "余额接口", subtitle: "用于 GET https://api.deepseek.com/user/balance") {
            VStack(alignment: .leading, spacing: 8) {
                Text("DeepSeek API Key / SK")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                SecureField("sk-...", text: $appState.apiKeyDraft)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    Button("保存 API Key") {
                        appState.saveAPIKey()
                    }
                    Button("清除 API Key") {
                        appState.clearAPIKey()
                    }
                    Spacer()
                }
            }
        }
    }

    private var platformSection: some View {
        settingsCard(title: "Platform 用量接口", subtitle: "用于 amount / cost 接口，只需要 Request Headers 里的 Authorization") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Authorization")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SecureField("Bearer ... 或直接填写 token", text: $appState.platformAuthorizationDraft)
                        .textFieldStyle(.roundedBorder)
                    Text("如果只填写 token，应用会自动补上 Bearer 前缀。也可以用内置浏览器登录后自动读取。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button("打开登录浏览器") {
                        appState.prepareLoginBrowserAuthorizationCapture()
                        openWindow(id: "login-browser")
                    }
                    Button("保存 Platform Authorization") {
                        appState.savePlatformCredentials()
                    }
                    Button("清除") {
                        appState.clearPlatformCredentials()
                    }
                    Spacer()
                }

                if !appState.browserTokenReadStatus.isEmpty {
                    Text(appState.browserTokenReadStatus)
                        .font(.caption2)
                        .foregroundStyle(appState.browserTokenReadStatus.hasPrefix("已读取") ? .green : .red)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var refreshSection: some View {
        settingsCard(title: "刷新", subtitle: "余额和用量会按间隔自动刷新") {
            HStack {
                Text("刷新间隔")
                Spacer()
                Picker("刷新间隔", selection: $appState.refreshInterval) {
                    Text("1 分钟").tag(TimeInterval(60))
                    Text("5 分钟").tag(TimeInterval(300))
                    Text("15 分钟").tag(TimeInterval(900))
                    Text("30 分钟").tag(TimeInterval(1800))
                }
                .frame(width: 140)
            }
        }
    }

    private var actionsSection: some View {
        HStack {
            Button("立即刷新") {
                Task { await appState.refreshNow() }
            }
            Link("打开 DeepSeek 控制台", destination: URL(string: "https://platform.deepseek.com/usage")!)
            Spacer()
        }
    }

    private var helpSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("说明")
                .font(.subheadline)
                .fontWeight(.semibold)
            Text("余额接口和 Platform 用量接口使用不同鉴权。若余额正常但今日花费/模型/7日用量为空，建议打开登录浏览器完成登录，应用会在登录成功后自动读取。")
            Text("你之前发出的 Authorization 属于敏感凭据，建议在平台侧刷新或失效后使用新的凭据。")
                .foregroundStyle(.orange)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func settingsCard<Content: View>(title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            content()
        }
        .padding(16)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
    }
}
