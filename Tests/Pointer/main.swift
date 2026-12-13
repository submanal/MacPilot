import Foundation

let p = Pointer()
let dt = 1.0 / 60
let aspect = 1.54
precondition(p.advance(CGPoint(x: 0.05, y: 0), seconds: dt, aspect: aspect) == nil)
let partial = p.advance(CGPoint(x: 0.2, y: 0), seconds: dt, aspect: aspect)!
let full = p.advance(CGPoint(x: 1, y: 0), seconds: dt, aspect: aspect)!
precondition(partial.type == "move" && full.type == "move")
precondition(
  partial.x > 0.5 && abs((full.x - partial.x) - (partial.x - 0.5)) < 1e-10 && full.y == 0.5)
precondition(p.advance(.zero, seconds: dt, aspect: aspect) == nil)
for type in ["tap", "double", "right"] {
  let click = p.action(type)
  precondition(click.type == type && click.x == full.x && click.y == full.y)
}
for _ in 0..<120 { _ = p.advance(CGPoint(x: -1, y: 1), seconds: dt, aspect: aspect) }
precondition(p.point == CGPoint(x: 0, y: 1))
var wheel = WheelHold()
for up in [true, false] {
  let first = wheel.begin(up: up)
  precondition(first.type == "scroll" && (first.y > 0) == up)
  var count = 0
  for _ in 0..<60 {
    if let a = wheel.tick(dt) {
      precondition(a.type == "scroll" && (a.y > 0) == up)
      count += 1
    }
  }
  precondition(count > 40)
  wheel.stop()
  for _ in 0..<60 { precondition(wheel.tick(dt) == nil) }
}
print("PASS joystick motion, dead zone, stop, bounds, buttons and both scroll directions")
for button in ["tap", "right"] {
  let test = Pointer()
  precondition(test.click(button, now: 0).value.isEmpty)
  let second = test.click(button, now: 0.23)
  precondition(second.type == button && second.value == "2")
  precondition(test.click(button, now: 0.33).value.isEmpty)
  precondition(test.click(button, now: 0.8).value.isEmpty)
  _ = test.advance(CGPoint(x: 1, y: 0), seconds: dt, aspect: aspect)
  precondition(test.click(button, now: 0.9).value.isEmpty)
}
let mixed = Pointer()
_ = mixed.click("right", now: 0)
precondition(mixed.click("tap", now: 0.1).value.isEmpty)
let speeds = [10.0, 55, 100, 150].map {
  Pointer().advance(CGPoint(x: 1, y: 0), seconds: dt, aspect: aspect, sensitivity: $0)!.x - 0.5
}
precondition(
  abs(speeds[1] / speeds[2] - 0.55) < 0.00001 && speeds[0] < speeds[1] && speeds[3] > speeds[2])

for hz in [30, 60, 120] {
  for vector in [
    CGPoint(x: 0.1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: -0.6, y: 0.6),
  ] {
    let cursor = Pointer()
    for _ in 0..<(hz / 5) {
      let before = cursor.point
      let action = cursor.advance(vector, seconds: 1 / Double(hz), aspect: aspect)!
      let step = hypot(action.x - before.x, (action.y - before.y) / aspect)
      precondition(abs(step * Double(hz) - 1.295 * 0.55) < 1e-10)
    }
    let stopped = cursor.point
    precondition(
      cursor.advance(.zero, seconds: dt, aspect: aspect) == nil && stopped == cursor.point)
    let reverse = cursor.advance(CGPoint(x: -vector.x, y: -vector.y), seconds: dt, aspect: aspect)!
    precondition((reverse.x - stopped.x) * vector.x + (reverse.y - stopped.y) * vector.y < 0)
  }
}
print(
  "PASS constant speed at 30/60/120 Hz, diagonal, immediate reversal and stop, sensitivity and double clicks"
)
var heading = Heading()
let noisy = CGPoint(x: 1, y: 0.2)
let straight = heading.update(CGPoint(x: 0.2, y: 0), dt: dt)
precondition(straight.x == 1 && straight.y == 0)
let filtered = heading.update(noisy, dt: dt)
precondition(filtered.y > 0 && filtered.y < 0.15 && abs(hypot(filtered.x, filtered.y) - 1) < 1e-10)
precondition(heading.update(CGPoint(x: -1, y: 0), dt: dt).x == -1)
precondition(heading.update(.zero, dt: dt) == .zero)
let local = Pointer()
var draws = 0
local.onMove = { _ in draws += 1 }
local.sync(CGPoint(x: 0.2, y: 0.5))
for _ in 0..<120 {
  _ = local.advance(CGPoint(x: 1, y: 0), seconds: 1 / 120, aspect: aspect)
}
precondition(draws == 121 && abs(local.point.x - 0.91225) < 1e-9)
print(
  "PASS 120 local cursor updates without video, steady speed, direction smoothing, reversal and stop"
)
let drag = Pointer()
precondition(drag.press(now: 0)?.type == "down")
precondition(drag.press(now: 0.01) == nil)
let moving = drag.advance(CGPoint(x: 1, y: 0), seconds: dt, aspect: aspect)!
precondition(moving.type == "drag" && moving.x > 0.5)
precondition(drag.release()?.x == moving.x && drag.release() == nil)
precondition(drag.press(now: 0.1)?.value == "")
precondition(drag.release()?.type == "up" && drag.press(now: 0.3)?.value == "2")
print("PASS hold, drag, exact release, double-click preservation")
func travel(_ radius: Double, _ hz: Int, _ seconds: Double) -> Double {
  var response = StickResponse()
  let cursor = Pointer()
  cursor.sync(CGPoint(x: 0, y: 0.5))
  let dt = 1 / Double(hz)
  for _ in 0..<Int(Double(hz) * seconds) {
    let motion = response.update(CGPoint(x: radius, y: 0), dt: dt)
    _ = cursor.advance(motion.direction, seconds: dt, aspect: aspect, gain: motion.gain)
  }
  precondition(response.update(.zero, dt: dt).gain == 0)
  return cursor.point.x * 1512
}
for hz in [30, 60, 120] {
  let flick = travel(1, hz, 0.1)
  let fine = travel(0.25, hz, 0.1)
  let far = travel(1, hz, 1)
  print(hz, "Hz: 100ms flick", flick, "fine", fine, "1s hold", far)
  precondition(fine > 0 && fine < flick && flick < 10 && far > 750)
}
