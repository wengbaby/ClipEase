import Foundation

enum URLParser {
    static func url(from text: String) -> URL? {
        let candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.contains(where: { $0.isWhitespace }) else {
            return nil
        }

        if hasExplicitHTTPScheme(candidate),
           let url = URL(string: candidate),
           isSupported(url) {
            return url
        }

        return nil
    }

    /// 校验外部打开/反序列化链路中的链接 URL，严格仅放行 http/https 且具备非空 host 且无控制字符。
    static func safeExternalHTTPURL(from url: URL?) -> URL? {
        guard let url else {
            return nil
        }
        return safeExternalHTTPURL(from: url.absoluteString)
    }

    static func safeExternalHTTPURL(from rawString: String?) -> URL? {
        guard let rawString else {
            return nil
        }
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false),
              !host.isEmpty else {
            return nil
        }
        return url
    }

    private static func hasExplicitHTTPScheme(_ candidate: String) -> Bool {
        let lowercased = candidate.lowercased()
        return lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://")
    }

    private static func isSupported(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host(percentEncoded: false),
              !host.isEmpty,
              isSupportedHost(host) else {
            return false
        }

        return true
    }

    private static func isSupportedHost(_ host: String) -> Bool {
        host.isHostLikeDomain || host.isIPv4Address || host.localizedCaseInsensitiveCompare("localhost") == .orderedSame
    }

}

private extension String {
    var isHostLikeDomain: Bool {
        let parts = split(separator: ".")
        guard parts.count >= 2,
              let last = parts.last,
              (2...24).contains(last.count),
              last.allSatisfy(\.isLetter) else {
            return false
        }

        return parts.allSatisfy { part in
            guard !part.isEmpty,
                  !part.hasPrefix("-"),
                  !part.hasSuffix("-") else {
                return false
            }

            return part.allSatisfy { character in
                character.isLetter || character.isNumber || character == "-"
            }
        }
    }

    var isIPv4Address: Bool {
        let parts = split(separator: ".")
        guard parts.count == 4 else {
            return false
        }

        return parts.allSatisfy { part in
            guard let value = Int(part), (0...255).contains(value) else {
                return false
            }

            return String(value) == part || part == "0"
        }
    }
}
