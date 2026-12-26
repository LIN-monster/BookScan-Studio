import CoreText
import ImageIO
import PDFKit

// macOS only. Each invocation owns a fresh sandbox. No camera roll or user library.
@main struct BatchStorage {
  static let fm = FileManager.default
  static func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let result = withUnsafeMutablePointer(to: &info) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
  }
  static func rss() -> Int {
    var result = rusage()
    getrusage(RUSAGE_SELF, &result)
    return result.ru_maxrss
  }
  static func bytes(_ dir: URL) throws -> Int {
    guard
      let paths = fm.enumerator(
        at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
    else { return 0 }
    var n = 0
    for case let url as URL in paths {
      let v = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      if v.isRegularFile == true { n += v.fileSize! }
    }
    return n
  }
  static func chart(_ id: Int) throws -> Data {
    let w = 1500
    let h = 2000
    let c = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.setFillColor(red: 0.98, green: 0.97, blue: 0.94, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let font = CTFontCreateWithName("Helvetica" as CFString, 42, nil)
    for j in 0..<10 {
      c.textPosition = CGPoint(x: 50, y: 1860 - j * 190)
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: "PDF \(id)   0123456789   \(j)",
          attributes: [.init(kCTFontAttributeName as String): font]))
      CTLineDraw(line, c)
      for k in 0..<6 {
        c.setStrokeColor(red: 0.1, green: CGFloat(k) / 8, blue: 0.65, alpha: 1)
        for x in 0..<200 {
          let y = Double(1830 - j * 190 - k * 17) + sin(Double(x + id + k) * 0.16) * 8
          let p = CGPoint(x: Double(55 + x * 7), y: y)
          if x == 0 { c.move(to: p) } else { c.addLine(to: p) }
        }
        c.strokePath()
      }
    }
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(
      dest, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.93] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw ScanError("chart") }
    return out as Data
  }
  static func main() async throws {
    let n = Int(CommandLine.arguments[1])!
    let spreads = CommandLine.arguments.contains("--spreads")
    let base = URL.temporaryDirectory.appending(path: "batch-\(UUID())")
    let root = base.appending(path: "Library")
    let outside = base.appending(path: "copy.pdf")
    defer { try? fm.removeItem(at: base) }
    let store = Store(root: root)
    let book = Book(title: "Batch", rtl: false)
    _ = try await store.load()
    print("n", n, "before", try bytes(root), "rss", rss())
    try await store.create(book)
    for i in 0..<n {
      let data = try autoreleasepool { try chart(i) }
      _ = try await store.save(data, book: book, split: spreads ? 0.5 : nil)
    }
    let entry = try await store.load()[0]
    print("saved", try bytes(root), "rss", rss())
    fflush(stdout)
    var files = [URL]()
    for search in [false, true] {
      // Sample the private work directory only. Account for the completed
      // file at rename even if the final flush falls between samples.
      let baseline = footprint()
      let meter = Task.detached { () -> (Int, UInt64) in
        var memory: UInt64 = 0
        var peak = 0
        while !Task.isCancelled {
          memory = max(memory, footprint())
          autoreleasepool {
            for path in (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
            where path.hasPrefix(".export-work.") {
              peak = max(peak, (try? bytes(root.appending(path: path))) ?? 0)
            }
          }
          try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return (peak, memory)
      }
      let start = Date()
      let url = try await Exporter.shared.pdf(
        entry, store: store, searchable: search, originals: true)
      let elapsed = Date().timeIntervalSince(start)
      meter.cancel()
      let (sampled, peak) = await meter.value
      try await Task.sleep(nanoseconds: 500_000_000)
      print(
        "footprint", baseline, peak, footprint(), "thermal",
        ProcessInfo.processInfo.thermalState.rawValue)
      let doc = PDFDocument(url: url)!
      precondition(doc.pageCount == n)
      if search { precondition(doc.page(at: n - 1)?.string?.contains("PDF") == true) }
      let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize!
      files.append(url)
      print("workPeak", max(length, sampled))
      print(
        "ocr", search, length, "per", length / n, "seconds", elapsed, "disk", try bytes(root),
        "rss", rss())
      fflush(stdout)
    }
    let reopened = Store(root: root)
    let fresh = try await reopened.load()[0]
    if spreads {
      for search in [false, true] {
        let split = try await Exporter.shared.pdf(
          fresh, store: reopened, searchable: search, originals: false)
        precondition(PDFDocument(url: split)?.pageCount == 2 * n)
        print("split", search, 2 * n)
      }
    }
    for i in [0, 1, 0, 1, 0, 1] {
      let repeatURL = try await Exporter.shared.pdf(
        fresh, store: reopened, searchable: i == 1, originals: true)
      precondition(repeatURL == files[i])
    }
    print("repeat", try bytes(root), "rss", rss())
    try fm.copyItem(at: files[0], to: outside)
    print("shareCopy", try bytes(root), "rss", rss())
    let task = Task {
      try await Exporter.shared.pdf(fresh, store: reopened, searchable: true, dpi: 200)
    }
    for _ in 0..<1000 {
      if try fm.contentsOfDirectory(atPath: root.path).contains(where: {
        $0.hasPrefix(".export-work.")
      }) {
        break
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    task.cancel()
    do {
      _ = try await task.value
      throw ScanError("cancel")
    } catch is CancellationError {}
    let scratch = try fm.contentsOfDirectory(atPath: root.path).filter {
      $0.hasPrefix(".export-work.")
    }
    precondition(scratch.isEmpty)
    print("cancel", try bytes(root), "scratch", scratch.count)
    try await reopened.permanentlyDelete(.book, from: fresh)
    print("delete", try bytes(root), "rss", rss())
    let after = try await Store(root: root).load()
    precondition(after.isEmpty && fm.fileExists(atPath: outside.path))
    print("restart", try bytes(root), "rss", rss())
  }
}
