import AVFoundation
import Network
import SwiftUI
import VisionKit

final class Client: ObservableObject {
  @Published var pair = Vault.load()
  @Published var picture: CGSize?
  var legacyImage: UIImage?
  let player = Player()
  let pointer = Pointer()
  var localPointer = false
  @Published var fps = 0
  @Published var quality =
    Quality(rawValue: UserDefaults.standard.string(forKey: "quality") ?? "") ?? .auto
  func select(_ q: Quality) {
    quality = q
    UserDefaults.standard.set(q.rawValue, forKey: "quality")
    send(Action(type: "video", x: 1, value: q.rawValue))
  }
  @Published var status = ""
  @Published var busy = false
  var pipe: Pipe?
  @Published var login: URL?
  var attempt = UUID()
  init() {
    #if targetEnvironment(simulator)
      if let raw = ProcessInfo.processInfo.environment["MACPILOT_TEST_PAIR"],
        let data = Data(base64Encoded: raw),
        let test = try? JSONDecoder().decode(Pair.self, from: data), test.host == "127.0.0.1",
        test.secret.count == 32
      {
        pair = test
      }
    #endif
  }
  func bind(_ str: String) {
    guard let p = try? JSONDecoder().decode(Pair.self, from: Data(str.utf8)), p.valid else {
      status = "Не удалось прочитать QR MacPilot"
      return
    }
    guard Vault.save(p) else {
      status = "Не удалось сохранить ключ"
      return
    }
    pair = p
    connect()
  }
  func connect() {
    guard let pair, pipe == nil, !busy else { return }
    busy = true
    login = nil
    route(pair)
  }
  func openStream(_ pair: Pair, host: NWEndpoint.Host, endpointPort: NWEndpoint.Port) {
    status = "Подключаюсь к Mac…"
    let s = Pipe(
      NWConnection(host: host, port: endpointPort, using: params(pair.secret)))
    pipe = s
    var peak = -1
    player.report = { [weak self] rate in
      self?.fps = rate
      #if DEBUG
        if let size = self?.picture, rate > peak {
          peak = rate
          try? "HEVC \(Int(size.width))x\(Int(size.height)) peak=\(peak)".write(
            to: URL.documentsDirectory.appending(path: "video-stage.txt"), atomically: true,
            encoding: .utf8)
        }
      #endif
    }
    player.failure = { [weak s] in s?.stop() }
    s.ready = { [weak self] in
      guard let self else { return }
      self.status = "Получаю экран…"
      self.send(Action(type: "video", x: 1, value: self.quality.rawValue))
    }
    s.received = { [weak self, weak s] data in
      guard let self else { return }
      if data.first == 0x7b, self.picture == nil,
        let start = try? JSONDecoder().decode(Action.self, from: data), start.type == "cursor"
      {
        self.localPointer = true
        self.pointer.sync(CGPoint(x: start.x, y: start.y))
        return
      }
      if data.first == 0x48 {
        guard let size = self.player.receive(data) else {
          s?.stop()
          return
        }
        if self.picture != size { self.picture = size }
      } else if let image = UIImage(data: data) {
        self.legacyImage = image
        self.picture = image.size
      } else {
        s?.stop()
        return
      }
      self.send(Action(type: "ack"))
    }
    s.ended = { [weak self] in
      _ = self?.pointer.release()
      self?.localPointer = false
      self?.player.stop()
      self?.fps = 0
      self?.pipe = nil
      self?.picture = nil
      self?.legacyImage = nil
      self?.busy = false
      self?.status = "Нет связи. Проверь Tailscale, ключ и доступ на Mac."
    }
    s.start(limit: 8 * 1024 * 1024)
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self, weak s] in
      if self?.picture == nil { s?.stop() }
    }
  }
  func stop() {
    attempt = UUID()
    busy = false
    pipe?.stop()
    status = ""
  }
  func send(_ a: Action) { if let d = try? JSONEncoder().encode(a) { pipe?.send(d) } }
}

struct Remote: View {
  @ObservedObject var client: Client
  @AppStorage("stickSensitivity") private var sensitivity = Pointer.defaultSensitivity
  @State private var adjusting = false
  @State var typing = false
  @State var shortcuts = false
  @State var draft = ""
  @FocusState var focus: Bool
  func commit() {
    if draft.isEmpty {
      client.send(Action(type: "key", value: "↩"))
      return
    }
    var chunk = ""
    for char in draft {
      if chunk.utf8.count + String(char).utf8.count > 512 {
        if !chunk.isEmpty { client.send(Action(type: "text", value: chunk)) }
        chunk = ""
      }
      chunk.append(char)
    }
    if !chunk.isEmpty { client.send(Action(type: "text", value: chunk)) }
    draft = ""
    focus = true
  }
  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 4) {
        if let picture = client.picture {
          CanvasView(
            size: picture, player: client.player, legacy: client.legacyImage,
            pointer: client.localPointer ? client.pointer : nil
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .allowsHitTesting(false)
          .overlay(alignment: .bottom) {
            if !typing {
              GameControls(
                sensitivity: sensitivity,
                pointer: client.pointer, aspect: picture.width / picture.height, send: client.send)
            }
          }
        }
        if typing {
          HStack {
            TextField("Текст на Mac", text: $draft).textFieldStyle(.roundedBorder).focused($focus)
              .onSubmit(commit).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button(action: commit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
          }.padding(.horizontal)
        }
        if shortcuts || typing {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack {
              ForEach(
                [
                  "↩", "⌫", "Esc", "⌘Tab", "⌘Space", "Tab", "⌘A", "⌘C", "⌘V", "⌘Z", "⌘T", "⌘W", "←",
                  "↑", "↓", "→", "⌃←", "⌃→", "⌃↑",
                ], id: \.self
              ) { k in
                Button(k) { client.send(Action(type: "key", value: k)) }.buttonStyle(.bordered)
                  .foregroundStyle(.white)
              }
            }
          }
          .frame(height: 44)
        }
      }
      VStack(spacing: 2) {
        Button(action: client.stop) {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            .frame(width: 48, height: 48)
        }.accessibilityLabel("Отключиться")
        Spacer(minLength: 0)
        if !typing {
          Menu {
            if let size = client.picture {
              Text(
                "\(Int(size.width)) × \(Int(size.height)) · \(client.legacyImage == nil ? "HEVC" : "JPEG")"
              )
            }
            ForEach(Quality.allCases, id: \.self) { q in
              Button {
                client.select(q)
              } label: {
                if client.quality == q {
                  Label(q.label, systemImage: "checkmark")
                } else {
                  Text(q.label)
                }
              }
            }
          } label: {
            VStack(spacing: 0) {
              Text(client.legacyImage == nil ? String(client.fps) : "JPEG").font(
                .system(size: 16, weight: .bold, design: .rounded)
              ).monospacedDigit()
              Text("FPS ▾").font(.system(size: 10, weight: .medium))
            }.frame(width: 48, height: 44)
          }.accessibilityLabel("Качество видео")
          Button {
            adjusting.toggle()
          } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 48, height: 48)
          }.accessibilityLabel("Чувствительность джойстика")
            .popover(isPresented: $adjusting, arrowEdge: .trailing) {
              VStack(alignment: .leading, spacing: 14) {
                HStack {
                  Text("Чувствительность").font(.headline)
                  Spacer()
                  Text("\(Int(sensitivity))%").font(.headline.monospacedDigit()).foregroundStyle(
                    .white)
                }
                Slider(value: $sensitivity, in: 10...150, step: 5)
                  .accessibilityLabel("Скорость курсора")
                HStack {
                  Text("Медленнее")
                  Spacer()
                  Text("Быстрее")
                }.font(.caption).foregroundStyle(.secondary)
                HStack {
                  Button("Сбросить") { sensitivity = Pointer.defaultSensitivity }
                  Spacer()
                  Button("Готово") { adjusting = false }.bold()
                }.font(.body)
              }.padding(20).frame(width: 310).presentationCompactAdaptation(.popover)
            }
          Spacer(minLength: 0)
        }
        Button {
          shortcuts.toggle()
        } label: {
          Image(systemName: "command").frame(width: 48, height: 48)
            .background(shortcuts ? Color.white.opacity(0.2) : Color.clear, in: Circle())
        }.accessibilityLabel("Сочетания клавиш")
        Button {
          typing.toggle()
          focus = typing
        } label: {
          Image(systemName: typing ? "keyboard.chevron.compact.down" : "keyboard")
            .frame(width: 48, height: 48)
        }.accessibilityLabel("Клавиатура")
      }.font(.title2).padding(.trailing, 4).padding(.vertical, 4)
    }
    .ignoresSafeArea(.container, edges: .vertical)
    .statusBarHidden()
    .persistentSystemOverlays(.hidden)
  }
}

struct Home: View {
  @StateObject var client = Client()
  @Environment(\.scenePhase) var phase
  @State var scan = false
  @State var help = false
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      if client.picture != nil {
        Remote(client: client)
      } else {
        LinearGradient(
          colors: [Color(white:0.16), .black], startPoint: .topLeading,
          endPoint: .bottomTrailing
        ).ignoresSafeArea()
        ScrollView {
          VStack(alignment: .leading, spacing: 22) {
            HStack {
              Text("MacPilot").font(.title2.bold())
              Spacer()
              Button {
                help = true
              } label: {
                Image(systemName: "questionmark.circle").font(.title2)
              }
            }
            VStack(spacing: 18) {
              Image(systemName: "macbook.and.iphone").font(.system(size: 72, weight: .light))
                .foregroundStyle(.white).padding(.top, 20)
              Text(client.pair?.host ?? "Подключи свой Mac").font(.title2.bold())
              Text(
                client.status.isEmpty
                  ? (client.pair == nil
                    ? "Для первой привязки понадобятся оба устройства."
                    : "Встроенный Tailscale") : client.status
              ).foregroundStyle(.secondary).multilineTextAlignment(.center)
              if client.busy {
                ProgressView()
                Button("Отменить", action: client.stop)
              } else {
                if let login = client.login {
                  Link(destination: login) {
                    Label("Войти в Tailscale", systemImage: "safari").frame(maxWidth: .infinity)
                  }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                }
                if client.pair != nil {
                  Button(action: client.connect) {
                    Text("Подключиться").bold().frame(maxWidth: .infinity)
                  }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                }
                Button {
                  AVCaptureDevice.requestAccess(for: .video) { ok in
                    DispatchQueue.main.async {
                      if ok && DataScannerViewController.isSupported
                        && DataScannerViewController.isAvailable
                      {
                        scan = true
                      } else {
                        client.status =
                          "Нужна камера с поддержкой сканирования QR. Проверь разрешения."
                      }
                    }
                  }
                } label: {
                  Label("Сканировать QR", systemImage: "qrcode.viewfinder").frame(
                    maxWidth: .infinity)
                }.buttonStyle(.bordered)
              }
            }.frame(maxWidth: .infinity).controlSize(.large).padding(24).background(
              .white.opacity(0.06), in: RoundedRectangle(cornerRadius: 28))
            if client.pair == nil {
              Text("Первая настройка").font(.headline)
              ForEach(
                Array(
                  [
                    "Включи Tailscale на Mac. На iPhone он уже встроен.",
                    "На Mac открой MacPilot и нажми «Показать QR».",
                    "Отсканируй код, включи доступ на Mac и войди в тот же аккаунт на iPhone.",
                  ].enumerated()), id: \.offset
              ) { i, t in
                HStack(alignment: .top, spacing: 14) {
                  Text("0" + String(i + 1)).monospacedDigit().foregroundStyle(.white)
                  Text(t)
                }
              }
            }
          }.frame(maxWidth: 510).padding(24).frame(maxWidth: .infinity)
        }
      }
    }.preferredColorScheme(.dark).tint(.white)
      .sheet(isPresented: $scan) {
        Scanner { str in
          scan = false
          client.bind(str)
        }
      }
      .sheet(isPresented: $help) {
        NavigationStack {
          List {
            ForEach(
              [
                "Картинка только для просмотра. Касания экрана вне кнопок не управляют Mac.",
                "Для точного наведения слегка отклони джойстик или коротко толкни его. Для дальнего движения удерживай у края.",
                "Для выделения зажми ЛКМ справа и веди джойстик слева. Отпусти ЛКМ в конце выделения.",
                "Дважды нажми ЛКМ или ПКМ для двойного клика соответствующей кнопкой.",
                "Удерживай стрелки справа для прокрутки. Отпусти, чтобы остановиться.",
                "Клавиатура — набери текст и нажми стрелку для отправки. Листай панель для сочетаний клавиш.",
              ], id: \.self
            ) { Text($0) }
          }.navigationTitle("Управление").toolbar { Button("Готово") { help = false } }
        }
      }
      .onChange(of: client.picture != nil) { _, connected in
        Orientation.update(remote: connected)
      }
      .onChange(of: phase) { _, p in
        if p == .background {
          client.stop()
        } else if p == .active && client.pair != nil && client.status.isEmpty {
          client.connect()
        }
      }
      .onAppear { if client.pair != nil { client.connect() } }
  }
}
@main struct MacPilotPhone: App {
  @UIApplicationDelegateAdaptor(Orientation.self) var orientation
  var body: some Scene { WindowGroup { Home() } }
}
