import CryptoKit
import Foundation

private struct Manifest: Codable {
  let book: Book
  let shots: [Shot]
  var reference: Data?
}

extension Store {
  // BSS1: length-prefixed JSON, manifest SHA256, then one length-prefixed original per record.
  func backup(_ entry: LibraryEntry) throws -> URL {
    try validate(entry)
    let base = folder(entry.id).appending(path: "Exports/\(UUID())")
    let final = base.appendingPathExtension("bookscan")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let json = try encoder.encode(
      Manifest(book: entry.book, shots: entry.shots, reference: entry.lastSignature?.data))
    try Task.checkCancellation()
    // Check before creating a second archive. A full book can exceed the remaining volume.
    for existing in try exports(for: entry.id) where !existing.isPDF {
      try Task.checkCancellation()
      if (try? matchesArchive(existing.url, manifest: json, shots: entry.shots)) == true {
        try Task.checkCancellation()
        return base.deletingLastPathComponent().appending(path: existing.url.lastPathComponent)
      }
    }
    let work = try ExportWork.start(root)
    defer { try? FileManager.default.removeItem(at: work) }
    let tmp = work.appending(path: "backup.partial")
    try Data("BSS1".utf8).write(to: tmp, options: .withoutOverwriting)
    let handle = try FileHandle(forWritingTo: tmp)
    try handle.seekToEnd()
    func append(_ data: Data, limit: Int) throws {
      guard data.count > 0, data.count <= limit else { throw ScanError("超出当前备份格式限制") }
      try ExportWork.space(work, needed: data.count)
      var n = UInt32(data.count).bigEndian
      try handle.write(contentsOf: withUnsafeBytes(of: &n) { Data($0) })
      try handle.write(contentsOf: data)
    }
    try append(json, limit: 16_000_000)
    try handle.write(contentsOf: Data(SHA256.hash(data: json)))
    for s in entry.shots {
      try Task.checkCancellation()
      try autoreleasepool { try append(Self.checked(original(s), s), limit: 256_000_000) }
    }
    try handle.synchronize()
    try handle.close()
    try Task.checkCancellation()
    try FileManager.default.moveItem(at: tmp, to: final)
    return final
  }

  // A matching manifest alone is insufficient. Verify every length, digest, and EOF
  // without storing the whole archive, or accepting an unchecked file from history.
  private func matchesArchive(_ url: URL, manifest: Data, shots: [Shot]) throws -> Bool {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    func length() throws -> Int {
      guard let raw = try handle.read(upToCount: 4), raw.count == 4 else { return -1 }
      return raw.reduce(0) { $0 * 256 + Int($1) }
    }
    guard try handle.read(upToCount: 4) == Data("BSS1".utf8),
      try length() == manifest.count,
      try handle.read(upToCount: manifest.count) == manifest,
      try handle.read(upToCount: 32) == Data(SHA256.hash(data: manifest))
    else { return false }
    for shot in shots {
      try Task.checkCancellation()
      let n = try length()
      guard (1...256_000_000).contains(n),
        try ExportWork.digest(handle, length: n) == shot.digest,
        try ExportWork.digest(original(shot)) == shot.digest
      else { return false }
    }
    return try handle.read(upToCount: 1)?.isEmpty != false
  }

  func restore(_ file: URL) async throws {
    let access = file.startAccessingSecurityScopedResource()
    defer { if access { file.stopAccessingSecurityScopedResource() } }
    let input = try FileHandle(forReadingFrom: file)
    let invalid = ScanError("备份不完整或格式错误，未替换已有书籍")
    func read(_ count: Int) throws -> Data {
      guard let data = try input.read(upToCount: count), data.count == count else { throw invalid }
      return data
    }
    func block(_ limit: Int) throws -> Data {
      let n = try read(4).reduce(0) { $0 * 256 + Int($1) }
      guard n > 0, n <= limit else { throw invalid }
      return try read(n)
    }
    guard try read(4) == Data("BSS1".utf8) else { throw invalid }
    let json = try block(16_000_000)
    guard try read(32) == Data(SHA256.hash(data: json)) else { throw invalid }
    let manifest = try JSONDecoder().decode(Manifest.self, from: json)
    let fresh = Book(
      title: manifest.book.title + "（恢复）", rtl: manifest.book.rtl,
      correction: manifest.book.correction)
    let staging = try ExportWork.start(root)
    defer { try? FileManager.default.removeItem(at: staging) }
    let scratch = Store(root: staging)
    // Publish only after the last record validates. The caller reloads the main index.
    try await scratch.create(fresh)
    let reference = manifest.reference.flatMap(PageSignature.init)
    if let data = manifest.reference {
      guard reference != nil, Data(SHA256.hash(data: data)) == manifest.shots.last?.previewDigest
      else { throw invalid }
    }
    var pageIDs = Set<UUID>()
    var previous = 0
    for s in manifest.shots {
      try s.checkPages(in: manifest.book, used: &pageIDs)
      guard s.number > previous else { throw invalid }
      previous = s.number
      try Task.checkCancellation()
      let data = try block(256_000_000)
      guard Data(SHA256.hash(data: data)) == s.digest else { throw invalid }
      let split = s.pages.count == 2 ? s.pages.map(\.start).max() : nil
      _ = try await scratch.save(
        data, book: fresh, split: split,
        signature: s.id == manifest.shots.last?.id ? reference : nil, layout: s.layout,
        origin: s.origin, unsplit: s.pendingSide != nil)
    }
    guard try input.read(upToCount: 1)?.isEmpty != false else { throw invalid }
    try input.close()
    try FileManager.default.moveItem(at: scratch.folder(fresh.id), to: folder(fresh.id))
  }
}
