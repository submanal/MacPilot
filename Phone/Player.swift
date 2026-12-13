import AVFoundation
import UIKit
import VideoToolbox

final class Player {
  let layer = AVSampleBufferDisplayLayer()
  private var format: CMVideoFormatDescription?
  private var decoder: VTDecompressionSession?
  private var generation = UUID()
  private var latest: CVPixelBuffer?
  private var link: CADisplayLink?
  private var lastTime = 0.0
  private var frames = 0
  var report: (Int) -> Void = { _ in }
  var failure: () -> Void = {}
  private final class Target: NSObject {
    weak var owner: Player?
    @objc func tick(_ display: CADisplayLink) { owner?.draw(display.timestamp) }
  }
  func stop() {
    generation = UUID()
    if let decoder { VTDecompressionSessionInvalidate(decoder) }
    decoder = nil
    format = nil
    latest = nil
    link?.invalidate()
    link = nil
    frames = 0
    lastTime = 0
    layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
  }
  func receive(_ data: Data) -> CGSize? {
    guard let sample = VideoPacket.unpack(data, format: &format), let format else { return nil }
    if let decoder,
      !VTDecompressionSessionCanAcceptFormatDescription(decoder, formatDescription: format)
    {
      VTDecompressionSessionInvalidate(decoder)
      self.decoder = nil
      generation = UUID()
      latest = nil
      layer.sampleBufferRenderer.flush()
    }
    if decoder == nil {
      let attrs =
        [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        as CFDictionary
      guard
        VTDecompressionSessionCreate(
          allocator: nil, formatDescription: format, decoderSpecification: nil,
          imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &decoder) == 0
      else { return nil }
    }
    if link == nil {
      let target = Target()
      target.owner = self
      let display = CADisplayLink(target: target, selector: #selector(Target.tick))
      display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
      display.add(to: .main, forMode: .common)
      link = display
    }
    let token = generation
    guard let decoder else { return nil }
    let result = VTDecompressionSessionDecodeFrame(
      decoder, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil
    ) { [weak self] status, _, image, _, _ in
      DispatchQueue.main.async {
        guard let self, self.generation == token else { return }
        if status == 0, let image { self.latest = image } else if status != 0 { self.failure() }
      }
    }
    guard result == 0 else { return nil }
    let size = CMVideoFormatDescriptionGetDimensions(format)
    return CGSize(width: Int(size.width), height: Int(size.height))
  }
  private func draw(_ now: Double) {
    if lastTime == 0 { lastTime = now }
    if now - lastTime >= 1 {
      report(Int((Double(frames) / (now - lastTime)).rounded()))
      lastTime = now
      frames = 0
    }
    guard let image = latest else { return }
    let renderer = layer.sampleBufferRenderer
    if renderer.status == .failed { renderer.flush() }
    guard renderer.isReadyForMoreMediaData else { return }
    latest = nil
    var description: CMVideoFormatDescription?
    var sample: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
      decodeTimeStamp: .invalid)
    guard
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: nil, imageBuffer: image, formatDescriptionOut: &description) == 0,
      let description,
      CMSampleBufferCreateReadyWithImageBuffer(
        allocator: nil, imageBuffer: image, formatDescription: description, sampleTiming: &timing,
        sampleBufferOut: &sample) == 0, let sample
    else { return }
    VideoPacket.immediate(sample)
    renderer.enqueue(sample)
    frames += 1
  }
}
