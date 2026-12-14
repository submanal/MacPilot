import Combine
import CoreImage.CIFilterBuiltins
import CryptoKit
import Network
import ServiceManagement
import SwiftUI

private func networkStatus() -> String {
  let dir = URL.applicationSupportDirectory.appending(path: "MacPilot/PrivateNetwork", directoryHint: .isDirectory)
  do {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    var url = dir
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
  } catch { return "storage" }
  guard let reply = MacPilotHostStatus(dir.path) else { return "start" }
  defer { free(reply) }
  return String(cString: reply)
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
  @Published var ip = ""
  @Published var login: URL?
  private var checking = false
  private var launchLogin = CommandLine.arguments.contains("--login")
  private var manualAccess = false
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
    }
    checkNetwork()
    poll = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
      self?.checkNetwork()
    }
    wake = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.checkNetwork() }
  }

  private func checkNetwork() {
    guard !checking else { return }
    checking = true
    Task { @MainActor in
      let result = await Task.detached { networkStatus() }.value
      checking = false
      if let addr = IPv4Address(result), addr.rawValue[0] == 100,
        (64...127).contains(addr.rawValue[1]) {
        login = nil
        launchLogin = false
        if ip != result {
          if active { stop() }
          qr = nil
          ip = result
          status = "Доступ выключен"
        }
        recover()
        return
      }
      if active { stop() }
      ip = ""
      qr = nil
      if let url = URL(string: result), url.scheme == "https",
        url.host == "login.tailscale.com", url.user == nil {
        login = url
        status = "Войди в сеть своего iPhone"
        if launchLogin {
          launchLogin = false
          NSWorkspace.shared.open(url)
        }
      } else {
        login = nil
        switch result {
        case "approval": status = "Подтверди macpilot-mac в Tailscale"
        case "storage": status = "Нет доступа к папке MacPilot"
        case "start": status = "Не удалось запустить сеть. Перезапусти MacPilot"
        default: status = "Подключаю Tailscale…"
        }
      }
    }
  }

  private func registerLogin() {
    if SMAppService.mainApp.status != .enabled {
      do { try SMAppService.mainApp.register() } catch { loginNote = error.localizedDescription }
    }
  }
  private func refreshLoginNote() {
    switch SMAppService.mainApp.status {
    case .enabled: loginNote = ""
    case .requiresApproval: loginNote = "Разреши автозапуск в настройках macOS"
    default: loginNote = "Автозапуск не зарегистрирован"
    }
  }
  func setAutomatic(_ enabled: Bool) {
    manualAccess = false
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
    guard automatic || manualAccess, qr == nil, !ip.isEmpty else { return }
    if !active { start(interactive: false) }
  }
  func disable() {
    manualAccess = false
    if automatic { setAutomatic(false) } else { stop() }
  }
  func pairing(reset: Bool = false) -> Pair? {
    guard !ip.isEmpty else {
      status = "Дождись подключения к Tailscale"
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
    MacPilotForward(0)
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
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    do {
      let l = try NWListener(using: p)
      listener = l
      active = true
      status = "Запуск…"
      l.stateUpdateHandler = { [weak self, weak l] state in
        guard let self, let l, self.listener === l else { return }
        switch state {
        case .ready:
          guard let localPort = l.port, MacPilotForward(Int32(localPort.rawValue)) == 1 else {
            self.stop("Ошибка подключения к встроенной сети")
            return
          }
          self.manualAccess = !self.automatic
          self.status = "Ожидаю iPhone"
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
      self.qr = nil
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
@MainActor
final class HostLifecycle: NSObject, NSApplicationDelegate {
  private let host = Host.shared
  private var item: NSStatusItem?
  private var iconUpdates: AnyCancellable?
  private let panel = NSPopover()

  func applicationDidFinishLaunching(_ notification: Notification) {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    self.item = item
    guard let button = item.button else { return }
    button.target = self
    button.action = #selector(clicked(_:))
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    button.toolTip = "MacPilot"
    button.setAccessibilityLabel("MacPilot")
    iconUpdates = host.$connected.combineLatest(host.$active)
      .sink { [weak button] connected, active in
        let symbol = connected ? "display.and.arrow.down" : active ? "macbook.and.iphone" : "display"
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MacPilot")
      }

    let controller = NSHostingController(rootView: HostPanel(host: host))
    controller.sizingOptions = [.preferredContentSize]
    panel.contentViewController = controller
    panel.behavior = .transient
    panel.appearance = NSAppearance(named: .darkAqua)
    host.configure()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  @objc private func clicked(_ button: NSStatusBarButton) {
    if Self.isContextClick(NSApp.currentEvent) {
      panel.performClose(nil)
      let menu = automaticMenu()
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY), in: button)
    } else if panel.isShown {
      panel.performClose(nil)
    } else {
      panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
  }

  static func isContextClick(_ event: NSEvent?) -> Bool {
    event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
  }

  func automaticMenu() -> NSMenu {
    let menu = NSMenu()
    let option = menu.addItem(
      withTitle: "Автоматический доступ при входе",
      action: #selector(toggleAutomatic), keyEquivalent: "")
    option.target = self
    option.state = host.automatic ? .on : .off
    if host.active && !host.connected {
      menu.addItem(withTitle: "Показать QR", action: #selector(showQR), keyEquivalent: "").target = self
    }
    return menu
  }

  @objc private func showQR() {
    guard let button = item?.button, !host.connected else { return }
    host.show()
    panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }

  @objc private func toggleAutomatic() {
    host.setAutomatic(!host.automatic)
  }
}

@main struct MacPilot: App {
  @NSApplicationDelegateAdaptor(HostLifecycle.self) var lifecycle
  var body: some Scene {
    Settings { EmptyView() }
  }
}

private struct HostPanel: View {
  @ObservedObject var host: Host
  @State private var reset = false

  var body: some View {
    VStack(spacing: 4) {
      VStack(spacing: 1) {
        Text(Foundation.Host.current().localizedName ?? "Mac")
          .font(.system(size: 12, weight: .semibold)).lineLimit(2).truncationMode(.middle)
        Text(host.ip.isEmpty ? "Встроенный Tailscale" : "Tailscale · " + host.ip)
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack(spacing: 5) {
        Circle().fill(host.connected ? Color.green : host.active ? .white : .gray)
          .frame(width: 6, height: 6)
        Text(host.status).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
      }
      Divider()
      if !host.loginNote.isEmpty {
        Text(host.loginNote).font(.caption).foregroundStyle(.secondary)
      }
      if let login = host.login {
        Button("Войти в Tailscale") { NSWorkspace.shared.open(login) }.buttonStyle(.borderedProminent)
      }
      if let qr = host.qr {
          VStack(spacing: 6) {
            Image(nsImage: qr).interpolation(.none).padding(10).background(.white)
            Text("Этот код даёт доступ к Mac. Храни его в секрете.").font(.caption)
          }.frame(maxWidth: .infinity)
          if host.active { Button("Скрыть QR") { hideQR() } }
      }
      if !host.active && !host.ip.isEmpty {
        if reset {
          Text("Сменить ключ и отключить ранее привязанные телефоны?")
          HStack {
            Button("Отмена") { reset = false }
            Button("Сменить ключ", role: .destructive) {
              reset = false
              host.show(true)
            }
          }
        } else {
          HStack {
            Button(host.qr == nil ? "Показать QR" : "Скрыть QR") {
              if host.qr == nil { host.show() } else { hideQR() }
            }
            Button("Включить доступ") { host.start() }.buttonStyle(.borderedProminent)
          }
          Button("Сменить ключ…") { reset = true }.buttonStyle(.link)
        }
      }
      if host.active || host.automatic {
        Button(role: .destructive) {
          reset = false
          host.qr = nil
          host.disable()
        } label: {
          Text("Отключить доступ")
        }
        .buttonStyle(.borderedProminent).controlSize(.small).tint(.red)
        .font(.system(size: 11, weight: .medium))
      }
      Button {
        host.stop()
        NSApp.terminate(nil)
      } label: {
        Label("Завершить MacPilot", systemImage: "power")
          .labelStyle(.iconOnly).font(.system(size: 11, weight: .medium))
          .frame(width: 20, height: 20).contentShape(Rectangle())
      }
      .buttonStyle(.plain).foregroundStyle(.secondary)
      .help("Завершить MacPilot").keyboardShortcut("q")
    }
    .multilineTextAlignment(.center)
    .controlSize(.small)
    .padding(.horizontal, 10).padding(.top, 9).padding(.bottom, 4)
    .frame(width: host.qr != nil ? 264 : (host.active ? 204 : 244)).preferredColorScheme(.dark).tint(.gray)
    .onDisappear {
      reset = false
      hideQR()
    }
  }

  private func hideQR() {
    guard host.qr != nil else { return }
    host.qr = nil
    if !host.connected { host.status = host.active ? "Ожидаю iPhone" : "Доступ выключен" }
  }
}
