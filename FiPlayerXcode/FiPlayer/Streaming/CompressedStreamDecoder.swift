//
//  CompressedStreamDecoder.swift
//  FiPlayer
//

import AudioToolbox
import AVFoundation
import Foundation

protocol RadioAudioDecoding: AnyObject {
    var onFormat: ((AVAudioFormat) -> Void)? { get set }
    var onPCMBuffer: ((AVAudioPCMBuffer) -> Void)? { get set }
    var onPacketTiming: ((Int, Double) -> Void)? { get set }
    func append(_ data: Data) throws
}

final class CompressedStreamDecoder: RadioAudioDecoding {
    var onFormat: ((AVAudioFormat) -> Void)?
    var onPCMBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onPacketTiming: ((Int, Double) -> Void)?
    var onError: ((Error) -> Void)?

    private var stream: AudioFileStreamID?
    private var converter: AVAudioConverter?
    private var outputFormat: AVAudioFormat?
    private var maximumPacketSize: UInt32 = 2_048
    private var hasReportedFormat = false
    private var terminalError: Error?
    private let codec: StreamCodec

    init(codec: StreamCodec) throws {
        self.codec = codec
        let status = AudioFileStreamOpen(
            Unmanaged.passUnretained(self).toOpaque(),
            streamPropertyListener,
            streamPacketsListener,
            Self.fileTypeHint(for: codec),
            &stream
        )
        guard status == noErr else {
            throw StreamDecodeError.couldNotOpenParser(status)
        }
    }

    deinit {
        if let stream {
            AudioFileStreamClose(stream)
        }
    }

    func append(_ data: Data) throws {
        guard terminalError == nil, !data.isEmpty, let stream else {
            if let terminalError { throw terminalError }
            return
        }

        let status = data.withUnsafeBytes { bytes in
            AudioFileStreamParseBytes(
                stream,
                UInt32(bytes.count),
                bytes.baseAddress,
                []
            )
        }
        guard status == noErr else {
            let error = StreamDecodeError.parserFailed(status)
            fail(error)
            throw error
        }
        if let terminalError {
            throw terminalError
        }
    }

    private static func fileTypeHint(for codec: StreamCodec) -> AudioFileTypeID {
        switch codec {
        case .mp3:
            kAudioFileMP3Type
        case .aac, .aacPlus:
            kAudioFileAAC_ADTSType
        case .flac:
            kAudioFileFLACType
        case .opus, .hls, .unknown:
            0
        }
    }

    fileprivate func propertyChanged(
        stream: AudioFileStreamID,
        propertyID: AudioFileStreamPropertyID
    ) {
        switch propertyID {
        case kAudioFileStreamProperty_DataFormat:
            configureConverter(from: stream)
        case kAudioFileStreamProperty_ReadyToProducePackets:
            configureConverter(from: stream)
            applyMagicCookie(from: stream)
        case kAudioFileStreamProperty_MaximumPacketSize,
             kAudioFileStreamProperty_PacketSizeUpperBound:
            readMaximumPacketSize(from: stream, propertyID: propertyID)
        default:
            break
        }
    }

    fileprivate func receivedPackets(
        byteCount: UInt32,
        packetCount: UInt32,
        inputData: UnsafeRawPointer,
        packetDescriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
    ) {
        guard packetCount > 0 else { return }
        guard let converter, let outputFormat else {
            configureConverterFromCurrentStream()
            guard let converter = self.converter, let outputFormat = self.outputFormat else {
                fail(StreamDecodeError.missingFormat)
                return
            }
            decode(
                byteCount: byteCount,
                packetCount: packetCount,
                inputData: inputData,
                packetDescriptions: packetDescriptions,
                converter: converter,
                outputFormat: outputFormat
            )
            return
        }

        decode(
            byteCount: byteCount,
            packetCount: packetCount,
            inputData: inputData,
            packetDescriptions: packetDescriptions,
            converter: converter,
            outputFormat: outputFormat
        )
    }

    private func configureConverterFromCurrentStream() {
        guard let stream else { return }
        configureConverter(from: stream)
        applyMagicCookie(from: stream)
    }

    private func configureConverter(from stream: AudioFileStreamID) {
        guard converter == nil else { return }

        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileStreamGetProperty(
            stream,
            kAudioFileStreamProperty_DataFormat,
            &size,
            &description
        ) == noErr else { return }
        guard description.mSampleRate > 0, description.mChannelsPerFrame > 0 else { return }

        var mutableDescription = description
        guard
            let inputFormat = AVAudioFormat(streamDescription: &mutableDescription),
            let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: description.mSampleRate,
                channels: description.mChannelsPerFrame,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        else {
            fail(StreamDecodeError.unsupportedFormat)
            return
        }

        self.converter = converter
        self.outputFormat = outputFormat
        readMaximumPacketSize(from: stream, propertyID: kAudioFileStreamProperty_PacketSizeUpperBound)
        if !hasReportedFormat {
            hasReportedFormat = true
            onFormat?(outputFormat)
        }
    }

    private func applyMagicCookie(from stream: AudioFileStreamID) {
        guard let converter else { return }
        var size: UInt32 = 0
        var writable = DarwinBoolean(false)
        guard AudioFileStreamGetPropertyInfo(
            stream,
            kAudioFileStreamProperty_MagicCookieData,
            &size,
            &writable
        ) == noErr, size > 0 else { return }

        var cookie = Data(count: Int(size))
        let status = cookie.withUnsafeMutableBytes { bytes in
            AudioFileStreamGetProperty(
                stream,
                kAudioFileStreamProperty_MagicCookieData,
                &size,
                bytes.baseAddress!
            )
        }
        if status == noErr {
            converter.magicCookie = cookie
        }
    }

    private func readMaximumPacketSize(
        from stream: AudioFileStreamID,
        propertyID: AudioFileStreamPropertyID
    ) {
        var packetSize: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioFileStreamGetProperty(stream, propertyID, &size, &packetSize) == noErr,
           packetSize > 0 {
            maximumPacketSize = packetSize
        }
    }

    private func decode(
        byteCount: UInt32,
        packetCount: UInt32,
        inputData: UnsafeRawPointer,
        packetDescriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?,
        converter: AVAudioConverter,
        outputFormat: AVAudioFormat
    ) {
        let averagePacketSize = (byteCount + packetCount - 1) / max(packetCount, 1)
        let describedPacketSize: UInt32
        if let packetDescriptions {
            describedPacketSize = (0..<Int(packetCount)).reduce(0) { maximum, index in
                max(maximum, packetDescriptions[index].mDataByteSize)
            }
        } else {
            describedPacketSize = 0
        }
        let packetSize = max(
            max(maximumPacketSize, averagePacketSize),
            max(describedPacketSize, 1)
        )
        let compressed = AVAudioCompressedBuffer(
            format: converter.inputFormat,
            packetCapacity: packetCount,
            maximumPacketSize: Int(packetSize)
        )

        compressed.packetCount = packetCount
        compressed.byteLength = byteCount
        compressed.data.copyMemory(from: inputData, byteCount: Int(byteCount))

        if let sourceDescriptions = packetDescriptions,
           let targetDescriptions = compressed.packetDescriptions {
            targetDescriptions.update(
                from: sourceDescriptions,
                count: Int(packetCount)
            )
        }

        let describedFrames = packetDescriptions.map { descriptions in
            (0..<Int(packetCount)).reduce(UInt64(0)) { total, index in
                total + UInt64(max(descriptions[index].mVariableFramesInPacket, 0))
            }
        } ?? 0
        if let onPacketTiming {
            let nominal = Int(converter.inputFormat.streamDescription.pointee.mFramesPerPacket)
            var frames = 0
            var bytes = 0
            for index in 0..<Int(packetCount) {
                if let packet = packetDescriptions?[index] {
                    let start = Int(packet.mStartOffset)
                    let size = Int(packet.mDataByteSize)
                    guard start >= 0, size > 0, start <= Int(byteCount) - size else { continue }
                    let exactFLACFrames = codec == .flac
                        ? Self.flacFrameCount(UnsafeRawBufferPointer(start: inputData + start, count: size))
                        : nil
                    let count = exactFLACFrames
                        ?? (packet.mVariableFramesInPacket > 0 ? Int(packet.mVariableFramesInPacket) : nominal)
                    if count > 0 {
                        frames += count
                        bytes += size
                    }
                } else if nominal > 0 {
                    frames = nominal * Int(packetCount)
                    bytes = Int(byteCount)
                    break
                }
            }
            if frames > 0 { onPacketTiming(bytes, Double(frames) / outputFormat.sampleRate) }
        }
        let framesPerPacket = max(converter.inputFormat.streamDescription.pointee.mFramesPerPacket, 1_024)
        let estimatedFrames = UInt64(packetCount) * UInt64(framesPerPacket)
        let capacity = AVAudioFrameCount(min(
            max(estimatedFrames, describedFrames, 2_048),
            UInt64(UInt32.max)
        ))
        var suppliedInput = false
        while true {
            guard let pcm = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                fail(StreamDecodeError.couldNotAllocateBuffer)
                return
            }

            var conversionError: NSError?
            let status = converter.convert(to: pcm, error: &conversionError) { _, inputStatus in
                if suppliedInput {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                suppliedInput = true
                inputStatus.pointee = .haveData
                return compressed
            }

            if let conversionError {
                fail(StreamDecodeError.converterFailed(conversionError.localizedDescription))
                return
            }
            if pcm.frameLength > 0 {
                onPCMBuffer?(pcm)
            }

            switch status {
            case .haveData where pcm.frameLength > 0:
                continue
            case .inputRanDry, .endOfStream, .haveData:
                return
            case .error:
                fail(StreamDecodeError.converterFailed("Core Audio returned an unspecified conversion error."))
                return
            @unknown default:
                fail(StreamDecodeError.converterFailed("Core Audio returned an unknown conversion status."))
                return
            }
        }
    }

    private static func flacFrameCount(_ packet: UnsafeRawBufferPointer) -> Int? {
        guard packet.count >= 6, packet[0] == 0xff, packet[1] & 0xfe == 0xf8 else { return nil }
        let code = Int(packet[2] >> 4)
        switch code {
        case 1: return 192
        case 2...5: return 576 << (code - 2)
        case 6, 7:
            // The optional block size follows the UTF-8-coded frame or sample index.
            let first = packet[4]
            let length = first & 0x80 == 0 ? 1 : (~first).leadingZeroBitCount
            guard (1...7).contains(length), packet.count > 4 + length + (code - 6) else { return nil }
            let offset = 4 + length
            return code == 6 ? Int(packet[offset]) + 1 : (Int(packet[offset]) << 8 | Int(packet[offset + 1])) + 1
        case 8...15: return 256 << (code - 8)
        default: return nil
        }
    }

    private func fail(_ error: Error) {
        guard terminalError == nil else { return }
        terminalError = error
        onError?(error)
    }
}

private let streamPropertyListener: AudioFileStream_PropertyListenerProc = {
    clientData, stream, propertyID, _ in
    Unmanaged<CompressedStreamDecoder>
        .fromOpaque(clientData)
        .takeUnretainedValue()
        .propertyChanged(stream: stream, propertyID: propertyID)
}

private let streamPacketsListener: AudioFileStream_PacketsProc = {
    clientData, byteCount, packetCount, inputData, packetDescriptions in
    Unmanaged<CompressedStreamDecoder>
        .fromOpaque(clientData)
        .takeUnretainedValue()
        .receivedPackets(
            byteCount: byteCount,
            packetCount: packetCount,
            inputData: inputData,
            packetDescriptions: packetDescriptions
        )
}

enum StreamDecodeError: LocalizedError {
    case couldNotOpenParser(OSStatus)
    case parserFailed(OSStatus)
    case missingFormat
    case unsupportedFormat
    case couldNotAllocateBuffer
    case converterFailed(String)

    var errorDescription: String? {
        switch self {
        case let .couldNotOpenParser(status):
            "Could not initialize the stream parser (AudioToolbox \(status))."
        case let .parserFailed(status):
            "The compressed stream could not be parsed (AudioToolbox \(status))."
        case .missingFormat:
            "The stream did not provide a decodable audio format."
        case .unsupportedFormat:
            "Core Audio could not decode this stream format."
        case .couldNotAllocateBuffer:
            "FiPlayer could not allocate a streaming audio buffer."
        case let .converterFailed(message):
            "The stream decoder failed: \(message)"
        }
    }
}
