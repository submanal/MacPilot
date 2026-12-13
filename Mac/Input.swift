import AppKit

final class Input {
  var bounds = CGRect.zero
  var held: CGPoint?
  private var heldCount: Int64 = 1
  func release() {
    if let p = held {
      mouse(.leftMouseUp, p, .left, heldCount)
      held = nil
    }
  }
  func mouse(
    _ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton = .left, _ count: Int64 = 1
  ) {
    let e = CGEvent(
      mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
    e?.setIntegerValueField(.mouseEventClickState, value: count)
    e?.post(tap: .cghidEventTap)
  }
  func apply(_ a: Action) {
    guard !bounds.isEmpty else { return }
    let p = CGPoint(
      x: bounds.minX + min(bounds.width - 1, bounds.width * max(0, a.x)),
      y: bounds.minY + min(bounds.height - 1, bounds.height * max(0, a.y)))
    switch a.type {
    case "tap", "double", "right":
      release()
      // Each tap sends exactly one down/up pair, including the second tap.
      let count: Int64 = a.value == "2" ? 2 : 1
      if count == 1 { mouse(.mouseMoved, p) }
      if a.type == "right" {
        mouse(.rightMouseDown, p, .right, count)
        mouse(.rightMouseUp, p, .right, count)
        return
      }
      mouse(.leftMouseDown, p, .left, count)
      mouse(.leftMouseUp, p, .left, count)
      if a.type == "double" {
        mouse(.leftMouseDown, p, .left, 2)
        mouse(.leftMouseUp, p, .left, 2)
      }
    case "down":
      release()
      held = p
      heldCount = a.value == "2" ? 2 : 1
      if heldCount == 1 { mouse(.mouseMoved, p) }
      mouse(.leftMouseDown, p, .left, heldCount)
    case "drag":
      if held != nil {
        held = p
        mouse(.leftMouseDragged, p, .left, heldCount)
      }
    case "up": release()
    case "move": mouse(.mouseMoved, p)
    case "scroll":
      func delta(_ d: Double) -> Int32 { Int32(max(-600, min(600, d))) }
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: delta(a.y),
        wheel2: delta(a.x), wheel3: 0)?.post(tap: .cghidEventTap)
    case "text":
      for scalar in a.value.unicodeScalars {
        let units = Array(String(scalar).utf16)
        for down in [true, false] {
          let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
          e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
          e?.post(tap: .cghidEventTap)
        }
      }
    case "key":
      let codes: [String: CGKeyCode] = [
        "↩": 36, "⌫": 51, "Esc": 53, "Tab": 48, "←": 123, "→": 124, "↓": 125, "↑": 126, "⌘C": 8,
        "⌘V": 9, "⌘A": 0, "⌘Z": 6, "⌘W": 13, "⌘T": 17, "⌘Tab": 48, "⌘Space": 49, "⌃←": 123,
        "⌃→": 124, "⌃↑": 126,
      ]
      guard let code = codes[a.value] else { return }
      for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        e?.flags =
          a.value.hasPrefix("⌘") ? .maskCommand : a.value.hasPrefix("⌃") ? .maskControl : []
        e?.post(tap: .cghidEventTap)
      }
    default: break
    }
  }
}
