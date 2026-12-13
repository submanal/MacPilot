import CoreImage.CIFilterBuiltins
import CryptoKit
import Network
import ServiceManagement
import SwiftUI

func address() -> String {
  var head: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&head) == 0, let head else { return "" }
  defer { freeifaddrs(head) }
  for node in sequence(first: head, next: { $0.pointee.ifa_next }) {
    guard let a = node.pointee.ifa_addr, a.pointee.sa_family == AF_INET else { continue }
    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    if getnameinfo(
      a, socklen_t(a.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
    {
      let ip = String(cString: name)
      if Pair(host: ip, secret: Data(count: 32)).valid { return ip }
    }
  }
  return ""
}

final class Host: ObservableObject {
  static let shared = Host()
  @Published var status = "Доступ выключен"
  @Published var qr: NSImage?
  @Published var active = false
  @Published var connected = false
  var listener: NWListener?
  var pipe: Pipe?
  var autoMode = false
  var localPointer = false
  var outstanding: [(Capture, TimeInterval)] = []
  var lastCheck = 0.0
  var delays = [Double]()
  func begin(_ quality: Quality, on s: Pipe) {
    capture?.stop()
    let cap = Capture(quality)
    cap.localPointer = localPointer
    capture = cap
    lastCheck = ProcessInfo.processInfo.systemUptime
    delays = []
    status = "iPhone · HEVC · " + quality.label
    cap.failure = { [weak s] in s?.stop() }
    cap.frame = { [weak self, weak s, weak cap] data in
      guard let self, let s, let cap, self.pipe === s, self.capture === cap else { return }
      self.outstanding.append((cap, ProcessInfo.processInfo.systemUptime))
      s.send(data)
    }
    Task { @MainActor in
      do { try await cap.start(self.input) } catch {
        if self.capture === cap && !s.closed {
          self.stop("Не удалось запустить видео. Проверь разрешения.")
        }
      }
    }
  }
  func acknowledge(_ s: Pipe) {
    guard !outstanding.isEmpty else { return }
    let (cap, time) = outstanding.removeFirst()
    guard cap === capture else { return }
    cap.ack()
    guard autoMode else { return }
    let now = ProcessInfo.processInfo.systemUptime
    delays.append(now - time)
    guard now - lastCheck > 4, delays.count >= 24 else { return }
    let elapsed = now - lastCheck
    let latency = delays.sorted()[delays.count * 8 / 10]
    let rate = Double(delays.count) / elapsed
    delays = []
    lastCheck = now
    if latency > 0.145 && cap.quality != .economy {
      begin(cap.quality == .high ? .balanced : .economy, on: s)
    } else if latency < 0.042 && rate > 15 && cap.quality != .high {
      begin(cap.quality == .economy ? .balanced : .high, on: s)
    }
  }
  var capture: Capture?
  var activity: NSObjectProtocol?
  let input = Input()
  @Published var ip = address()
  @Published private(set) var automatic = UserDefaults.standard.bool(forKey: "automaticAccess")
  @Published var loginNote = ""
  private var poll: Timer?
  private var wake: NSObjectProtocol?
  private var initialized = false
  func configure() {
    guard !initialized else { return }
    initialized = true
    if automatic {
      if UserDefaults.standard.bool(forKey: "registerLoginOnce") {
        if SMAppService.mainApp.status == .enabled {try? SMAppService.mainApp.unregister()}
        UserDefaults.standard.removeObject(forKey: "registerLoginOnce")
        registerLogin()
      }
      refreshLoginNote()
      if !FileManager.default.fileExists(atPath: "/Applications/Tailscale.app") {
        loginNote = "Проверь установку Tailscale"
      } else if NSRunningApplication.runningApplications(
        withBundleIdentifier: "io.tailscale.ipn.macsys"
      ).isEmpty && ip.isEmpty {
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        NSWorkspace.shared.openApplication(
          at: URL(fileURLWithPath: "/Applications/Tailscale.app"), configuration: options)
      }
      recover()
    }
    poll = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
      self?.recover()
    }
    wake = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self, self.automatic else { return }
      self.stop("Восстанавливаю доступ…")
      self.recover()
    }
  }
  private func registerLogin() {
    if SMAppService.mainApp.status != .enabled {
      do { try SMAppService.mainApp.register() } catch { loginNote = error.localizedDescription }
    }
  }
  private func refreshLoginNote() {
    switch SMAppService.mainApp.status {
    case .enabled: loginNote = "Автозапуск при входе в macOS включён"
    case .requiresApproval: loginNote = "Разреши автозапуск в настройках macOS"
    default: loginNote = "Автозапуск не зарегистрирован"
    }
  }
  func setAutomatic(_ enabled: Bool) {
    automatic = enabled
    UserDefaults.standard.set(enabled, forKey: "automaticAccess")
    if enabled {
      qr = nil
      registerLogin()
      refreshLoginNote()
      recover()
    } else {
      stop()
      loginNote = ""
      if SMAppService.mainApp.status != .notRegistered {
        do { try SMAppService.mainApp.unregister() } catch {
          loginNote = error.localizedDescription
        }
      }
    }
  }
  private func recover() {
    guard automatic, qr == nil else { return }
    let current = address()
    if active && current != ip { stop("Сеть изменилась") }
    if !active { start(interactive: false) }
  }
  func disable() {
    if automatic { setAutomatic(false) } else { stop() }
  }
  func pairing(reset: Bool = false) -> Pair? {
    ip = address()
    guard !ip.isEmpty else {
      status = "Включи Tailscale на Mac"
      return nil
    }
    if !reset, let old = Vault.load() { return Pair(host: ip, secret: old.secret) }
    let pair = Pair(host: ip, secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    guard Vault.save(pair) else {
      status = "Ошибка сохранения ключа"
      return nil
    }
    return pair
  }
  func show(_ reset: Bool = false) {
    guard let pair = pairing(reset: reset) else { return }
    let f = CIFilter.qrCodeGenerator()
    f.message = pair.data
    guard let ci = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
      let cg = CIContext().createCGImage(ci, from: ci.extent)
    else { return }
    qr = NSImage(cgImage: cg, size: NSSize(width: 224, height: 224))
    status = "Отсканируй код в приложении MacPilot"
  }
  func stop(_ message: String = "Доступ выключен") {
    listener?.cancel()
    listener = nil
    pipe?.stop()
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
    active = false
    status = message
  }
  func start(interactive: Bool = true) {
    guard !active else { return }
    qr = nil
    ip = address()
    guard !ip.isEmpty else {
      status = "Ожидаю Tailscale"
      return
    }
    guard let pair = Vault.load() else {
      status = "Проверь связку ключей или привяжи iPhone"
      return
    }
    guard CGPreflightScreenCaptureAccess() else {
      if interactive { CGRequestScreenCaptureAccess() }
      status = "Разреши запись экрана и перезапусти приложение"
      return
    }
    guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": interactive] as CFDictionary)
    else {
      status = "Разреши универсальный доступ и повтори"
      return
    }
    let p = params(pair.secret)
    p.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(ip), port: port)
    do {
      let l = try NWListener(using: p)
      listener = l
      active = true
      status = "Запуск…"
      l.stateUpdateHandler = { [weak self, weak l] state in
        guard let self, let l, self.listener === l else { return }
        switch state {
        case .ready: self.status = "Ожидаю iPhone"
        case .failed, .waiting: self.stop("Проверь Tailscale и повтори")
        default: break
        }
      }
      l.newConnectionHandler = { [weak self, weak l] c in
        guard let self, let l, self.listener === l, self.pipe == nil else {
          c.cancel()
          return
        }
        self.accept(c)
      }
      l.start(queue: .main)
      activity = ProcessInfo.processInfo.beginActivity(
        options: [.idleSystemSleepDisabled], reason: "Доступ с iPhone")
    } catch { stop(error.localizedDescription) }
  }
  func accept(_ c: NWConnection) {
    let s = Pipe(c)
    pipe = s
    s.ended = { [weak self] in
      guard let self else { return }
      self.capture?.stop()
      self.capture = nil
      self.outstanding = []
      self.input.release()
      self.pipe = nil
      self.connected = false
      self.status = "Ожидаю iPhone"
    }
    s.ready = { [weak self] in
      guard let self else { return }
      self.connected = true
      self.status = "iPhone · выбор качества…"
    }
    s.received = { [weak self, weak s] data in
      guard let self, let s, let a = try? JSONDecoder().decode(Action.self, from: data) else {
        return
      }
      switch a.type {
      case "video":
        guard let q = Quality(rawValue: a.value) else { return }
        if self.capture == nil {
          self.localPointer = a.x == 1
          if self.localPointer {
            let bounds = CGDisplayBounds(CGMainDisplayID())
            let pos = CGEvent(source: nil)?.location ?? CGPoint(x: bounds.midX, y: bounds.midY)
            let start = Action(
              type: "cursor", x: (pos.x - bounds.minX) / bounds.width,
              y: (pos.y - bounds.minY) / bounds.height)
            if let data = try? JSONEncoder().encode(start) { s.send(data) }
          }
        }
        self.autoMode = q == .auto
        self.begin(q == .auto ? .balanced : q, on: s)
      case "ack": self.acknowledge(s)
      default: self.input.apply(a)
      }
    }
    s.start(limit: 4096)
  }
}
final class HostLifecycle: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) { Host.shared.configure() }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
@main struct MacPilot: App {
  @NSApplicationDelegateAdaptor(HostLifecycle.self) var lifecycle
  @Environment(\.openWindow) private var openWindow
  @StateObject var host = Host.shared
  @State var reset = false
  var body: some Scene {
    Window("MacPilot", id: "host") {
      VStack(spacing: 16) {
        Image(systemName: "macbook.and.iphone").font(.system(size: 44)).foregroundStyle(.primary)
        Text(host.status).font(.headline)
        Text(host.ip.isEmpty ? "Tailscale не найден" : "Tailscale · " + host.ip).foregroundStyle(
          .secondary)
        if let qr = host.qr {
          Image(nsImage: qr).interpolation(.none).padding(10).background(.white)
          Text("Этот код даёт доступ к Mac. Храни его в секрете.").font(.caption)
        }
        Toggle(
          "Автоматический доступ при входе",
          isOn: Binding(get: { host.automatic }, set: { host.setAutomatic($0) })
        ).toggleStyle(.switch)
        if !host.loginNote.isEmpty {
          Text(host.loginNote).font(.caption).foregroundStyle(.secondary)
        }
        if host.active {
          Button("Отключить доступ", role: .destructive) { host.disable() }.buttonStyle(
            .borderedProminent
          ).tint(.red)
          Text("Оставь Mac открытым и подключённым к питанию.").font(.caption)
        } else {
          HStack {
            Button(host.qr == nil ? "Показать QR" : "Скрыть QR") {
              if host.qr == nil {
                host.show()
              } else {
                host.qr = nil
                host.status = "Доступ выключен"
              }
            }
            Button("Включить доступ") { host.start() }.buttonStyle(.borderedProminent)
          }
          Button("Сменить ключ…") { reset = true }.buttonStyle(.link)
        }
      }.padding(28).frame(width: 430).preferredColorScheme(.dark).tint(.gray)
        .confirmationDialog("Отключить ранее привязанные телефоны?", isPresented: $reset) {
          Button("Сменить ключ", role: .destructive) { host.show(true) }
        }
        .onDisappear { host.qr = nil }
    }.windowResizability(.contentSize)
    MenuBarExtra(
      "MacPilot",
      systemImage: host.connected
        ? "display.and.arrow.down" : (host.active ? "macbook.and.iphone" : "display")
    ) {
      Text(host.status)
      Button("Открыть MacPilot") {
        openWindow(id: "host")
        NSApp.activate(ignoringOtherApps: true)
      }
      if host.active || host.automatic { Button("Отключить доступ") { host.disable() } }
      Divider()
      Button("Завершить MacPilot") {
        host.stop()
        NSApp.terminate(nil)
      }
    }
  }
}
