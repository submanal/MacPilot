import UIKit

@MainActor
final class Orientation: NSObject, UIApplicationDelegate {
  static var allowed: UIInterfaceOrientationMask = .portrait

  func application(
    _ application: UIApplication,
    supportedInterfaceOrientationsFor window: UIWindow?
  ) -> UIInterfaceOrientationMask {
    Self.allowed
  }

  static func update(remote: Bool) {
    allowed = remote ? .landscape : .portrait
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      for window in scene.windows {
        window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
      }
      scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowed)) { error in
        print("Orientation: \(error.localizedDescription)")
      }
    }
  }
}
