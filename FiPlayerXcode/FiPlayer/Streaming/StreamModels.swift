//
//  StreamModels.swift
//  FiPlayer
//

import Foundation

enum StreamCodec: String, Equatable, Sendable {
    case mp3 = "MP3"
    case aac = "AAC"
    case aacPlus = "HE-AAC"
    case flac = "FLAC"
    case opus = "Opus"
    case hls = "HLS"
    case unknown = "Unknown"
}

enum StreamDelivery: String, Equatable, Sendable {
    case direct = "Direct stream"
    case hls = "HLS"
}

struct StreamInspection: Equatable, Sendable {
    let requestedURL: URL
    let resolvedURL: URL
    let stationName: String?
    let genre: String?
    let codec: StreamCodec
    let delivery: StreamDelivery
    let contentType: String?
    let reportedBitrateKbps: Int?
    let reportedSampleRate: Double?
    let metadataInterval: Int?

    var isPlayableDirectStream: Bool {
        delivery == .direct && [.mp3, .aac, .aacPlus, .flac, .opus].contains(codec)
    }

    var isPlayableStream: Bool {
        delivery == .hls || isPlayableDirectStream
    }

    var supportsOriginalStreamRecording: Bool {
        delivery == .hls || (isPlayableDirectStream && codec != .opus)
    }

    var isOggFLAC: Bool {
        codec == .flac && contentType?.lowercased().contains("ogg") == true
    }

    var formatSummary: String {
        var parts = [codec.rawValue]
        if let reportedSampleRate {
            parts.append("\(Int(reportedSampleRate.rounded())) Hz reported")
        }
        if let reportedBitrateKbps {
            parts.append("\(reportedBitrateKbps) kbps reported")
        }
        return parts.joined(separator: " / ")
    }
}

struct LiveStreamInfo: Equatable, Sendable {
    var measuredBitrateKbps: Int? = nil
    let inspection: StreamInspection
    var decodedFormat: AudioFormatInfo?
    var nowPlaying: ICYTrackMetadata? = nil

    var stationName: String {
        inspection.stationName ?? inspection.resolvedURL.host() ?? "Internet Radio"
    }

    var nowPlayingTitle: String {
        nowPlaying?.title ?? stationName
    }

    var nowPlayingArtist: String? {
        nowPlaying?.artist
    }

    var formatSummary: String {
        if let decodedFormat {
            return "\(inspection.codec.rawValue) / \(Int(decodedFormat.sampleRate.rounded())) Hz / \(decodedFormat.channelCount) ch"
        }
        return inspection.formatSummary
    }
}

struct StreamHTTPResponse: Equatable, Sendable {
    let finalURL: URL
    let statusCode: Int
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

enum StreamError: LocalizedError, Equatable {
    case emptyURL
    case invalidURL
    case unsupportedScheme
    case embeddedCredentials
    case requestFailed(Int)
    case responseTooLarge
    case emptyPlaylist
    case playlistLoop
    case tooManyPlaylistHops
    case invalidResponse
    case unsupportedForPlayback
    case connectionEnded
    case connectionStalled
    case noAudioReceived
    case audioDecodeStalled
    case invalidHLSPlaylist
    case emptyHLSPlaylist
    case unsupportedHLSEncryption
    case hlsSegmentHasNoAudio

    var errorDescription: String? {
        switch self {
        case .emptyURL: "Enter a stream URL."
        case .invalidURL: "The stream URL is not valid."
        case .unsupportedScheme: "FiPlayer accepts only HTTP and HTTPS stream URLs."
        case .embeddedCredentials: "Stream URLs containing embedded credentials are not accepted."
        case let .requestFailed(status): "The stream server returned HTTP \(status)."
        case .responseTooLarge: "The stream playlist exceeded FiPlayer's inspection limit."
        case .emptyPlaylist: "The playlist does not contain a valid stream URL."
        case .playlistLoop: "The stream playlists refer to each other in a loop."
        case .tooManyPlaylistHops: "The stream uses too many nested playlists."
        case .invalidResponse: "The server did not return a valid HTTP stream response."
        case .unsupportedForPlayback: "FiPlayer currently plays HLS and direct MP3, AAC, HE-AAC, FLAC, and Ogg Opus streams."
        case .connectionEnded: "The radio stream ended its connection."
        case .connectionStalled: "The radio stream stopped sending audio."
        case .noAudioReceived: "No audio data arrived before the startup timeout."
        case .audioDecodeStalled: "Audio data arrived, but FiPlayer could not decode it."
        case .invalidHLSPlaylist: "The server did not return a valid HLS playlist."
        case .emptyHLSPlaylist: "The HLS playlist does not contain playable media segments."
        case .unsupportedHLSEncryption: "This HLS stream uses segment encryption that FiPlayer does not support yet."
        case .hlsSegmentHasNoAudio: "An HLS segment did not contain a decodable audio track."
        }
    }
}

enum StreamURLValidator {
    static func validatedURL(from input: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StreamError.emptyURL }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var components = URLComponents(string: candidate), components.host != nil else {
            throw StreamError.invalidURL
        }
        guard let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            throw StreamError.unsupportedScheme
        }
        guard components.user == nil, components.password == nil else {
            throw StreamError.embeddedCredentials
        }
        components.fragment = nil
        guard let result = components.url else { throw StreamError.invalidURL }
        return result
    }

    static func validatedURL(_ url: URL) throws -> URL {
        try validatedURL(from: url.absoluteString)
    }
}

enum StreamPlaylistParser {
    static let maximumBodySize = 512 * 1_024

    static func isPlaylist(contentType: String?, url: URL) -> Bool {
        if ["m3u", "pls"].contains(url.pathExtension.lowercased()) { return true }
        guard let type = contentType?.lowercased() else { return false }
        return type.contains("mpegurl") || type.contains("scpls") || type.contains("playlist")
    }

    static func isHLS(contentType: String?, url: URL, body: Data) -> Bool {
        if url.pathExtension.lowercased() == "m3u8" { return true }
        if contentType?.lowercased().contains("vnd.apple.mpegurl") == true { return true }
        return decodedText(body).uppercased().contains("#EXT-X-")
    }

    static func streamURLs(in body: Data, relativeTo baseURL: URL) -> [URL] {
        let lines = decodedText(body)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        let plsValues = lines.compactMap { line -> String? in
            guard let separator = line.firstIndex(of: "=") else { return nil }
            let key = line[..<separator].lowercased()
            guard key.hasPrefix("file"), Int(key.dropFirst(4)) != nil else { return nil }
            return String(line[line.index(after: separator)...])
        }
        let candidates = plsValues.isEmpty
            ? lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            : plsValues

        return candidates.compactMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL }
    }

    private static func decodedText(_ data: Data) -> String {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }
}
