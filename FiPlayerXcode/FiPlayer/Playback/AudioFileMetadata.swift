//
//  AudioFileMetadata.swift
//  FiPlayer
//

import AVFoundation
import Foundation

struct AudioFileMetadata: Codable, Equatable, Sendable {
    let title: String?
    let artist: String?
    let album: String?
    let albumArtist: String?
    let trackNumber: String?
    let discNumber: String?
    let genre: String?
    let year: String?
    let encoder: String?

    static let empty = AudioFileMetadata()

    init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        albumArtist: String? = nil,
        trackNumber: String? = nil,
        discNumber: String? = nil,
        genre: String? = nil,
        year: String? = nil,
        encoder: String? = nil
    ) {
        self.title = Self.cleaned(title)
        self.artist = Self.cleaned(artist)
        self.album = Self.cleaned(album)
        self.albumArtist = Self.cleaned(albumArtist)
        self.trackNumber = Self.cleaned(trackNumber)
        self.discNumber = Self.cleaned(discNumber)
        self.genre = Self.cleaned(genre)
        self.year = Self.cleaned(year)
        self.encoder = Self.cleaned(encoder)
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}

struct RawAudioMetadataField: Equatable, Sendable {
    let identifiers: [String]
    let value: String?
    let data: Data?
}

enum AudioMetadataReader {
    static func read(url: URL) async -> AudioFileMetadata {
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let asset = AVURLAsset(url: url)

        do {
            var items = try await asset.load(.commonMetadata)
            let formats = try await asset.load(.availableMetadataFormats)
            for format in formats {
                items.append(contentsOf: try await asset.loadMetadata(for: format))
            }
            return metadata(from: await fields(from: items))
        } catch {
            return .empty
        }
    }

    static func metadata(from fields: [RawAudioMetadataField]) -> AudioFileMetadata {
        AudioFileMetadata(
            title: value(in: fields, aliases: ["common/title", "tit2", "%a9nam", "title"]),
            artist: value(in: fields, aliases: ["common/artist", "tpe1", "%a9art", "artist"]),
            album: value(in: fields, aliases: ["common/albumname", "talb", "%a9alb", "album"]),
            albumArtist: value(in: fields, aliases: ["tpe2", "aart", "albumartist", "album artist"]),
            trackNumber: numberedValue(
                in: fields,
                aliases: ["trck", "trkn", "tracknumber", "track number"]
            ),
            discNumber: numberedValue(in: fields, aliases: ["tpos", "disk", "discnumber", "disc number"]),
            genre: value(in: fields, aliases: ["common/type", "tcon", "%a9gen", "genre"]),
            year: value(in: fields, aliases: ["common/creationdate", "tdrc", "tyer", "%a9day", "date", "year"]),
            encoder: value(in: fields, aliases: [
                "tenc", "tsse", "%a9too", "encodedby", "encoding tool", "encoder", "software"
            ])
        )
    }

    private static func fields(from items: [AVMetadataItem]) async -> [RawAudioMetadataField] {
        var fields: [RawAudioMetadataField] = []
        fields.reserveCapacity(items.count)

        for item in items {
            let identifiers = [
                item.identifier?.rawValue,
                item.commonKey?.rawValue,
                item.keySpace?.rawValue,
                item.key.map(String.init(describing:))
            ].compactMap { $0 }
            let stringValue = try? await item.load(.stringValue)
            let numberValue = try? await item.load(.numberValue)
            let dataValue = try? await item.load(.dataValue)
            fields.append(RawAudioMetadataField(
                identifiers: identifiers,
                value: stringValue ?? numberValue?.stringValue,
                data: dataValue
            ))
        }
        return fields
    }

    private static func value(
        in fields: [RawAudioMetadataField],
        aliases: [String]
    ) -> String? {
        for alias in aliases {
            if let value = fields.first(where: { matches($0, alias: alias) })?.value,
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }

    private static func numberedValue(
        in fields: [RawAudioMetadataField],
        aliases: [String]
    ) -> String? {
        for alias in aliases {
            guard let field = fields.first(where: { matches($0, alias: alias) }) else { continue }
            if let value = field.value, !value.isEmpty {
                return value
            }
            if let data = field.data, data.count >= 6 {
                let bytes = [UInt8](data)
                let number = Int(bytes[2]) << 8 | Int(bytes[3])
                let total = Int(bytes[4]) << 8 | Int(bytes[5])
                if number > 0 {
                    return total > 0 ? "\(number)/\(total)" : "\(number)"
                }
            }
        }
        return nil
    }

    private static func matches(_ field: RawAudioMetadataField, alias: String) -> Bool {
        let alias = normalized(alias)
        return field.identifiers.contains { identifier in
            let identifier = normalized(identifier)
            return identifier == alias
                || identifier.hasSuffix("/\(alias)")
                || identifier.hasSuffix(":\(alias)")
        }
    }

    private static func normalized(_ value: String) -> String {
        value
            .lowercased()
            .replacingOccurrences(of: "©", with: "%a9")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }
}
