//
//  ICYMetadataParser.swift
//  FiPlayer
//

import Foundation

struct ICYTrackMetadata: Equatable, Sendable {
    let streamTitle: String
    let artist: String?
    let title: String
}

enum ICYMetadataParser {
    static func parse(_ data: Data) -> ICYTrackMetadata? {
        let payload = Data(data.prefix { $0 != 0 })
        guard !payload.isEmpty else { return nil }
        guard let text = String(data: payload, encoding: .utf8)
                ?? String(data: payload, encoding: .isoLatin1),
              let streamTitle = fields(in: text)["streamtitle"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !streamTitle.isEmpty else {
            return nil
        }

        let identity = splitIdentity(streamTitle)
        return ICYTrackMetadata(
            streamTitle: streamTitle,
            artist: identity.artist,
            title: identity.title
        )
    }

    private static func splitIdentity(_ value: String) -> (artist: String?, title: String) {
        for separator in [" - ", " – ", " — "] {
            guard let range = value.range(of: separator) else { continue }
            let artist = value[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let title = value[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !artist.isEmpty, !title.isEmpty {
                return (artist, title)
            }
        }
        return (nil, value)
    }

    private static func fields(in text: String) -> [String: String] {
        var result: [String: String] = [:]
        var index = text.startIndex

        while index < text.endIndex {
            skipSeparators(in: text, from: &index)
            let keyStart = index
            while index < text.endIndex, text[index] != "=", text[index] != ";" {
                index = text.index(after: index)
            }
            guard index < text.endIndex, text[index] == "=" else {
                skipToNextField(in: text, from: &index)
                continue
            }

            let key = text[keyStart..<index]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            index = text.index(after: index)
            skipWhitespace(in: text, from: &index)
            let value = readValue(in: text, from: &index)
            if !key.isEmpty {
                result[key] = value
            }
            skipToNextField(in: text, from: &index)
        }

        return result
    }

    private static func readValue(in text: String, from index: inout String.Index) -> String {
        guard index < text.endIndex else { return "" }
        let quote: Character? = text[index] == "'" || text[index] == "\"" ? text[index] : nil
        if quote != nil {
            index = text.index(after: index)
        }

        var value = ""
        while index < text.endIndex {
            let character = text[index]
            if character == "\\" {
                let next = text.index(after: index)
                if next < text.endIndex {
                    value.append(text[next])
                    index = text.index(after: next)
                    continue
                }
            }
            if let quote, character == quote {
                let afterQuote = text.index(after: index)
                var lookahead = afterQuote
                skipWhitespace(in: text, from: &lookahead)
                if lookahead == text.endIndex || text[lookahead] == ";" {
                    index = afterQuote
                    break
                }
            } else if quote == nil, character == ";" {
                break
            }
            value.append(character)
            index = text.index(after: index)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func skipWhitespace(in text: String, from index: inout String.Index) {
        while index < text.endIndex, text[index].isWhitespace {
            index = text.index(after: index)
        }
    }

    private static func skipSeparators(in text: String, from index: inout String.Index) {
        while index < text.endIndex, text[index].isWhitespace || text[index] == ";" {
            index = text.index(after: index)
        }
    }

    private static func skipToNextField(in text: String, from index: inout String.Index) {
        while index < text.endIndex, text[index] != ";" {
            index = text.index(after: index)
        }
        if index < text.endIndex {
            index = text.index(after: index)
        }
    }
}
