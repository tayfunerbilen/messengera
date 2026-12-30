import Foundation

/// Hides credentials in text shown on the lock screen or written to our own log file.
public enum Redactor {
    static let mask = "•••"

    private static let rules: [(NSRegularExpression, String)] = {
        let keyWords = "pass(?:word|wd|phrase)?|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credentials?|parola|şifre|sifre"
        let list: [(String, String)] = [
            ("-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\\z)", mask),
            // Known token shapes.
            ("\\b(?:sk|pk|rk)[-_](?:live|test|ant|proj)?[-_A-Za-z0-9]{12,}", mask),
            ("\\b(?:gh[pousr]_|github_pat_|glpat-|npm_|xox[abeoprs]-|hf_|shpat_|whsec_)[-_A-Za-z0-9]{8,}", mask),
            ("\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b", mask),
            ("\\bAIza[-_A-Za-z0-9]{20,}", mask),
            ("\\beyJ[-_A-Za-z0-9]{8,4096}+\\.[-_A-Za-z0-9]{8,}(?:\\.[-_A-Za-z0-9]*)?", mask),
            // user:password@host
            ("(://[^\\s/:@'\"]*:)[^\\s/@'\"]+(@)", "$1\(mask)$2"),
            ("(?i)\\b(authorization\\s*[:=]\\s*[\"']?(?:bearer|basic|token)?\\s*)[^\\s\"']+", "$1\(mask)"),
            ("(?i)\\b(bearer\\s+)[-._~+/A-Za-z0-9]{8,}=*", "$1\(mask)"),
            // PASSWORD=x, "token": "x", --api-key x. Each word is looked at once, from its start: a long one would take minutes otherwise.
            ("(?i)(?<![\\w-])(?=[\\w-]*?(?:\(keyWords)))([\\w-]*+[\"']?\\s*[:=]\\s*)(\"[^\"]*\"|'[^']*'|[^\\s\"',;&|]+)", "$1\(mask)"),
            ("(?i)(?<![\\w-])(?=\\w*-[\\w-]*?(?:\(keyWords)))([\\w-]*+\\s+)(\"[^\"]*\"|'[^']*'|[^\\s\"'-][^\\s\"']*)", "$1\(mask)"),
            ("(\\s-u\\s*[\"']?[^\\s:\"']+:)[^\\s\"']+", "$1\(mask)"),
            // Long random strings: mixed case and digits, 40 or more.
            ("(?<![A-Za-z0-9+/_-])(?=[A-Za-z0-9+/_-]*[a-z])(?=[A-Za-z0-9+/_-]*[A-Z])(?=[A-Za-z0-9+/_-]*[0-9])[A-Za-z0-9+_-]{40,}={0,2}", mask),
        ]
        return list.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    }()

    public static func redact(_ text: String) -> String {
        rules.reduce(text) { t, r in
            r.0.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: r.1)
        }
    }
}
