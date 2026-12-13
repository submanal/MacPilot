import CoreGraphics
import Foundation

final class Pointer {
  private(set) var point = CGPoint(x: 0.5, y: 0.5)
  private(set) var holding = false
  func press(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Action? {
    guard !holding else { return nil }
    holding = true
    return click("down", now: now)
  }
  func release() -> Action? {
    guard holding else { return nil }
    holding = false
    return action("up")
  }
  var onMove: ((CGPoint) -> Void)?
  func sync(_ p: CGPoint) {
    previous = nil
    point = CGPoint(x: max(0, min(p.x, 1)), y: max(0, min(p.y, 1)))
    onMove?(point)
  }
  static let defaultSensitivity = 55.0
  private var previous: (button: String, time: TimeInterval)?
  func click(_ button: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Action {
    var event = action(button)
    if let previous, previous.button == button, (0...0.36).contains(now - previous.time) {
      event.value = "2"
      self.previous = nil
    } else {
      previous = (button, now)
    }
    return event
  }
  func action(_ type: String) -> Action { Action(type: type, x: point.x, y: point.y) }

  // Integrate the filtered direction and speed in display coordinates.
  func advance(
    _ stick: CGPoint, seconds: Double, aspect: Double,
    sensitivity: Double = Pointer.defaultSensitivity, gain: Double = 1
  ) -> Action? {
    let length = hypot(stick.x, stick.y)
    guard length > 0.09, seconds > 0, aspect > 0, gain > 0 else { return nil }
    let scale = min(150, max(10, sensitivity)) / 100
    let distance = 1.295 * scale * gain * min(seconds, 0.05) / length
    let next = CGPoint(
      x: min(1, max(0, point.x + stick.x * distance)),
      y: min(1, max(0, point.y + stick.y * distance * aspect)))
    guard point != next else { return nil }
    sync(next)
    return action(holding ? "drag" : "move")
  }
}

struct WheelHold {
  private var direction = 0.0
  private var elapsed = 0.0
  private var remainder = 0.0
  mutating func begin(up: Bool) -> Action {
    elapsed = 0
    remainder = 0
    direction = up ? 1 : -1
    return Action(type: "scroll", y: 40 * direction)
  }
  mutating func stop() { direction = 0 }
  mutating func tick(_ seconds: Double) -> Action? {
    guard direction != 0, seconds > 0 else { return nil }
    let dt = min(seconds, 0.05)
    elapsed += dt
    guard elapsed >= 0.18 else { return nil }
    remainder += dt * min(1100, 380 + elapsed * 420)
    let pixels = floor(remainder)
    remainder -= pixels
    return pixels > 0 ? Action(type: "scroll", y: direction * pixels) : nil
  }
}

// Filter small changes of heading only. Magnitude is always one while moving.
struct Heading {
  private var previous = CGPoint.zero
  mutating func update(_ input: CGPoint, dt: Double) -> CGPoint {
    let magnitude = hypot(input.x, input.y)
    guard magnitude > 0.09 else {
      previous = .zero
      return .zero
    }
    let unit = CGPoint(x: input.x / magnitude, y: input.y / magnitude)
    if previous.x * unit.x + previous.y * unit.y < 0.7 {
      previous = unit
    } else {
      let weight = 1 - exp(-max(0, dt) / 0.026)
      let x = previous.x + (unit.x - previous.x) * weight
      let y = previous.y + (unit.y - previous.y) * weight
      let length = hypot(x, y)
      previous = CGPoint(x: x / length, y: y / length)
    }
    return previous
  }
}

// A sharp outward flick gets a short precision window. Holding the stick
// restores travel speed smoothly. Returning to center never coasts.
struct StickResponse {
  private var heading = Heading()
  private var lastRadius = 0.0
  private var speed = 0.0
  private var flickAge = 1.0
  private var lastDirection = CGPoint.zero
  mutating func update(_ stick: CGPoint, dt: Double) -> (direction: CGPoint, gain: Double) {
    let radius = min(1, hypot(stick.x, stick.y))
    guard radius > 0.09, dt > 0 else {
      self = StickResponse()
      return (.zero, 0)
    }
    let direction = heading.update(stick, dt: dt)
    let turn = lastDirection.x * direction.x + lastDirection.y * direction.y
    if (radius - lastRadius) / dt > 6 && radius - lastRadius > 0.045 || turn < 0 {
      flickAge = 0
      if turn < 0 { speed = 0 }
    }
    lastDirection = direction
    lastRadius = radius
    let x = (radius - 0.09) / 0.91
    let target = 0.15 * x + 0.85 * x * x
    let t = min(1, max(0, (flickAge + dt / 2 - 0.09) / 0.18))
    let blend = t * t * (3 - 2 * t)
    let limited = min(target, 0.10) + max(0, target - 0.10) * blend
    let tau = limited > speed ? 0.042 : 0.018
    speed += (limited - speed) * (1 - exp(-dt / tau))
    flickAge += dt
    return (direction, speed)
  }
}
