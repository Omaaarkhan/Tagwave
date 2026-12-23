import Foundation

private let invalidFilenameCharacters = CharacterSet(charactersIn: "/:\\*?\"<>|").union(.controlCharacters)
private let placeholderRegex = try! NSRegularExpression(pattern: "%([A-Za-z0-9_ .-]+)%")
private let functionRegex = try! NSRegularExpression(pattern: "\\$(upper|lower|title|caps|num|replace|left|right|trim|if)\\(([^()]*)\\)")

/// "1 file", "12 files".
func fileCount(_ count: Int) -> String {
    "\(count) \(count == 1 ? "file" : "files")"
}

/// "1 track", "12 tracks".
func trackCountText(_ count: Int) -> String {
    "\(count) \(count == 1 ? "track" : "tracks")"
}

func safeFilename(_ value: String) -> String {
    var output = ""
    for scalar in value.unicodeScalars {
        output.append(invalidFilenameCharacters.contains(scalar) ? "_" : Character(scalar))
    }
    let collapsed = output.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return trimmed.isEmpty ? "untitled" : trimmed
}

func containsInvalidFilenameCharacters(_ value: String) -> Bool {
    value.unicodeScalars.contains { invalidFilenameCharacters.contains($0) }
}

/// Expands `%field%` placeholders and a small set of `$function(...)` calls.
func renderFormat(_ format: String, tags: [String: String], url: URL? = nil) -> String {
    var context = tags
    if let url {
        context["filename"] = url.deletingPathExtension().lastPathComponent
        context["_filename"] = url.deletingPathExtension().lastPathComponent
        context["_extension"] = url.pathExtension
        context["_path"] = url.path
        context["_directory"] = url.deletingLastPathComponent().lastPathComponent
        context["folder"] = url.deletingLastPathComponent().lastPathComponent
    }
    // Track and disc placeholders use the number part; %tracktotal% / %disctotal% give the total.
    let track = splitNumberPair(context["track"] ?? "")
    let disc = splitNumberPair(context["disc"] ?? "")
    context["track"] = track.number
    context["tracktotal"] = track.total
    context["disc"] = disc.number
    context["disctotal"] = disc.total
    context["year"] = String((context["date"] ?? "").prefix(4))

    // Tag values are swapped for single marker characters until the end, so that commas, quotes and brackets in
    // "Tyler, The Creator" or "Song (Live)" aren't mistaken for part of the pattern.
    var hiddenValues: [String] = []
    let firstMarker: UInt32 = 0xF0000

    func hide(_ text: String) -> String {
        guard !text.isEmpty, let marker = UnicodeScalar(firstMarker + UInt32(hiddenValues.count)) else { return text }
        hiddenValues.append(text)
        return String(marker)
    }

    func reveal(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let index = Int(scalar.value) - Int(firstMarker)
            if hiddenValues.indices.contains(index) {
                result += hiddenValues[index]
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    func placeholders(_ input: String) -> String {
        var value = input
        let matches = placeholderRegex.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed()
        for match in matches {
            guard let range = Range(match.range(at: 0), in: value), let keyRange = Range(match.range(at: 1), in: value) else { continue }
            let raw = String(value[keyRange]).lowercased()
            let key = ["tracktotal", "disctotal", "year", "folder"].contains(raw) ? raw : normalizeKey(raw)
            value.replaceSubrange(range, with: hide(context[key] ?? ""))
        }
        return value
    }

    func splitArgs(_ input: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        for char in input {
            if let active = quote {
                if char == active { quote = nil } else { current.append(char) }
            } else if char == "'" || char == "\"" {
                quote = char
            } else if char == "," {
                args.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(char)
            }
        }
        args.append(current.trimmingCharacters(in: .whitespaces))
        return args
    }

    var value = placeholders(format)
    for _ in 0..<20 {
        let before = value
        let matches = functionRegex.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed()
        for match in matches {
            guard let fullRange = Range(match.range(at: 0), in: value),
                  let funcRange = Range(match.range(at: 1), in: value),
                  let argRange = Range(match.range(at: 2), in: value) else { continue }
            let args = splitArgs(String(value[argRange])).map(reveal)
            let first = args.first ?? ""
            let replacement: String
            switch String(value[funcRange]) {
            case "upper": replacement = first.uppercased()
            case "lower": replacement = first.lowercased()
            case "title": replacement = smartTitleCase(first)
            case "caps": replacement = first.capitalized
            case "num":
                let width = args.count > 1 ? (Int(args[1]) ?? 2) : 2
                replacement = String(format: "%0\(max(1, min(width, 9)))d", leadingInt(first) ?? 0)
            case "replace": replacement = args.count >= 3 ? first.replacingOccurrences(of: args[1], with: args[2]) : first
            case "left": replacement = String(first.prefix(Int(args.count > 1 ? args[1] : "0") ?? 0))
            case "right": replacement = String(first.suffix(Int(args.count > 1 ? args[1] : "0") ?? 0))
            case "trim": replacement = first.trimmingCharacters(in: .whitespaces)
            case "if": replacement = first.isEmpty ? (args.count > 2 ? args[2] : "") : (args.count > 1 ? args[1] : "")
            default: replacement = ""
            }
            value.replaceSubrange(fullRange, with: hide(replacement))
        }
        if value == before { break }
    }
    return reveal(value)
}

struct RenamePlan {
    var destination: URL
    /// True when a rendered part contained characters that were replaced with "_".
    var replacedInvalidCharacters: Bool
}

/// Builds the destination for "Rename from tags". "/" in the pattern creates folders relative to the file's folder.
func renamePlan(item: AudioItem, format: String) -> RenamePlan {
    var replaced = false
    let parts = format.split(separator: "/", omittingEmptySubsequences: true).map { part -> String in
        let rendered = renderFormat(String(part), tags: item.tags, url: item.url)
        if containsInvalidFilenameCharacters(rendered) { replaced = true }
        return safeFilename(rendered)
    }
    var relative = parts.isEmpty ? safeFilename(item.url.deletingPathExtension().lastPathComponent) : parts.joined(separator: "/")
    let ext = item.url.pathExtension
    if !ext.isEmpty && !relative.lowercased().hasSuffix("." + ext.lowercased()) {
        relative += ".\(ext)"
    }
    return RenamePlan(destination: item.url.deletingLastPathComponent().appendingPathComponent(relative).standardizedFileURL,
                      replacedInvalidCharacters: replaced)
}

func filenameForTags(item: AudioItem, format: String) -> URL {
    renamePlan(item: item, format: format).destination
}

/// Parses tags out of a filename stem using a `%field%` pattern. Returns [:] when the stem doesn't match.
func tagsFromFilename(stem: String, pattern: String) -> [String: String] {
    let nsPattern = pattern as NSString
    let matches = placeholderRegex.matches(in: pattern, range: NSRange(location: 0, length: nsPattern.length))
    guard !matches.isEmpty else { return [:] }
    var tokens: [(literal: String?, field: String?)] = []
    var cursor = 0
    for match in matches {
        if match.range.location > cursor {
            tokens.append((nsPattern.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), nil))
        }
        tokens.append((nil, normalizeKey(nsPattern.substring(with: match.range(at: 1)))))
        cursor = match.range.location + match.range.length
    }
    if cursor < nsPattern.length {
        tokens.append((nsPattern.substring(from: cursor), nil))
    }
    var index = stem.startIndex
    var result: [String: String] = [:]
    for tokenIndex in tokens.indices {
        let token = tokens[tokenIndex]
        if let literal = token.literal {
            guard stem[index...].hasPrefix(literal) else { return [:] }
            index = stem.index(index, offsetBy: literal.count)
        } else if let field = token.field {
            let nextLiteral = tokens.dropFirst(tokenIndex + 1).first { $0.literal != nil }?.literal ?? ""
            let end: String.Index
            if nextLiteral.isEmpty {
                end = stem.endIndex
            } else if let range = stem[index...].range(of: nextLiteral) {
                end = range.lowerBound
            } else {
                return [:]
            }
            if field != "dummy" && field != "_" {
                result[field] = String(stem[index..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            index = end
        }
    }
    return result
}

func csvEscape(_ value: String) -> String {
    if value.contains(",") || value.contains("\"") || value.contains(where: \.isNewline) {
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    return value
}

func htmlEscape(_ value: String) -> String {
    value.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

func parseKeyValueText(_ text: String) -> [String: String] {
    var updates: [String: String] = [:]
    for rawLine in text.components(separatedBy: .newlines) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { continue }
        guard let separator = line.firstIndex(of: "=") ?? line.firstIndex(of: ":") else { continue }
        let key = normalizeKey(String(line[..<separator]))
        let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { continue }
        updates[key] = value
    }
    return updates
}

/// Case conversions offered by the Case sheet.
enum CaseMode: String, CaseIterable, Identifiable {
    case title = "Title Case"
    case sentence = "Sentence case"
    case upper = "UPPERCASE"
    case lower = "lowercase"
    var id: String { rawValue }

    func apply(_ value: String) -> String {
        switch self {
        case .title: return smartTitleCase(value)
        case .sentence: return sentenceCase(value)
        case .upper: return value.uppercased()
        case .lower: return value.lowercased()
        }
    }
}

func sentenceCase(_ value: String) -> String {
    let lowered = value.lowercased()
    guard let firstLetter = lowered.firstIndex(where: { $0.isLetter }) else { return lowered }
    var result = lowered
    result.replaceSubrange(firstLetter...firstLetter, with: String(lowered[firstLetter]).uppercased())
    return result
}
