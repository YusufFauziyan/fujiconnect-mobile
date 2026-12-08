import AppKit
import CoreML

// tool/faces_check.sh: groups the faces in a folder with the app's FaceIndex and draws a contact sheet.
let args = CommandLine.arguments
let dir = args[1], sheetPath = args[2], model = args[3]
let maxPx = CGFloat(Double(args[4])!)
FaceIndex.minSimilarity = Float(args[5])!
FaceIndex.model = try! MLModel(contentsOf: URL(fileURLWithPath: model))
var prints: [[Float]] = [], crops: [Data] = [], total = 0
for f in try! FileManager.default.contentsOfDirectory(atPath: dir).sorted() where f.lowercased().hasSuffix(".jpg") {
  let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: dir + "/" + f) as CFURL, nil)!
  let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPx,
    kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts)!
  for face in FaceIndex.faces(in: cg) {
    total += 1
    if !face.print.isEmpty { prints.append(face.print); crops.append(face.crop) }
  }
}
// FACES_SHUFFLE=n: also group n shuffled orders, to see how much the order changes the result.
for seed in 0..<(Int(ProcessInfo.processInfo.environment["FACES_SHUFFLE"] ?? "") ?? 0) {
  var g = SystemRandomNumberGenerator()
  let order = prints.indices.shuffled(using: &g)
  let sizes = FaceIndex.group(order.map { prints[$0] }).map(\.count).filter { $0 >= FaceIndex.minGroup }
  print("shuffle", seed, sizes)
}
let groups = FaceIndex.group(prints)
print("faces", total, "grouped", prints.count, "groups", groups.map { $0.count })
let cell = 40, cols = 24
let flat: [[Int]] = groups.filter { $0.count >= FaceIndex.minGroup }.flatMap { c in
  stride(from: 0, to: c.count, by: cols).map { Array(c[$0..<min($0 + cols, c.count)]) } + [[]]
}
let rows = max(1, min(flat.count, 60))
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: cols * cell, pixelsHigh: rows * cell, bitsPerSample: 8,
  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor.gray.setFill()
NSRect(x: 0, y: 0, width: cols * cell, height: rows * cell).fill()
for (r, c) in flat.prefix(rows).enumerated() {
  for (k, i) in c.enumerated() {
    NSImage(data: crops[i])?.draw(in: NSRect(x: k * cell, y: (rows - 1 - r) * cell, width: cell - 2, height: cell - 2))
  }
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: sheetPath))
