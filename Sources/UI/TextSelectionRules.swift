import AppKit

/// Text selection rules shared by the SQL editor and the value inspector, so
/// double and triple click behave the same in both: a word keeps dots and
/// underscores but stops at `-`, and a triple click selects the contents of a
/// quoted literal, of the innermost parentheses, or between `%` wildcards,
/// without the delimiters themselves.
enum TextSelectionRules {
    static func isWordChar(_ c: unichar) -> Bool {
        if c == 95 || c == 36 || c == 46 { return true } // _ $ .
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// The word under the caret. Dots and underscores stay inside a word
    /// (`D.SERIAL_NUMBER`), dashes do not.
    static func wordRange(in s: NSString, at location: Int) -> NSRange? {
        guard s.length > 0 else { return nil }
        let pos = min(max(location, 0), s.length - 1)

        var a = pos
        var b = pos
        if !isWordChar(s.character(at: pos)) {
            if pos > 0, isWordChar(s.character(at: pos - 1)) {
                a = pos - 1
                b = pos - 1
            } else {
                return nil
            }
        }
        while a > 0, isWordChar(s.character(at: a - 1)) { a -= 1 }
        while b < s.length - 1, isWordChar(s.character(at: b + 1)) { b += 1 }
        guard b >= a else { return nil }
        return NSRange(location: a, length: b - a + 1)
    }

    /// Contents of the quoted literal on the caret's line (without quotes).
    static func quotedContentsRange(in s: NSString, at location: Int) -> NSRange? {
        guard s.length > 0 else { return nil }
        let pos = min(max(location, 0), s.length - 1)

        var lineStart = 0
        var lineEnd = 0
        var contentsEnd = 0
        s.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                       for: NSRange(location: pos, length: 0))

        var quoteStart = -1
        var quoteChar: unichar = 0
        var i = lineStart
        while i < contentsEnd {
            let c = s.character(at: i)
            if c == 39 || c == 34 {
                if quoteStart < 0 {
                    quoteStart = i
                    quoteChar = c
                } else if c == quoteChar {
                    if i + 1 < contentsEnd, s.character(at: i + 1) == quoteChar {
                        i += 2
                        continue
                    }
                    if pos >= quoteStart, pos <= i {
                        return NSRange(location: quoteStart + 1, length: i - quoteStart - 1)
                    }
                    quoteStart = -1
                }
            }
            i += 1
        }
        return nil
    }

    /// The whole comma-separated list of quoted values around the caret when
    /// that list is the argument of `IN (...)`. The range includes the quotes,
    /// so `IN ('a','b')` selects `'a','b'` and not just one value. Returns nil
    /// for a single value or for anything that is not a plain list of literals.
    static func quotedListRange(in s: NSString, at location: Int) -> NSRange? {
        guard quotedContentsRange(in: s, at: location) != nil,
              let parens = parenContentsRange(in: s, at: location) else { return nil }

        let open = parens.location - 1
        guard open >= 0, isInOperator(before: open, in: s) else { return nil }

        let close = NSMaxRange(parens)
        var literals: [NSRange] = []
        var i = parens.location
        while i < close {
            while i < close, isSpace(s.character(at: i)) { i += 1 }
            guard i < close else { break }
            let quote = s.character(at: i)
            guard quote == 39 || quote == 34 else { return nil }
            let start = i
            i += 1
            var closed = false
            while i < close {
                let c = s.character(at: i)
                if c == quote {
                    if i + 1 < close, s.character(at: i + 1) == quote { i += 2; continue }
                    i += 1
                    closed = true
                    break
                }
                i += 1
            }
            guard closed else { return nil }
            literals.append(NSRange(location: start, length: i - start))
            while i < close, isSpace(s.character(at: i)) { i += 1 }
            if i < close {
                guard s.character(at: i) == 44 else { return nil } // ,
                i += 1
            }
        }

        guard literals.count >= 2, let first = literals.first, let last = literals.last else { return nil }
        let list = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        guard NSLocationInRange(location, list) else { return nil }
        return list
    }

    /// Whether the word ending right before `index` is `IN`.
    private static func isInOperator(before index: Int, in s: NSString) -> Bool {
        var i = index
        while i > 0, isSpace(s.character(at: i - 1)) { i -= 1 }
        let end = i
        while i > 0, isWordChar(s.character(at: i - 1)) { i -= 1 }
        guard end > i else { return false }
        let word = s.substring(with: NSRange(location: i, length: end - i)).uppercased()
        return word == "IN"
    }

    private static func isSpace(_ c: unichar) -> Bool {
        c == 32 || c == 9 || c == 10 || c == 13
    }

    /// Contents of the innermost parentheses that enclose the caret.
    /// Quotes, `--` comments and `/* */` comments are ignored while matching.
    static func parenContentsRange(in s: NSString, at location: Int) -> NSRange? {
        guard s.length > 0 else { return nil }
        let pos = min(max(location, 0), s.length - 1)

        var stack: [Int] = []
        var best: (open: Int, close: Int)?
        var quote: unichar = 0
        var lineComment = false
        var blockComment = false
        var i = 0

        while i < s.length {
            let c = s.character(at: i)
            let next: unichar? = i + 1 < s.length ? s.character(at: i + 1) : nil

            if lineComment {
                if c == 10 || c == 13 { lineComment = false }
                i += 1
                continue
            }
            if blockComment {
                if c == 42, next == 47 { blockComment = false; i += 2; continue }
                i += 1
                continue
            }
            if quote != 0 {
                if c == quote {
                    if next == quote { i += 2; continue }
                    quote = 0
                }
                i += 1
                continue
            }
            if c == 45, next == 45 { lineComment = true; i += 2; continue }
            if c == 47, next == 42 { blockComment = true; i += 2; continue }
            if c == 39 || c == 34 { quote = c; i += 1; continue }

            if c == 40 {
                stack.append(i)
            } else if c == 41, let open = stack.popLast() {
                if pos >= open, pos <= i, best == nil || open > best!.open {
                    best = (open, i)
                }
            }
            i += 1
        }

        guard let best else { return nil }
        return NSRange(location: best.open + 1, length: best.close - best.open - 1)
    }

    /// The range a triple click should select, if any.
    static func literalContentsRange(in s: NSString, at location: Int) -> NSRange? {
        if let quoted = quotedContentsRange(in: s, at: location) {
            return trimmingPercent(quoted, in: s)
        }
        if let paren = parenContentsRange(in: s, at: location) {
            return trimmingPercent(paren, in: s)
        }
        return percentContentsRange(in: s, at: location)
    }

    /// Cuts leading and trailing `%` characters, so a LIKE wildcard is not
    /// included when a value is selected by triple click. A value made only of
    /// `%` keeps its original range instead of becoming an empty selection.
    static func trimmingPercent(_ range: NSRange, in s: NSString) -> NSRange {
        var start = range.location
        var end = range.location + range.length
        while start < end, s.character(at: start) == 37 { start += 1 }
        while end > start, s.character(at: end - 1) == 37 { end -= 1 }
        let trimmed = NSRange(location: start, length: end - start)
        return trimmed.length > 0 ? trimmed : range
    }

    /// Text between the nearest `%` before and after the caret on the same
    /// line. Used for unquoted values such as `%ПРИЛА%`, where `%` acts as a
    /// delimiter like a quote. The wildcards themselves are not selected.
    static func percentContentsRange(in s: NSString, at location: Int) -> NSRange? {
        guard s.length > 0 else { return nil }
        let pos = min(max(location, 0), s.length - 1)

        var lineStart = 0
        var lineEnd = 0
        var contentsEnd = 0
        s.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                       for: NSRange(location: pos, length: 0))

        var masks: [Int] = []
        var i = lineStart
        while i < contentsEnd {
            if s.character(at: i) == 37 { masks.append(i) }
            i += 1
        }
        guard masks.count >= 2 else { return nil }

        var open: Int?
        var close: Int?
        if masks.contains(pos) {
            // The caret sits on a wildcard: use it as the opening delimiter
            // when a closing one follows, otherwise as the closing one.
            if let next = masks.first(where: { $0 > pos }) {
                open = pos
                close = next
            } else if let prev = masks.last(where: { $0 < pos }) {
                open = prev
                close = pos
            }
        } else {
            open = masks.last(where: { $0 < pos })
            close = masks.first(where: { $0 > pos })
        }
        guard let start = open, let end = close, end > start else { return nil }

        let trimmed = trimmingPercent(NSRange(location: start + 1, length: end - start - 1), in: s)
        return trimmed.length > 0 ? trimmed : nil
    }
}
