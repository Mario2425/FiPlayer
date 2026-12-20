//
//  RadioStreamTests.swift
//  FiPlayerTests
//

import Foundation
import AVFoundation
import Testing
@testable import FiPlayer

@Suite(.serialized)
struct RadioStreamTests {
    @Test func validatesAndNormalizesHTTPURLs() throws {
        #expect(try StreamURLValidator.validatedURL(from: "radio.example/live").absoluteString == "https://radio.example/live")
        #expect(throws: StreamError.unsupportedScheme) {
            try StreamURLValidator.validatedURL(from: "file:///tmp/audio.mp3")
        }
        #expect(throws: StreamError.embeddedCredentials) {
            try StreamURLValidator.validatedURL(from: "https://user:secret@radio.example/live")
        }
    }

    @Test func parsesM3UAndPLSWithoutTreatingMetadataAsURLs() {
        let base = URL(string: "https://radio.example/lists/stations.m3u")!
        let m3u = Data("#EXTM3U\n#EXTINF:-1,Station\n../live.mp3\n".utf8)
        #expect(StreamPlaylistParser.streamURLs(in: m3u, relativeTo: base) == [URL(string: "https://radio.example/live.mp3")!])

        let pls = Data("[playlist]\nNumberOfEntries=1\nFile1=https://cdn.example/stream\nTitle1=Station\n".utf8)
        #expect(StreamPlaylistParser.streamURLs(in: pls, relativeTo: base) == [URL(string: "https://cdn.example/stream")!])
    }

    @Test func resolvesPlaylistAndPreservesReportedMetadata() async throws {
        let playlist = URL(string: "https://radio.example/listen.m3u")!
        let stream = URL(string: "https://cdn.example/live")!
        let inspector = MockStreamInspector(responses: [
            playlist: StreamHTTPResponse(
                finalURL: playlist,
                statusCode: 200,
                headers: ["content-type": "audio/x-mpegurl"],
                body: Data("#EXTM3U\nhttps://cdn.example/live\n".utf8)
            ),
            stream: StreamHTTPResponse(
                finalURL: stream,
                statusCode: 200,
                headers: [
                    "content-type": "audio/mpeg",
                    "icy-name": "Reference FM",
                    "icy-genre": "Jazz",
                    "icy-br": "192",
                    "icy-metaint": "16000",
                    "ice-audio-info": "samplerate=44100;bitrate=192"
                ],
                body: Data()
            )
        ])

        let result = try await StreamResolver(inspector: inspector).inspect(playlist.absoluteString)
        #expect(result.resolvedURL == stream)
        #expect(result.stationName == "Reference FM")
        #expect(result.codec == .mp3)
        #expect(result.reportedBitrateKbps == 192)
        #expect(result.reportedSampleRate == 44_100)
        #expect(result.metadataInterval == 16_000)
    }

    @Test func recognizesHLSWithoutFollowingMediaSegments() async throws {
        let url = URL(string: "https://radio.example/live.m3u8")!
        let inspector = MockStreamInspector(responses: [
            url: StreamHTTPResponse(
                finalURL: url,
                statusCode: 200,
                headers: ["content-type": "application/vnd.apple.mpegurl"],
                body: Data("#EXTM3U\n#EXT-X-VERSION:3\nsegment.ts\n".utf8)
            )
        ])
        let result = try await StreamResolver(inspector: inspector).inspect(url.absoluteString)
        #expect(result.delivery == .hls)
        #expect(result.codec == .hls)
        #expect(result.isPlayableStream)
    }

    @Test func parsesHLSMasterAndChoosesHighestBandwidthVariant() throws {
        let url = URL(string: "https://radio.example/master.m3u8")!
        let data = Data("""
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS="mp4a.40.2"
        low/playlist.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=320000,CODECS="mp4a.40.2"
        high/playlist.m3u8
        """.utf8)

        guard case let .master(master) = try HLSPlaylistParser.parse(data, relativeTo: url) else {
            Issue.record("Expected an HLS master playlist")
            return
        }
        #expect(master.variants.count == 2)
        #expect(master.preferredVariant?.url == URL(string: "https://radio.example/high/playlist.m3u8"))
        #expect(master.preferredVariant?.codecs == "mp4a.40.2")
    }

    @Test func prefersDefaultExternalAudioRenditionOverVideoVariant() throws {
        let url = URL(string: "https://radio.example/master.m3u8")!
        let data = Data("""
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Stereo",DEFAULT=YES,URI="audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,CODECS="avc1.4d401f",AUDIO="audio"
        video.m3u8
        """.utf8)

        guard case let .master(master) = try HLSPlaylistParser.parse(data, relativeTo: url) else {
            Issue.record("Expected an HLS master playlist")
            return
        }
        #expect(master.preferredVariant?.url == URL(string: "https://radio.example/audio.m3u8"))
        #expect(master.preferredVariant?.isAudioRendition == true)
    }

    @Test func parsesLiveHLSMediaSequenceMapRangesAndDiscontinuity() throws {
        let url = URL(string: "https://radio.example/live/playlist.m3u8")!
        let data = Data("""
        #EXTM3U
        #EXT-X-TARGETDURATION:4
        #EXT-X-MEDIA-SEQUENCE:42
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="500@0"
        #EXTINF:4.0,
        #EXT-X-BYTERANGE:1000@500
        media.mp4
        #EXT-X-DISCONTINUITY
        #EXTINF:3.5,
        next.m4s
        """.utf8)

        guard case let .media(playlist) = try HLSPlaylistParser.parse(data, relativeTo: url) else {
            Issue.record("Expected an HLS media playlist")
            return
        }
        #expect(playlist.targetDuration == 4)
        #expect(playlist.segments.map(\.sequence) == [42, 43])
        #expect(playlist.segments[0].byteRange == HLSByteRange(length: 1000, offset: 500))
        #expect(playlist.segments[0].initializationMap?.url == URL(string: "https://radio.example/live/init.mp4"))
        #expect(playlist.segments[1].isDiscontinuity)
    }

    @Test func resolvesImplicitHLSByteRangeOffsetsPerResource() throws {
        let url = URL(string: "https://radio.example/live/playlist.m3u8")!
        let data = Data("""
        #EXTM3U
        #EXTINF:4,
        #EXT-X-BYTERANGE:100@20
        media.aac
        #EXTINF:4,
        #EXT-X-BYTERANGE:80
        media.aac
        """.utf8)

        guard case let .media(playlist) = try HLSPlaylistParser.parse(data, relativeTo: url) else {
            Issue.record("Expected an HLS media playlist")
            return
        }
        #expect(playlist.segments[0].byteRange == HLSByteRange(length: 100, offset: 20))
        #expect(playlist.segments[1].byteRange == HLSByteRange(length: 80, offset: 120))
    }

    @Test func rejectsEncryptedHLSUntilTransparentDecryptionIsAvailable() {
        let url = URL(string: "https://radio.example/live.m3u8")!
        let data = Data("""
        #EXTM3U
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin"
        #EXTINF:6,
        segment.ts
        """.utf8)
        #expect(throws: StreamError.unsupportedHLSEncryption) {
            try HLSPlaylistParser.parse(data, relativeTo: url)
        }
    }

    @Test func recognizesOggFLACByInspectingItsIdentificationPacket() async throws {
        let url = URL(string: "https://radio.example/live.oga")!
        let inspector = MockStreamInspector(responses: [
            url: StreamHTTPResponse(
                finalURL: url,
                statusCode: 200,
                headers: [
                    "content-type": "application/ogg",
                    "icy-name": "Reference FLAC"
                ],
                body: try fixtureData(named: "stream-test-flac.oga")
            )
        ])

        let result = try await StreamResolver(inspector: inspector).inspect(url.absoluteString)
        #expect(result.codec == .flac)
        #expect(result.isOggFLAC)
        #expect(result.isPlayableDirectStream)
    }

    @Test func stripsICYMetadataAcrossArbitraryNetworkChunks() {
        var demultiplexer = ICYAudioDemultiplexer(metadataInterval: 4)
        let metadata = Array("StreamTitle='X';".utf8)
        #expect(metadata.count == 16)
        var wireBytes = Array("ABCD".utf8)
        wireBytes.append(1)
        wireBytes.append(contentsOf: metadata)
        wireBytes.append(contentsOf: "EFGH".utf8)
        wireBytes.append(0)
        wireBytes.append(contentsOf: "IJKL".utf8)

        var audio = Data()
        for byte in wireBytes {
            audio.append(demultiplexer.extractAudio(from: Data([byte])))
        }

        #expect(String(decoding: audio, as: UTF8.self) == "ABCDEFGHIJKL")
    }

    @Test func emitsCompleteICYMetadataOnlyAfterItsFinalPaddedByte() throws {
        let metadata = Data("StreamTitle='Artist - Track';".utf8)
        let blockCount = (metadata.count + 15) / 16
        var paddedMetadata = metadata
        paddedMetadata.append(Data(repeating: 0, count: blockCount * 16 - metadata.count))
        var wire = Data("ABC".utf8)
        wire.append(UInt8(blockCount))
        wire.append(paddedMetadata)
        wire.append(Data("DEF".utf8))

        var demultiplexer = ICYAudioDemultiplexer(metadataInterval: 3)
        var audio = Data()
        var blocks: [Data] = []
        for offset in stride(from: 0, to: wire.count, by: 2) {
            let result = demultiplexer.consume(wire.subdata(in: offset..<min(offset + 2, wire.count)))
            audio.append(result.audio)
            blocks.append(contentsOf: result.metadataBlocks)
        }

        #expect(String(decoding: audio, as: UTF8.self) == "ABCDEF")
        let block = try #require(blocks.first)
        #expect(ICYMetadataParser.parse(block) == ICYTrackMetadata(
            streamTitle: "Artist - Track",
            artist: "Artist",
            title: "Track"
        ))
        #expect(blocks.count == 1)
    }

    @Test func parsesQuotedICYTitlesAndFallsBackToLatin1() throws {
        let escaped = Data("StreamTitle='Sinéad O\\'Connor - Nothing; Compares';StreamUrl='';".utf8)
        let parsed = try #require(ICYMetadataParser.parse(escaped))
        #expect(parsed.artist == "Sinéad O'Connor")
        #expect(parsed.title == "Nothing; Compares")

        let latin1Text = "StreamTitle='Björk - Jóga';"
        let latin1 = try #require(latin1Text.data(using: .isoLatin1))
        #expect(ICYMetadataParser.parse(latin1)?.artist == "Björk")
        #expect(ICYMetadataParser.parse(latin1)?.title == "Jóga")
        #expect(ICYMetadataParser.parse(Data(repeating: 0, count: 16)) == nil)
    }

    @Test func bufferBudgetAppliesAndReleasesBackpressureWithHysteresis() {
        var budget = StreamBufferBudget(highWatermark: 8, lowWatermark: 3)
        let belowHighWatermark = budget.add(7.9)
        let reachedHighWatermark = budget.add(0.2)
        let aboveLowWatermark = budget.acknowledge(5)
        let reachedLowWatermark = budget.acknowledge(0.2)
        #expect(!belowHighWatermark)
        #expect(reachedHighWatermark)
        #expect(aboveLowWatermark)
        #expect(!reachedLowWatermark)
        #expect(abs(budget.pendingDuration - 2.9) < 0.000_001)
    }

    @Test func reconnectPolicyUsesBoundedBackoffAndRejectsTerminalFailures() {
        let policy = StreamReconnectPolicy.standard
        #expect((1...6).map(policy.delay(forRetry:)) == [1, 2, 4, 8, 15, nil])
        #expect(policy.permitsRetry(after: StreamError.connectionEnded))
        #expect(policy.permitsRetry(after: StreamError.connectionStalled))
        #expect(policy.permitsRetry(after: StreamError.requestFailed(503)))
        #expect(policy.permitsRetry(after: URLError(.networkConnectionLost)))
        #expect(!policy.permitsRetry(after: StreamError.requestFailed(404)))
        #expect(!policy.permitsRetry(after: URLError(.serverCertificateUntrusted)))
    }

    @Test @MainActor func playbackReconnectsWithoutAcceptingStaleAttemptCallbacks() async throws {
        let factory = MockRadioSessionFactory()
        let output = RadioTestOutput()
        let policy = StreamReconnectPolicy(
            maximumRetries: 2,
            initialDelay: 0,
            multiplier: 1,
            maximumDelay: 0
        )
        let playback = PlaybackEngine(
            output: output,
            enableSystemMediaControls: false,
            streamSessionFactory: { factory.make(inspection: $0) },
            reconnectPolicy: policy,
            reconnectSleep: { _ in await Task.yield() }
        )
        defer { playback.shutdown() }

        let inspection = testInspection()
        playback.playStream(inspection)
        let first = try #require(factory.sessions.first)
        #expect(first.startCount == 1)
        #expect(playback.state == .connecting)

        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let frames = AVAudioFrameCount(format.sampleRate * 0.7)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        first.emitFormat(format)
        first.emit(buffer)
        #expect(playback.state == .playing)
        #expect(output.scheduledStreamBufferCount == 1)

        first.emitFailure(URLError(.networkConnectionLost))
        #expect(playback.state == .reconnecting(attempt: 1, maximum: 2))
        await waitForSessionCount(2, in: factory)
        let second = try #require(factory.sessions.last)
        #expect(playback.state == .connecting)

        first.emit(buffer)
        #expect(output.scheduledStreamBufferCount == 1)

        second.emitFailure(StreamError.requestFailed(404))
        #expect(playback.state == .failed("The stream server returned HTTP 404."))
        #expect(playback.canRetryStream)

        playback.retryStream()
        #expect(factory.sessions.count == 3)
        let third = try #require(factory.sessions.last)
        third.emitFailure(StreamError.connectionEnded)
        #expect(playback.state == .reconnecting(attempt: 1, maximum: 2))

        playback.pause()
        #expect(playback.state == .paused)
        await Task.yield()
        await Task.yield()
        #expect(factory.sessions.count == 3)

        playback.play()
        #expect(factory.sessions.count == 4)
        #expect(playback.state == .connecting)
    }

    @Test func incrementallyDecodesMP3ToStereoPCM() throws {
        let result = try decodeFixture(named: "stream-test.mp3", codec: .mp3, chunkSize: 17)
        #expect(result.sampleRate == 44_100)
        #expect(result.channelCount == 2)
        #expect(result.frameCount > 0)
    }

    @Test func incrementallyDecodesADTSAACToStereoPCM() throws {
        let result = try decodeFixture(named: "stream-test.aac", codec: .aac, chunkSize: 23)
        #expect(result.sampleRate == 48_000)
        #expect(result.channelCount == 2)
        #expect(result.frameCount > 0)
    }

    @Test func decodesHLSTransportStreamSegmentToPCM() async throws {
        let buffers = try await HLSSegmentDecoder().decode(
            fixtureData(named: "hls-test.ts"),
            fileExtension: "ts"
        )
        let format = try #require(buffers.first?.format)
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 2)
        #expect(buffers.reduce(0) { $0 + Int($1.frameLength) } > 0)
    }

    @Test func decodesInitializedHLSFragmentedMP4SegmentToPCM() async throws {
        let media = try fixtureData(named: "hls-test-init.mp4")
            + fixtureData(named: "hls-test.m4s")
        let buffers = try await HLSSegmentDecoder().decode(media, fileExtension: "mp4")
        let format = try #require(buffers.first?.format)
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 2)
        #expect(buffers.reduce(0) { $0 + Int($1.frameLength) } > 0)
    }

    @Test func incrementallyDemultiplexesAndDecodesOggFLAC() throws {
        let source = try fixtureData(named: "stream-test-flac.oga")
        var singlePass = OggFLACDemultiplexer()
        let expectedNativeStream = try singlePass.consume(source)
        #expect(expectedNativeStream.starts(with: Data("fLaC".utf8)))

        var demultiplexer = OggFLACDemultiplexer()
        let decoder = try CompressedStreamDecoder(codec: .flac)
        var decodedFormat: AVAudioFormat?
        var decodedFrames = 0
        var decoderError: Error?
        var reconstructedNativeStream = Data()
        decoder.onFormat = { decodedFormat = $0 }
        decoder.onPCMBuffer = { decodedFrames += Int($0.frameLength) }
        decoder.onError = { decoderError = $0 }

        for offset in stride(from: 0, to: source.count, by: 13) {
            let nativeBytes = try demultiplexer.consume(
                source.subdata(in: offset..<min(offset + 13, source.count))
            )
            reconstructedNativeStream.append(nativeBytes)
            try decoder.append(nativeBytes)
        }

        if let decoderError { throw decoderError }
        let format = try #require(decodedFormat)
        #expect(reconstructedNativeStream == expectedNativeStream)
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 2)
        // AudioFileStream retains the final partial FLAC block until more live bytes arrive.
        #expect(decodedFrames > 0)
        #expect(12_000 - decodedFrames >= 0)
        #expect(12_000 - decodedFrames < 4_608)
    }

    @Test func preservesCompleteMP3AndAACFramesByteForByte() throws {
        for (name, codec, chunkSize) in [
            ("stream-test.mp3", StreamCodec.mp3, 19),
            ("stream-test.aac", StreamCodec.aac, 23)
        ] {
            let source = try fixtureData(named: name)
            var assembler = try CompressedAudioFrameAssembler(codec: codec)
            var recorded = Data()
            for offset in stride(from: 0, to: source.count, by: chunkSize) {
                recorded.append(assembler.consume(
                    source.subdata(in: offset..<min(offset + chunkSize, source.count))
                ))
            }

            #expect(assembler.endConnection() == 0)
            #expect(recorded == source)
        }
    }

    @Test func reconnectDropsOnlyAnIncompleteCompressedFrame() throws {
        let first = makeADTSFrame(payloadByte: 0x11, payloadCount: 31)
        let interrupted = makeADTSFrame(payloadByte: 0x22, payloadCount: 47)
        let resumed = makeADTSFrame(payloadByte: 0x33, payloadCount: 29)
        let following = makeADTSFrame(payloadByte: 0x44, payloadCount: 37)
        var assembler = try CompressedAudioFrameAssembler(codec: .aac)

        var recorded = assembler.consume(first + interrupted.prefix(15))
        #expect(assembler.endConnection() == 15)
        recorded.append(assembler.consume(resumed + following))

        #expect(assembler.endConnection() == 0)
        #expect(recorded == first + resumed + following)
    }

    @Test func originalStreamRecorderFinalizesAudioAndTechnicalSidecar() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FiPlayerRecordingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let destination = directory.appending(path: "Reference FM.mp3")
        let source = try fixtureData(named: "stream-test.mp3")
        let recorder = try OriginalStreamRecorder(
            destinationURL: destination,
            stream: LiveStreamInfo(inspection: testInspection(), decodedFormat: nil)
        )
        recorder.record(metadata: ICYTrackMetadata(
            streamTitle: "Artist - Track",
            artist: "Artist",
            title: "Track"
        ))
        for offset in stride(from: 0, to: source.count, by: 17) {
            recorder.append(source.subdata(in: offset..<min(offset + 17, source.count)))
        }

        let result = try await recorder.finish()
        #expect(try Data(contentsOf: result.audioURL) == source)
        #expect(result.bytesWritten == Int64(source.count))
        #expect(FileManager.default.fileExists(atPath: result.sidecarURL.path))

        let sidecarData = try Data(contentsOf: result.sidecarURL)
        let sidecar = try #require(JSONSerialization.jsonObject(with: sidecarData) as? [String: Any])
        #expect(sidecar["mode"] as? String == "original-stream")
        #expect(sidecar["codec"] as? String == "MP3")
        #expect(sidecar["station"] as? String == "Reference FM")
        #expect((sidecar["trackEvents"] as? [[String: Any]])?.count == 1)
    }

    private func decodeFixture(
        named name: String,
        codec: StreamCodec,
        chunkSize: Int
    ) throws -> (sampleRate: Double, channelCount: AVAudioChannelCount, frameCount: Int) {
        let data = try fixtureData(named: name)
        let decoder = try CompressedStreamDecoder(codec: codec)
        var decodedFormat: AVAudioFormat?
        var decodedFrames = 0
        var decoderError: Error?
        decoder.onFormat = { decodedFormat = $0 }
        decoder.onPCMBuffer = { decodedFrames += Int($0.frameLength) }
        decoder.onError = { decoderError = $0 }

        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            try decoder.append(data.subdata(in: offset..<end))
            offset = end
        }

        if let decoderError { throw decoderError }
        let format = try #require(decodedFormat)
        return (format.sampleRate, format.channelCount, decodedFrames)
    }

    private func fixtureData(named name: String) throws -> Data {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures")
            .appending(path: name)
        return try Data(contentsOf: fixtureURL)
    }

    private func makeADTSFrame(payloadByte: UInt8, payloadCount: Int) -> Data {
        let frameLength = payloadCount + 7
        let header: [UInt8] = [
            0xFF,
            0xF1,
            0x4C,
            0x80 | UInt8((frameLength >> 11) & 0x03),
            UInt8((frameLength >> 3) & 0xFF),
            UInt8((frameLength & 0x07) << 5) | 0x1F,
            0xFC
        ]
        return Data(header) + Data(repeating: payloadByte, count: payloadCount)
    }

    private func testInspection() -> StreamInspection {
        let url = URL(string: "https://radio.example/live")!
        return StreamInspection(
            requestedURL: url,
            resolvedURL: url,
            stationName: "Reference FM",
            genre: "Test",
            codec: .mp3,
            delivery: .direct,
            contentType: "audio/mpeg",
            reportedBitrateKbps: 192,
            reportedSampleRate: 48_000,
            metadataInterval: 16_000
        )
    }

    @MainActor
    private func waitForSessionCount(
        _ count: Int,
        in factory: MockRadioSessionFactory
    ) async {
        for _ in 0..<20 where factory.sessions.count < count {
            await Task.yield()
        }
    }
}

private final class MockRadioSessionFactory {
    private(set) var sessions: [MockRadioSession] = []

    func make(inspection: StreamInspection) -> any LiveRadioSessioning {
        let session = MockRadioSession()
        sessions.append(session)
        return session
    }
}

private final class MockRadioSession: LiveRadioSessioning {
    var onCompressedAudio: ((Data) -> Void)?
    var onFormat: (@MainActor (AVAudioFormat) -> Void)?
    var onPCMBuffer: (@MainActor (AVAudioPCMBuffer) -> Void)?
    var onMetadata: (@MainActor (ICYTrackMetadata) -> Void)?
    var onFailure: (@MainActor (Error) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() { startCount += 1 }
    func pause() {}
    func resume() {}
    func acknowledgePlayed(duration: TimeInterval) {}
    func stop() { stopCount += 1 }

    @MainActor func emitFormat(_ format: AVAudioFormat) { onFormat?(format) }
    @MainActor func emit(_ buffer: AVAudioPCMBuffer) { onPCMBuffer?(buffer) }
    @MainActor func emitFailure(_ error: Error) { onFailure?(error) }
}

@MainActor
private final class RadioTestOutput: PCMOutputRouting {
    var outputFormat: FiPlayer.AudioFormatInfo? { nil }
    var renderedFrame: AVAudioFramePosition? { nil }
    private(set) var scheduledStreamBufferCount = 0
    private(set) var stopCount = 0

    func schedule(
        source: PCMTrackSource,
        from startFrame: AVAudioFramePosition,
        completion: @escaping @MainActor () -> Void
    ) throws {}

    func scheduleStreamBuffer(
        _ buffer: AVAudioPCMBuffer,
        completion: @escaping @MainActor () -> Void
    ) {
        scheduledStreamBufferCount += 1
    }

    func play() throws {}
    func pause() {}
    func stop() { stopCount += 1 }
    func selectOutputDevice(_ deviceID: AudioObjectID) throws {}
    func shutdown() {}
}

private struct MockStreamInspector: StreamHTTPInspecting {
    let responses: [URL: StreamHTTPResponse]

    func inspect(_ url: URL) async throws -> StreamHTTPResponse {
        guard let response = responses[url] else { throw StreamError.invalidResponse }
        return response
    }
}
