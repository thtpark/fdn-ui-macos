import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
  fatalError("Usage: swift generate-icon.swift OUTPUT_ICONSET")
}
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func polygon(_ points: [(CGFloat, CGFloat)], color: NSColor) {
  let path = NSBezierPath()
  path.move(to: NSPoint(x: points[0].0, y: points[0].1))
  for point in points.dropFirst() { path.line(to: NSPoint(x: point.0, y: point.1)) }
  path.close()
  color.setFill()
  path.fill()
}

for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = size * scale
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { fatalError("Could not allocate icon image") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    context.cgContext.translateBy(x: 0, y: 1024)
    context.cgContext.scaleBy(x: 1, y: -1)
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 72, y: 72, width: 880, height: 880), xRadius: 196, yRadius: 196)
    NSColor(srgbRed: 0.11, green: 0.09, blue: 0.18, alpha: 1).setFill()
    tile.fill()
    context.cgContext.saveGState()
    context.cgContext.setShadow(
      offset: .zero, blur: 32, color: NSColor.black.withAlphaComponent(0.36).cgColor)
    NSColor.black.withAlphaComponent(0.24).setFill()
    NSBezierPath(ovalIn: NSRect(x: 295, y: 772, width: 434, height: 36)).fill()
    context.cgContext.restoreGState()
    polygon(
      [(512, 195), (210, 430), (512, 710), (512, 472)],
      color: NSColor(srgbRed: 0.39, green: 0.31, blue: 0.65, alpha: 1))
    polygon(
      [(512, 195), (814, 430), (512, 710), (512, 472)],
      color: NSColor(srgbRed: 0.56, green: 0.48, blue: 0.82, alpha: 1))
    polygon(
      [(512, 195), (814, 430), (512, 472), (210, 430)],
      color: NSColor(srgbRed: 0.85, green: 0.81, blue: 0.95, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
      fatalError("Could not encode icon PNG")
    }
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try data.write(to: destination.appendingPathComponent(name))
  }
}
