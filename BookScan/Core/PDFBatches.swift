import Foundation

// Only accepts classic xref files made by our own fresh, unencrypted Quartz contexts.
// Do not feed this writer imported PDFs. Image, font program and page drawing streams stay opaque.
// One small page tree per batch keeps Quartz's image cache independent of book length.
final class PDFBatches {
  static let limit = 16
  private let out: FileHandle
  private var offsets: [UInt64] = [0, 0, 0]
  private var roots = [Int]()
  private let invalid = ScanError("系统生成的 PDF 分段格式异常，未发布文件")
  private let ref = try! NSRegularExpression(pattern: #"(?<![\w./])(\d+)\s+0\s+R\b"#)
  init(_ url: URL) throws {
    try Data("%PDF-1.7\n%âãÏÓ\n".utf8).write(to: url, options: .withoutOverwriting)
    out = try FileHandle(forWritingTo: url)
    try out.seekToEnd()
  }
  private func write(_ text: String) throws { try out.write(contentsOf: Data(text.utf8)) }
  private func begin(_ id: Int) throws {
    offsets[id] = try out.offset()
    try write("\(id) 0 obj\n")
  }
  func append(_ part: URL, replacements: [String: String] = [:]) throws {
    let bytes = try Data(contentsOf: part, options: .alwaysMapped)
    let tail = String(decoding: bytes.suffix(256), as: UTF8.self).split(whereSeparator: {
      $0.isWhitespace
    })
    guard tail.count >= 3, tail.last == "%%EOF", tail[tail.count - 3] == "startxref",
      let xref = Int(tail[tail.count - 2]), xref > 0, xref < bytes.count
    else { throw invalid }
    let rows = String(decoding: bytes[xref...], as: UTF8.self).split(separator: "\n")
    guard rows.count > 3, rows[0] == "xref", rows[1].hasPrefix("0 "),
      let count = Int(rows[1].dropFirst(2)), count > 2, count < rows.count - 2,
      rows[2 + count] == "trailer"
    else { throw invalid }
    var objects = [(offset: Int, id: Int)]()
    var ids = [Int: Int]()
    for id in 1..<count {
      let row = rows[id + 2]
      guard row.count >= 18, let offset = Int(row.prefix(10)), offset >= 0, offset < xref else {
        throw invalid
      }
      if offset == 0 { continue }  // empty slots from Quartz font subsetting
      guard row.dropFirst(10).hasPrefix(" 00000 n") else { throw invalid }
      objects.append((offset, id))
      ids[id] = offsets.count
      offsets.append(0)
    }
    objects.sort { $0.offset < $1.offset }
    var maps = Set<Int>()
    if !replacements.isEmpty {
      for (i, object) in objects.enumerated() {
        let start = object.offset + "\(object.id) 0 obj\n".utf8.count
        let end = i + 1 < objects.count ? objects[i + 1].offset : xref
        guard start < end, let map = OCRUnicodeMap.reference(in: bytes[start..<end]) else {
          continue
        }
        maps.insert(map)
      }
    }
    let before = roots.count
    for (i, obj) in objects.enumerated() {
      try Task.checkCancellation()
      let end = i + 1 < objects.count ? objects[i + 1].offset : xref
      let prefix = Data("\(obj.id) 0 obj\n".utf8)
      guard end > obj.offset, bytes[obj.offset..<end].starts(with: prefix), let id = ids[obj.id]
      else { throw invalid }
      let body = bytes[obj.offset + prefix.count..<end]
      if maps.contains(obj.id), let fixed = try OCRUnicodeMap.repair(body, using: replacements) {
        try begin(id)
        try out.write(contentsOf: fixed)
        continue
      }
      let stream = body.range(of: Data("\nstream\n".utf8))?.lowerBound ?? end
      // PDF literal strings can contain arbitrary bytes, e.g. UTF-16 producer names.
      // Map one byte to one code unit and restore each byte after renumbering.
      let header = String(decoding: body[..<stream].map(UInt16.init), as: UTF16.self)
      var updated = header
      // Do not rewrite references inside PDF strings. Quartz puts the actual text in streams.
      let matches = ref.matches(in: header, range: NSRange(header.startIndex..., in: header))
      // CID font dictionaries mix indirect widths with literal registry names.
      // Accept only the simple strings from Quartz, never arbitrary PDF syntax.
      if !matches.isEmpty && header.contains("(") {
        let stripped = header.replacingOccurrences(
          of: #"\([A-Za-z0-9_-]+\)"#, with: "", options: .regularExpression)
        guard !stripped.contains("("), !stripped.contains(")") else { throw invalid }
      }
      for match in matches.reversed() {
        guard let group = Range(match.range(at: 1), in: header), let source = Int(header[group]),
          let dest = ids[source], let range = Range(match.range(at: 1), in: updated)
        else { throw invalid }
        updated.replaceSubrange(range, with: String(dest))
      }
      if header.hasPrefix("<< /Type /Pages "), !header.contains("/Parent") {
        roots.append(id)
        updated = "<< /Parent 2 0 R " + updated.dropFirst(3)
      }
      try begin(id)
      try out.write(contentsOf: Data(updated.utf16.map { UInt8($0) }))
      if stream < end { try out.write(contentsOf: body[stream...]) }
    }
    guard roots.count == before + 1 else { throw invalid }
  }
  func finish(pages: Int) throws {
    try begin(1)
    try write("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
    try begin(2)
    let kids = roots.map { "\($0) 0 R" }.joined(separator: " ")
    try write("<< /Type /Pages /Count \(pages) /Kids [ \(kids) ] >>\nendobj\n")
    let xref = try out.offset()
    guard xref < 10_000_000_000 else { throw invalid }
    var table = "xref\n0 \(offsets.count)\n0000000000 65535 f \n"
    for offset in offsets.dropFirst() {
      guard offset > 0 else { throw invalid }
      table += String(format: "%010llu 00000 n \n", offset)
    }
    try write(
      table + "trailer\n<< /Root 1 0 R /Size \(offsets.count) >>\nstartxref\n\(xref)\n%%EOF\n")
    try out.synchronize()
    try out.close()
  }
}
