import CoreMedia
import Foundation
import VideoToolbox

struct EncodedPacket {
    var flags: UInt8
    var ptsMicros: UInt64
    var data: Data
}

/// Hardware HEVC/H.264 encoder tuned for real-time, low-latency desktop streaming.
final class VideoEncoder {
    enum Codec: String { case hevc, avc }

    struct Config {
        var width: Int
        var height: Int
        var fps: Int
        var bitrate: Int
        var codec: Codec
    }

    var onPacket: ((EncodedPacket) -> Void)?
    let config: Config
    private var session: VTCompressionSession?
    private var forceKeyframe = true
    private let lock = NSLock()

    init(config: Config) throws {
        self.config = config
        let codecType = config.codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264

        func create(_ spec: [CFString: Any]) -> (OSStatus, VTCompressionSession?) {
            var s: VTCompressionSession?
            let st = VTCompressionSessionCreate(allocator: nil, width: Int32(config.width), height: Int32(config.height),
                                                codecType: codecType, encoderSpecification: spec as CFDictionary,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &s)
            return (st, s)
        }

        var (status, s) = create([
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
        ])
        var lowLatency = true
        if status != noErr {
            lowLatency = false
            (status, s) = create([kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true])
        }
        guard status == noErr, let s else {
            throw NSError(domain: "SecondFrame", code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed (\(status))"])
        }
        session = s

        func set(_ key: CFString, _ value: Any) {
            let st = VTSessionSetProperty(s, key: key, value: value as CFTypeRef)
            if st != noErr { Log.info("encoder: property \(key) not applied (\(st))") }
        }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue!)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse!)
        set(kVTCompressionPropertyKey_ProfileLevel,
            config.codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AverageBitRate, config.bitrate)
        // Allow short bursts (e.g. a full-screen change) without blowing latency.
        set(kVTCompressionPropertyKey_DataRateLimits, [config.bitrate / 8 * 2, 1] as CFArray)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, config.fps)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, config.fps * 120)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 120)
        set(kVTCompressionPropertyKey_MaxFrameDelayCount, 0)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        if #available(macOS 13.0, *) {
            set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue!)
        }
        VTCompressionSessionPrepareToEncodeFrames(s)
        Log.info("Encoder: \(config.codec.rawValue) \(config.width)x\(config.height) @\(config.fps) \(config.bitrate / 1_000_000)Mbps lowLatencyRC=\(lowLatency)")
    }

    func requestKeyframe() {
        lock.lock(); forceKeyframe = true; lock.unlock()
    }

    /// Adjusts target bitrate dynamically without recreating the hardware compression session.
    func updateBitrate(_ bitrate: Int) {
        guard let session else { return }
        _ = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        _ = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [bitrate / 8 * 2, 1] as CFArray)
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard let session else { return }
        lock.lock()
        let key = forceKeyframe
        forceKeyframe = false
        lock.unlock()
        let props: CFDictionary? = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary : nil
        let ptsMicros = UInt64(max(0, CMTimeGetSeconds(pts)) * 1_000_000)

        VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
                                        duration: .invalid, frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sb in
            guard let self, status == noErr, let sb else { return }
            self.handleOutput(sb, ptsMicros: ptsMicros)
        }
    }

    func invalidate() {
        if let s = session {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        session = nil
    }

    deinit { invalidate() }

    // MARK: - AVCC -> Annex-B

    private static let startCode: [UInt8] = [0, 0, 0, 1]

    private func handleOutput(_ sb: CMSampleBuffer, ptsMicros: UInt64) {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return }
        var isKey = true
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let notSync = atts.first?[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKey = !notSync
        }

        var nalLen = 4
        if isKey, let fd = CMSampleBufferGetFormatDescription(sb) {
            var csd = Data()
            nalLen = appendParameterSets(fd, into: &csd)
            if !csd.isEmpty { onPacket?(EncodedPacket(flags: VideoFlags.config, ptsMicros: ptsMicros, data: csd)) }
        }

        let total = CMBlockBufferGetDataLength(block)
        var avcc = Data(count: total)
        let st = avcc.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: $0.baseAddress!) }
        guard st == noErr else { return }

        var out = Data(capacity: total + 64)
        var i = 0
        while i + nalLen <= total {
            var len = 0
            for k in 0..<nalLen { len = (len << 8) | Int(avcc[i + k]) }
            i += nalLen
            guard len > 0, i + len <= total else { break }
            out.append(contentsOf: VideoEncoder.startCode)
            out.append(avcc[i..<(i + len)])
            i += len
        }
        onPacket?(EncodedPacket(flags: isKey ? VideoFlags.keyframe : 0, ptsMicros: ptsMicros, data: out))
    }

    /// Appends VPS/SPS/PPS (HEVC) or SPS/PPS (H.264) in Annex-B form. Returns NAL length size.
    private func appendParameterSets(_ fd: CMFormatDescription, into data: inout Data) -> Int {
        var count = 0
        var nalHeaderLen: Int32 = 4
        let hevc = config.codec == .hevc
        _ = hevc
            ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                 parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                 nalUnitHeaderLengthOut: &nalHeaderLen)
            : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                 parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                 nalUnitHeaderLengthOut: &nalHeaderLen)
        for idx in 0..<count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            let st = hevc
                ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fd, parameterSetIndex: idx, parameterSetPointerOut: &ptr,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                     nalUnitHeaderLengthOut: nil)
                : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: idx, parameterSetPointerOut: &ptr,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                     nalUnitHeaderLengthOut: nil)
            if st == noErr, let ptr {
                data.append(contentsOf: VideoEncoder.startCode)
                data.append(ptr, count: size)
            }
        }
        return Int(nalHeaderLen)
    }
}
