//
//  HLSRadioSession.swift
//  FiPlayer
//

@preconcurrency import AVFoundation
import Foundation

final class HLSRadioSession: LiveRadioSessioning, @unchecked Sendable {
    var onCompressedAudio: ((Data) -> Void)?
    var onFormat: (@MainActor (AVAudioFormat) -> Void)?
    var onPCMBuffer: (@MainActor (AVAudioPCMBuffer) -> Void)?
    var onMetadata: (@MainActor (ICYTrackMetadata) -> Void)?
    var onFailure: (@MainActor (Error) -> Void)?

    private let inspection: StreamInspection
    private let decoder = HLSSegmentDecoder()
    private let stateLock = NSLock()
    private var worker: Task<Void, Never>?
    private var session: URLSession!
    private var budget = StreamBufferBudget()
    private var isStopped = false
    private var isUserPaused = false
    private var lastFormat: AVAudioFormat?
    private var lastMetadata: ICYTrackMetadata?
    private var cachedMap: (map: HLSMap, data: Data)?
    private var originalSegmentHandler: ((HLSOriginalSegment) -> Void)?

    func setOriginalSegmentHandler(_ handler: ((HLSOriginalSegment) -> Void)?) {
        stateLock.lock()
        originalSegmentHandler = handler
        stateLock.unlock()
    }

    init(inspection: StreamInspection, configuration: URLSessionConfiguration = .ephemeral) throws {
        guard inspection.delivery == .hls else { throw StreamError.unsupportedForPlayback }
        self.inspection = inspection
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.httpAdditionalHeaders = ["User-Agent": "FiPlayer/1.0"]
        session = URLSession(configuration: configuration)
    }

    func start() {
        stateLock.lock()
        guard worker == nil, !isStopped else {
            stateLock.unlock()
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.run()
        }
        worker = task
        stateLock.unlock()
    }

    func pause() {
        stateLock.lock()
        isUserPaused = true
        stateLock.unlock()
    }

    func resume() {
        stateLock.lock()
        isUserPaused = false
        stateLock.unlock()
    }

    func acknowledgePlayed(duration: TimeInterval) {
        stateLock.lock()
        _ = budget.acknowledge(duration)
        stateLock.unlock()
    }

    func stop() {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        isStopped = true
        let activeWorker = worker
        worker = nil
        budget.reset()
        originalSegmentHandler = nil
        stateLock.unlock()
        activeWorker?.cancel()
        session.invalidateAndCancel()
    }

    private func run() async {
        do {
            var playlistURL = inspection.resolvedURL
            var nextSequence: Int?

            while !Task.isCancelled {
                try await waitUntilReady()
                let playlistData = try await fetch(playlistURL)
                switch try HLSPlaylistParser.parse(playlistData, relativeTo: playlistURL) {
                case let .master(master):
                    guard let variant = master.preferredVariant else {
                        throw StreamError.emptyHLSPlaylist
                    }
                    playlistURL = variant.url
                    nextSequence = nil

                case let .media(playlist):
                    if nextSequence == nil, let lastSequence = playlist.segments.last?.sequence {
                        nextSequence = max(playlist.segments.first?.sequence ?? 0, lastSequence - 2)
                    }
                    let pending = playlist.segments.filter { $0.sequence >= (nextSequence ?? 0) }
                    for segment in pending {
                        try Task.checkCancellation()
                        try await waitUntilReady()
                        try await process(segment)
                        nextSequence = segment.sequence + 1
                    }

                    if playlist.hasEnded, pending.isEmpty {
                        throw StreamError.connectionEnded
                    }
                    let reloadDelay = min(max(playlist.targetDuration * 0.5, 0.75), 6)
                    try await Task<Never, Never>.sleep(
                        nanoseconds: UInt64(reloadDelay * 1_000_000_000)
                    )
                }
            }
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            fail(error)
        }
    }

    private func process(_ segment: HLSSegment) async throws {
        let segmentData = try await fetch(segment.url, byteRange: segment.byteRange)
        publishMetadataIfPresent(in: segmentData)

        var initializationData: Data?
        if let map = segment.initializationMap {
            if let cachedMap, cachedMap.map == map, !segment.isDiscontinuity {
                initializationData = cachedMap.data
            } else {
                let mapData = try await fetch(map.url, byteRange: map.byteRange)
                cachedMap = (map, mapData)
                initializationData = mapData
            }
        }
        var decodableData = initializationData ?? Data()
        decodableData.append(segmentData)

        let fileExtension = fileExtension(for: segment)
        let buffers = try await decoder.decode(
            decodableData,
            fileExtension: fileExtension
        )
        try Task.checkCancellation()
        if !buffers.isEmpty {
            publishOriginal(HLSOriginalSegment(
                segment: segment,
                media: segmentData,
                initialization: initializationData,
                fileExtension: fileExtension
            ))
        }
        for buffer in buffers {
            try Task.checkCancellation()
            try await waitUntilReady()
            publish(buffer)
        }
    }

    private func publishOriginal(_ segment: HLSOriginalSegment) {
        stateLock.lock()
        defer { stateLock.unlock() }
        if !isStopped { originalSegmentHandler?(segment) }
    }

    private func fetch(_ url: URL, byteRange: HLSByteRange? = nil) async throws -> Data {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 30
        )
        if let byteRange {
            guard let offset = byteRange.offset, offset >= 0, byteRange.length > 0,
                  offset <= Int.max - byteRange.length else { throw StreamError.invalidResponse }
            request.setValue(
                "bytes=\(offset)-\(offset + byteRange.length - 1)",
                forHTTPHeaderField: "Range"
            )
        }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw StreamError.invalidResponse }
        guard (200...299).contains(response.statusCode) else {
            throw StreamError.requestFailed(response.statusCode)
        }
        if let byteRange {
            if response.statusCode == 206 {
                let offset = byteRange.offset ?? 0
                let expected = "bytes \(offset)-\(offset + byteRange.length - 1)/"
                guard data.count == byteRange.length,
                      response.value(forHTTPHeaderField: "Content-Range")?.lowercased()
                        .hasPrefix(expected) == true else { throw StreamError.invalidResponse }
                return data
            }
            let offset = byteRange.offset ?? 0
            guard offset >= 0, offset + byteRange.length <= data.count else {
                throw StreamError.invalidResponse
            }
            return data.subdata(in: offset..<(offset + byteRange.length))
        }
        guard response.statusCode != 206 else { throw StreamError.invalidResponse }
        return data
    }

    private func waitUntilReady() async throws {
        while true {
            try Task.checkCancellation()
            let (shouldWait, stopped) = readinessState()
            if stopped { throw CancellationError() }
            if !shouldWait { return }
            try await Task<Never, Never>.sleep(nanoseconds: 50_000_000)
        }
    }

    private func readinessState() -> (shouldWait: Bool, stopped: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (isUserPaused || budget.isBackpressured, isStopped)
    }

    private func publish(_ buffer: AVAudioPCMBuffer) {
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        stateLock.lock()
        _ = budget.add(duration)
        let formatChanged = lastFormat?.isEqual(buffer.format) != true
        if formatChanged { lastFormat = buffer.format }
        let stopped = isStopped
        stateLock.unlock()
        guard !stopped else { return }

        if formatChanged, let callback = onFormat {
            Task { @MainActor in callback(buffer.format) }
        }
        if let callback = onPCMBuffer {
            Task { @MainActor in callback(buffer) }
        }
    }

    private func publishMetadataIfPresent(in data: Data) {
        guard let metadata = HLSTimedID3Parser.parse(data), metadata != lastMetadata else { return }
        lastMetadata = metadata
        guard let callback = onMetadata else { return }
        Task { @MainActor in callback(metadata) }
    }

    private func fail(_ error: Error) {
        stateLock.lock()
        guard !isStopped else {
            stateLock.unlock()
            return
        }
        isStopped = true
        stateLock.unlock()
        guard let callback = onFailure else { return }
        Task { @MainActor in callback(error) }
    }

    private func fileExtension(for segment: HLSSegment) -> String {
        if segment.initializationMap != nil { return "mp4" }
        let pathExtension = segment.url.pathExtension.lowercased()
        return pathExtension.isEmpty ? "ts" : pathExtension
    }
}

private enum HLSTimedID3Parser {
    static func parse(_ data: Data) -> ICYTrackMetadata? {
        let bytes = [UInt8](data)
        guard bytes.count >= 20 else { return nil }
        var offset = 0
        while offset + 10 <= bytes.count {
            guard bytes[offset...].starts(with: [0x49, 0x44, 0x33]) else {
                offset += 1
                continue
            }
            let version = bytes[offset + 3]
            let tagSize = synchsafe(bytes[(offset + 6)..<(offset + 10)])
            let tagEnd = min(offset + 10 + tagSize, bytes.count)
            var frameOffset = offset + 10
            var title: String?
            var artist: String?
            while frameOffset + 10 <= tagEnd {
                let identifier = String(bytes: bytes[frameOffset..<(frameOffset + 4)], encoding: .ascii) ?? ""
                if identifier.trimmingCharacters(in: CharacterSet(charactersIn: "\0")).isEmpty { break }
                let sizeBytes = bytes[(frameOffset + 4)..<(frameOffset + 8)]
                let frameSize = version == 4 ? synchsafe(sizeBytes) : bigEndian(sizeBytes)
                let payloadStart = frameOffset + 10
                let payloadEnd = min(payloadStart + frameSize, tagEnd)
                if payloadStart < payloadEnd {
                    let value = decodeText(Array(bytes[payloadStart..<payloadEnd]))
                    if identifier == "TIT2" { title = value }
                    if identifier == "TPE1" { artist = value }
                }
                guard frameSize > 0 else { break }
                frameOffset = payloadStart + frameSize
            }
            if let title {
                return ICYTrackMetadata(
                    streamTitle: artist.map { "\($0) - \(title)" } ?? title,
                    artist: artist,
                    title: title
                )
            }
            offset = tagEnd
        }
        return nil
    }

    private static func decodeText(_ bytes: [UInt8]) -> String? {
        guard let encoding = bytes.first, bytes.count > 1 else { return nil }
        let payload = Data(bytes.dropFirst())
        let value: String?
        switch encoding {
        case 0: value = String(data: payload, encoding: .isoLatin1)
        case 1, 2: value = String(data: payload, encoding: .utf16)
        default: value = String(data: payload, encoding: .utf8)
        }
        return value?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
    }

    private static func synchsafe(_ bytes: ArraySlice<UInt8>) -> Int {
        bytes.reduce(0) { ($0 << 7) | Int($1 & 0x7F) }
    }

    private static func bigEndian(_ bytes: ArraySlice<UInt8>) -> Int {
        bytes.reduce(0) { ($0 << 8) | Int($1) }
    }
}
