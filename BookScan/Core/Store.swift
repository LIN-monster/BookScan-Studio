import CryptoKit
import Foundation
import ImageIO
import SQLite3

struct Book: Codable, Identifiable, Equatable {
  var id = UUID()
  let title: String
  let rtl: Bool
  var created = Date()
  var correction: SpreadCorrection?
}
struct SpreadCorrection: Codable, Hashable {
  enum Rotation: String, Codable, CaseIterable {
    case left = "左转 90°"
    case up = "不旋转"
    case right = "右转 90°"
    case down = "倒转"
  }
  var rotation: Rotation = .left
  var seam = 0.5
  var rtl = false
  var valid: Bool { (0.15...0.85).contains(seam) }
  var horizontal: Bool { rotation == .left || rotation == .right }
  var cameraSeam: Double { rotation == .right || rotation == .down ? 1 - seam : seam }
}
struct Page: Identifiable, Codable, Equatable {
  var id = UUID()
  let start: Double
  let end: Double
}
enum CaptureOrigin: String, Codable {
  case manual, automatic, imported
}
struct Shot: Codable, Identifiable, Equatable {
  let id: UUID
  let book: UUID
  let number: Int
  let date: Date
  let digest: Data
  let pages: [Page]
  var pendingSide: UUID?
  var isSpread: Bool { pages.count == 2 || pendingSide != nil }
  func renderedPages(_ correction: SpreadCorrection?) -> [Page] {
    guard let correction, isSpread else { return pages }
    if let pendingSide, let first = pages.first {
      let left = Page(id: first.id, start: 0, end: correction.seam)
      let right = Page(id: pendingSide, start: correction.seam, end: 1)
      return correction.rtl ? [right, left] : [left, right]
    }
    return pages.sorted { correction.rtl ? $0.start > $1.start : $0.start < $1.start }
  }
  var origin: CaptureOrigin?
  var previewDigest: Data?
  var layout: BookLayout?
  var validLayout: Bool {
    // Page ranges partition the logical sheet. The actual crop (including a
    // non-full manual frame) is independent and lives in BookLayout.
    guard layout?.valid != false, let first = pages.first else { return false }
    if pages.count == 1 {
      return first.start == 0 && first.end == 1 && layout?.spine == nil
        && (pendingSide == nil || (layout == nil && pendingSide != first.id))
    }
    guard pages.count == 2, pendingSide == nil, first.id != pages[1].id else { return false }
    let (left, right) = first.start == 0 ? (first, pages[1]) : (pages[1], first)
    guard left.start == 0, right.end == 1, left.end == right.start else { return false }
    if let layout { return layout.spine?.middle == left.end }
    return (0.15...0.85).contains(left.end)
  }

  func checkPages(in book: Book, used: inout Set<UUID>) throws {
    let ids = pages.map(\.id) + (pendingSide.map { [$0] } ?? [])
    guard self.book == book.id, validLayout,
      pages.count != 2 || (pages[0].start > 0) == book.rtl,
      used.isDisjoint(with: ids)
    else { throw ScanError("第 \(number) 拍分割或归属异常，请核对原片和页序后重新检查") }
    used.formUnion(ids)
  }
}
struct ScanError: LocalizedError {
  let message: String
  init(_ text: String) { message = text }
  var errorDescription: String? { message }
}
struct LibraryEntry: Identifiable {
  let book: Book
  var shots: [Shot]
  var warnings: [String]
  var lastSignature: PageSignature?
  var latestPDF: String?
  var unfinished = [UUID: Int]()
  var modified: Date { max(book.created, shots.last?.date ?? book.created) }
  var needsReferenceCheck: Bool { shots.last?.previewDigest != nil && lastSignature == nil }
  var id: UUID { book.id }
  func pages(_ shot: Shot) -> [Page] {
    shot.renderedPages(book.correction)
  }
  var count: Int {
    shots.reduce(0) { $0 + ($1.pendingSide != nil && book.correction != nil ? 2 : $1.pages.count) }
  }

}

private final class Index {
  private var db: OpaquePointer?
  init(_ url: URL) throws {
    guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw ScanError("无法打开索引") }
    try run(
      "CREATE TABLE IF NOT EXISTS pendingRemoval(token TEXT PRIMARY KEY); CREATE TABLE IF NOT EXISTS captures(id TEXT PRIMARY KEY, book TEXT, seq INTEGER, UNIQUE(book,seq)); CREATE TABLE IF NOT EXISTS pages(id TEXT PRIMARY KEY, capture TEXT, position INTEGER);"
    )
  }
  deinit { sqlite3_close(db) }
  func run(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
      throw ScanError(String(cString: sqlite3_errmsg(db)))
    }
  }
  func ledger(_ id: UUID? = nil) throws -> [UUID: [UUID: Int]] {
    var statement: OpaquePointer?
    let query = "SELECT book,id,seq FROM captures" + (id.map { " WHERE book='\($0)'" } ?? "")
    guard
      sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK
    else { throw ScanError("索引查询失败") }
    defer { sqlite3_finalize(statement) }
    var result = [UUID: [UUID: Int]]()
    while true {
      let status = sqlite3_step(statement)
      if status == SQLITE_DONE { return result }
      guard status == SQLITE_ROW, let a = sqlite3_column_text(statement, 0),
        let b = sqlite3_column_text(statement, 1),
        let book = UUID(uuidString: String(cString: a)),
        let id = UUID(uuidString: String(cString: b))
      else { throw ScanError("拍摄索引损坏") }
      result[book, default: [:]][id] = Int(sqlite3_column_int64(statement, 2))
    }
  }
  // Record only a random staging token. Never replay a delete against a live book.
  func stageRemoval(book: UUID, shot: UUID?, includeRecords: Bool, token: UUID) throws {
    try run("BEGIN IMMEDIATE")
    do {
      if includeRecords {
        var predicate = "book='\(book)'"
        if let shot { predicate += " AND id='\(shot)'" }
        try run("DELETE FROM pages WHERE capture IN (SELECT id FROM captures WHERE \(predicate))")
        try run("DELETE FROM captures WHERE \(predicate)")
      }
      try run("INSERT INTO pendingRemoval VALUES('\(token)')")
      try run("COMMIT")
    } catch {
      try run("ROLLBACK")
      throw error
    }
  }
  func pending() throws -> [UUID] {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT token FROM pendingRemoval", -1, &stmt, nil) == SQLITE_OK
    else { throw ScanError("无法读取删除记录") }
    defer { sqlite3_finalize(stmt) }
    var tokens = [UUID]()
    while true {
      let status = sqlite3_step(stmt)
      if status == SQLITE_DONE { return tokens }
      guard status == SQLITE_ROW, let value = sqlite3_column_text(stmt, 0),
        let token = UUID(uuidString: String(cString: value))
      else { throw ScanError("删除记录损坏") }
      tokens.append(token)
    }
  }
  func finish(_ token: UUID) throws {
    try run("DELETE FROM pendingRemoval WHERE token='\(token)'")
  }
  func add(_ shots: [Shot]) throws {
    try run("BEGIN IMMEDIATE")
    do {

      for s in shots {
        try run("INSERT INTO captures VALUES('\(s.id)','\(s.book)',\(s.number))")
        for (i, p) in s.pages.enumerated() {
          try run("INSERT INTO pages VALUES('\(p.id)','\(s.id)',\(i))")
        }
      }
      try run("COMMIT")
    } catch {
      try run("ROLLBACK")
      throw error
    }
  }
}

actor Store {
  static let shared = Store(root: URL.applicationSupportDirectory.appending(path: "Projects"))
  let root: URL
  private let fm = FileManager.default
  private var index: Index?
  private(set) var issues = [String]()
  private var next = [UUID: Int]()
  init(root: URL) { self.root = root }
  nonisolated func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString) }
  nonisolated func original(_ s: Shot) -> URL {
    folder(s.book).appending(path: "Originals/\(s.id)/photo")
  }
  private func prepare() throws {
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    var location = root
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try location.setResourceValues(values)
    if index == nil {
      try ExportWork.reap(root)
      index = try Index(root.appending(path: "index.sqlite"))
    }
  }
  // A marker identifies a request, never a committed photo. It contains no image data.
  func beginCapture(_ book: UUID, request: UUID) throws {
    guard let number = next[book] else { throw ScanError("请重新打开书库") }
    let marker = folder(book).appending(path: ".capture-\(request)")
    try Data(String(number).utf8).write(to: marker, options: .withoutOverwriting)
  }

  private func pending(_ id: UUID) throws -> [UUID: Int] {
    let dir = folder(id)
    var entries = [UUID: Int]()
    for name in try fm.contentsOfDirectory(atPath: dir.path) {
      for prefix in [".capture-", ".unfinished-"] where name.hasPrefix(prefix) {
        guard let key = UUID(uuidString: String(name.dropFirst(prefix.count))) else { continue }
        let url = dir.appending(path: name)
        if prefix == ".capture-" {
          guard let value = Int(try String(contentsOf: url, encoding: .utf8)), value > 0 else {
            throw ScanError("拍摄状态异常")
          }
          entries[key] = value
        } else {
          let shot = try JSONDecoder().decode(
            Shot.self, from: Data(contentsOf: url.appending(path: "shot.json")))
          guard shot.id == key, shot.book == id else { throw ScanError("暂存状态异常") }
          entries[key] = shot.number
        }
      }
    }
    return entries
  }

  func acknowledge(_ entry: LibraryEntry) throws {
    let current = try pending(entry.id)
    for (key, number) in entry.unfinished where current[key] == number {
      try retireMarker(entry.id, key)
    }
  }

  private func retireMarker(_ book: UUID, _ key: UUID) throws {
    let dir = folder(book)
    for prefix in [".capture-", ".unfinished-"] {
      let marker = dir.appending(path: "\(prefix)\(key)")
      if fm.fileExists(atPath: marker.path) {
        if prefix == ".capture-" {
          guard try marker.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
            Int(try String(contentsOf: marker, encoding: .utf8)) != nil
          else { throw ScanError("拍摄状态异常") }
          try fm.removeItem(at: marker)
        } else {
          try fm.moveItem(at: marker, to: dir.appending(path: ".reviewed-\(key)"))
        }
      }
    }
  }

  // Compare the frozen order with both sources of truth, including before cache reuse.
  func validate(_ entry: LibraryEntry) throws {
    guard entry.warnings.isEmpty else { throw ScanError(entry.warnings.joined(separator: "\n")) }
    let dir = folder(entry.id)
    let changed = ScanError("拍摄记录已变化或尚未恢复，请重新检查")
    guard let index, next[entry.id] != nil, try pending(entry.id).isEmpty,
      try JSONDecoder().decode(Book.self, from: Data(contentsOf: dir.appending(path: "book.json")))
        == entry.book,
      try fm.contentsOfDirectory(atPath: dir.appending(path: "Temporary").path).isEmpty
    else { throw changed }
    let ledger = try index.ledger(entry.id)[entry.id] ?? [:]
    var previous = 0
    var pageIDs = Set<UUID>()
    for shot in entry.shots {
      try shot.checkPages(in: entry.book, used: &pageIDs)
      try Task.checkCancellation()
      let url = original(shot)
      let meta = url.deletingLastPathComponent().appending(path: "shot.json")
      guard shot.book == entry.id, shot.number > previous, ledger[shot.id] == shot.number,
        (try? JSONDecoder().decode(Shot.self, from: Data(contentsOf: meta))) == shot,
        fm.fileExists(atPath: url.path)
      else { throw ScanError("第 \(shot.number) 拍记录或原图异常，请重新检查") }
      previous = shot.number
    }
    guard ledger.count == entry.shots.count,
      try fm.contentsOfDirectory(atPath: dir.appending(path: "Originals").path).count
        == ledger.count
    else { throw changed }
  }

  func publish(_ entry: LibraryEntry, temp: URL, final: URL, receipt: Data) throws {
    try validate(entry)
    try Task.checkCancellation()
    let side = final.deletingPathExtension().appendingPathExtension("json")
    try receipt.write(to: side, options: .atomic)
    do {
      try Task.checkCancellation()
      try fm.moveItem(at: temp, to: final)
    } catch {
      try? fm.removeItem(at: side)
      throw error
    }
  }

  func setCorrection(_ correction: SpreadCorrection?, for id: UUID) throws {
    guard correction?.valid != false, next[id] != nil else { throw ScanError("请检查书脊位置或重新打开书库") }
    let url = folder(id).appending(path: "book.json")
    var book = try JSONDecoder().decode(Book.self, from: Data(contentsOf: url))
    guard book.id == id else { throw ScanError("书籍目录不匹配") }
    book.correction = correction
    try JSONEncoder().encode(book).write(to: url, options: .atomic)
  }
  func create(_ book: Book) throws {
    guard book.correction?.valid != false else { throw ScanError("书脊位置无效") }
    try prepare()
    let dir = folder(book.id)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    for sub in ["Originals", "Temporary", "Exports", "Processed", "OCR"] {
      try fm.createDirectory(at: dir.appending(path: sub), withIntermediateDirectories: false)
    }
    try JSONEncoder().encode(book).write(to: dir.appending(path: "book.json"), options: .atomic)
    next[book.id] = 1
  }
  func load(only selected: UUID? = nil) throws -> [LibraryEntry] {
    try prepare()
    if let selected { next[selected] = nil } else { next.removeAll() }
    issues.removeAll()
    guard let index else { throw ScanError("未打开索引") }
    for token in try index.pending() {
      do { try finishRemoval(token, index: index) } catch {
        issues.append("仍有文件未清除，请重新打开书库。\(error.localizedDescription)")
      }
    }
    var previous = try index.ledger(selected)
    var result = [LibraryEntry]()
    var numbers = next
    let directories =
      try selected.map { [folder($0)] }
      ?? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    for dir in directories {
      guard let id = UUID(uuidString: dir.lastPathComponent) else { continue }
      do {
        let known = previous.removeValue(forKey: id) ?? [:]
        var seen = Set<Int>()
        var pageIDs = Set<UUID>()
        let book = try JSONDecoder().decode(
          Book.self, from: Data(contentsOf: dir.appending(path: "book.json")))
        guard book.id == id, book.correction?.valid != false else { throw ScanError("书库目录不匹配") }
        if !fm.fileExists(atPath: dir.appending(path: "Exports").path) {
          try fm.createDirectory(
            at: dir.appending(path: "Exports"), withIntermediateDirectories: false)
        }
        var entry = LibraryEntry(book: book, shots: [], warnings: [])
        for name in ["Originals", "Temporary"] {
          for item in try fm.contentsOfDirectory(
            at: dir.appending(path: name), includingPropertiesForKeys: nil)
          {
            do {
              if name == "Temporary", UUID(uuidString: item.lastPathComponent) != nil,
                try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                try fm.contentsOfDirectory(atPath: item.path).isEmpty
              {
                try fm.moveItem(
                  at: item, to: dir.appending(path: ".empty-\(item.lastPathComponent)"))
                issues.append("上次拍摄未写入照片，请核对并补拍")
                continue
              }
              let shot = try JSONDecoder().decode(
                Shot.self, from: Data(contentsOf: item.appending(path: "shot.json")))
              guard shot.book == id, shot.id.uuidString == item.lastPathComponent else {
                throw ScanError("第 \(shot.number) 拍记录不匹配，请核对原片")
              }
              guard (1..<Int.max).contains(shot.number),
                known[shot.id] == nil || known[shot.id] == shot.number
              else { throw ScanError("页序或分割记录无效") }
              let file = item.appending(path: "photo")
              if name == "Temporary",
                try fm.contentsOfDirectory(atPath: item.path) == ["shot.json"],
                try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                try item.appending(path: "shot.json").resourceValues(forKeys: [.isRegularFileKey])
                  .isRegularFile == true
              {
                // Keep the metadata for diagnosis. Never discard an unknown payload.
                try fm.moveItem(at: item, to: dir.appending(path: ".unfinished-\(shot.id)"))
                issues.append("第 \(shot.number) 拍没有写入照片，请检查并补拍")
                continue
              }
              guard fm.fileExists(atPath: file.path) else { throw ScanError("缺少原图") }
              try shot.checkPages(in: book, used: &pageIDs)
              if name == "Temporary" {
                _ = try Self.checked(file, shot)
                try fm.moveItem(at: item, to: original(shot).deletingLastPathComponent())
              }
              guard seen.insert(shot.number).inserted else { throw ScanError("拍摄序号冲突") }
              entry.shots.append(shot)
            } catch {
              entry.warnings.append("\(item.lastPathComponent) · \(error.localizedDescription)")
            }
          }
        }
        entry.shots.sort { $0.number < $1.number }
        if let latest = entry.shots.last, let digest = latest.previewDigest {
          do {
            let ref = original(latest).deletingLastPathComponent().appending(path: "reference.v1")
            guard
              try ref.resourceValues(forKeys: [.fileSizeKey]).fileSize == PageSignature.width
                * PageSignature.height
            else {
              throw ScanError("防重复参考帧尺寸异常")
            }
            let data = try Data(contentsOf: ref)
            guard Data(SHA256.hash(data: data)) == digest else { throw ScanError("防重复参考帧校验失败") }
            entry.lastSignature = PageSignature(data)
          } catch {
            issues.append("\(book.title) · 上次拍摄参考帧不可用，续扫时请手动拍摄首张。\(error.localizedDescription)")
          }
        }
        let missing = Set(known.keys).subtracting(entry.shots.map(\.id))
        for number in missing.compactMap({ known[$0] }).sorted() {
          entry.warnings.append("第 \(number) 拍缺少有效文件，请重新检查")
        }
        try index.add(entry.shots.filter { known[$0.id] == nil })
        var unresolved = try pending(id)
        for shot in entry.shots where unresolved[shot.id] == shot.number {
          try retireMarker(id, shot.id)
          unresolved[shot.id] = nil
        }
        entry.unfinished = unresolved
        for number in unresolved.values.sorted() {
          entry.warnings.append("第 \(number) 拍未确认保存，请核对后补拍")
        }
        let highest = max(entry.shots.last?.number ?? 0, known.values.max() ?? 0)
        guard highest < Int.max else { throw ScanError("序号异常") }
        numbers[id] = highest + 1
        if let file = try? exports(for: id).first(where: { $0.isPDF }),
          let receipt = readReceipt(file.url)
        {
          entry.latestPDF =
            receipt.input == entry.shots && receipt.correction == book.correction
            ? file.summary : "照片已更新，上次 PDF 未包含这些修改"
        }
        result.append(entry)
      } catch { issues.append("\(id) · \(error.localizedDescription)") }
    }
    for id in previous.keys { issues.append("书籍目录缺失 · \(id)") }
    next = numbers
    return result.sorted { $0.modified > $1.modified }
  }
  nonisolated static func checked(_ url: URL, _ shot: Shot) throws -> Data {
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    guard Data(SHA256.hash(data: data)) == shot.digest else {
      throw ScanError("第 \(shot.number) 拍原图校验失败")
    }
    return data
  }
  func save(
    _ data: Data, book: Book, split: Double?, signature: PageSignature? = nil,
    layout: BookLayout? = nil, origin: CaptureOrigin? = nil, unsplit: Bool = false,
    request: UUID = UUID()
  ) throws
    -> Shot
  {
    guard let n = next[book.id], let index else { throw ScanError("请重新打开书库恢复索引") }
    guard let image = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetStatus(image) == .statusComplete,
      CGImageSourceCreateThumbnailAtIndex(
        image, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 128,
        ] as CFDictionary) != nil
    else { throw ScanError("照片无法解码") }
    if let layout {
      guard layout.valid, layout.spine?.middle == split else { throw ScanError("取景区域与分割位置不匹配") }
    }
    guard !unsplit || (split == nil && layout == nil) else { throw ScanError("待分割原图不能带有裁切范围") }
    var pages = [Page(start: 0, end: 1)]
    if let x = split {
      guard layout != nil || (0.15...0.85).contains(x) else { throw ScanError("书脊超出范围") }
      pages = [Page(start: 0, end: x), Page(start: x, end: 1)]
      if book.rtl { pages.reverse() }
    }
    let shot = Shot(
      id: request, book: book.id, number: n, date: Date(), digest: Data(SHA256.hash(data: data)),
      pages: pages, pendingSide: unsplit ? UUID() : nil, origin: origin,
      previewDigest: signature.map { Data(SHA256.hash(data: $0.data)) },
      layout: layout)
    let tmp = folder(book.id).appending(path: "Temporary/\(shot.id)")
    try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
    try JSONEncoder().encode(shot).write(to: tmp.appending(path: "shot.json"), options: .atomic)
    next[book.id] = nil
    try data.write(to: tmp.appending(path: "photo"), options: .atomic)
    _ = try Self.checked(tmp.appending(path: "photo"), shot)
    if let signature {
      // A reference is optional. Never lose an original because this extra write failed.
      do {
        try signature.data.write(to: tmp.appending(path: "reference.v1"), options: .atomic)
      } catch {
        issues.append("\(book.title) · 防重复参考帧未保存。\(error.localizedDescription)")
      }
    }
    try fm.moveItem(at: tmp, to: original(shot).deletingLastPathComponent())
    try index.add([shot])
    next[book.id] = n + 1
    if origin == .manual { try? retireMarker(book.id, shot.id) }
    return shot
  }
}

enum Removal {
  case book
  case shot(Shot)
  case exports
}

extension Store {
  private func staged(_ token: UUID) -> URL { root.appending(path: ".purge-\(token)") }
  private func finishRemoval(_ token: UUID, index: Index) throws {
    do { try fm.removeItem(at: staged(token)) } catch let e as CocoaError
      where e.code == .fileNoSuchFile
    {}
    try index.finish(token)
  }

  // Called only after confirmation. If interrupted before rename, load rebuilds
  // the index from intact originals. After rename only the staged data is retried.
  func permanentlyDelete(_ target: Removal, from entry: LibraryEntry) throws {
    let id = entry.id
    guard let index, next[id] != nil else { throw ScanError("请重新打开书库再试") }
    let dir = folder(id)
    let source: URL
    var shotID: UUID?
    var records = true
    switch target {
    case .book:
      let current = try fm.contentsOfDirectory(atPath: dir.appending(path: "Originals").path)
      guard Set(current) == Set(entry.shots.map { $0.id.uuidString }),
        try fm.contentsOfDirectory(atPath: dir.appending(path: "Temporary").path).isEmpty
      else { throw ScanError("书籍有变动或存在未恢复的原片，请先检查书库") }
      source = dir
    case .shot(let shot):
      guard shot.book == id, entry.shots.contains(where: { $0.id == shot.id }) else {
        throw ScanError("原图不属于这本书")
      }
      source = original(shot).deletingLastPathComponent()
      shotID = shot.id
    case .exports:
      source = dir.appending(path: "Exports")
      records = false
    }
    for path in [dir, dir.appending(path: "Originals"), source] {
      let info = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard info.isDirectory == true, info.isSymbolicLink != true else { throw ScanError("文件路径异常") }
    }
    let token = UUID()
    try index.stageRemoval(book: id, shot: shotID, includeRecords: records, token: token)
    next[id] = nil
    try fm.moveItem(at: source, to: staged(token))
    try finishRemoval(token, index: index)
    if !records { try fm.createDirectory(at: source, withIntermediateDirectories: false) }
  }
}

struct LocalExport: Identifiable, Equatable {
  let url: URL
  let date: Date
  let bytes: Int
  var summary: String?
  var id: URL { url }
  var isPDF: Bool { url.pathExtension == "pdf" }
}

extension Store {
  func exports(for id: UUID) throws -> [LocalExport] {
    let dir = folder(id).appending(path: "Exports")
    for path in [folder(id), dir] {
      guard try path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
        throw ScanError("导出目录异常")
      }
    }
    let keys: Set<URLResourceKey> = [
      .fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]
    let urls = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))
    return try urls.compactMap { url -> LocalExport? in
      guard ["pdf", "bookscan"].contains(url.pathExtension),
        UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
      else { return nil }
      let info = try url.resourceValues(forKeys: keys)
      guard info.isRegularFile == true, info.isSymbolicLink == false,
        let date = info.contentModificationDate, let size = info.fileSize
      else { return nil }
      return LocalExport(url: url, date: date, bytes: size, summary: exportSummary(url))
    }.sorted { $0.date > $1.date }
  }

  func deleteExport(_ file: LocalExport, book: UUID) throws {
    guard let match = try exports(for: book).first(where: { $0 == file }) else {
      throw ScanError("文件已变动，请重新打开列表")
    }
    try fm.removeItem(at: match.url)
    if match.isPDF {
      let receipt = match.url.deletingPathExtension().appendingPathExtension("json")
      if fm.fileExists(atPath: receipt.path) {
        guard try receipt.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          throw ScanError("导出记录异常")
        }
        try fm.removeItem(at: receipt)
      }
    }
  }
}
