import Foundation

enum BrowserTokenReaderError: LocalizedError {
    case tokenNotFound
    case appleScriptFailed(String)

    var errorDescription: String? {
        switch self {
        case .tokenNotFound:
            return "未读取到浏览器 localStorage.userToken。请确认已在 Chrome、Edge 或 Safari 登录 platform.deepseek.com。"
        case let .appleScriptFailed(message):
            return "读取浏览器 localStorage 失败：\(message)"
        }
    }
}

struct BrowserTokenReader {
    private struct StoredUserToken: Decodable {
        let value: String
    }

    static func readPlatformAuthorizationToken(allowAppleScriptFallback: Bool = true) throws -> String {
        if let token = readTokenFromChromiumLocalStorage() {
            return token
        }

        guard allowAppleScriptFallback else {
            throw BrowserTokenReaderError.tokenNotFound
        }

        var errors: [String] = []
        for browser in Browser.allCases {
            do {
                if let rawToken = try readRawUserTokenByAppleScript(from: browser),
                   let token = parseTokenValue(from: rawToken),
                   !token.isEmpty {
                    return token
                }
            } catch {
                errors.append("\(browser.displayName): \(error.localizedDescription)")
            }
        }

        if !errors.isEmpty {
            throw BrowserTokenReaderError.appleScriptFailed(errors.joined(separator: "；"))
        }
        throw BrowserTokenReaderError.tokenNotFound
    }

    private static func parseTokenValue(from rawToken: String) -> String? {
        let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let data = trimmed.data(using: .utf8),
           let payload = try? JSONDecoder().decode(StoredUserToken.self, from: data) {
            return payload.value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func readTokenFromChromiumLocalStorage() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let bases = [
            home.appendingPathComponent("Library/Application Support/Google/Chrome"),
            home.appendingPathComponent("Library/Application Support/Microsoft Edge")
        ]

        for base in bases {
            guard let dirs = findLevelDBDirectories(under: base) else { continue }
            for dir in dirs {
                if let token = scanLevelDBDirectory(dir) {
                    return token
                }
            }
        }
        return nil
    }

    private static func findLevelDBDirectories(under baseDirectory: URL) -> [URL]? {
        guard FileManager.default.fileExists(atPath: baseDirectory.path) else { return nil }
        guard let enumerator = FileManager.default.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var results: [URL] = []
        for case let url as URL in enumerator {
            if url.lastPathComponent == "leveldb",
               url.path.contains("Local Storage") || url.path.contains("Session Storage") {
                results.append(url)
                enumerator.skipDescendants()
            }
        }
        return results
    }

    private static func scanLevelDBDirectory(_ directory: URL) -> String? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let candidates = files
            .filter { ["ldb", "log"].contains($0.pathExtension.lowercased()) }
            .sorted { lhs, rhs in
                let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lhsDate > rhsDate
            }

        var tokens: [String] = []
        for file in candidates {
            guard let data = try? Data(contentsOf: file), !data.isEmpty else { continue }
            tokens.append(contentsOf: extractTokensFromLevelDBData(data))
        }

        return tokens
            .filter(isLikelyPlatformUserToken)
            .sorted { platformTokenScore($0) > platformTokenScore($1) }
            .first
    }

    private static func extractTokensFromLevelDBData(_ data: Data) -> [String] {
        var tokens = extractTokensFromLevelDBBytes(data)
        for text in normalizedTextVariants(from: data) {
            guard text.contains("platform.deepseek.com") || text.contains("api.openai.com/v1") else {
                continue
            }

            tokens.append(contentsOf: extractStoredUserTokens(from: text))
        }

        return Array(Set(tokens))
    }

    private static func extractTokensFromLevelDBBytes(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        guard contains(bytes, needle: Array("platform.deepseek.com".utf8)) else {
            return []
        }

        var tokens: [String] = []
        let tokenNeedles = [Array("userToken".utf8), Array("Token".utf8)]

        for needle in tokenNeedles {
            var searchStart = 0
            while let index = firstIndex(of: needle, in: bytes, from: searchStart) {
                tokens.append(contentsOf: asciiTokenRunsNear(bytes: bytes, center: index, forwardWindow: 260, backwardWindow: 140))
                searchStart = index + needle.count
            }
        }

        return tokens.filter(isLikelyPlatformUserToken)
    }

    private static func asciiTokenRunsNear(bytes: [UInt8], center: Int, forwardWindow: Int, backwardWindow: Int) -> [String] {
        let start = max(0, center - backwardWindow)
        let end = min(bytes.count, center + forwardWindow)
        var results: [String] = []
        var index = start

        while index < end {
            while index < end, !isTokenByte(bytes[index]) {
                index += 1
            }

            let runStart = index
            while index < end, isTokenByte(bytes[index]) {
                index += 1
            }

            let runLength = index - runStart
            if runLength >= 40, runLength <= 200 {
                let slice = bytes[runStart..<index]
                if let token = String(bytes: slice, encoding: .ascii) {
                    results.append(token)
                }
            }
        }

        return results
    }

    private static func isTokenByte(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) ||
        (byte >= 97 && byte <= 122) ||
        (byte >= 48 && byte <= 57) ||
        byte == 95 || byte == 43 || byte == 45 || byte == 47 || byte == 61
    }

    private static func contains(_ bytes: [UInt8], needle: [UInt8]) -> Bool {
        firstIndex(of: needle, in: bytes, from: 0) != nil
    }

    private static func firstIndex(of needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard !needle.isEmpty, bytes.count >= needle.count, start < bytes.count else { return nil }
        var index = start
        while index <= bytes.count - needle.count {
            if Array(bytes[index..<(index + needle.count)]) == needle {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func normalizedTextVariants(from data: Data) -> [String] {
        var variants: [String] = []

        if let utf8 = String(data: data, encoding: .utf8) {
            variants.append(utf8)
        }

        let withoutNulls = Data(data.filter { $0 != 0 })
        if let compactUTF8 = String(data: withoutNulls, encoding: .utf8) {
            variants.append(compactUTF8)
        }

        if let utf16 = String(data: data, encoding: .utf16LittleEndian) {
            variants.append(utf16)
        }

        return Array(Set(variants))
    }

    private static func extractAuth0AccessToken(from text: String) -> String? {
        let patterns = [
            #"access_token\s*"?\s*[:=]\s*"(eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+)"#,
            #"access_token[^e]*(eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+)"#,
            #"auth0spajs[^e]*(eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+)"#,
            #"(eyJ[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+)"#
        ]

        for pattern in patterns {
            if let token = firstRegexMatch(pattern: pattern, in: text), token.hasPrefix("eyJ") {
                return token
            }
        }

        return nil
    }

    private static func extractStoredUserTokens(from text: String) -> [String] {
        let patterns = [
            #"\{\s*\"value\"\s*:\s*\"([A-Za-z0-9_+\-/=]{40,200})\"\s*,\s*\"_{1,2}version\"\s*:\s*\"0\"\s*\}"#,
            #"\{\\\"value\\\":\\\"([A-Za-z0-9_+\-/=]{40,200})\\\"[\s\S]{0,200}?_{1,2}version[\s\S]{0,50}?0"#,
            #"userToken[\s\S]{0,3000}\{\s*\"value\"\s*:\s*\"([^\"]+)\"\s*,\s*\"_{1,2}version\"\s*:\s*\"0\"\s*\}"#,
            #"userToken[\s\S]{0,3000}\{\\\"value\\\":\\\"([^\\\"]+)\\\"[\s\S]{0,200}?_{1,2}version[\s\S]{0,50}?0"#,
            #"userToken[\s\S]{0,3000}\{\s*\"value\"\s*:\s*\"([^\"]+)\"[^\}]*\}"#,
            #"userToken[\s\S]{0,3000}\{\\\"value\\\":\\\"([^\\\"]+)\\\"[^\}]*\}"#,
            #"([A-Za-z0-9_+\-/=]{40,200})[\s\S]{0,120}Token"#,
            #"Token[\s\S]{0,220}?([A-Za-z0-9_+\-/=]{40,200})"#
        ]

        var candidates: [String] = []
        for pattern in patterns {
            candidates.append(contentsOf: regexMatches(pattern: pattern, in: text))
        }

        return candidates
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(isLikelyPlatformUserToken)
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

    private static func platformTokenScore(_ token: String) -> Int {
        var score = 0
        if token.contains("+") { score += 25 }
        if token.contains("/") { score += 25 }
        if token.count >= 50 && token.count <= 100 { score += 35 }
        if token.count >= 40 && token.count <= 120 { score += 15 }
        if token.hasPrefix("/") { score -= 100 }
        if token.hasPrefix("eyJ") { score -= 100 }
        if token.contains("2025") || token.contains("2026") { score -= 80 }
        return score
    }

    private static func regexMatches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            let captureIndex = match.numberOfRanges > 1 ? 1 : 0
            guard let captureRange = Range(match.range(at: captureIndex), in: text) else { return nil }
            return String(text[captureRange])
        }
    }

    private static func firstRegexMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        let captureIndex = match.numberOfRanges > 1 ? 1 : 0
        guard let captureRange = Range(match.range(at: captureIndex), in: text) else { return nil }
        return String(text[captureRange])
    }

    private static func readRawUserTokenByAppleScript(from browser: Browser) throws -> String? {
        var errorInfo: NSDictionary?
        guard let appleScript = NSAppleScript(source: browser.appleScript) else {
            throw BrowserTokenReaderError.appleScriptFailed("AppleScript 初始化失败")
        }

        let output = appleScript.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "\(errorInfo)"
            throw BrowserTokenReaderError.appleScriptFailed(message)
        }

        let value = output.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    private enum Browser: CaseIterable {
        case chrome
        case edge
        case safari

        var displayName: String {
            switch self {
            case .chrome: return "Google Chrome"
            case .edge: return "Microsoft Edge"
            case .safari: return "Safari"
            }
        }

        var appleScript: String {
            switch self {
            case .chrome:
                return chromiumAppleScript(applicationName: "Google Chrome", processName: "Google Chrome")
            case .edge:
                return chromiumAppleScript(applicationName: "Microsoft Edge", processName: "Microsoft Edge")
            case .safari:
                return """
                set tokenJSON to ""
                tell application "System Events"
                    set isRunning to (name of processes) contains "Safari"
                end tell
                if isRunning then
                    tell application "Safari"
                        repeat with d in documents
                            try
                                set pageURL to URL of d
                                if pageURL contains "platform.deepseek.com" then
                                    set tokenJSON to do JavaScript "localStorage.getItem('userToken')" in d
                                    if tokenJSON is not missing value and tokenJSON is not "" then return tokenJSON
                                end if
                            end try
                        end repeat
                    end tell
                end if
                return tokenJSON
                """
            }
        }

        private func chromiumAppleScript(applicationName: String, processName: String) -> String {
            """
            set tokenJSON to ""
            tell application "System Events"
                set isRunning to (name of processes) contains "\(processName)"
            end tell
            if isRunning then
                tell application "\(applicationName)"
                    repeat with w in windows
                        repeat with t in tabs of w
                            try
                                set tabURL to URL of t
                                if tabURL contains "platform.deepseek.com" then
                                    set tokenJSON to execute t javascript "localStorage.getItem('userToken')"
                                    if tokenJSON is not missing value and tokenJSON is not "" then return tokenJSON
                                end if
                            end try
                        end repeat
                    end repeat
                end tell
            end if
            return tokenJSON
            """
        }
    }
}