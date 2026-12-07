import Foundation

/// Automatic partners for brackets and quotes in the SQL editor.
///
/// Typing an opening bracket inserts the closing one and keeps the caret
/// between them. Quotes behave the same way, except inside an existing literal.
/// The closing character is only added at the end of a word: when a space or
/// nothing follows the caret. Before existing text the typed character is
/// inserted alone. When text is selected, typing a bracket or quote wraps the
/// selection instead.
enum AutoPairing {
    enum Action: Equatable {
        /// Insert the typed text as is.
        case insert
        /// Move the caret over the closing character that is already there.
        case stepOver
        /// Insert the opening character and `closer`, caret in between.
        case pair(String)
        /// Put the typed character before the selected text and `closer`
        /// after it.
        case wrap(String)
    }

    static let bracketPairs: [String: String] = ["(": ")", "[": "]", "{": "}"]
    static let closingBrackets: Set<String> = [")", "]", "}"]
    static let quoteCharacters: Set<String> = ["'", "\"", "`"]

    /// Decides what typing `typedText` at `range` should do. `range.length`
    /// is the selection length; a caret has length 0.
    static func action(for typedText: String, in text: NSString, range: NSRange) -> Action {
        // Only a single typed character can be paired.
        guard typedText.utf16.count == 1, let typed = typedText.utf16.first else {
            return .insert
        }

        // A selection is wrapped: `(` around `abc` gives `(abc)`.
        if range.length > 0 {
            guard let closer = autoCloser(for: typedText) else { return .insert }
            return .wrap(closer)
        }

        let caret = range.location
        let next = caret < text.length ? text.character(at: caret) : 0

        // The matching closer is already there: step over it.
        if (closingBrackets.contains(typedText) || quoteCharacters.contains(typedText)),
           next == typed {
            return .stepOver
        }

        // The closing character is added only at the end of a word: when the
        // caret is followed by a space or by nothing. If text already follows
        // the caret, the typed character goes before it: at the start of TEXT
        // `(` gives `(TEXT`, not `()TEXT`.
        if next != 0, !isWhitespace(next) {
            return .insert
        }

        // Quotes are paired only when opening a new literal, not inside one.
        if quoteCharacters.contains(typedText) {
            return isInsideQuote(typed, in: text, before: caret) ? .insert : .pair(typedText)
        }

        if let closer = autoCloser(for: typedText) {
            return .pair(closer)
        }
        return .insert
    }

    private static func autoCloser(for text: String) -> String? {
        if let closer = bracketPairs[text] { return closer }
        if quoteCharacters.contains(text) { return text }
        return nil
    }

    private static func isWhitespace(_ character: unichar) -> Bool {
        guard let scalar = UnicodeScalar(character) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// True when the caret is inside a literal/identifier opened with `quote`.
    /// Comments are skipped and doubled quotes inside a literal are escapes, so
    /// an apostrophe in `-- don't` does not count as an open string.
    private static func isInsideQuote(_ quote: unichar, in text: NSString, before caret: Int) -> Bool {
        var open: unichar = 0
        var index = 0
        while index < caret {
            let character = text.character(at: index)
            if open != 0 {
                if character == open {
                    if index + 1 < caret, text.character(at: index + 1) == open {
                        index += 2
                        continue
                    }
                    open = 0
                }
                index += 1
                continue
            }
            if character == 45, index + 1 < caret, text.character(at: index + 1) == 45 {
                index += 2
                while index < caret,
                      text.character(at: index) != 10,
                      text.character(at: index) != 13 {
                    index += 1
                }
                continue
            }
            if character == 47, index + 1 < caret, text.character(at: index + 1) == 42 {
                index += 2
                while index + 1 < caret {
                    if text.character(at: index) == 42,
                       text.character(at: index + 1) == 47 {
                        index += 2
                        break
                    }
                    index += 1
                }
                continue
            }
            if character == 39 || character == 34 || character == 96 {
                open = character
            }
            index += 1
        }
        return open == quote
    }
}
