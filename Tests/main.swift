import Foundation
import Network

let key = Data(repeating: 3, count: 32)
let p = params(key)
p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
let l = try NWListener(using: p)
var server: [Pipe] = []
var client: Pipe!
var rejected = false
func connect(_ secret: Data) {
  client = Pipe(NWConnection(host: "127.0.0.1", port: l.port!, using: params(secret)))
  client.ready = {
    guard rejected else { fatalError("accepted wrong key") }
    client.send(Data("hello".utf8))
  }
  client.received = { d in
    precondition(d == Data("hello".utf8))
    print("PASS wrong key rejected and valid key echoed")
    exit(0)
  }
  client.ended = {
    if rejected {
      print("valid connection failed")
      exit(1)
    }
    rejected = true
    connect(key)
  }
  client.start(limit: 100)
}
l.newConnectionHandler = { c in
  let s = Pipe(c)
  server.append(s)
  s.received = { s.send($0) }
  s.start(limit: 100)
}
l.stateUpdateHandler = { if case .ready = $0 { connect(Data(repeating: 4, count: 32)) } }
l.start(queue: .main)
DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(2) }
dispatchMain()
