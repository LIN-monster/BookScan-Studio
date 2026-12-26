import CoreGraphics
import Foundation

// Check the final Quartz object, not just the intermediate JPEG.
enum PDFStructure {
  struct Image: Equatable {
    let width: Int
    let height: Int
    let filter: String
  }
  static func images(_ page: CGPDFPage) -> [Image] {
    var resources: CGPDFDictionaryRef?
    var objects: CGPDFDictionaryRef?
    guard let dictionary = page.dictionary,
      CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
      CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects
    else { return [] }
    var found = [Image]()
    CGPDFDictionaryApplyBlock(
      objects,
      { _, object, _ in
        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
          let dict = CGPDFStreamGetDictionary(stream)
        else { return true }
        var width = 0
        var height = 0
        var name: UnsafePointer<CChar>?
        var filter: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dict, "Subtype", &name), let name,
          String(cString: name) == "Image",
          CGPDFDictionaryGetInteger(dict, "Width", &width),
          CGPDFDictionaryGetInteger(dict, "Height", &height)
        else { return true }
        CGPDFDictionaryGetName(dict, "Filter", &filter)
        found.append(
          Image(width: width, height: height, filter: filter.map { String(cString: $0) } ?? ""))
        return true
      }, nil)
    return found
  }
}
