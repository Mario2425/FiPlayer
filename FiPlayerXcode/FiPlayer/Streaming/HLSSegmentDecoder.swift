//
//  HLSSegmentDecoder.swift
//  FiPlayer
//

@preconcurrency import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

struct HLSSegmentDecoder: Sendable {
    func decode(_ mediaData: Data, fileExtension: String) async throws -> [AVAudioPCMBuffer] {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FiPlayer-HLS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "segment-\(UUID().uuidString).\(fileExtension)")
        try mediaData.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }

        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw StreamError.hlsSegmentHasNoAudio }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: true
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw StreamError.hlsSegmentHasNoAudio }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? StreamError.hlsSegmentHasNoAudio
        }

        var buffers: [AVAudioPCMBuffer] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            if let buffer = try Self.copyPCMBuffer(from: sampleBuffer) {
                buffers.append(buffer)
            }
        }
        if reader.status == .failed {
            throw reader.error ?? StreamError.hlsSegmentHasNoAudio
        }
        guard !buffers.isEmpty else { throw StreamError.hlsSegmentHasNoAudio }
        return buffers
    }

    static func copyPCMBuffer(from sampleBuffer: CMSampleBuffer) throws -> AVAudioPCMBuffer? {
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0,
              let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let sourceASBD = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              let format = AVAudioFormat(
                standardFormatWithSampleRate: sourceASBD.mSampleRate,
                channels: sourceASBD.mChannelsPerFrame
              ),
              let destination = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
              ) else { return nil }

        var sourceListSize = 0
        let sizingStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &sourceListSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizingStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(sizingStatus))
        }

        let sourceListStorage = UnsafeMutableRawPointer.allocate(
            byteCount: sourceListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { sourceListStorage.deallocate() }
        let sourceList = sourceListStorage.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: sourceList,
            bufferListSize: sourceListSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }

        let sourceBuffers = UnsafeMutableAudioBufferListPointer(sourceList)
        let channelCount = Int(format.channelCount)
        if sourceASBD.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0, channelCount > 1 {
            guard sourceBuffers.count == 1,
                  let source = sourceBuffers[0].mData?.assumingMemoryBound(to: Float.self),
                  Int(sourceBuffers[0].mDataByteSize) >= frameCount * channelCount * MemoryLayout<Float>.stride,
                  let target = destination.floatChannelData else { throw StreamError.hlsSegmentHasNoAudio }
            for channel in 0..<channelCount {
                for frame in 0..<frameCount {
                    target[channel][frame] = source[frame * channelCount + channel]
                }
            }
            destination.frameLength = AVAudioFrameCount(frameCount)
            return destination
        }
        let destinationBuffers = UnsafeMutableAudioBufferListPointer(destination.mutableAudioBufferList)
        guard sourceBuffers.count == destinationBuffers.count else {
            throw StreamError.hlsSegmentHasNoAudio
        }
        for index in sourceBuffers.indices {
            guard let source = sourceBuffers[index].mData,
                  let target = destinationBuffers[index].mData else { continue }
            let byteCount = min(
                Int(sourceBuffers[index].mDataByteSize),
                Int(destinationBuffers[index].mDataByteSize)
            )
            memcpy(target, source, byteCount)
            destinationBuffers[index].mDataByteSize = UInt32(byteCount)
        }
        destination.frameLength = AVAudioFrameCount(frameCount)
        return destination
    }
}
