import CoreImage
import CoreMedia
import CryptoKit
import Foundation
import Network

// Synthetic image only. No desktop capture or event injection in this fixture.
let pair = Pair(
  host: "127.0.0.1", secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })

let p = params(pair.secret)
p.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(pair.host), port: 45982)
let l = try NWListener(using: p)
let context = CIContext()
var server: Pipe?
var enc: Encoder?
var counter = 0
var acks = 0
func next() {
  guard let server, !server.closed else { return }
  if counter == 240 { return }
  let (w, h) = counter < 90 ? (1108, 720) : (1662, 1080)
  if counter == 0 || counter == 90 { enc = Encoder(w, h, .balanced) }
  var pixel: CVPixelBuffer?
  precondition(
    CVPixelBufferCreate(
      nil, w, h, kCVPixelFormatType_32BGRA,
      [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pixel) == 0)
  let bar = CIImage(color: CIColor.white).cropped(
    to: CGRect(x: counter * 7 % w, y: 0, width: 40, height: h))
  context.render(
    bar.composited(over: CIImage(color: CIColor(red: 0.11, green: 0.56, blue: 0.49))), to: pixel!)
  enc!.encode(pixel!, pts: CMTime(value: Int64(counter), timescale: 60)) { data in
    DispatchQueue.main.async { server.send(data!) }
  }
  counter += 1
  DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { next() }
}
l.newConnectionHandler = { c in
  let s = Pipe(c)
  server = s
  s.received = { d in
    let a = try! JSONDecoder().decode(Action.self, from: d)
    if a.type == "video" {
      if a.x == 1 { s.send(try! JSONEncoder().encode(Action(type: "cursor", x: 0.6, y: 0.35))) }
      next()
      return
    }
    precondition(a.type == "ack")
    acks += 1
    if acks >= 238 {
      print("PASS HEVC including resolution switch", acks)
      exit(0)
    }
  }
  s.start(limit: 4096)
}
l.stateUpdateHandler = { state in
  if case .ready = state {
    try! pair.data.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
  }
  if case .failed(let error) = state {
    print(error)
    exit(1)
  }
}
l.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now() + 22) { exit(2) }
dispatchMain()
