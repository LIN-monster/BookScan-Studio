import CryptoKit
import Foundation

enum ExportWork {
  // This app has one process. A second Store in the same process must not reap active work.
  static let session = UUID()
  static func start(_ root: URL) throws -> URL {
    try Task.checkCancellation()
    try space(root)
    let dir = root.appending(path: ".export-work.\(session).\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
  }
  static func reap(_ root: URL) throws {
    for url in try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil)
    {
      let parts = url.lastPathComponent.components(separatedBy: ".")
      guard parts.count == 4, parts[0] == "", parts[1] == "export-work",
        let owner = UUID(uuidString: parts[2]), owner != session, UUID(uuidString: parts[3]) != nil
      else { continue }
      let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      if info.isDirectory == true && info.isSymbolicLink == false {
        try FileManager.default.removeItem(at: url)
      }
    }
  }
  static func space(_ dir: URL, needed: Int = 0) throws {
    // The same work URL is reused across pages. Its cached free space can go stale.
    var current = dir
    current.removeCachedResourceValue(forKey: .volumeAvailableCapacityKey)
    if let free = try current.resourceValues(forKeys: [.volumeAvailableCapacityKey])
      .volumeAvailableCapacity,
      free < needed + 8_388_608
    {
      throw ScanError("可用空间不足，请释放空间后重新导出")
    }
  }
  static func digest(_ url: URL) throws -> Data {
    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink == false else {
      throw ScanError("文件路径异常")
    }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try digest(file)
  }
  static func digest(_ file: FileHandle, length: Int? = nil) throws -> Data {
    var remaining = length
    var hash = SHA256()
    while remaining != 0 {
      try Task.checkCancellation()
      let limit = min(1 << 20, remaining ?? Int.max)
      guard let chunk = try autoreleasepool(invoking: { try file.read(upToCount: limit) }),
        !chunk.isEmpty
      else {
        if remaining != nil { throw ScanError("备份文件不完整") }
        break
      }
      hash.update(data: chunk)
      if let count = remaining { remaining = count - chunk.count }
    }
    return Data(hash.finalize())
  }
}
