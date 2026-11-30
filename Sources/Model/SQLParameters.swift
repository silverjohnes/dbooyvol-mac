import Foundation

/// SQL dialect used by the parameter scanner. The JDBC URL is more specific
/// than the profile kind: a custom URL can point at MySQL or SQL Server even
/// when the profile was created as PostgreSQL.
enum SQLDialect {
    case postgres, oracle, sqlite, clickhouse, mysql, sqlServer, generic

    static func forKind(_ kind: String, jdbcURL: String) -> SQLDialect {
        let url = jdbcURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if url.hasPrefix("jdbc:mysql:") || url.hasPrefix("jdbc:mariadb:") { return .mysql }
        if url.hasPrefix("jdbc:sqlserver:") { return .sqlServer }
        if url.hasPrefix("jdbc:postgresql:") { return .postgres }
        if url.hasPrefix("jdbc:oracle:") { return .oracle }
        if url.hasPrefix("jdbc:sqlite:") { return .sqlite }
        if url.hasPrefix("jdbc:clickhouse:") { return .clickhouse }
        switch kind {
        case "postgres": return .postgres
        case "oracle": return .oracle
        case "sqlite": return .sqlite
        case "clickhouse": return .clickhouse
        default: return .generic
        }
    }
}

/// Finds named `:parameters` without looking inside strings, quoted
/// identifiers, comments, Oracle q-quotes or PostgreSQL dollar-quotes.
/// This must stay in step with `SqlBinder.java`; both sides use the same
/// fixture set in `Sidecar/src/test` and the Swift self-test.
enum SQLParameters {
    static func names(in sql: String, dialect: SQLDialect) -> [String] {
        let chars = Array(sql.utf16)
        let n = chars.count
        var names: [String] = []
        var seen = Set<String>()
        var i = 0

        func add(_ name: String) {
            if seen.insert(name.lowercased()).inserted { names.append(name) }
        }

        while i < n {
            let c = chars[i]

            if c == 45, i + 1 < n, chars[i + 1] == 45, dashStartsComment(chars, i, dialect) {
                while i < n, chars[i] != 10 { i += 1 }
                continue
            }
            if c == 35, dialect == .mysql {
                while i < n, chars[i] != 10 { i += 1 }
                continue
            }
            if c == 47, i + 1 < n, chars[i + 1] == 42 {
                i = blockCommentEnd(chars, i)
                continue
            }

            if dialect == .oracle, (c == 113 || c == 81),
               i + 2 < n, chars[i + 1] == 39,
               !isWordPart(i > 0 ? chars[i - 1] : 0) {
                let end = oracleQuoteEnd(chars, i)
                if end > i { i = end; continue }
            }
            if dialect == .oracle, (c == 110 || c == 78),
               i + 1 < n, chars[i + 1] == 39,
               !isWordPart(i > 0 ? chars[i - 1] : 0) {
                i = quotedEnd(chars, i + 1, quote: 39, backslash: false)
                continue
            }
            if dialect == .postgres, (c == 101 || c == 69),
               i + 1 < n, chars[i + 1] == 39,
               !isWordPart(i > 0 ? chars[i - 1] : 0) {
                i = quotedEnd(chars, i + 1, quote: 39, backslash: true)
                continue
            }

            if c == 39 || c == 34 {
                i = quotedEnd(chars, i, quote: c, backslash: dialect == .mysql)
                continue
            }
            if c == 96, dialect == .mysql {
                i = quotedEnd(chars, i, quote: 96, backslash: false)
                continue
            }
            if c == 91, dialect == .sqlServer {
                i = bracketEnd(chars, i)
                continue
            }
            if c == 36, dialect == .postgres {
                let end = dollarQuoteEnd(chars, i)
                if end > i { i = end; continue }
            }

            if c == 58 { // :
                if i + 1 < n, chars[i + 1] == 58 || chars[i + 1] == 61 {
                    i += 2
                    continue
                }
                let j = i + 1
                if j < n, isLetter(chars[j]) || chars[j] == 95 {
                    var k = j + 1
                    while k < n, isWordPart(chars[k]) { k += 1 }
                    add(String(decoding: chars[j..<k], as: UTF16.self))
                    i = k
                    continue
                }
            }

            i += 1
        }
        return names
    }

    private static func dashStartsComment(_ chars: [unichar], _ i: Int, _ dialect: SQLDialect) -> Bool {
        guard dialect == .mysql else { return true }
        if i + 2 >= chars.count { return true }
        let after = chars[i + 2]
        return isWhitespace(after) || after < 32
    }

    private static func blockCommentEnd(_ chars: [unichar], _ start: Int) -> Int {
        let n = chars.count
        var depth = 1
        var i = start + 2
        while i < n {
            if i + 1 < n, chars[i] == 47, chars[i + 1] == 42 {
                depth += 1
                i += 2
            } else if i + 1 < n, chars[i] == 42, chars[i + 1] == 47 {
                depth -= 1
                i += 2
                if depth == 0 { return i }
            } else {
                i += 1
            }
        }
        return n
    }

    private static func quotedEnd(_ chars: [unichar], _ start: Int,
                                  quote: unichar, backslash: Bool) -> Int {
        let n = chars.count
        var i = start + 1
        while i < n {
            let c = chars[i]
            if backslash, c == 92 {
                i += 2
                continue
            }
            if c == quote {
                if i + 1 < n, chars[i + 1] == quote {
                    i += 2
                    continue
                }
                return i + 1
            }
            i += 1
        }
        return n
    }

    private static func bracketEnd(_ chars: [unichar], _ start: Int) -> Int {
        let n = chars.count
        var i = start + 1
        while i < n {
            if chars[i] == 93 {
                if i + 1 < n, chars[i + 1] == 93 {
                    i += 2
                    continue
                }
                return i + 1
            }
            i += 1
        }
        return n
    }

    private static func oracleQuoteEnd(_ chars: [unichar], _ start: Int) -> Int {
        let n = chars.count
        guard start + 2 < n else { return n }
        let open = chars[start + 2]
        let close: unichar
        switch open {
        case 91: close = 93   // [
        case 123: close = 125 // {
        case 40: close = 41   // (
        case 60: close = 62   // <
        default: close = open
        }
        var i = start + 3
        while i + 1 < n {
            if chars[i] == close, chars[i + 1] == 39 { return i + 2 }
            i += 1
        }
        return n
    }

    private static func dollarQuoteEnd(_ chars: [unichar], _ start: Int) -> Int {
        let n = chars.count
        var tagEnd = start + 1
        while tagEnd < n {
            let c = chars[tagEnd]
            if !(isLetter(c) || isDigit(c) || c == 95) { break }
            tagEnd += 1
        }
        guard tagEnd < n, chars[tagEnd] == 36 else { return start }
        let tagLength = tagEnd - start + 1
        var i = tagEnd + 1
        while i + tagLength <= n {
            var same = true
            for offset in 0..<tagLength where chars[i + offset] != chars[start + offset] {
                same = false
                break
            }
            if same { return i + tagLength }
            i += 1
        }
        return n
    }

    private static func isLetter(_ c: unichar) -> Bool {
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.letters.contains(scalar)
    }

    private static func isDigit(_ c: unichar) -> Bool {
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.decimalDigits.contains(scalar)
    }

    private static func isWhitespace(_ c: unichar) -> Bool {
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private static func isWordPart(_ c: unichar) -> Bool {
        isLetter(c) || isDigit(c) || c == 95 || c == 36 || c == 35
    }
}
