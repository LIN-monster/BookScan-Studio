#if targetEnvironment(simulator)
  import SwiftUI

  enum SimulatorFixture {
    static let delayedCapture = ProcessInfo.processInfo.arguments.contains("-delayedCapture")
    @MainActor static func captureData() -> Data {
      if ProcessInfo.processInfo.arguments.contains("-invalidCapture") { return Data() }
      return UIGraphicsImageRenderer(size: CGSize(width: 160, height: 240)).pngData { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 240))
      }
    }
    static func populate(_ book: Book) async throws {
      let args = ProcessInfo.processInfo.arguments
      let numbered = args.contains("-numberedSpreads")
      guard numbered || args.contains("-syntheticSpread") else { return }
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let bounds = CGRect(x: 0, y: 0, width: 1200, height: 700)
      let count = numbered ? (args.contains("-longFixture") ? 24 : 2) : 1
      for n in 1...count {
        let data = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
          UIColor.white.setFill()
          context.fill(bounds)
          if numbered {
            for side in 0...1 {
              let text = "BookScan Test\n\(side == 0 ? "LEFT" : "RIGHT") \(n)"
              (text as NSString).draw(
                at: CGPoint(x: 60 + 600 * side, y: 170),
                withAttributes: [
                  .font: UIFont.systemFont(ofSize: 60), .foregroundColor: UIColor.black,
                ])
            }
          }
        }
        _ = try await Store.shared.save(data, book: book, split: 0.5)
      }
      if args.contains("-unfinishedRequest") {
        try await Store.shared.beginCapture(book.id, request: UUID())
      }
    }
  }
#endif
