import Foundation

private let smallWords: Set<String> = [
    "a", "an", "and", "as", "at", "but", "by", "en", "for", "from", "in", "into", "nor",
    "of", "on", "onto", "or", "per", "so", "the", "to", "up", "via", "vs", "vs.", "with", "yet"
]
private let featuringWords: Set<String> = ["feat", "feat.", "ft", "ft.", "featuring"]
private let romanNumerals: Set<String> = ["ii", "iii", "iv", "vi", "vii", "viii", "ix", "xi", "xii", "xiii", "xiv", "xv"]
/// "Mac" names are only recapitalised when listed, since "machine" or "mace" must stay as they are.
private let macNames: Set<String> = [
    "macarthur", "macbeth", "macdonald", "macdougall", "macfarlane", "macgregor", "macintyre",
    "mackay", "mackenzie", "mackinnon", "maclean", "macleod", "macmillan", "macneil", "macpherson"
]

/// Title-cases a tag value without the damage `String.capitalized` does:
/// keeps words already in capitals or mixed case (AC/DC, McCartney, iPhone),
/// lowercases small words except at the start, end or after punctuation,
/// writes "feat." in lowercase, and handles Mc/Mac, O'/D' prefixes, hyphens and roman numerals.
func smartTitleCase(_ input: String) -> String {
    // Tokenise into words and the whitespace between them so spacing is preserved.
    var tokens: [String] = []
    var current = ""
    var currentIsSpace: Bool?
    for char in input {
        let isSpace = char.isWhitespace
        if currentIsSpace != nil && currentIsSpace != isSpace {
            tokens.append(current)
            current = ""
        }
        current.append(char)
        currentIsSpace = isSpace
    }
    if !current.isEmpty { tokens.append(current) }

    let wordIndices = tokens.indices.filter { !(tokens[$0].first?.isWhitespace ?? true) }
    guard let firstWord = wordIndices.first, let lastWord = wordIndices.last else { return input }

    var previousEndsClause = true
    for i in wordIndices {
        let word = tokens[i]
        let core = word.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: ".")))
        let opensClause = word.first.map { "([{\"'“‘-–—".contains($0) } ?? false
        let isEdge = i == firstWord || i == lastWord || previousEndsClause || opensClause

        if hasDeliberateCapitals(word) {
            // Leave AC/DC, McCartney, iTunes, DJ as written.
        } else if featuringWords.contains(core) {
            tokens[i] = replacingCore(of: word, with: core == "featuring" ? "featuring" : (core.hasPrefix("ft") ? "ft." : "feat."))
        } else if romanNumerals.contains(core) {
            tokens[i] = word.uppercased()
        } else if smallWords.contains(core) && !isEdge {
            tokens[i] = word.lowercased()
        } else {
            tokens[i] = capitalizeWord(word.lowercased())
        }
        previousEndsClause = word.last.map { ":.!?([{–—".contains($0) } ?? false || word == "-"
    }
    return tokens.joined()
}

/// True when a word has an uppercase letter anywhere except as its only capital at the start.
private func hasDeliberateCapitals(_ word: String) -> Bool {
    let letters = word.filter { $0.isLetter }
    guard letters.count >= 2 else { return false }
    let upper = letters.filter { $0.isUppercase }
    if upper.isEmpty { return false }
    if upper.count == letters.count { return true }
    // A capital after the first letter (McCartney, iPhone, DeVito).
    return letters.dropFirst().contains { $0.isUppercase }
}

private func replacingCore(of word: String, with replacement: String) -> String {
    let leading = word.prefix { !$0.isLetter }
    let trailing = String(word.reversed().prefix { !$0.isLetter && $0 != "." }.reversed())
    return leading + replacement + trailing
}

/// Capitalises a lowercased word, including each part of hyphenated or slashed words.
private func capitalizeWord(_ word: String) -> String {
    var result = ""
    var capitalizeNext = true
    var segment = ""
    for char in word {
        if char.isLetter || char.isNumber {
            // Some letters, such as "ß" and "ﬁ", become two when capitalised.
            result += capitalizeNext && char.isLetter ? String(char).capitalized : String(char)
            capitalizeNext = false
            segment.append(char)
        } else if char == "'" || char == "’" {
            result.append(char)
            // O'Neil, D'Angelo: capitalise after an apostrophe that follows a lone O or D. "don't" stays as is.
            capitalizeNext = segment == "o" || segment == "d"
            segment = ""
        } else {
            result.append(char)
            if "-/([{\"“".contains(char) {
                capitalizeNext = true
            }
            segment = ""
        }
    }
    return result.split(separator: "-", omittingEmptySubsequences: false).map { applyMcMac(String($0)) }.joined(separator: "-")
}

private func applyMcMac(_ word: String) -> String {
    let letters = word.lowercased()
    let leading = word.prefix { !$0.isLetter }
    let body = word.dropFirst(leading.count)
    let lowerBody = letters.dropFirst(leading.count)
    if lowerBody.hasPrefix("mc"), body.count > 2 {
        let rest = body.dropFirst(2)
        return leading + "Mc" + rest.prefix(1).uppercased() + rest.dropFirst()
    }
    let stem = String(lowerBody.prefix { $0.isLetter })
    if macNames.contains(stem) {
        let rest = body.dropFirst(3)
        return leading + "Mac" + rest.prefix(1).uppercased() + rest.dropFirst()
    }
    return word
}
