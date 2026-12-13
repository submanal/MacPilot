import Foundation
import VideoToolbox

final class Encoder {
  private let session: VTCompressionSession
  init?(_ width: Int, _ height: Int, _ quality: Quality) {
    var candidate: VTCompressionSession?
    let spec =
      [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true] as CFDictionary
    guard
      VTCompressionSessionCreate(
        allocator: nil, width: Int32(width), height: Int32(height),
        codecType: kCMVideoCodecType_HEVC, encoderSpecification: spec, imageBufferAttributes: nil,
        compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
        compressionSessionOut: &candidate) == 0, let candidate
    else { return nil }
    session = candidate
    let settings: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_MaxKeyFrameInterval: quality.fps * 2,
      kVTCompressionPropertyKey_ExpectedFrameRate: quality.fps,
      kVTCompressionPropertyKey_AverageBitRate: quality.bitrate,
      kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
    ]
    guard VTSessionSetProperties(session, propertyDictionary: settings as CFDictionary) == 0,
      VTCompressionSessionPrepareToEncodeFrames(session) == 0
    else { return nil }
  }
  deinit { VTCompressionSessionInvalidate(session) }
  func encode(_ buffer: CVPixelBuffer, pts: CMTime, done: @escaping (Data?) -> Void) {
    let status = VTCompressionSessionEncodeFrame(
      session, imageBuffer: buffer, presentationTimeStamp: pts, duration: .invalid,
      frameProperties: nil, infoFlagsOut: nil
    ) { status, _, sample in
      done(status == 0 ? sample.flatMap(VideoPacket.pack) : nil)
    }
    if status != 0 { done(nil) }
  }
}
