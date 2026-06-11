import Foundation

struct BrowserTokenReader {
    private struct StoredUserToken: Decodable {
        let value: String
    }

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

    static func platformAuthorizationToken(fromRawUserToken rawToken: String) -> String? {
        guard let token = authorizationToken(fromRawUserToken: rawToken),
              isLikelyPlatformUserToken(token) else {
            return nil
        }

        return token
    }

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
