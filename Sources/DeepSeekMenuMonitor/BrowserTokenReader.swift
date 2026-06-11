import Foundation

struct BrowserTokenReader {
    private struct StoredUserToken: Decodable {
        let value: String
    }

    // DeepSeek 的 userToken 有时是纯字符串，有时是 {"value": "..."}，这里统一取出真实 token。
    static func authorizationToken(fromRawUserToken rawToken: String) -> String? {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let data = trimmed.data(using: .utf8),
           let payload = try? JSONDecoder().decode(StoredUserToken.self, from: data) {
            let value = payload.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return trimmed
    }

    // 只返回看起来像 Platform 登录态的 token，避免把普通字段或 API Key 误当成 Authorization。
    static func platformAuthorizationToken(fromRawUserToken rawToken: String) -> String? {
        guard let token = authorizationToken(fromRawUserToken: rawToken),
              isLikelyPlatformUserToken(token) else {
            return nil
        }

        return token
    }

    // 本地存储里会混入很多字符串，使用长度、字符集和常见前缀做保守过滤。
    private static func isLikelyPlatformUserToken(_ token: String) -> Bool {
        guard token.count >= 40, token.count <= 200 else { return false }
        guard token.range(of: #"^[A-Za-z0-9_+\-/=]+$"#, options: .regularExpression) != nil else { return false }

        let lowercased = token.lowercased()
        if lowercased == "true" || lowercased == "false" || lowercased == "system" || lowercased == "cny" {
            return false
        }
        if token.hasPrefix("eyJ") || token.hasPrefix("app_") || token.contains("http") || token.contains("META") {
            return false
        }
        if token.hasPrefix("/") || token.contains("2025") || token.contains("2026") {
            return false
        }

        return token.contains("+") || token.contains("/") || token.count >= 60
    }
}
