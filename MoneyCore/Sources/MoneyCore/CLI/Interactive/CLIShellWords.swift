// Splits a line typed in the session into words the way a shell does: spaces separate words, single quotes keep
// everything, double quotes keep everything but let a backslash escape `"` and `\`, and a backslash outside quotes
// escapes the next character. `""` is an empty word.
public enum CLIShellWords {
    public static func split(_ line: String) throws(CLIUsageError) -> [String] {
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        var chars = line.makeIterator()
        while let c = chars.next() {
            if let q = quote {
                if c == q {
                    quote = nil
                } else if c == "\\", q == "\"" {
                    guard let next = chars.next() else { word.append(c); continue }
                    if next != "\"", next != "\\" { word.append(c) }
                    word.append(next)
                } else {
                    word.append(c)
                }
            } else if c == "'" || c == "\"" {
                quote = c; inWord = true
            } else if c == "\\" {
                inWord = true
                word.append(chars.next() ?? c)
            } else if c.isWhitespace {
                if inWord { words.append(word); word = ""; inWord = false }
            } else {
                word.append(c); inWord = true
            }
        }
        if quote != nil { throw CLIUsageError("A quote isn't closed.") }
        if inWord { words.append(word) }
        return words
    }
}
