import Foundation
import ReplayKit
import CoreMedia
import AudioToolbox

/// ReplayKit Broadcast Upload Extension for iPhone Link.
/// Captures ONLY screen video (`.video`) and app/game audio (`.audioApp`) over LAN.
/// Explicitly ignores `.audioMic` and requests NO microphone permission so in-game Open Mic
/// and 0 ms wired/BT headset audio on the iPhone continue working uninterrupted.
final class SampleHandler: RPBroadcastSampleHandler {
    private let discovery = ILNKDiscovery()
    private let client = ILNKTcpClient()
    private let encoder = VideoEncoder()
    private let reconnectQueue = DispatchQueue(label: "com.iphonelink.reconnect")
    private var isActive = false
    private var targetHost: (String, UInt16)?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        isActive = true

        encoder.onConfig = { [weak self] avcc, width, height in
            self?.client.sendVideoConfig(avcc: avcc, width: width, height: height, isHevc: false)
        }
        encoder.onFrame = { [weak self] frameData, isKey in
            self?.client.sendVideoFrame(avccPayload: frameData, isKeyframe: isKey)
        }

        client.onReady = { [weak self] in
            guard let self = self else { return }
            self.client.sendHello(deviceName: "iPhone", fps: 60)
            self.encoder.requestKeyframe()
        }
        client.onDisconnect = { [weak self] _ in
            guard let self = self, self.isActive else { return }
            self.reconnectQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.discoverAndConnect()
            }
        }

        // Optional explicit host via ReplayKit setupInfo
        if let rawHost = setupInfo?["host"] as? String,
           let parsed = ILNKPacketBuilder.parseHostPort(rawHost) {
            targetHost = parsed
            client.connect(host: parsed.0, port: parsed.1)
            return
        }

        discoverAndConnect()
    }

    private func discoverAndConnect() {
        guard isActive else { return }
        discovery.discoverFirst(timeout: 4.0) { [weak self] found in
            guard let self = self, self.isActive else { return }
            if let found = found {
                self.targetHost = (found.host, found.port)
                self.client.connect(host: found.host, port: found.port)
            } else if let prev = self.targetHost {
                self.client.connect(host: prev.0, port: prev.1)
            } else {
                // Retry discovery automatically until PC clicks "Mulai Receiver Broadcast"
                self.reconnectQueue.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.discoverAndConnect()
                }
            }
        }
    }

    override func broadcastPaused() {
        // Keep TCP connection alive during brief pause
    }

    override func broadcastResumed() {
        encoder.requestKeyframe()
    }

    override func broadcastFinished() {
        isActive = false
        discovery.cancel()
        encoder.stop()
        client.disconnect()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard isActive else { return }
        switch sampleBufferType {
        case .video:
            encoder.encode(sampleBuffer: sampleBuffer)
        case .audioApp:
            forwardAppAudio(sampleBuffer)
        case .audioMic:
            // Intentionally ignored so the iPhone microphone stays 100% free for in-game Open Mic.
            break
        @unknown default:
            break
        }
    }

    private func forwardAppAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return
        }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return }

        let sampleRate = UInt32(max(8000, min(192000, Int(asbd.mSampleRate.rounded()))))
        let channels = UInt32(max(1, min(2, Int(asbd.mChannelsPerFrame))))
        let bps = UInt32(max(2, min(4, Int(asbd.mBitsPerChannel / 8))))
        let isFloat: UInt32 = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 ? 1 : 0
        let isBigEndian: UInt32 = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0 ? 1 : 0
        let isNonInterleaved: UInt32 = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0 ? 1 : 0

        let flags: UInt32 =
            (sampleRate & 0xFFFFF)
            | ((channels & 0x0F) << 20)
            | ((bps & 0x0F) << 24)
            | (isFloat << 28)
            | (isBigEndian << 29)
            | (isNonInterleaved << 30)

        guard let pcmData = extractAudioBytes(sampleBuffer) else { return }
        client.sendAudioPcm(pcmData: pcmData, flags: flags)
    }

    private func extractAudioBytes(_ sampleBuffer: CMSampleBuffer) -> Data? {
        var blockBuffer: CMBlockBuffer?
        var listSizeNeeded: Int = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &listSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, listSizeNeeded > 0 else { return nil }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: listSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        let ablPtr = rawPtr.bindMemory(to: AudioBufferList.self, capacity: 1)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: listSizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        var totalBytes = 0
        for b in buffers {
            totalBytes += Int(b.mDataByteSize)
        }
        guard totalBytes > 0 else { return nil }

        var out = Data(capacity: totalBytes)
        for b in buffers {
            if let mData = b.mData, b.mDataByteSize > 0 {
                out.append(mData.assumingMemoryBound(to: UInt8.self), count: Int(b.mDataByteSize))
            }
        }
        return out
    }
}
