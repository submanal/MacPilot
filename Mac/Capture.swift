import AppKit
import ScreenCaptureKit

final class Capture: NSObject, SCStreamOutput, SCStreamDelegate {
  private let queue = DispatchQueue(label: "frames", qos: .userInteractive)
  private var stream: SCStream?
  private var stopped = false
  private var encoder: Encoder?
  private var pending: (CVPixelBuffer, CMTime)?
  private var inFlight = 0
  let quality: Quality
  init(_ quality: Quality) { self.quality = quality }
  var localPointer = false
  var failure: () -> Void = {}
  var frame: (Data) -> Void = { _ in }
  @MainActor func start(_ input: Input) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard !stopped,
      let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
    else { throw CancellationError() }
    input.bounds = CGDisplayBounds(display.displayID)
    let filter = SCContentFilter(
      display: display,
      excludingApplications: content.applications.filter { $0.processID == getpid() },
      exceptingWindows: [])
    let mode = CGDisplayCopyDisplayMode(display.displayID)
    let (w, h) = quality.dimensions(
      mode?.pixelWidth ?? display.width, mode?.pixelHeight ?? display.height)
    let config = SCStreamConfiguration()
    config.width = w
    config.height = h
    config.queueDepth = 5
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(quality.fps))
    config.showsCursor = !localPointer
    guard let encoder = Encoder(w, h, quality) else { throw CocoaError(.coderInvalidValue) }
    self.encoder = encoder
    let s = SCStream(filter: filter, configuration: config, delegate: self)
    try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    stream = s
    try await s.startCapture()
    if stopped { try? await s.stopCapture() }
  }
  func stop() {
    stopped = true
    stream?.stopCapture(completionHandler: nil)
    stream = nil
    queue.async {
      self.pending = nil
      self.encoder = nil
    }
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async { if !self.stopped { self.failure() } }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    guard let buffer = sampleBuffer.imageBuffer else { return }
    if let info =
      (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
      as? [[SCStreamFrameInfo: Any]])?.first,
      let state = info[.status] as? Int, state != SCFrameStatus.complete.rawValue
    {
      return
    }
    pending = (buffer, sampleBuffer.presentationTimeStamp)
    flush()
  }
  func ack() {
    queue.async {
      self.inFlight = max(0, self.inFlight - 1)
      self.flush()
    }
  }
  // Drop only unencoded frames. Dropping HEVC reference frames breaks later frames.
  private func flush() {
    guard let encoder, let (pixel, time) = pending, inFlight < max(4, quality.fps / 10) else {
      return
    }
    inFlight += 1
    pending = nil
    encoder.encode(pixel, pts: time) { [weak self] data in
      guard let self else { return }
      DispatchQueue.main.async {
        guard !self.stopped else { return }
        if let data { self.frame(data) } else { self.failure() }
      }
    }
  }
}
