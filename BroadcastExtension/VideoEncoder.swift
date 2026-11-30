import Foundation
import CoreMedia
import CoreVideo
import VideoToolbox

/// Hardware real-time H.264 VideoToolbox encoder optimized for ReplayKit's 50 MB RAM ceiling & zero-B-frame latency.
final class VideoEncoder {
    private let encodeQueue = DispatchQueue(label: "com.iphonelink.videoencoder", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var currentWidth: Int = 0
    private var currentHeight: Int = 0
    private var lastAvccSent: Data?
    private var forceNextKeyframe = true

    var maxLongEdge: Int = 1280
    var bitrateBps: Int = 8_000_000
    var targetFps: Int = 60

    var onConfig: ((Data, Int, Int) -> Void)?
    var onFrame: ((Data, Bool) -> Void)?

    func requestKeyframe() {
        encodeQueue.async { [weak self] in
            self?.forceNextKeyframe = true
            self?.lastAvccSent = nil
        }
    }

    func encode(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let duration = CMSampleBufferGetDuration(sampleBuffer)

        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        guard srcW > 0, srcH > 0 else { return }

        let (encW, encH) = scaledEvenDimensions(width: srcW, height: srcH, maxLongEdge: maxLongEdge)

        encodeQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session == nil || self.currentWidth != encW || self.currentHeight != encH {
                self.configureSession(width: encW, height: encH)
            }
            guard let sess = self.session else { return }

            var frameProps: CFDictionary?
            if self.forceNextKeyframe {
                self.forceNextKeyframe = false
                frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary
            }

            _ = VTCompressionSessionEncodeFrame(
                sess,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                frameProperties: frameProps,
                infoFlagsOut: nil,
                outputHandler: { [weak self] status, _, encodedSample in
                    guard status == noErr, let encodedSample = encodedSample, let self = self else { return }
                    self.handleEncodedSample(encodedSample, width: encW, height: encH)
                }
            )
        }
    }

    func stop() {
        encodeQueue.sync {
            if let sess = session {
                VTCompressionSessionInvalidate(sess)
                session = nil
            }
            currentWidth = 0
            currentHeight = 0
            lastAvccSent = nil
        }
    }

    private func scaledEvenDimensions(width: Int, height: Int, maxLongEdge: Int) -> (Int, Int) {
        let longEdge = max(width, height)
        let scale: Double = longEdge > maxLongEdge ? (Double(maxLongEdge) / Double(longEdge)) : 1.0
        let w = max(2, (Int((Double(width) * scale).rounded()) / 2) * 2)
        let h = max(2, (Int((Double(height) * scale).rounded()) / 2) * 2)
        return (w, h)
    }

    private func configureSession(width: Int, height: Int) {
        if let old = session {
            VTCompressionSessionInvalidate(old)
            session = nil
        }
        var newSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &newSession
        )
        guard status == noErr, let sess = newSession else { return }

        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: targetFps))
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: targetFps))
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 1.0))
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrateBps))
        let byteLimitPerSec = max(500_000, (bitrateBps / 8) * 13 / 10)
        let limits: [NSNumber] = [NSNumber(value: byteLimitPerSec), NSNumber(value: 1)]
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_DataRateLimits, value: limits as CFArray)
        VTSessionSetProperty(sess, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CABAC)

        VTCompressionSessionPrepareToEncodeFrames(sess)
        session = sess
        currentWidth = width
        currentHeight = height
        lastAvccSent = nil
        forceNextKeyframe = true
    }

    private func handleEncodedSample(_ sampleBuffer: CMSampleBuffer, width: Int, height: Int) {
        let isKeyframe = isSampleKeyframe(sampleBuffer)

        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
           let avcc = extractAvcC(from: formatDesc) {
            if lastAvccSent != avcc {
                lastAvccSent = avcc
                onConfig?(avcc, width, height)
            }
        }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, totalLength > 0, let ptr = dataPointer else { return }

        let frameData = Data(bytes: ptr, count: totalLength)
        onFrame?(frameData, isKeyframe)
    }

    private func isSampleKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        if let notSyncNum = first[kCMSampleAttachmentKey_NotSync] as? NSNumber {
            return !notSyncNum.boolValue
        }
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            return !notSync
        }
        return true
    }

    private func extractAvcC(from formatDesc: CMVideoFormatDescription) -> Data? {
        // Primary path: Apple's pre-built ISO/IEC 14496-15 avcC atom
        if let atoms = CMFormatDescriptionGetExtension(
            formatDesc,
            extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any], let avcc = atoms["avcC"] as? Data, avcc.count >= 7 {
            return avcc
        }

        // Fallback path: construct standard avcC from SPS (index 0) & PPS (index 1)
        var spsPtr: UnsafePointer<UInt8>?
        var spsSize: Int = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsSize: Int = 0
        let s1 = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 0,
            parameterSetPointerOut: &spsPtr,
            parameterSetSizeOut: &spsSize,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: nil
        )
        let s2 = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 1,
            parameterSetPointerOut: &ppsPtr,
            parameterSetSizeOut: &ppsSize,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: nil
        )
        guard s1 == noErr, s2 == noErr,
              let sps = spsPtr, spsSize >= 4,
              let pps = ppsPtr, ppsSize >= 1 else {
            return nil
        }

        var avcc = Data(capacity: 11 + spsSize + ppsSize)
        avcc.append(0x01)          // configurationVersion
        avcc.append(sps[1])        // AVCProfileIndication
        avcc.append(sps[2])        // profile_compatibility
        avcc.append(sps[3])        // AVCLevelIndication
        avcc.append(0xFF)          // lengthSizeMinusOne = 3 (4-byte AVCC NAL lengths)
        avcc.append(0xE1)          // numOfSequenceParameterSets = 1
        avcc.append(UInt8((spsSize >> 8) & 0xFF))
        avcc.append(UInt8(spsSize & 0xFF))
        avcc.append(sps, count: spsSize)
        avcc.append(0x01)          // numOfPictureParameterSets = 1
        avcc.append(UInt8((ppsSize >> 8) & 0xFF))
        avcc.append(UInt8(ppsSize & 0xFF))
        avcc.append(pps, count: ppsSize)
        return avcc
    }
}
