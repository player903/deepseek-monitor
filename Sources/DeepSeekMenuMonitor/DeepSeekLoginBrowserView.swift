import SwiftUI
import WebKit

enum DeepSeekLoginBrowserError: LocalizedError {
    case tokenNotFound

    var errorDescription: String? {
        switch self {
        case .tokenNotFound:
            return "当前页面未找到 localStorage.userToken。"
        }
    }
}

final class DeepSeekLoginBrowserSession: NSObject, ObservableObject {
    @Published private(set) var currentAddress = "https://platform.deepseek.com/usage"
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false

    var onRawUserTokenDetected: ((String) -> Void)?

    let webView: WKWebView
    private var hasCapturedPlatformTokenBaseline = false
    private var baselinePlatformToken: String?
    private var hasObservedLoginFlow = false
    private var hasObservedBrowserInteraction = false
    private var isDetectingTokenAfterLogin = false
    private var tokenDetectionAttempt = 0
    private var tokenDetectionWorkItem: DispatchWorkItem?
    private var pendingRawTokenAfterLogin = ""
    private var lastDetectedRawToken = ""

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.userContentController.addUserScript(Self.loginCaptureUserScript)
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(
            WeakScriptMessageDelegate(delegate: self),
            name: Self.scriptMessageName
        )
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func loadUsagePage() {
        load(URL(string: "https://platform.deepseek.com/usage")!)
    }

    func loadLoginPage() {
        load(URL(string: "https://platform.deepseek.com/")!)
    }

    func reload() {
        webView.reload()
    }

    func goBack() {
        guard webView.canGoBack else { return }
        webView.goBack()
    }

    func goForward() {
        guard webView.canGoForward else { return }
        webView.goForward()
    }

    func readRawUserToken(completion: @escaping (Result<String, Error>) -> Void) {
        let script = """
        (() => {
            const value = window.localStorage.getItem('userToken');
            return value || '';
        })();
        """

        webView.evaluateJavaScript(script) { result, error in
            if let error {
                completion(.failure(error))
                return
            }

            guard let token = result as? String,
                  !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                completion(.failure(DeepSeekLoginBrowserError.tokenNotFound))
                return
            }

            completion(.success(token))
        }
    }

    private func load(_ url: URL) {
        currentAddress = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    private func updateNavigationState() {
        currentAddress = webView.url?.absoluteString ?? currentAddress
        isLoading = webView.isLoading
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    // 报告前再次校验并去重，避免页面轮询时重复覆盖同一个 token。
    private func reportDetectedRawUserToken(_ rawToken: String) -> Bool {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = BrowserTokenReader.platformAuthorizationToken(fromRawUserToken: trimmed),
              !token.isEmpty,
              trimmed != lastDetectedRawToken else {
            return false
        }
        lastDetectedRawToken = trimmed
        onRawUserTokenDetected?(trimmed)
        return true
    }

    private func platformToken(from rawToken: String) -> String? {
        BrowserTokenReader.platformAuthorizationToken(fromRawUserToken: rawToken)
    }

    // 首次进入页面时记录已有 token，防止还没登录就把旧登录态当成新结果。
    private func capturePlatformTokenBaselineIfNeeded(_ token: String?) {
        guard !hasCapturedPlatformTokenBaseline else { return }
        baselinePlatformToken = token
        hasCapturedPlatformTokenBaseline = true
    }

    // 登录流程开始前持续更新基线，只有用户真正登录后的变化才会被采纳。
    private func updatePlatformTokenBaselineBeforeLogin(_ token: String?) {
        guard !hasObservedLoginFlow, !hasObservedBrowserInteraction else { return }

        if let token {
            baselinePlatformToken = token
            hasCapturedPlatformTokenBaseline = true
        } else if !hasCapturedPlatformTokenBaseline {
            baselinePlatformToken = nil
            hasCapturedPlatformTokenBaseline = true
        }
    }

    // 主框架从登录页回到 platform 页面时，开始主动检测 localStorage 中的新 token。
    private func observeMainFrameNavigation(to url: URL) {
        if isLoginFlowURL(url) {
            hasObservedLoginFlow = true
            return
        }

        guard hasObservedLoginFlow, isPostLoginPlatformURL(url) else { return }
        _ = reportPendingRawTokenIfAvailable()
        startTokenDetectionAfterLogin()
    }

    // 页面快照只在用户进入过登录流程或发生交互后才处理，避免刚打开页面就误读。
    private func handleRawUserTokenSnapshot(_ rawToken: String, href: String?) -> Bool {
        observeFrameURL(from: href)
        let token = platformToken(from: rawToken)
        updatePlatformTokenBaselineBeforeLogin(token)

        guard hasObservedLoginFlow || hasObservedBrowserInteraction,
              let token,
              token != baselinePlatformToken else {
            return false
        }

        return reportRawUserTokenFromPage(rawToken, href: href, allowLoginURL: true)
    }

    // localStorage 变化通常意味着登录完成或扫码确认，仍需和基线对比后再上报。
    private func handleRawUserTokenChange(_ rawToken: String, href: String?) -> Bool {
        observeFrameURL(from: href)
        let token = platformToken(from: rawToken)
        updatePlatformTokenBaselineBeforeLogin(token)

        guard hasObservedLoginFlow || hasObservedBrowserInteraction,
              let token,
              token != baselinePlatformToken else {
            return false
        }

        return reportRawUserTokenFromPage(rawToken, href: href, allowLoginURL: true)
    }

    // 登录页里提前出现的 token 先暂存，等跳回平台页面后再认为登录完成。
    private func reportRawUserTokenFromPage(_ rawToken: String, href: String?, allowLoginURL: Bool = false) -> Bool {
        guard platformToken(from: rawToken) != nil else { return false }

        let url = href.flatMap(URL.init(string:)) ?? webView.url
        if let url, isLoginFlowURL(url), !allowLoginURL {
            pendingRawTokenAfterLogin = rawToken
            return false
        }

        if url.map(isPostLoginPlatformURL) ?? false {
            if !reportDetectedRawUserToken(rawToken) {
                pendingRawTokenAfterLogin = rawToken
                return false
            }
            return true
        }

        if allowLoginURL {
            return reportDetectedRawUserToken(rawToken)
        }

        pendingRawTokenAfterLogin = rawToken
        return false
    }

    private func reportPendingRawTokenIfAvailable() -> Bool {
        guard !pendingRawTokenAfterLogin.isEmpty else { return false }
        if reportDetectedRawUserToken(pendingRawTokenAfterLogin) {
            pendingRawTokenAfterLogin = ""
            return true
        }
        return false
    }

    private func observeFrameURL(from href: String?) {
        guard let href, let url = URL(string: href) else { return }
        if isLoginFlowURL(url) {
            hasObservedLoginFlow = true
        }
    }

    private func observeLoginView() {
        capturePlatformTokenBaselineIfNeeded(nil)
        hasObservedLoginFlow = true
        startTokenDetectionAfterLogin()
    }

    // 进入登录页后短时间轮询 localStorage，兼容账号密码登录和扫码登录的不同回跳时机。
    private func startTokenDetectionAfterLogin() {
        guard !isDetectingTokenAfterLogin else { return }

        isDetectingTokenAfterLogin = true
        tokenDetectionAttempt = 0
        scheduleTokenDetection(after: 0.8)
    }

    private func scheduleTokenDetection(after delay: TimeInterval) {
        tokenDetectionWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            self?.detectRawUserTokenAfterLogin()
        }
        tokenDetectionWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    // 最多轮询约 90 秒；扫码登录可能比普通表单登录更晚写入 userToken。
    private func detectRawUserTokenAfterLogin() {
        guard isDetectingTokenAfterLogin else { return }

        tokenDetectionAttempt += 1
        readRawUserToken { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.isDetectingTokenAfterLogin else { return }

                if case let .success(rawToken) = result,
                   self.handleRawUserTokenSnapshot(rawToken, href: self.webView.url?.absoluteString) {
                    self.isDetectingTokenAfterLogin = false
                    self.tokenDetectionWorkItem?.cancel()
                    return
                }

                if self.tokenDetectionAttempt < 90 {
                    self.scheduleTokenDetection(after: 1)
                } else {
                    self.isDetectingTokenAfterLogin = false
                }
            }
        }
    }

    // 登录流程可能经过 DeepSeek 自身、OAuth 或第三方扫码页面，所以 host 判断需要放宽。
    private func isLoginFlowURL(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        let pathAndQuery = "\(url.path)?\(url.query ?? "")".lowercased()

        if host == "platform.deepseek.com" {
            return pathAndQuery.contains("login")
                || pathAndQuery.contains("signin")
                || pathAndQuery.contains("sign-in")
                || pathAndQuery.contains("authorize")
                || pathAndQuery.contains("callback")
                || pathAndQuery.contains("oauth")
        }

        return host.contains("deepseek")
            || host.contains("auth0")
            || host.contains("auth")
            || host.contains("login")
            || host.contains("oauth")
    }

    // 只有回到非登录路径的 platform.deepseek.com，才认为页面已经进入登录后的控制台。
    private func isPostLoginPlatformURL(_ url: URL) -> Bool {
        guard url.host?.lowercased() == "platform.deepseek.com" else { return false }

        let pathAndQuery = "\(url.path)?\(url.query ?? "")".lowercased()
        return !pathAndQuery.contains("login")
            && !pathAndQuery.contains("signin")
            && !pathAndQuery.contains("sign-in")
            && !pathAndQuery.contains("authorize")
            && !pathAndQuery.contains("callback")
            && !pathAndQuery.contains("oauth")
    }
}

extension DeepSeekLoginBrowserSession: WKScriptMessageHandler {
    private static let scriptMessageName = "deepseekLoginCapture"

    private static let loginCaptureUserScript = WKUserScript(
        source: """
        (() => {
            if (window.__deepseekLoginCaptureInstalled) {
                return;
            }
            window.__deepseekLoginCaptureInstalled = true;

            const postMessage = (payload) => {
                try {
                    payload.href = window.location.href;
                    window.webkit.messageHandlers.deepseekLoginCapture.postMessage(payload);
                } catch (_) {}
            };

            const currentRawToken = () => {
                try {
                    return window.localStorage && window.localStorage.getItem('userToken') || '';
                } catch (_) {
                    return '';
                }
            };

            let lastRawToken = currentRawToken();

            const markInteraction = () => {
                postMessage({ type: 'interaction', rawToken: currentRawToken() });
            };

            ['click', 'keydown', 'input', 'submit'].forEach((eventName) => {
                window.addEventListener(eventName, markInteraction, { capture: true, passive: true });
            });

            const detectLoginView = () => {
                try {
                    const text = (document.body && document.body.innerText || '').toLowerCase();
                    const hasPasswordInput = Boolean(document.querySelector('input[type="password"]'));
                    const hasQRCodeLikeElement = Boolean(document.querySelector('canvas, svg, img[src*="qr"], img[alt*="码"], img[alt*="qr"]'));
                    const hasLoginText = text.includes('登录')
                        || text.includes('登陆')
                        || text.includes('微信')
                        || text.includes('扫码')
                        || text.includes('二维码')
                        || text.includes('手机')
                        || text.includes('password')
                        || text.includes('sign in')
                        || text.includes('login');

                    if (hasPasswordInput || hasQRCodeLikeElement || hasLoginText) {
                        postMessage({ type: 'loginViewDetected', rawToken: currentRawToken() });
                    }
                } catch (_) {}
            };

            const hasUsableTokenValue = (rawToken) => {
                if (typeof rawToken !== 'string') {
                    return false;
                }

                let token = rawToken.trim();
                try {
                    const payload = JSON.parse(rawToken);
                    if (payload && typeof payload.value === 'string') {
                        token = payload.value.trim();
                    }
                } catch (_) {}

                return Boolean(token && token !== 'null' && token !== 'undefined');
            };

            const originalSetItem = Storage.prototype.setItem;
            Storage.prototype.setItem = function(key, value) {
                const result = originalSetItem.apply(this, arguments);
                if (this === window.localStorage && key === 'userToken') {
                    const rawToken = String(value || '');
                    if (hasUsableTokenValue(rawToken)) {
                        lastRawToken = rawToken;
                        postMessage({ type: 'userTokenChanged', rawToken });
                    }
                }
                return result;
            };

            const sendSnapshot = () => {
                postMessage({ type: 'userTokenSnapshot', rawToken: currentRawToken() });
            };

            const checkTokenChange = () => {
                const rawToken = currentRawToken();
                if (rawToken === lastRawToken) {
                    return;
                }
                lastRawToken = rawToken;
                if (hasUsableTokenValue(rawToken)) {
                    postMessage({ type: 'userTokenChanged', rawToken });
                }
            };

            const originalPushState = history.pushState;
            history.pushState = function() {
                const result = originalPushState.apply(this, arguments);
                setTimeout(() => postMessage({ type: 'locationChanged', rawToken: currentRawToken() }), 0);
                return result;
            };

            const originalReplaceState = history.replaceState;
            history.replaceState = function() {
                const result = originalReplaceState.apply(this, arguments);
                setTimeout(() => postMessage({ type: 'locationChanged', rawToken: currentRawToken() }), 0);
                return result;
            };

            window.addEventListener('popstate', () => {
                postMessage({ type: 'locationChanged', rawToken: currentRawToken() });
            });

            setTimeout(sendSnapshot, 0);
            setTimeout(detectLoginView, 300);
            setTimeout(detectLoginView, 1200);
            setInterval(detectLoginView, 2500);
            setInterval(checkTokenChange, 1000);
        })();
        """,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false
    )

    // 接收页面注入脚本发回的登录视图、路由变化和 localStorage 变化事件。
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.scriptMessageName,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else {
            return
        }

        switch type {
        case "loginViewDetected":
            observeLoginView()
            if let rawToken = body["rawToken"] as? String {
                _ = handleRawUserTokenSnapshot(rawToken, href: body["href"] as? String)
            }
        case "interaction":
            hasObservedBrowserInteraction = true
            if let rawToken = body["rawToken"] as? String {
                _ = handleRawUserTokenSnapshot(rawToken, href: body["href"] as? String)
            }
            if hasObservedLoginFlow {
                startTokenDetectionAfterLogin()
            }
        case "locationChanged":
            observeFrameURL(from: body["href"] as? String)
            if let rawToken = body["rawToken"] as? String {
                _ = handleRawUserTokenSnapshot(rawToken, href: body["href"] as? String)
            }
        case "userTokenSnapshot":
            guard let rawToken = body["rawToken"] as? String else { return }
            _ = handleRawUserTokenSnapshot(rawToken, href: body["href"] as? String)
        case "userTokenChanged":
            guard let rawToken = body["rawToken"] as? String else { return }
            _ = handleRawUserTokenChange(rawToken, href: body["href"] as? String)
        default:
            break
        }
    }
}

private final class WeakScriptMessageDelegate: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

extension DeepSeekLoginBrowserSession: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url {
            observeMainFrameNavigation(to: url)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        updateNavigationState()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        updateNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        updateNavigationState()
        if let url = webView.url {
            observeMainFrameNavigation(to: url)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        updateNavigationState()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        updateNavigationState()
    }
}

extension DeepSeekLoginBrowserSession: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let requestURL = navigationAction.request.url {
            load(requestURL)
        }
        return nil
    }
}

struct DeepSeekLoginBrowserView: NSViewRepresentable {
    @ObservedObject var session: DeepSeekLoginBrowserSession

    func makeNSView(context: Context) -> WKWebView {
        session.webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct DeepSeekLoginBrowserWindowView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var session = DeepSeekLoginBrowserSession()
    @State private var hasLoadedInitialPage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            addressBar

            DeepSeekLoginBrowserView(session: session)
                .frame(minWidth: 760, minHeight: 520)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
                )

            if !appState.browserTokenReadStatus.isEmpty {
                Text(appState.browserTokenReadStatus)
                    .font(.caption)
                    .foregroundStyle(appState.browserTokenReadStatus.hasPrefix("已读取") ? .green : .red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(minWidth: 820, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            session.onRawUserTokenDetected = { rawToken in
                Task { @MainActor in
                    appState.usePlatformAuthorizationFromLoginBrowser(rawToken: rawToken)
                }
            }

            guard !hasLoadedInitialPage else { return }
            hasLoadedInitialPage = true
            session.loadUsagePage()
        }
        .onDisappear {
            session.onRawUserTokenDetected = nil
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button {
                session.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!session.canGoBack)
            .help("后退")

            Button {
                session.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!session.canGoForward)
            .help("前进")

            Button {
                session.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("重新加载")

            Button("打开用量页") {
                session.loadUsagePage()
            }

            Spacer()

            Text("登录成功后自动读取")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            if session.isLoading {
                ProgressView()
                    .controlSize(.small)
            }

            Text(session.currentAddress)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}
