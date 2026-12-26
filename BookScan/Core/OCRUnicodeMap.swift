import Foundation
import zlib

// Quartz can map a shared glyph to a Kangxi radical (e.g. U+2F54) instead of the
// ideograph supplied to Core Text. Only disambiguate when the input is unambiguous.
struct OCRUnicodeMap {
  private static let aliases: [UInt32: UInt32] = {
    var map = [UInt32: UInt32]()
    for value: UInt32 in 0x2F00...0x2FD5 {
      guard let scalar = Unicode.Scalar(value) else { continue }
      let normalized = String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars
      if normalized.count == 1, let first = normalized.first, first != scalar {
        map[value] = first.value
      }
    }
    return map
  }()
  private static let relevant = Set(aliases.keys).union(aliases.values)
  private var input = Set<UInt32>()

  mutating func record(_ text: String) {
    for scalar in text.unicodeScalars where Self.relevant.contains(scalar.value) {
      input.insert(scalar.value)
    }
  }

  var replacements: [String: String] {
    var result = [String: String]()
    for (radical, han) in Self.aliases where input.contains(han) && !input.contains(radical) {
      result[String(radical, radix: 16)] = String(han, radix: 16)
    }
    return result
  }

  // iOS Type1 font dictionaries may list hundreds of glyphs before /ToUnicode.
  static func reference(in body: Data) -> Int? {
    guard body.starts(with: "<< /Type /Font ".utf8),
      let ref = body.range(of: Data("/ToUnicode ".utf8))
    else { return nil }
    let fields = String(decoding: body[ref.upperBound...].prefix(32), as: UTF8.self)
      .split(whereSeparator: { $0.isWhitespace })
    guard fields.count >= 3, fields[1] == "0", fields[2] == "R" else { return nil }
    return Int(fields[0])
  }

  // Only for /ToUnicode streams referenced by our own newly produced Quartz font objects.
  // Unknown CMap syntax is kept intact. Never rewrite arbitrary streams or normalize OCR text.
  static func corrected(_ text: String, using replacements: [String: String]) -> String? {
    guard text.contains("begincmap"), text.contains("endcmap") else { return nil }
    var lines = text.components(separatedBy: "\n")
    var inRanges = false
    var changed = false
    for i in lines.indices {
      let line = lines[i]
      if line.hasSuffix(" beginbfrange") {
        inRanges = true
        continue
      }
      if line == "endbfrange" {
        inRanges = false
        continue
      }
      guard inRanges, line.hasPrefix("<"), line.hasSuffix(">") else { continue }
      let parts = line.dropFirst().dropLast().components(separatedBy: "><")
      guard parts.count == 3, parts[0] == parts[1], [2, 4].contains(parts[0].utf8.count),
        UInt16(parts[0], radix: 16) != nil, let value = replacements[parts[2].lowercased()]
      else { continue }
      lines[i] = String(line.dropLast(5)) + value + ">"
      changed = true
    }
    return changed ? lines.joined(separator: "\n") : nil
  }

  static func repair(_ body: Data, using replacements: [String: String]) throws -> Data? {
    guard let delimiter = body.range(of: Data("\nstream\n".utf8)) else { return nil }
    let header = String(decoding: body[..<delimiter.lowerBound], as: UTF8.self)
    let fields = header.split(whereSeparator: { $0.isWhitespace })
    guard fields.count == 6, fields[0] == "<<", fields[1] == "/Length",
      let length = Int(fields[2]), length > 0, fields[3] == "/Filter",
      fields[4] == "/FlateDecode", fields[5] == ">>"
    else { return nil }
    let stream = body[delimiter.upperBound...]
    let invalid = ScanError("PDF 文字映射校验失败，未发布文件")
    guard length <= stream.count, stream.dropFirst(length).starts(with: "\nendstream".utf8)
    else { throw invalid }
    // A 16-page Quartz subset is normally only a few KiB. Bound the decompression buffer.
    var buffer = [UInt8](repeating: 0, count: 2 * 1024 * 1024)
    var size = uLongf(buffer.count)
    let status = stream.prefix(length).withUnsafeBytes { bytes in
      uncompress(&buffer, &size, bytes.bindMemory(to: Bytef.self).baseAddress, uLong(length))
    }
    guard status == Z_OK else { throw invalid }
    guard let text = String(bytes: buffer.prefix(Int(size)), encoding: .ascii),
      let mapped = corrected(text, using: replacements)
    else { return nil }
    let source = Array(mapped.utf8)
    var compressedSize = compressBound(uLong(source.count))
    var compressed = [UInt8](repeating: 0, count: Int(compressedSize))
    guard compress(&compressed, &compressedSize, source, uLong(source.count)) == Z_OK
    else { throw invalid }
    var result = Data("<< /Length \(compressedSize) /Filter /FlateDecode >>\nstream\n".utf8)
    result.append(contentsOf: compressed.prefix(Int(compressedSize)))
    result.append(stream.dropFirst(length))
    return result
  }
}
