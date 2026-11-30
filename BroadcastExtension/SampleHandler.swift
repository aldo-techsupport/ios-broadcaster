import Foundation
import ReplayKit
import CoreMedia
import AudioToolbox

/// ReplayKit Broadcast Upload Extension for AirStream.
/// Captures ONLY screen video (`.video`) at 1080p 60fps and app/game audio (`.audioApp`) over LAN.
/// Uses dedicated Dual-Channel TCP (separate Video + Audio sockets with Wi-Fi QoS `interactiveVoice`)
/// when connected to AirStream PC v2 so large video keyframes NEVER stall or crackle game audio.
/// Explicitly ignores `.audioMic` and requests NO microphone permission so in-game Open Mic
/// and 0 ms wired/BT headset audio on the iPhone continue working uninterrupted.
final class SampleHandler: RPBroadcastSampleHandler {
    private let discovery = ILNKDiscovery()
    private let videoClient = ILNKTcpClient(
        label: "com.airstream.tcp.video",
        serviceClass: .interactiveVideo,
        maxPendingVideo: 4,
        maxPendingAudio: 24
    )
    private let audioClient = ILNKTcpClient(
        label: "com.airstream.tcp.audio",
        serviceClass: .interactiveVoice,
        maxPendingVideo: 2,
        maxPendingAudio: 32
    )
    private let encoder = VideoEncoder()
    private let reconnectQueue = DispatchQueue(label: "com.airstream.reconnect")
    private let stateLock = NSLock()

    private var isActive = false
    private var targetHost: (String, UInt16)?
    private var useDualChannel = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        stateLock.lock()
        isActive = true
        useDualChannel = false
        stateLock.unlock()

        encoder.onConfig = { [weak self] avcc, width, height in
            self?.videoClient.sendVideoConfig(avcc: avcc, width: width, height: height, isHevc: false)
        }
        encoder.onFrame = { [weak self] frameData, isKey, rotQuarterTurns in
            self?.videoClient.sendVideoFrame(
                avccPayload: frameData,
                isKeyframe: isKey,
                rotationQuarterTurns: rotQuarterTurns
            )
        }

        videoClient.onReady = { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let dual = self.useDualChannel
            self.stateLock.unlock()
            self.videoClient.sendHello(deviceName: "iPhone", fps: 60, role: dual ? "video" : "combined")
            self.encoder.requestKeyframe()
        }
        videoClient.onDisconnect = { [weak self] _ in
            guard let self = self else { return }
            self.stateLock.lock()
            let active = self.isActive
            self.stateLock.unlock()
            guard active else { return }
            self.reconnectQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.discoverAndConnect()
            }
        }

        audioClient.onReady = { [weak self] in
            self?.audioClient.sendHello(deviceName: "iPhone", fps: 60, role: "audio")
        }
        audioClient.onDisconnect = { [weak self] _ in
            guard let self = self else { return }
            self.stateLock.lock()
            let active = self.isActive
            let dual = self.useDualChannel
            let host = self.targetHost
            self.stateLock.unlock()
            guard active, dual, let target = host else { return }
            // Reconnect dedicated audio channel independently without interrupting video!
            self.reconnectQueue.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self = self else { return }
                self.stateLock.lock()
                let stillActive = self.isActive && self.useDualChannel
                self.stateLock.unlock()
                if stillActive {
                    self.audioClient.connect(host: target.0, port: target.1)
                }
            }
        }

        // Optional explicit host via ReplayKit setupInfo
        if let rawHost = setupInfo?["host"] as? String,
           let parsed = ILNKPacketBuilder.parseHostPort(rawHost) {
            stateLock.lock()
            targetHost = parsed
            useDualChannel = true
            stateLock.unlock()
            connectChannels(host: parsed.0, port: parsed.1, dual: true)
            return
        }

        discoverAndConnect()
    }

    private func connectChannels(host: String, port: UInt16, dual: Bool) {
        videoClient.connect(host: host, port: port)
        if dual {
            audioClient.connect(host: host, port: port)
        } else {
            audioClient.disconnect()
        }
    }

    private func discoverAndConnect() {
        stateLock.lock()
        let active = isActive
        stateLock.unlock()
        guard active else { return }

        discovery.discoverFirst(timeout: 4.0) { [weak self] found in
            guard let self = self else { return }
            self.stateLock.lock()
            let stillActive = self.isActive
            let prevTarget = self.targetHost
            let prevDual = self.useDualChannel
            self.stateLock.unlock()
            guard stillActive else { return }

            if let found = found {
                self.stateLock.lock()
                self.targetHost = (found.host, found.port)
                self.useDualChannel = found.supportsDualChannel
                self.stateLock.unlock()
                self.connectChannels(host: found.host, port: found.port, dual: found.supportsDualChannel)
            } else if let prev = prevTarget {
                self.connectChannels(host: prev.0, port: prev.1, dual: prevDual)
            } else {
                self.reconnectQueue.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.discoverAndConnect()
                }
            }
        }
    }

    override func broadcastPaused() {
        // Keep TCP connections alive during brief pause
    }

    override func broadcastResumed() {
        encoder.requestKeyframe()
    }

    override func broadcastFinished() {
        stateLock.lock()
        isActive = false
        useDualChannel = false
        stateLock.unlock()
        discovery.cancel()
        encoder.stop()
        audioClient.disconnect()
        videoClient.disconnect()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        stateLock.lock()
        let active = isActive
        stateLock.unlock()
        guard active else { return }

        switch sampleBufferType {
        case .video:
            encoder.encode(sampleBuffer: sampleBuffer)
        case .audioApp:
            autoreleasepool {
                forwardAppAudio(sampleBuffer)
            }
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

        stateLock.lock()
        let dual = useDualChannel
        stateLock.unlock()

        if dual {
            if audioClient.isConnectedReady {
                audioClient.sendAudioPcm(pcmData: pcmData, flags: flags)
            }
        } else {
            videoClient.sendAudioPcm(pcmData: pcmData, flags: flags)
        }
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
