import CoreMedia
import Foundation

enum Quality: String, CaseIterable {
  case auto, economy, balanced, high, ultra, native
  var label: String {
    switch self {
    case .auto: return "Авто"
    case .economy: return "Экономный · 720p · 30"
    case .balanced: return "Баланс · 1080p · 60"
    case .high: return "Высокий · 1440p · 60"
    case .ultra: return "Ультра · 1080p · 120"
    case .native: return "Retina · до 3024 × 1964 · 60"
    }
  }
  var fps: Int { self == .ultra ? 120 : self == .economy ? 30 : 60 }
  var bitrate: Int {
    switch self {
    case .economy: return 2_500_000
    case .high: return 14_000_000
    case .ultra: return 18_000_000
    case .native: return 24_000_000
    default: return 8_000_000
    }
  }
  func dimensions(_ width: Int, _ height: Int) -> (Int, Int) {
    let h = self == .native ? 1964 : self == .high ? 1440 : self == .economy ? 720 : 1080
    let scale = min(1, Double(h) / Double(height), 3024 / Double(width))
    return (Int(Double(width) * scale) / 2 * 2, Int(Double(height) * scale) / 2 * 2)
  }
}

// A frame carries three length-prefixed HEVC parameter sets on sync samples,
// followed by the VideoToolbox length-prefixed NAL units. TCP preserves order.
enum VideoPacket {
  static func pack(_ sample: CMSampleBuffer) -> Data? {
    guard let format = sample.formatDescription, let block = sample.dataBuffer else { return nil }
    let attachments =
      CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
    let sync = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true
    var data = Data([0x48, sync ? 3 : 0])
    if sync {
      for index in 0..<3 {
        var ptr: UnsafePointer<UInt8>?
        var count = 0
        guard
          CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format, parameterSetIndex: index, parameterSetPointerOut: &ptr,
            parameterSetSizeOut: &count, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            == 0, let ptr, count > 0, count < 65536
        else { return nil }
        data.append(UInt8(count >> 8))
        data.append(UInt8(count & 255))
        data.append(ptr, count: count)
      }
    }
    let start = data.count
    let size = CMBlockBufferGetDataLength(block)
    data.count += size
    let result = data.withUnsafeMutableBytes { raw in
      CMBlockBufferCopyDataBytes(
        block, atOffset: 0, dataLength: size, destination: raw.baseAddress!.advanced(by: start))
    }
    return result == 0 ? data : nil
  }
  static func unpack(_ data: Data, format: inout CMVideoFormatDescription?) -> CMSampleBuffer? {
    guard data.count > 2, data[0] == 0x48, [0, 3].contains(data[1]) else { return nil }
    var offset = 2
    if data[1] == 3 {
      var candidate: CMVideoFormatDescription?
      let ok = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
        var pointers = [UnsafePointer<UInt8>]()
        var lengths = [Int]()
        for _ in 0..<3 {
          guard offset + 2 <= bytes.count else { return false }
          let n = Int(bytes[offset]) * 256 + Int(bytes[offset + 1])
          offset += 2
          guard n > 0, offset + n <= bytes.count else { return false }
          lengths.append(n)
          pointers.append(
            bytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt8.self))
          offset += n
        }
        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
          allocator: nil, parameterSetCount: 3, parameterSetPointers: pointers,
          parameterSetSizes: lengths, nalUnitHeaderLength: 4, extensions: nil,
          formatDescriptionOut: &candidate) == 0
      }
      guard ok, let candidate else { return nil }
      let dims = CMVideoFormatDescriptionGetDimensions(candidate)
      guard (1...3024).contains(dims.width), (1...1964).contains(dims.height) else { return nil }
      format = candidate
    }
    let size = data.count - offset
    var block: CMBlockBuffer?
    guard let format, size > 0,
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: kCFAllocatorDefault,
        customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block)
        == 0, let block
    else { return nil }
    let result = data.withUnsafeBytes { raw in
      CMBlockBufferReplaceDataBytes(
        with: raw.baseAddress!.advanced(by: offset), blockBuffer: block, offsetIntoDestination: 0,
        dataLength: size)
    }
    var sample: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
      decodeTimeStamp: .invalid)
    var length = size
    guard result == 0,
      CMSampleBufferCreateReady(
        allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
        sampleSizeArray: &length, sampleBufferOut: &sample) == 0, let sample
    else { return nil }
    return sample
  }
  static func immediate(_ sample: CMSampleBuffer) {
    if let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(
        dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
  }
}
