//
//  HLSPlaylist.swift
//  FiPlayer
//

import Foundation

struct HLSByteRange: Equatable, Hashable, Sendable {
    let length: Int
    let offset: Int?
}

struct HLSMap: Equatable, Hashable, Sendable {
    let url: URL
    let byteRange: HLSByteRange?
}

struct HLSSegment: Equatable, Sendable {
    let sequence: Int
    let url: URL
    let duration: TimeInterval
    let byteRange: HLSByteRange?
    let initializationMap: HLSMap?
    let isDiscontinuity: Bool
}

struct HLSMediaPlaylist: Equatable, Sendable {
    let targetDuration: TimeInterval
    let segments: [HLSSegment]
    let hasEnded: Bool
}

struct HLSMasterPlaylist: Equatable, Sendable {
    struct Variant: Equatable, Sendable {
        let url: URL
        let bandwidth: Int?
        let codecs: String?
        let isAudioRendition: Bool
        let isDefault: Bool
    }

    let variants: [Variant]

    var preferredVariant: Variant? {
        let audioRenditions = variants.filter(\.isAudioRendition)
        if !audioRenditions.isEmpty {
            return audioRenditions.first(where: \.isDefault) ?? audioRenditions.first
        }
        return variants.max { ($0.bandwidth ?? 0) < ($1.bandwidth ?? 0) }
    }
}

enum HLSPlaylist: Equatable, Sendable {
    case master(HLSMasterPlaylist)
    case media(HLSMediaPlaylist)
}

enum HLSPlaylistParser {
    static func parse(_ data: Data, relativeTo baseURL: URL) throws -> HLSPlaylist {
        guard let text = String(data: data, encoding: .utf8),
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#EXTM3U") else {
            throw StreamError.invalidHLSPlaylist
        }

        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let audioRenditions = parseAudioRenditions(lines, relativeTo: baseURL)
        let variants = parseVariants(lines, relativeTo: baseURL)
        if !audioRenditions.isEmpty || !variants.isEmpty {
            return .master(HLSMasterPlaylist(variants: audioRenditions + variants))
        }
        return .media(try parseMedia(lines, relativeTo: baseURL))
    }

    private static func parseAudioRenditions(
        _ lines: [String],
        relativeTo baseURL: URL
    ) -> [HLSMasterPlaylist.Variant] {
        lines.compactMap { line in
            guard line.hasPrefix("#EXT-X-MEDIA:"),
                  let attributes = attributes(after: ":", in: line),
                  attributes["TYPE"]?.uppercased() == "AUDIO",
                  let uri = attributes["URI"],
                  let url = URL(string: uri, relativeTo: baseURL)?.absoluteURL else { return nil }
            return HLSMasterPlaylist.Variant(
                url: url,
                bandwidth: nil,
                codecs: nil,
                isAudioRendition: true,
                isDefault: attributes["DEFAULT"]?.uppercased() == "YES"
            )
        }
    }

    private static func parseVariants(
        _ lines: [String],
        relativeTo baseURL: URL
    ) -> [HLSMasterPlaylist.Variant] {
        var variants: [HLSMasterPlaylist.Variant] = []
        for index in lines.indices where lines[index].hasPrefix("#EXT-X-STREAM-INF:") {
            guard let attributes = attributes(after: ":", in: lines[index]),
                  let uriLine = lines[(index + 1)...].first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
                  let url = URL(string: uriLine, relativeTo: baseURL)?.absoluteURL else { continue }
            variants.append(HLSMasterPlaylist.Variant(
                url: url,
                bandwidth: attributes["BANDWIDTH"].flatMap(Int.init),
                codecs: attributes["CODECS"],
                isAudioRendition: false,
                isDefault: false
            ))
        }
        return variants
    }

    private static func parseMedia(
        _ lines: [String],
        relativeTo baseURL: URL
    ) throws -> HLSMediaPlaylist {
        let sequence = lines.first(where: { $0.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") })
            .flatMap { Int($0.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) } ?? 0
        let targetDuration = lines.first(where: { $0.hasPrefix("#EXT-X-TARGETDURATION:") })
            .flatMap { Double($0.dropFirst("#EXT-X-TARGETDURATION:".count)) } ?? 6

        var segments: [HLSSegment] = []
        var pendingDuration: TimeInterval?
        var pendingRange: HLSByteRange?
        var currentMap: HLSMap?
        var discontinuity = false
        var segmentSequence = sequence
        var rangeEndByURL: [URL: Int] = [:]

        for line in lines {
            if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",", maxSplits: 1)[0]
                pendingDuration = Double(value)
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingRange = parseByteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)))
            } else if line.hasPrefix("#EXT-X-MAP:"),
                      let attributes = attributes(after: ":", in: line),
                      let uri = attributes["URI"],
                      let url = URL(string: uri, relativeTo: baseURL)?.absoluteURL {
                let parsedRange = attributes["BYTERANGE"].flatMap(parseByteRange)
                let resolvedRange = try resolvedByteRange(parsedRange, for: url, ends: &rangeEndByURL)
                currentMap = HLSMap(
                    url: url,
                    byteRange: resolvedRange
                )
            } else if line.hasPrefix("#EXT-X-KEY:"),
                      let attributes = attributes(after: ":", in: line),
                      attributes["METHOD"]?.uppercased() != "NONE" {
                throw StreamError.unsupportedHLSEncryption
            } else if line == "#EXT-X-DISCONTINUITY" {
                discontinuity = true
            } else if !line.isEmpty, !line.hasPrefix("#"), let duration = pendingDuration,
                      let url = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                guard segmentSequence >= 0, segmentSequence < Int.max else {
                    throw StreamError.invalidHLSPlaylist
                }
                let resolvedRange = try resolvedByteRange(pendingRange, for: url, ends: &rangeEndByURL)
                segments.append(HLSSegment(
                    sequence: segmentSequence,
                    url: url,
                    duration: duration,
                    byteRange: resolvedRange,
                    initializationMap: currentMap,
                    isDiscontinuity: discontinuity
                ))
                segmentSequence += 1
                pendingDuration = nil
                pendingRange = nil
                discontinuity = false
            }
        }

        guard !segments.isEmpty else { throw StreamError.emptyHLSPlaylist }
        return HLSMediaPlaylist(
            targetDuration: max(targetDuration, 1),
            segments: segments,
            hasEnded: lines.contains("#EXT-X-ENDLIST")
        )
    }

    private static func parseByteRange(_ text: String) -> HLSByteRange? {
        let parts = text.split(separator: "@", maxSplits: 1).map(String.init)
        guard let length = parts.first.flatMap(Int.init), length > 0 else { return nil }
        return HLSByteRange(length: length, offset: parts.count == 2 ? Int(parts[1]) : nil)
    }

    private static func resolvedByteRange(
        _ range: HLSByteRange?,
        for url: URL,
        ends: inout [URL: Int]
    ) throws -> HLSByteRange? {
        guard let range else { return nil }
        let offset = range.offset ?? ends[url] ?? 0
        guard offset >= 0, offset <= Int.max - range.length else {
            throw StreamError.invalidHLSPlaylist
        }
        ends[url] = offset + range.length
        return HLSByteRange(length: range.length, offset: offset)
    }

    private static func attributes(after separator: Character, in line: String) -> [String: String]? {
        guard let separatorIndex = line.firstIndex(of: separator) else { return nil }
        let source = line[line.index(after: separatorIndex)...]
        var result: [String: String] = [:]
        var current = ""
        var quoted = false
        var fields: [String] = []
        for character in source {
            if character == "\"" { quoted.toggle() }
            if character == ",", !quoted {
                fields.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        fields.append(current)

        for field in fields {
            let pair = field.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { continue }
            result[pair[0].uppercased()] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return result
    }
}
