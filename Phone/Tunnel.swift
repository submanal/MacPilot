import Foundation
import Network

extension Client {
  func route(_ pair: Pair) {
    #if targetEnvironment(simulator)
      openStream(pair, host: NWEndpoint.Host(pair.host), endpointPort: pair.host == "127.0.0.1" ? 45982 : port)
    #else
      let request = UUID()
      attempt = request
      status = "Подключаю встроенный Tailscale…"
      Task { @MainActor [weak self] in
        for _ in 0..<25 {
          guard self?.attempt == request else { return }
          let value = await Task.detached(priority: .userInitiated) {
            let directory = URL.applicationSupportDirectory.appending(
              path: "PrivateNetwork", directoryHint: .isDirectory)
            do {
              try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [
                  .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
                ])
              var resource = URLResourceValues()
              resource.isExcludedFromBackup = true
              var location = directory
              try location.setResourceValues(resource)
            } catch { return "storage" }
            guard let reply = MacPilotRoute(directory.path, pair.host) else { return "start" }
            defer { free(reply) }
            return String(cString: reply)
          }.value
          guard let self, self.attempt == request else { return }
          #if DEBUG
            let known = [
              "wait", "invalid", "approval", "offline", "start", "status", "storage", "listen",
            ]
            let stage =
              known.contains(value)
              ? value : (UInt16(value) != nil ? "transport-ready" : "login-required")
            try? stage.write(
              to: URL.documentsDirectory.appending(path: "connection-stage.txt"), atomically: true,
              encoding: .utf8)
          #endif
          if value == "wait" {
            try? await Task.sleep(for: .seconds(1))
            continue
          }
          if let p = UInt16(value), let endpoint = NWEndpoint.Port(rawValue: p) {
            self.login = nil
            self.openStream(pair, host: "127.0.0.1", endpointPort: endpoint)
            return
          }
          self.busy = false
          if let url = URL(string: value), url.scheme == "https", url.host == "login.tailscale.com",
            url.user == nil
          {
            self.login = url
            self.status =
              "Войди через браузер в аккаунт Tailscale своего Mac. Подтверди добавление macpilot-iphone и вернись сюда."
          } else if value == "approval" {
            self.status = "Добавление iPhone ожидает одобрения в Tailscale."
          } else if value == "offline" {
            self.status = "Mac недоступен. Проверь аккаунт, Tailscale и «Включить доступ» на Mac."
          } else {
            self.status = "Сбой встроенной сети. Проверь интернет и повтори."
          }
          return
        }
        if self?.attempt == request {
          self?.busy = false
          self?.status = "Нет ответа от Tailscale. Проверь интернет и повтори."
        }
      }
    #endif
  }
}
