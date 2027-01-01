// Run with xcrun swift Tools/Icon.swift from the project root.
import AppKit

let root = URL(fileURLWithPath: "Sources/Assets.xcassets")
let icons = root.appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
let info: [String: Any] = ["author": "xcode", "version": 1]
var entries: [[String: String]] = []
for s in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = s * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let gc = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = gc
    gc.cgContext.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    let tile = NSBezierPath(
      roundedRect: CGRect(x: 92, y: 92, width: 840, height: 840), xRadius: 196, yRadius: 196)
    NSGradient(
      starting: NSColor(srgbRed: 0.08, green: 0.14, blue: 0.33, alpha: 1),
      ending: NSColor(srgbRed: 0.23, green: 0.35, blue: 0.94, alpha: 1))!.draw(in: tile, angle: 64)
    NSColor(white: 1, alpha: 0.22).setStroke()
    tile.lineWidth = 4
    tile.stroke()
    func segment(_ a: CGPoint, _ b: CGPoint, _ color: NSColor) {
      let path = NSBezierPath()
      path.lineCapStyle = .round
      path.lineWidth = 112
      path.move(to: a)
      path.line(to: b)
      color.setStroke()
      path.stroke()
    }
    segment(CGPoint(x: 324, y: 316), CGPoint(x: 324, y: 708), .white)
    segment(
      CGPoint(x: 442, y: 512), CGPoint(x: 686, y: 306),
      NSColor(srgbRed: 0.35, green: 0.96, blue: 0.84, alpha: 1))
    segment(CGPoint(x: 335, y: 426), CGPoint(x: 680, y: 718), .white)
    NSGraphicsContext.restoreGraphicsState()
    let file = "Kitly-\(s)@\(scale)x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: icons.appendingPathComponent(file))
    entries.append(["size": "\(s)x\(s)", "idiom": "mac", "filename": file, "scale": "\(scale)x"])
  }
}
for (dir, dict) in [
  (root, ["info": info] as [String: Any]), (icons, ["images": entries, "info": info]),
] {
  try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]).write(
    to: dir.appendingPathComponent("Contents.json"))
}
