import SwiftUI
import VisionKit

struct Scanner: UIViewControllerRepresentable {
  let result: (String) -> Void
  final class Delegate: NSObject, DataScannerViewControllerDelegate {
    var result: ((String) -> Void)?
    func dataScanner(
      _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for item in addedItems {
        if case .barcode(let b) = item, let str = b.payloadStringValue {
          result?(str)
          result = nil
        }
      }
    }
    func dataScanner(
      _ dataScanner: DataScannerViewController,
      becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) { result?("") }
  }
  func makeCoordinator() -> Delegate {
    let d = Delegate()
    d.result = result
    return d
  }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let vc = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
    vc.delegate = context.coordinator
    DispatchQueue.main.async { do { try vc.startScanning() } catch { result("") } }
    return vc
  }
  func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
  static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Delegate) {
    vc.stopScanning()
  }
}
