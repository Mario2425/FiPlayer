import Foundation

struct HLSOriginalSegment: Sendable {
    let segment: HLSSegment
    let media: Data
    let initialization: Data?
    let fileExtension: String
}

struct HLSOriginalArchive {
    private struct Part {
        let firstSequence: Int
        var lastSequence: Int
        let map: HLSMap?
        let initialization: Data?
        let fileExtension: String
        var targetDuration = 1
        var entries: [String] = []
    }

    let directory: URL
    private(set) var playlists: [String] = []
    private var part: Part?

    init(directory: URL) {
        self.directory = directory
    }

    mutating func append(_ capture: HLSOriginalSegment) throws -> Int {
        let segment = capture.segment
        guard !capture.media.isEmpty, segment.sequence >= 0, segment.sequence < Int.max,
              segment.duration > 0, let segmentTarget = Int(exactly: segment.duration.rounded(.up)),
              (segment.initializationMap != nil) == (capture.initialization?.isEmpty == false) else {
            throw StreamError.invalidResponse
        }
        let allowedExtensions = ["ts", "mp4", "m4s", "aac", "mp3", "ac3", "ec3"]
        let fileExtension = allowedExtensions.contains(capture.fileExtension) ? capture.fileExtension : "bin"

        if let previous = part,
           segment.isDiscontinuity || segment.sequence != previous.lastSequence + 1
            || segment.initializationMap != previous.map || capture.initialization != previous.initialization
            || fileExtension != previous.fileExtension {
            try closePart()
        }

        let prefix = String(format: "part-%03d", playlists.count + 1)
        var bytes = capture.media.count
        if part == nil {
            if let initialization = capture.initialization {
                try initialization.write(to: directory.appendingPathComponent("\(prefix)-init.\(fileExtension)"))
                bytes += initialization.count
            }
            part = Part(
                firstSequence: segment.sequence,
                lastSequence: segment.sequence,
                map: segment.initializationMap,
                initialization: capture.initialization,
                fileExtension: fileExtension
            )
        }
        let name = "\(prefix)-segment-\(segment.sequence).\(fileExtension)"
        try capture.media.write(to: directory.appendingPathComponent(name))
        let duration = String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), segment.duration)
        part?.entries.append("#EXTINF:\(duration),\n\(name)\n")
        part?.lastSequence = segment.sequence
        let target = max(part?.targetDuration ?? 1, segmentTarget)
        part?.targetDuration = target
        return bytes
    }

    mutating func closePart() throws {
        guard let part else { return }
        let prefix = String(format: "part-%03d", playlists.count + 1)
        let name = "\(prefix).m3u8"
        var playlist = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-TARGETDURATION:\(part.targetDuration)\n"
        playlist += "#EXT-X-MEDIA-SEQUENCE:\(part.firstSequence)\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        if part.initialization != nil {
            playlist += "#EXT-X-MAP:URI=\"\(prefix)-init.\(part.fileExtension)\"\n"
        }
        playlist += part.entries.joined() + "#EXT-X-ENDLIST\n"
        try playlist.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        playlists.append(name)
        self.part = nil
    }
}
