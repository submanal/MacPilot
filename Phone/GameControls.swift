import SwiftUI
import UIKit

struct GameControls: View {
  let sensitivity: Double
  let pointer: Pointer
  let aspect: Double
  let send: (Action) -> Void
  var body: some View {
    HStack(alignment: .bottom, spacing: 14) {
      RepeatingInput(
        kind: .stick, pointer: pointer, aspect: aspect, send: send, sensitivity: sensitivity
      )
      .frame(width: 142, height: 142)
      Spacer(minLength: 0)
      VStack(spacing: 10) {
        Button {
          if !pointer.holding { send(pointer.click("right")) }
        } label: {
          Text("ПКМ").font(.system(size: 16, weight: .bold, design: .rounded))
            .frame(width: 76, height: 54).foregroundStyle(.white)
            .background(.black, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white, lineWidth: 1.6))
        }.buttonStyle(.plain)
        RepeatingInput(kind: .left, pointer: pointer, aspect: aspect, send: send)
          .frame(width: 76, height: 70)
      }
      VStack(spacing: 10) {
        ForEach([true, false], id: \.self) { up in
          RepeatingInput(kind: up ? .up : .down, pointer: pointer, aspect: aspect, send: send)
            .frame(width: 62, height: 62)
        }
      }
    }.compositingGroup().opacity(0.5).padding(.horizontal, 18).padding(.bottom, 22)
  }
}

private struct RepeatingInput: UIViewRepresentable {
  enum Kind { case stick, up, down, left }
  let kind: Kind
  let pointer: Pointer
  let aspect: Double
  let send: (Action) -> Void
  var sensitivity = Pointer.defaultSensitivity
  func makeUIView(context: Context) -> PadControl { PadControl(kind, pointer, send) }
  func updateUIView(_ control: PadControl, context: Context) {
    control.aspect = aspect
    control.sensitivity = sensitivity
  }
  static func dismantleUIView(_ control: PadControl, coordinator: ()) { control.reset() }
}

private final class PadControl: UIControl {
  let kind: RepeatingInput.Kind
  let pointer: Pointer
  let send: (Action) -> Void
  var aspect = 1.0
  var sensitivity = Pointer.defaultSensitivity
  private var link: CADisplayLink?
  private var last = 0.0
  private var wheel = WheelHold()
  private var stick = CGPoint.zero
  private var response = StickResponse()
  private var origin = CGPoint.zero
  private let knob = UIView()
  private let icon = UIImageView()
  private let label = UILabel()
  private var radius: CGFloat { max(1, (bounds.width - 54) / 2) }
  init(_ kind: RepeatingInput.Kind, _ pointer: Pointer, _ send: @escaping (Action) -> Void) {
    self.kind = kind
    self.pointer = pointer
    self.send = send
    super.init(frame: .zero)
    backgroundColor = .black
    layer.borderColor = UIColor.white.cgColor
    layer.borderWidth = 2
    if kind == .left {
      backgroundColor = .lightGray
      label.text = "ЛКМ"
      label.font = .systemFont(ofSize: 17, weight: .bold)
      label.textColor = .black
      label.textAlignment = .center
      addSubview(label)
      accessibilityLabel = "Левая кнопка мыши"
    } else if kind == .stick {
      knob.backgroundColor = .lightGray
      knob.layer.cornerRadius = 25
      knob.layer.borderWidth = 2
      knob.layer.borderColor = UIColor.white.cgColor
      knob.isUserInteractionEnabled = false
      addSubview(knob)
      accessibilityLabel = "Джойстик курсора"
    } else {
      let symbol = kind == .up ? "chevron.up" : "chevron.down"
      icon.image = UIImage(
        systemName: symbol,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .bold))
      icon.tintColor = .white
      icon.contentMode = .center
      addSubview(icon)
      accessibilityLabel = kind == .up ? "Прокрутить вверх" : "Прокрутить вниз"
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(reset), name: UIApplication.willResignActiveNotification,
      object: nil)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    layer.cornerRadius = kind == .left ? 18 : bounds.width / 2
    label.frame = bounds
    icon.frame = bounds
    knob.bounds = CGRect(x: 0, y: 0, width: 50, height: 50)
    updateKnob()
  }
  override func point(inside p: CGPoint, with event: UIEvent?) -> Bool {
    if kind == .left { return bounds.contains(p) }
    return hypot(p.x - bounds.midX, p.y - bounds.midY) <= bounds.width / 2
  }
  private func updateKnob() {
    knob.center = CGPoint(x: bounds.midX + stick.x * radius, y: bounds.midY + stick.y * radius)
  }
  private func steer(_ touch: UITouch) {
    let p = touch.location(in: self)
    let x = p.x - origin.x
    let y = p.y - origin.y
    let length = max(radius, hypot(x, y))
    stick = CGPoint(x: x / length, y: y / length)
    updateKnob()
  }
  override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    if kind == .left {
      guard let down = pointer.press() else { return false }
      backgroundColor = .white
      label.text = "Зажато"
      send(down)
      return true
    }
    reset()
    if kind == .stick {
      let start = touch.location(in: self)
      let center = CGPoint(x: bounds.midX, y: bounds.midY)
      origin = hypot(start.x - center.x, start.y - center.y) <= 25 ? start : center
      steer(touch)
    } else {
      guard !pointer.holding else { return false }
      backgroundColor = .darkGray
      send(pointer.action("move"))
      send(wheel.begin(up: kind == .up))
    }
    last = 0
    let timer = CADisplayLink(target: self, selector: #selector(step))
    timer.preferredFrameRateRange =
      kind == .stick
      ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    timer.add(to: .main, forMode: .common)
    link = timer
    return true
  }
  @objc private func step() {
    guard let link else { return }
    let now = link.targetTimestamp
    let interval = max(1.0 / 120, now - link.timestamp)
    let delta = last == 0 ? interval : min(now - last, interval * 1.5)
    last = now
    if kind == .stick {
      let motion = response.update(stick, dt: delta)
      if let action = pointer.advance(
        motion.direction, seconds: delta, aspect: aspect,
        sensitivity: sensitivity, gain: motion.gain)
      {
        send(action)
      }
    } else if let action = wheel.tick(delta) {
      send(action)
    }
  }
  override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    if kind == .left { return pointer.holding }
    guard link != nil else { return false }
    if kind == .stick {
      steer(touch)
    } else if !point(inside: touch.location(in: self), with: event) {
      reset()
      return false
    }
    return true
  }
  override func endTracking(_ touch: UITouch?, with event: UIEvent?) { reset() }
  override func cancelTracking(with event: UIEvent?) { reset() }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { reset() }
  }
  @objc func reset() {
    if kind == .left {
      if let up = pointer.release() { send(up) }
      backgroundColor = .lightGray
      label.text = "ЛКМ"
      return
    }
    link?.invalidate()
    link = nil
    wheel.stop()
    response = StickResponse()
    stick = .zero
    updateKnob()
    backgroundColor = .black
  }
}
