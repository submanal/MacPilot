import Foundation
import Network
import Security

struct Pair: Codable {
  let host: String
  let secret: Data
  var valid: Bool {
    let p = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
    return p.count == 4 && p[0] == 100 && (64...127).contains(p[1])
      && host == p.map { String($0) }.joined(separator: ".") && secret.count == 32
  }
  var data: Data { try! JSONEncoder().encode(self) }
}

struct Action: Codable {
  let type: String
  var x: Double = 0
  var y: Double = 0
  var value: String = ""
}

let port: NWEndpoint.Port = 45981
func params(_ secret: Data) -> NWParameters {
  let tls = NWProtocolTLS.Options()
  let o = tls.securityProtocolOptions
  func bytes(_ d: Data) -> DispatchData { d.withUnsafeBytes { DispatchData(bytes: $0) } }
  sec_protocol_options_add_pre_shared_key(
    o, bytes(secret) as dispatch_data_t, bytes(Data("pocket-v1".utf8)) as dispatch_data_t)
  sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
  sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
  sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: 0x00A8)!)
  let tcp = NWProtocolTCP.Options()
  tcp.noDelay = true
  tcp.enableKeepalive = true
  tcp.keepaliveIdle = 10
  tcp.keepaliveInterval = 3
  tcp.keepaliveCount = 3
  return NWParameters(tls: tls, tcp: tcp)
}

// All connection state is serialized on the main queue.
final class Pipe {
  let connection: NWConnection
  var received: (Data) -> Void = { _ in }
  var ready: () -> Void = {}
  var ended: () -> Void = {}
  var closed = false
  init(_ c: NWConnection) { connection = c }
  func start(limit: Int) {
    connection.stateUpdateHandler = { [weak self] state in
      guard let self, !self.closed else { return }
      switch state {
      case .ready:
        self.ready()
        self.read(4, limit, true)
      case .failed, .cancelled, .waiting: self.stop()
      default: break
      }
    }
    connection.start(queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
      if self?.connection.state != .ready { self?.stop() }
    }
  }
  func stop() {
    guard !closed else { return }
    closed = true
    connection.cancel()
    ended()
  }
  func send(_ data: Data, done: @escaping () -> Void = {}) {
    guard !closed else { return }
    var n = UInt32(data.count).bigEndian
    connection.send(
      content: Data(bytes: &n, count: 4) + data,
      completion: .contentProcessed { [weak self] error in
        if error != nil { self?.stop() }
        done()
      })
  }
  private func read(_ n: Int, _ limit: Int, _ header: Bool) {
    connection.receive(minimumIncompleteLength: n, maximumLength: n) {
      [weak self] data, _, eof, error in
      guard let self, !self.closed else { return }
      guard let data, data.count == n, error == nil else {
        self.stop()
        return
      }
      if header {
        let size = data.reduce(0) { $0 * 256 + Int($1) }
        guard (1...limit).contains(size) else {
          self.stop()
          return
        }
        self.read(size, limit, false)
      } else {
        self.received(data)
        if eof { self.stop() } else if !self.closed { self.read(4, limit, true) }
      }
    }
  }
}
