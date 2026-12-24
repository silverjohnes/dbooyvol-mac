import AppKit

/// Text selection rules shared by the SQL editor and the value inspector, so
/// clicks behave the same in both: a word keeps dots and underscores but stops
/// at `-` (double click); a triple click selects the contents of a quoted
/// literal, a list value, the innermost parentheses, or text between `%`
/// wildcards; a quadruple click selects all values of an IN/ANY/ALL/VALUES/
/// ARRAY list without its outer delimiters.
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

    /// Innermost matching `opener`/`closer` pair enclosing `location`.
    /// Quotes, `--` comments and `/* */` comments are ignored while matching.
    private static func enclosingPair(in s: NSString, opener: Int, closer: Int,
                                      at location: Int) -> (open: Int, close: Int)? {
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
            if c == 45, next == 45 {
                var lineEnd = i + 2
                while lineEnd < s.length {
                    let d = s.character(at: lineEnd)
                    if d == 10 || d == 13 { break }
                    lineEnd += 1
                }
                if pos >= i, pos < lineEnd {
                    // The caret is inside commented-out SQL: treat the
                    // comment body as code so lists still select normally.
                    i += 2
                    continue
                }
                lineComment = true
                i += 2
                continue
            }
            if c == 47, next == 42 {
                var commentEnd = i + 2
                while commentEnd + 1 < s.length,
                      !(s.character(at: commentEnd) == 42 && s.character(at: commentEnd + 1) == 47) {
                    commentEnd += 1
                }
                let closeEnd = commentEnd + 1 < s.length ? commentEnd + 2 : s.length
                if pos >= i, pos < closeEnd {
                    i += 2
                    continue
                }
                blockComment = true
                i += 2
                continue
            }
            if c == 39 || c == 34 { quote = c; i += 1; continue }

            if Int(c) == opener {
                stack.append(i)
            } else if Int(c) == closer, let open = stack.popLast() {
                if pos >= open, pos <= i, best == nil || open > best!.open {
                    best = (open, i)
                }
            }
            i += 1
        }

        return best
    }

    /// Contents of the innermost parentheses that enclose the caret.
    /// Quotes, `--` comments and `/* */` comments are ignored while matching.
    static func parenContentsRange(in s: NSString, at location: Int) -> NSRange? {
        guard let best = enclosingPair(in: s, opener: 40, closer: 41, at: location) else {
            return nil
        }
        return NSRange(location: best.open + 1, length: best.close - best.open - 1)
    }

    private struct ListElement {
        let full: NSRange
        let content: NSRange
    }

    private struct ListMatch {
        let open: Int
        let close: Int
        let contents: NSRange
        let elements: [ListElement]
        /// From the first value's contents to the last value's contents, so
        /// outer quotes/parentheses and surrounding spaces are left out while
        /// the commas and inner quotes between values stay in the selection.
        let valueRange: NSRange
    }

    private static let listKeywords: Set<String> = [
        "IN", "ANY", "ALL", "SOME", "VALUES", "ROW", "ARRAY"
    ]

    private static let nonLiteralWords: Set<String> = [
        "SELECT", "DISTINCT", "FROM", "WHERE", "AND", "OR", "NOT", "CASE",
        "WHEN", "THEN", "ELSE", "END", "EXISTS", "IN", "IS", "LIKE", "ILIKE",
        "BETWEEN", "JOIN", "ON", "USING", "UNION", "EXCEPT", "INTERSECT",
        "ORDER", "GROUP", "BY", "HAVING", "LIMIT", "OFFSET", "FETCH",
        "INSERT", "UPDATE", "DELETE", "INTO", "SET", "CREATE", "DROP",
        "ALTER", "WITH", "RECURSIVE", "AS", "VALUES", "RETURNING", "WINDOW",
        "OVER", "PARTITION"
    ]

    /// Finds the innermost recognised value list around `location`: an IN /
    /// NOT IN list, ANY / ALL / SOME list, a VALUES tuple, a ROW list or an
    /// ARRAY[...] list. Only plain comma-separated literals are accepted, so
    /// subqueries and expressions are left to the normal text selection.
    private static func listMatch(in s: NSString, at location: Int) -> ListMatch? {
        guard s.length > 0 else { return nil }
        let pos = min(max(location, 0), s.length - 1)

        var pairs: [(open: Int, close: Int, square: Bool)] = []
        if let p = enclosingPair(in: s, opener: 40, closer: 41, at: pos) {
            pairs.append((p.open, p.close, false))
        }
        if let p = enclosingPair(in: s, opener: 91, closer: 93, at: pos) {
            pairs.append((p.open, p.close, true))
        }
        guard let pair = pairs.max(by: { $0.open < $1.open }) else { return nil }
        guard pos >= pair.open, pos <= pair.close else { return nil }

        if pair.square {
            guard precedingWord(before: pair.open, in: s) == "ARRAY" else { return nil }
        } else {
            let word = precedingWord(before: pair.open, in: s)
            let isList = listKeywords.contains(word)
                || (word.isEmpty && isValuesTuple(open: pair.open, in: s))
            guard isList else { return nil }
        }

        let contents = NSRange(location: pair.open + 1, length: pair.close - pair.open - 1)
        guard let elements = parseListElements(in: s, contents: contents),
              let first = elements.first, let last = elements.last else { return nil }
        let valueRange = NSRange(location: first.content.location,
                                 length: NSMaxRange(last.content) - first.content.location)
        guard valueRange.length > 0 else { return nil }
        return ListMatch(open: pair.open, close: pair.close, contents: contents,
                         elements: elements, valueRange: valueRange)
    }

    /// A later row of `VALUES (...), (...)` has a comma rather than the word
    /// VALUES before its opening parenthesis.
    private static func isValuesTuple(open: Int, in s: NSString) -> Bool {
        var i = open - 1
        while i >= 0, isSpace(s.character(at: i)) { i -= 1 }
        guard i >= 0, s.character(at: i) == 44 else { return false } // ,

        // Walk back over previous parenthesised tuples separated by commas.
        var cursor = i
        while cursor >= 0 {
            while cursor >= 0, isSpace(s.character(at: cursor)) { cursor -= 1 }
            if cursor >= 0, s.character(at: cursor) == 44 {
                cursor -= 1
                continue
            }
            guard cursor >= 0, s.character(at: cursor) == 41 else { return false } // )
            var depth = 0
            var tupleOpen = -1
            while cursor >= 0 {
                let c = s.character(at: cursor)
                if c == 41 { depth += 1 }
                else if c == 40 {
                    depth -= 1
                    if depth == 0 { tupleOpen = cursor; break }
                }
                cursor -= 1
            }
            guard tupleOpen >= 0 else { return false }
            let word = precedingWord(before: tupleOpen, in: s)
            if word == "VALUES" { return true }
            // More than two rows: step back over the comma before this tuple.
            var before = tupleOpen - 1
            while before >= 0, isSpace(s.character(at: before)) { before -= 1 }
            guard before >= 0, s.character(at: before) == 44 else { return false }
            cursor = before - 1
        }
        return false
    }

    private static func parseListElements(in s: NSString, contents: NSRange) -> [ListElement]? {
        let end = NSMaxRange(contents)
        var i = contents.location
        var elements: [ListElement] = []
        var expectingElement = true

        while true {
            while i < end, isSpace(s.character(at: i)) { i += 1 }
            if i >= end {
                guard !expectingElement, elements.count >= 2 else { return nil }
                return elements
            }
            if !expectingElement {
                guard s.character(at: i) == 44 else { return nil } // ,
                i += 1
                expectingElement = true
                continue
            }
            guard let element = parseListElement(in: s, at: i, end: end) else { return nil }
            elements.append(element)
            i = NSMaxRange(element.full)
            expectingElement = false
        }
    }

    private static func parseListElement(in s: NSString, at start: Int,
                                         end: Int) -> ListElement? {
        let quote = s.character(at: start)
        if quote == 39 || quote == 34 {
            var i = start + 1
            var contentEnd = -1
            while i < end {
                let c = s.character(at: i)
                if c == quote {
                    if i + 1 < end, s.character(at: i + 1) == quote { i += 2; continue }
                    contentEnd = i
                    i += 1
                    break
                }
                i += 1
            }
            guard contentEnd >= 0 else { return nil }
            return ListElement(
                full: NSRange(location: start, length: i - start),
                content: NSRange(location: start + 1, length: contentEnd - start - 1)
            )
        }

        var i = start
        while i < end {
            let c = s.character(at: i)
            if isSpace(c) || c == 44 { break }
            switch c {
            case 40, 41, 91, 93, 123, 125: return nil // ()[]{} mean an expression
            default: break
            }
            i += 1
        }
        guard i > start else { return nil }
        let token = s.substring(with: NSRange(location: start, length: i - start))
        guard isPlainListToken(token) else { return nil }
        let range = NSRange(location: start, length: i - start)
        return ListElement(full: range, content: range)
    }

    private static func isPlainListToken(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        let upper = token.uppercased()
        if nonLiteralWords.contains(upper) { return false }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-+@$?")
        return token.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// The word immediately before `index`, skipping spaces in between.
    private static func precedingWord(before index: Int, in s: NSString) -> String {
        var i = index
        while i > 0, isSpace(s.character(at: i - 1)) { i -= 1 }
        let end = i
        while i > 0, isWordChar(s.character(at: i - 1)) { i -= 1 }
        guard end > i else { return "" }
        return s.substring(with: NSRange(location: i, length: end - i)).uppercased()
    }

    /// The value selected by a triple click inside a recognised list: the
    /// contents of the quoted literal (without quotes), or the unquoted
    /// token (number, UUID, keyword and so on).
    static func listElementRange(in s: NSString, at location: Int) -> NSRange? {
        guard let match = listMatch(in: s, at: location) else { return nil }
        let pos = min(max(location, 0), s.length - 1)
        for element in match.elements
        where pos >= element.full.location && pos < NSMaxRange(element.full) {
            return element.content
        }
        return nil
    }

    /// The whole list selected by a quadruple click. Outer delimiters are
    /// excluded, and for quoted lists the outer quotes are excluded too:
    /// `IN ('a','b','c')` selects `a','b','c`.
    static func listValueRange(in s: NSString, at location: Int) -> NSRange? {
        listMatch(in: s, at: location)?.valueRange
    }

    /// Whole UUID token under the caret, including its hyphens.
    static func uuidRange(in s: NSString, at location: Int) -> NSRange? {
        guard s.length > 0 else { return nil }
        let pos = min(max(location, 0), s.length - 1)
        guard isUUIDChar(s.character(at: pos)) else { return nil }
        var a = pos
        var b = pos
        while a > 0, isUUIDChar(s.character(at: a - 1)) { a -= 1 }
        while b < s.length - 1, isUUIDChar(s.character(at: b + 1)) { b += 1 }
        let range = NSRange(location: a, length: b - a + 1)
        return isValidUUID(s, range) ? range : nil
    }

    private static func isUUIDChar(_ c: unichar) -> Bool {
        if c == 45 { return true } // -
        return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
    }

    private static func isValidUUID(_ s: NSString, _ range: NSRange) -> Bool {
        guard range.length == 36 else { return false }
        let hyphens: Set<Int> = [8, 13, 18, 23]
        for offset in 0..<36 {
            let c = s.character(at: range.location + offset)
            if hyphens.contains(offset) {
                if c != 45 { return false }
            } else if !isUUIDChar(c) || c == 45 {
                return false
            }
        }
        return true
    }

    /// Triple click on any word of a commented line that contains exactly one
    /// UUID selects that UUID, so a row like
    /// `-- Markir Plus da559e14-2727-4f38-8bda-a15e22bef528` works from any
    /// word on the line.
    static func commentedLineUUIDRange(in s: NSString, at location: Int) -> NSRange? {
        guard s.length > 0, isInComment(in: s, at: location) else { return nil }
        let (lineStart, contentsEnd) = lineRange(in: s, at: location)
        guard contentsEnd > lineStart else { return nil }

        var found: [NSRange] = []
        var i = lineStart
        while i < contentsEnd {
            guard isUUIDChar(s.character(at: i)) else { i += 1; continue }
            var j = i
            while j < contentsEnd, isUUIDChar(s.character(at: j)) { j += 1 }
            let run = NSRange(location: i, length: j - i)
            if isValidUUID(s, run) { found.append(run) }
            i = j
        }
        return found.count == 1 ? found[0] : nil
    }

    private static func isInComment(in s: NSString, at location: Int) -> Bool {
        let pos = min(max(location, 0), s.length - 1)
        var quote: unichar = 0
        var i = 0
        while i < s.length {
            let c = s.character(at: i)
            let next: unichar? = i + 1 < s.length ? s.character(at: i + 1) : nil
            if quote != 0 {
                if c == quote {
                    if next == quote { i += 2; continue }
                    quote = 0
                }
                i += 1
                continue
            }
            if c == 39 || c == 34 { quote = c; i += 1; continue }
            if c == 45, next == 45 {
                var end = i + 2
                while end < s.length {
                    let d = s.character(at: end)
                    if d == 10 || d == 13 { break }
                    end += 1
                }
                if pos >= i, pos < end { return true }
                i = end
                continue
            }
            if c == 47, next == 42 {
                var end = i + 2
                while end + 1 < s.length,
                      !(s.character(at: end) == 42 && s.character(at: end + 1) == 47) {
                    end += 1
                }
                end = end + 1 < s.length ? end + 2 : s.length
                if pos >= i, pos < end { return true }
                i = end
                continue
            }
            i += 1
        }
        return false
    }

    private static func lineRange(in s: NSString, at location: Int) -> (start: Int, contentsEnd: Int) {
        let pos = min(max(location, 0), s.length - 1)
        var lineStart = 0
        var lineEnd = 0
        var contentsEnd = 0
        s.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                       for: NSRange(location: pos, length: 0))
        return (lineStart, contentsEnd)
    }

    /// Whole line contents without the line terminator.
    static func lineContentsRange(in s: NSString, at location: Int) -> NSRange? {
        guard s.length > 0 else { return nil }
        let (start, end) = lineRange(in: s, at: location)
        let range = NSRange(location: start, length: end - start)
        return range.length > 0 ? range : nil
    }

    /// Target of the fourth click: the whole value list when the caret is in
    /// one, otherwise the whole current line.
    static func quadrupleRange(in s: NSString, at location: Int) -> NSRange? {
        if let list = listValueRange(in: s, at: location) { return list }
        return lineContentsRange(in: s, at: location)
    }

    /// The range a triple click should select, if any.
    static func literalContentsRange(in s: NSString, at location: Int) -> NSRange? {
        if let match = listMatch(in: s, at: location) {
            if let element = listElementRange(in: s, at: location) {
                return element
            }
            return match.valueRange
        }
        if let quoted = quotedContentsRange(in: s, at: location) {
            return trimmingPercent(quoted, in: s)
        }
        if let uuid = uuidRange(in: s, at: location) {
            return uuid
        }
        if let uuid = commentedLineUUIDRange(in: s, at: location) {
            return uuid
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
