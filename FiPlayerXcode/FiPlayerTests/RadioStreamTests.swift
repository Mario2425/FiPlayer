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
    @Test func bitrateUsesAudioDurationAndReplacesOldSamples() {
        var meter = StreamBitrateMeter()
        #expect(meter.add(bytes: 2_500, seconds: 0.125) == nil)
        #expect(meter.add(bytes: 3_750, seconds: 0.125) == nil)
        #expect(meter.add(bytes: 3_125, seconds: 0.125) == 200)
        var estimate: Int?
        for _ in 0..<6 {
            estimate = meter.add(bytes: 50_000, seconds: 1)
        }
        #expect(estimate == 400)
    }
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
        #expect(result.supportsOriginalStreamRecording)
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

    @Test(arguments: [true, false])
    func probesFLACContainerEvenWhenHTTPLabelsBothAsNative(ogg: Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FLACContainerURLProtocol.self]
        let resolver = StreamResolver(inspector: URLSessionStreamHTTPInspector(configuration: configuration))
        let result = try await resolver.inspect("https://radio.example/\(ogg ? "wrapped" : "native")")
        #expect(result.codec == .flac)
        #expect(result.isOggFLAC == ogg)
        #expect(result.stationName == "Fixture FLAC")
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
        #expect(policy.permitsRetry(after: StreamError.noAudioReceived))
        #expect(policy.permitsRetry(after: StreamError.audioDecodeStalled))
        #expect(policy.permitsRetry(after: StreamError.requestFailed(503)))
        #expect(policy.permitsRetry(after: URLError(.networkConnectionLost)))
        #expect(!policy.permitsRetry(after: StreamError.requestFailed(404)))
        #expect(!policy.permitsRetry(after: URLError(.serverCertificateUntrusted)))
    }

    @Test func livenessPolicySeparatesNetworkAndDecoderStalls() {
        let policy = StreamLivenessPolicy(
            networkStallTimeout: .seconds(20),
            audioDecodeStartupTimeout: .seconds(10)
        )
        #expect(policy.failure(
            networkIdle: .seconds(1),
            startupElapsed: .seconds(9),
            hasReceivedAudio: false,
            hasDecodedAudio: false
        ) == nil)
        #expect(policy.failure(
            networkIdle: .seconds(1),
            startupElapsed: .seconds(10),
            hasReceivedAudio: true,
            hasDecodedAudio: false
        ) == .audioDecodeStalled)
        #expect(policy.failure(
            networkIdle: .seconds(1),
            startupElapsed: .seconds(10),
            hasReceivedAudio: false,
            hasDecodedAudio: false
        ) == .noAudioReceived)
        #expect(policy.failure(
            networkIdle: .seconds(20),
            startupElapsed: .seconds(10),
            hasReceivedAudio: true,
            hasDecodedAudio: false
        ) == .connectionStalled)
        #expect(policy.failure(
            networkIdle: .seconds(1),
            startupElapsed: .seconds(30),
            hasReceivedAudio: true,
            hasDecodedAudio: true
        ) == nil)
    }

    @Test @MainActor func playbackReconnectsWithoutAcceptingStaleAttemptCallbacks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Reconnect.mp3")
        let source = try fixtureData(named: "stream-test.mp3")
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
        playback.startOriginalStreamRecording(to: destination)
        first.onCompressedAudio?(source)
        first.onMetadata?(ICYTrackMetadata(streamTitle: "Before", artist: nil, title: "Before"))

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
        let retryReason = try #require(playback.lastStreamFailure)
        #expect(first.onCompressedAudio == nil)
        first.emitFormat(format)
        first.emit(buffer)
        first.onMetadata?(ICYTrackMetadata(streamTitle: "Stale", artist: nil, title: "Stale"))
        first.emitFailure(StreamError.requestFailed(403))
        #expect(playback.state == .reconnecting(attempt: 1, maximum: 2))
        #expect(playback.currentStream?.nowPlaying?.title == "Before")
        #expect(output.scheduledStreamBufferCount == 1)
        await waitForSessionCount(2, in: factory)
        let second = try #require(factory.sessions.last)
        #expect(playback.state == .connecting)
        #expect(playback.lastStreamFailure == retryReason)

        first.emit(buffer)
        #expect(output.scheduledStreamBufferCount == 1)

        second.onCompressedAudio?(source)
        second.onMetadata?(ICYTrackMetadata(streamTitle: "After", artist: nil, title: "After"))
        second.emitFailure(StreamError.requestFailed(404))
        #expect(playback.state == .failed("The stream server returned HTTP 404."))
        #expect(playback.canRetryStream)
        guard case .finalizing = playback.streamRecordingState else {
            Issue.record("Expected the terminal stream error to finalize the recording")
            return
        }
        playback.startOriginalStreamRecording(to: directory.appendingPathComponent("Other.mp3"))
        for _ in 0..<100 {
            if case .finalizing = playback.streamRecordingState {
                try await Task.sleep(for: .milliseconds(10))
            } else {
                break
            }
        }
        guard case let .completed(recording) = playback.streamRecordingState else {
            Issue.record("Expected the recording to finish saving")
            return
        }
        // This fixture has a 45-byte leading ID3 tag, which must not recur mid-file.
        #expect(try Data(contentsOf: recording.audioURL) == source + source.dropFirst(45))
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: recording.sidecarURL)) as? [String: Any])
        let tracks = try #require(json["trackEvents"] as? [[String: Any]])
        #expect(tracks.compactMap { $0["title"] as? String } == ["Before", "After"])
        #expect((json["connectionEvents"] as? [[String: Any]])?.count == 2)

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

    @Test @MainActor func startsPlaybackOfLiveNative24BitFLAC() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FLACContainerURLProtocol.self]
        let address = "https://radio.example/live24"
        let resolver = StreamResolver(inspector: URLSessionStreamHTTPInspector(configuration: configuration))
        let inspection = try await resolver.inspect(address)
        let output = RadioTestOutput()
        let playback = PlaybackEngine(
            output: output, enableSystemMediaControls: false,
            streamSessionFactory: { try LiveRadioSession(inspection: $0, configuration: configuration) }
        )
        defer { playback.shutdown() }
        playback.playStream(inspection)
        for _ in 0..<150 where playback.state != .playing && playback.lastStreamFailure == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(playback.state == .playing)
        #expect(playback.currentStream?.decodedFormat?.sampleRate == 44_100)
        #expect((playback.currentStream?.measuredBitrateKbps ?? 0) > 0)
        #expect(playback.currentStream?.inspection.reportedBitrateKbps == nil)
        #expect(output.scheduledStreamBufferCount > 0)
        #expect(playback.lastStreamFailure == nil)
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
        #expect(!format.isInterleaved)
        #expect(buffers.reduce(0) { $0 + Int($1.frameLength) } > 0)
    }

    @Test func decodesInitializedHLSFragmentedMP4SegmentToPCM() async throws {
        let media = try fixtureData(named: "hls-test-init.mp4")
            + fixtureData(named: "hls-test.m4s")
        let buffers = try await HLSSegmentDecoder().decode(media, fileExtension: "mp4")
        let format = try #require(buffers.first?.format)
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 2)
        #expect(!format.isInterleaved)
        #expect(buffers.reduce(0) { $0 + Int($1.frameLength) } > 0)
    }

    @Test func identifiesOggOpusByItsHeaderAndOffersCleanConversion() async throws {
        let url = URL(string: "https://radio.example/live.opus")!
        let inspector = MockStreamInspector(responses: [
            url: StreamHTTPResponse(
                finalURL: url, statusCode: 200, headers: ["content-type": "application/octet-stream"],
                body: try fixtureData(named: "stream-test.opus")
            )
        ])
        let inspection = try await StreamResolver(inspector: inspector).inspect(url.absoluteString)
        #expect(inspection.codec == .opus)
        #expect(inspection.isPlayableDirectStream)
        #expect(!inspection.supportsOriginalStreamRecording)
    }

    @Test(arguments: [17, 65_536], [1, 2])
    func incrementallyDecodesOggOpusAndTrimsExactly(chunkSize: Int, channels: Int) throws {
        // Synthetic 997 Hz tones: mono 20 ms packets, stereo 60 ms packets.
        let source = try fixtureData(named: channels == 1 ? "stream-test-mono.opus" : "stream-test.opus")
        let decoder = OggOpusDecoder()
        var format: AVAudioFormat?
        var frames = 0
        var peak: Float = 0
        decoder.onFormat = { format = $0 }
        decoder.onPCMBuffer = { buffer in
            frames += Int(buffer.frameLength)
            if let first = buffer.floatChannelData?[0] {
                for frame in 0..<Int(buffer.frameLength) {
                    peak = max(peak, abs(first[frame]))
                }
            }
        }
        for offset in stride(from: 0, to: source.count, by: chunkSize) {
            try decoder.append(source.subdata(in: offset..<min(source.count, offset + chunkSize)))
        }
        #expect(format?.sampleRate == 48_000)
        #expect(format?.channelCount == AVAudioChannelCount(channels))
        #expect(frames == (channels == 1 ? 5_136 : 55_344))
        #expect(peak > 0.05)
    }

    @Test func rejectsCorruptOggOpusPages() throws {
        var source = try fixtureData(named: "stream-test.opus")
        source[source.count - 1] ^= 1
        #expect(throws: OggOpusError.invalidPage) { try OggOpusDecoder().append(source) }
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

    @Test func decodesLiveOggFLACWithUnknownTotalSampleCount() throws {
        let source = try fixtureData(named: "stream-test-live-flac.oga")
        var demultiplexer = OggFLACDemultiplexer()
        let decoder = try CompressedStreamDecoder(codec: .flac)
        var decodedFormat: AVAudioFormat?
        var decodedFrames = 0
        var decoderError: Error?
        decoder.onFormat = { decodedFormat = $0 }
        decoder.onPCMBuffer = { decodedFrames += Int($0.frameLength) }
        decoder.onError = { decoderError = $0 }

        for offset in stride(from: 0, to: source.count, by: 8_192) {
            let nativeBytes = try demultiplexer.consume(
                source.subdata(in: offset..<min(offset + 8_192, source.count))
            )
            try decoder.append(nativeBytes)
        }

        if let decoderError { throw decoderError }
        let format = try #require(decodedFormat)
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 2)
        #expect(decodedFrames > 0)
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

    @MainActor
    @Test(arguments: [true, false])
    func hlsSessionCapturesOnlyMatchingHTTPByteRanges(validResponse: Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HLSFixtureURLProtocol.self]
        let host = validResponse ? "matching.example" : "mismatched.example"
        let url = URL(string: "https://\(host)/live.m3u8")!
        let inspection = StreamInspection(
            requestedURL: url, resolvedURL: url, stationName: nil, genre: nil, codec: .hls,
            delivery: .hls, contentType: nil, reportedBitrateKbps: nil, reportedSampleRate: nil,
            metadataInterval: nil
        )
        let session = try HLSRadioSession(inspection: inspection, configuration: configuration)
        let (events, continuation) = AsyncStream<HLSOriginalSegment?>.makeStream()
        session.setOriginalSegmentHandler { continuation.yield($0); continuation.finish() }
        session.onFailure = { _ in continuation.yield(nil); continuation.finish() }
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            continuation.finish()
        }
        defer { timeout.cancel(); session.stop() }
        session.start()
        var iterator = events.makeAsyncIterator()
        let event = try #require(await iterator.next())
        if validResponse {
            let capture = try #require(event)
            #expect(capture.segment.sequence == 40)
            #expect(try capture.media == fixtureData(named: "hls-test.ts"))
        } else {
            #expect(event == nil)
        }
    }

    @Test func originalHLSRecordingPreservesLocalMediaAndSplitsBoundaries() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("Reference FM.hls")
        let url = URL(string: "https://radio.example/live.m3u8")!
        let inspection = StreamInspection(
            requestedURL: url, resolvedURL: url, stationName: "Reference FM", genre: nil,
            codec: .hls, delivery: .hls, contentType: nil, reportedBitrateKbps: nil,
            reportedSampleRate: nil, metadataInterval: nil
        )
        let stream = LiveStreamInfo(inspection: inspection, decodedFormat: nil)
        let empty = try OriginalStreamRecorder(destinationURL: destination, stream: stream)
        #expect(throws: OriginalStreamRecordingError.noHLSSegments) { try empty.finishSynchronously() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

        let recorder = try OriginalStreamRecorder(destinationURL: destination, stream: stream)
        let initialization = try fixtureData(named: "hls-test-init.mp4")
        let fragment = try fixtureData(named: "hls-test.m4s")
        let transport = try fixtureData(named: "hls-test.ts")
        let map = HLSMap(url: url, byteRange: HLSByteRange(length: initialization.count, offset: 0))

        func append(_ sequence: Int, fragmented: Bool = true, discontinuity: Bool = false) {
            recorder.appendHLSSegment(HLSOriginalSegment(
                segment: HLSSegment(
                    sequence: sequence, url: url, duration: 1.25, byteRange: nil,
                    initializationMap: fragmented ? map : nil, isDiscontinuity: discontinuity
                ),
                media: fragmented ? fragment : transport,
                initialization: fragmented ? initialization : nil,
                fileExtension: fragmented ? "mp4" : "ts"
            ))
        }

        append(10)
        append(11)
        append(13) // Missing sequence.
        append(14, discontinuity: true)
        recorder.endConnection(reason: "Reconnecting")
        append(15)
        append(16, fragmented: false)
        let result = try await recorder.finish()
        let sidecar = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: result.sidecarURL)) as? [String: Any])
        let playlists = try #require(sidecar["hlsPlaylists"] as? [String])
        #expect(playlists.count == 5)
        #expect(result.bytesWritten == Int64(4 * initialization.count + 5 * fragment.count + transport.count))
        let expectedSequences = [[10, 11], [13], [14], [15], [16]]
        for (index, path) in playlists.enumerated() {
            let localURL = directory.appendingPathComponent(path)
            let playlistData = try Data(contentsOf: localURL)
            guard case let .media(playlist) = try HLSPlaylistParser.parse(playlistData, relativeTo: localURL) else {
                Issue.record("Expected an offline media playlist")
                return
            }
            #expect(playlist.hasEnded)
            #expect(playlist.segments.map(\.sequence) == expectedSequences[index])
            for segment in playlist.segments {
                #expect(segment.url.isFileURL)
                #expect(try Data(contentsOf: segment.url) == (index == 4 ? transport : fragment))
                if index == 4 {
                    #expect(segment.initializationMap == nil)
                } else {
                    let localMap = try #require(segment.initializationMap)
                    #expect(localMap.byteRange == nil)
                    #expect(try Data(contentsOf: localMap.url) == initialization)
                }
            }
        }
    }

    @Test func originalOggFLACRecordingPreservesPagesAndSegmentsReconnects() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FiPlayerOggFLACRecordingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = try fixtureData(named: "stream-test-flac.oga")
        let url = URL(string: "https://radio.example/live.oga")!
        let inspection = StreamInspection(
            requestedURL: url,
            resolvedURL: url,
            stationName: "Reference FLAC",
            genre: nil,
            codec: .flac,
            delivery: .direct,
            contentType: "application/ogg",
            reportedBitrateKbps: 1_200,
            reportedSampleRate: 48_000,
            metadataInterval: nil
        )
        let destination = directory.appending(path: "Reference FLAC.oga")
        let recorder = try OriginalStreamRecorder(
            destinationURL: destination,
            stream: LiveStreamInfo(inspection: inspection, decodedFormat: nil)
        )
        for offset in stride(from: 0, to: source.count, by: 37) {
            recorder.append(source.subdata(in: offset..<min(offset + 37, source.count)))
        }
        recorder.endConnection(reason: "Reference reconnect")
        for offset in stride(from: 0, to: source.count, by: 53) {
            recorder.append(source.subdata(in: offset..<min(offset + 53, source.count)))
        }

        let result = try await recorder.finish()
        let secondPart = directory.appending(path: "Reference FLAC.part-002.oga")
        #expect(try Data(contentsOf: result.audioURL) == source)
        #expect(try Data(contentsOf: secondPart) == source)
        #expect(result.discardedPartialBytes == 0)

        let sidecarData = try Data(contentsOf: result.sidecarURL)
        let sidecar = try #require(JSONSerialization.jsonObject(with: sidecarData) as? [String: Any])
        #expect(sidecar["audioFiles"] as? [String] == [
            "Reference FLAC.oga",
            "Reference FLAC.part-002.oga"
        ])
    }

    @Test func originalNativeFLACRecordingKeepsOnlyCompleteFrames() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FiPlayerNativeFLACRecordingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var demultiplexer = OggFLACDemultiplexer()
        let nativeSource = try demultiplexer.consume(fixtureData(named: "stream-test-flac.oga"))
        let url = URL(string: "https://radio.example/live.flac")!
        let inspection = StreamInspection(
            requestedURL: url,
            resolvedURL: url,
            stationName: "Native FLAC",
            genre: nil,
            codec: .flac,
            delivery: .direct,
            contentType: "audio/flac",
            reportedBitrateKbps: 1_200,
            reportedSampleRate: 48_000,
            metadataInterval: nil
        )
        let recorder = try OriginalStreamRecorder(
            destinationURL: directory.appending(path: "Native FLAC.flac"),
            stream: LiveStreamInfo(inspection: inspection, decodedFormat: nil)
        )
        for offset in stride(from: 0, to: nativeSource.count, by: 29) {
            recorder.append(nativeSource.subdata(in: offset..<min(offset + 29, nativeSource.count)))
        }

        let result = try await recorder.finish()
        let recorded = try Data(contentsOf: result.audioURL)
        #expect(recorded.starts(with: Data("fLaC".utf8)))
        #expect(nativeSource.starts(with: recorded))
        #expect(recorded.count < nativeSource.count)
        #expect(result.discardedPartialBytes > 0)

        let decoded = try decodeData(recorded, codec: .flac, chunkSize: 113)
        #expect(decoded.sampleRate == 48_000)
        #expect(decoded.channelCount == 2)
        #expect(decoded.frameCount > 0)
    }

    @Test func cleanConvertedRecorderWritesEveryOfferedFormatBeforeDSP() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FiPlayerConvertedRecordingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let buffer = try makeStereoToneBuffer()
        let stream = LiveStreamInfo(
            inspection: testInspection(),
            decodedFormat: AudioFormatInfo(format: buffer.format)
        )
        let cases: [(name: String, preset: ConvertedRecordingPreset)] = [
            ("reference-flac", .flac),
            ("reference-wav", .wav24),
            ("reference-alac", .alac24),
            ("reference-aac", .aac(256))
        ]

        for item in cases {
            let destination = directory
                .appending(path: item.name)
                .appendingPathExtension(item.preset.format.fileExtension)
            let recorder = try ConvertedStreamRecorder(
                destinationURL: destination,
                stream: stream,
                preset: item.preset
            )
            recorder.record(metadata: ICYTrackMetadata(
                streamTitle: "Artist - Track",
                artist: "Artist",
                title: "Track"
            ))
            recorder.append(buffer)
            recorder.endConnection(reason: "Reference reconnect")

            let result = try await recorder.finish()
            let recordedFile = try AVAudioFile(forReading: result.audioURL)
            #expect(recordedFile.fileFormat.sampleRate == 48_000)
            #expect(recordedFile.fileFormat.channelCount == 2)
            #expect(recordedFile.length > 0)
            #expect(result.mode == .cleanConversion)
            #expect(result.bytesWritten > 0)
            if item.preset.format == .flac {
                let analysis = try PCMAnalyzer.analyze(url: result.audioURL)
                #expect(analysis.sourceBitDepth == 24)
                #expect(analysis.sourceFormatSummary == "FLAC / 24-bit / 48000 Hz / 2 ch")
            }

            let sidecarData = try Data(contentsOf: result.sidecarURL)
            let sidecar = try #require(JSONSerialization.jsonObject(with: sidecarData) as? [String: Any])
            #expect(sidecar["mode"] as? String == "clean-conversion")
            #expect(sidecar["signalPath"] as? String == "decoded-pcm-pre-dsp")
            #expect(sidecar["outputFormat"] as? String == item.preset.format.displayName)
            #expect((sidecar["trackEvents"] as? [[String: Any]])?.count == 1)
            #expect((sidecar["connectionEvents"] as? [[String: Any]])?.count == 1)
        }
    }

    @Test func processedRecorderCapturesDSPSettingsAndOverloads() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FiPlayerProcessedRecordingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let buffer = try makeStereoToneBuffer()
        let channels = try #require(buffer.floatChannelData)
        channels[0][0] = 1.2
        channels[1][0] = -1.2
        let stream = LiveStreamInfo(
            inspection: testInspection(),
            decodedFormat: AudioFormatInfo(format: buffer.format)
        )
        let band = EQBand(filterType: .bell, frequency: 1_000, gain: 3, q: 0.8)
        let snapshot = ProcessedRecordingSnapshot(
            preampGainDB: 2,
            isPreampEnabled: true,
            isEqualizerEnabled: true,
            equalizerSampleRate: 48_000,
            equalizerBands: [band]
        )
        let recorder = try ConvertedStreamRecorder(
            destinationURL: directory.appending(path: "processed.wav"),
            stream: stream,
            preset: .wav24,
            mode: .processedOutput,
            processingSnapshot: snapshot
        )
        recorder.appendSynchronously(buffer)
        recorder.record(processingSnapshot: ProcessedRecordingSnapshot(
            preampGainDB: -1,
            isPreampEnabled: true,
            isEqualizerEnabled: false,
            equalizerSampleRate: 48_000,
            equalizerBands: [band]
        ))
        recorder.recordDroppedFrames(64)

        let result = try await recorder.finish()
        #expect(result.mode == .processedOutput)
        #expect(result.isClippingDetected)

        let sidecarData = try Data(contentsOf: result.sidecarURL)
        let sidecar = try #require(JSONSerialization.jsonObject(with: sidecarData) as? [String: Any])
        #expect(sidecar["mode"] as? String == "processed-output")
        #expect(sidecar["signalPath"] as? String == "post-preamp-and-eq")
        #expect((sidecar["peakDBFS"] as? Double ?? 0) > 0)
        #expect(sidecar["clippedSampleCount"] as? Int == 2)
        #expect(sidecar["droppedFrames"] as? Int == 64)
        let processing = try #require(sidecar["processing"] as? [String: Any])
        #expect(processing["preampGainDB"] as? Double == 2)
        #expect(processing["isPreampEnabled"] as? Bool == true)
        #expect(processing["isEqualizerEnabled"] as? Bool == true)
        #expect((processing["equalizerBands"] as? [[String: Any]])?.count == 1)
        #expect((sidecar["processingEvents"] as? [[String: Any]])?.count == 2)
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

    private func decodeData(
        _ data: Data,
        codec: StreamCodec,
        chunkSize: Int
    ) throws -> (sampleRate: Double, channelCount: AVAudioChannelCount, frameCount: Int) {
        let decoder = try CompressedStreamDecoder(codec: codec)
        var decodedFormat: AVAudioFormat?
        var decodedFrames = 0
        var decoderError: Error?
        decoder.onFormat = { decodedFormat = $0 }
        decoder.onPCMBuffer = { decodedFrames += Int($0.frameLength) }
        decoder.onError = { decoderError = $0 }
        for offset in stride(from: 0, to: data.count, by: chunkSize) {
            try decoder.append(data.subdata(in: offset..<min(offset + chunkSize, data.count)))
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

    private func makeStereoToneBuffer() throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let frameCount: AVAudioFrameCount = 4_800
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<Int(frameCount) {
            let sample = Float(sin(2 * Double.pi * 997 * Double(frame) / format.sampleRate) * 0.25)
            channels[0][frame] = sample
            channels[1][frame] = sample
        }
        return buffer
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

private final class HLSFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try #require(request.url)
            let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/hls-test.ts")
            let media = try Data(contentsOf: fixture)
            let data: Data
            let status: Int
            var headers: [String: String] = [:]
            if url.path == "/live.m3u8" {
                data = Data("""
                    #EXTM3U
                    #EXT-X-VERSION:4
                    #EXT-X-TARGETDURATION:2
                    #EXT-X-MEDIA-SEQUENCE:40
                    #EXTINF:1,
                    #EXT-X-BYTERANGE:\(media.count)@7
                    media.ts
                    #EXT-X-ENDLIST
                    """.utf8)
                status = 200
            } else {
                #expect(request.value(forHTTPHeaderField: "Range") == "bytes=7-\(media.count + 6)")
                let start = url.host == "matching.example" ? 7 : 8
                headers["Content-Range"] = "bytes \(start)-\(start + media.count - 1)/\(media.count + 10)"
                data = media
                status = 206
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class FLACContainerURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try #require(request.url)
            let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures")
            let audio: Data
            if url.path == "/live24" {
                audio = try Data(contentsOf: fixtures.appendingPathComponent("stream-test-live24.flac"))
            } else {
                let ogg = try Data(contentsOf: fixtures.appendingPathComponent("stream-test-live-flac.oga"))
                var demultiplexer = OggFLACDemultiplexer()
                audio = url.path == "/wrapped" ? ogg : try demultiplexer.consume(ogg)
            }
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "audio/flac", "icy-name": "Fixture FLAC"]
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(audio.prefix(3)))
            for offset in stride(from: 3, to: audio.count, by: 8_192) {
                client?.urlProtocol(self, didLoad: audio.subdata(in: offset..<min(offset + 8_192, audio.count)))
            }
            if url.path != "/live24" { client?.urlProtocolDidFinishLoading(self) }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
