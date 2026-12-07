//
//  SupportedAudioFileType.swift
//  FiPlayer
//

import Foundation
import UniformTypeIdentifiers

enum SupportedAudioFileType: String, CaseIterable, Identifiable {
    case wave
    case aiff
    case flac
    case mpeg4Audio
    case mp3
    case aac

    var id: Self { self }

    var displayName: String {
        switch self {
        case .wave:
            "WAV"
        case .aiff:
            "AIFF"
        case .flac:
            "FLAC"
        case .mpeg4Audio:
            "M4A (AAC or ALAC)"
        case .mp3:
            "MP3"
        case .aac:
            "AAC"
        }
    }

    var fileExtensions: [String] {
        switch self {
        case .wave:
            ["wav"]
        case .aiff:
            ["aif", "aiff", "aifc"]
        case .flac:
            ["flac"]
        case .mpeg4Audio:
            ["m4a"]
        case .mp3:
            ["mp3"]
        case .aac:
            ["aac"]
        }
    }

    static var supportedExtensions: Set<String> {
        Set(allCases.flatMap(\.fileExtensions))
    }

    static var contentTypes: [UTType] {
        supportedExtensions
            .sorted()
            .compactMap { UTType(filenameExtension: $0) }
    }

    static func type(for url: URL) -> SupportedAudioFileType? {
        let fileExtension = url.pathExtension.lowercased()
        return allCases.first { $0.fileExtensions.contains(fileExtension) }
    }
}

