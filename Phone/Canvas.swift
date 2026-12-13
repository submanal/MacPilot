import AVFoundation
import SwiftUI

struct CanvasView: UIViewRepresentable {
  let size: CGSize
  let player: Player
  let legacy: UIImage?
  let pointer: Pointer?
  func makeUIView(context: Context) -> Surface { Surface(pointer) }
  func updateUIView(_ view: Surface, context: Context) {
    view.videoSize = size
    view.picture.image = legacy
    if legacy == nil && player.layer.superlayer !== view.picture.layer {
      view.picture.layer.addSublayer(player.layer)
      view.videoLayer = player.layer
    }
    view.setNeedsLayout()
  }
}

final class Surface: UIView {
  let picture = UIImageView()
  var videoSize: CGSize?
  weak var videoLayer: AVSampleBufferDisplayLayer?
  private let arrow = CAShapeLayer()
  private let pointer: Pointer?
  init(_ pointer: Pointer?) {
    self.pointer = pointer
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    clipsToBounds = true
    addSubview(picture)
    guard let pointer else { return }
    let path = UIBezierPath()
    path.move(to: .zero)
    for (x, y) in [(0, 18), (4.5, 13.5), (8, 21), (11.5, 19.5), (8, 12), (15, 12)]
      as [(CGFloat, CGFloat)]
    {
      path.addLine(to: CGPoint(x: x, y: y))
    }
    path.close()
    arrow.path = path.cgPath
    arrow.fillColor = UIColor.black.cgColor
    arrow.strokeColor = UIColor.white.cgColor
    arrow.lineWidth = 1.3
    arrow.lineJoin = .round
    arrow.contentsScale = traitCollection.displayScale
    layer.addSublayer(arrow)
    pointer.onMove = { [weak self] point in self?.place(point) }
  }
  private func place(_ point: CGPoint) {
    let frame = picture.frame
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    arrow.position = CGPoint(
      x: frame.minX + point.x * frame.width, y: frame.minY + point.y * frame.height)
    CATransaction.commit()
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    guard let size = videoSize else { return }
    let k = min(bounds.width / size.width, bounds.height / size.height)
    let w = size.width * k
    let h = size.height * k
    picture.frame = CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    videoLayer?.frame = picture.bounds
    if let pointer { place(pointer.point) }
    CATransaction.commit()
  }
}
