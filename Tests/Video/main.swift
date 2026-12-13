import CoreImage
import Foundation
import VideoToolbox

let context = CIContext()
for quality in Quality.allCases where quality != .auto {
  let (w, h) = quality.dimensions(3024, 1964)
  guard let encoder = Encoder(w, h, quality) else { fatalError("Encoder failed \(quality)") }
  var format: CMVideoFormatDescription?
  var decoder: VTDecompressionSession?
  let gate = DispatchSemaphore(value: 8)
  let group = DispatchGroup()
  let lock = NSLock()
  var count = 0
  let start = CFAbsoluteTimeGetCurrent()
  for i in 0..<120 {
    precondition(gate.wait(timeout: .now() + 5) == .success)
    var pixel: CVPixelBuffer?
    precondition(
      CVPixelBufferCreate(
        nil, w, h, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pixel) == 0)
    context.render(
      CIImage(color: CIColor(red: 0.1, green: CGFloat(i) / 120, blue: 0.6)), to: pixel!)
    group.enter()
    encoder.encode(pixel!, pts: CMTime(value: Int64(i), timescale: Int32(quality.fps))) { d in
      guard let d, let sample = VideoPacket.unpack(d, format: &format), let format else {
        fatalError("packet")
      }
      if decoder == nil {
        precondition(
          VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder) == 0
        )
      }
      precondition(
        VTDecompressionSessionDecodeFrame(
          decoder!, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { status, _, img, _, _ in
          precondition(
            status == 0 && img != nil && CVPixelBufferGetWidth(img!) == w
              && CVPixelBufferGetHeight(img!) == h)
          lock.lock()
          count += 1
          lock.unlock()
          group.leave()
          gate.signal()
        } == 0)
    }
  }
  precondition(group.wait(timeout: .now() + 5) == .success)
  print(
    quality, w, h, count, "frames", Int(Double(count) / (CFAbsoluteTimeGetCurrent() - start)),
    "fps synthetic")
  VTDecompressionSessionInvalidate(decoder!)
}
