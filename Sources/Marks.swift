import AppKit
import UniformTypeIdentifiers

enum CaptureMode: String {
  case live, frozen
  static let key = "captureMode"
  static func current(_ defaults: UserDefaults = .standard) -> Self {
    Self(rawValue: defaults.string(forKey: key) ?? "") ?? .live
  }
}

enum Ink {
  static let key = "inkRGB"
  static let palette: [(String, Int)] = [
    ("红色", 0xff3b30), ("橙色", 0xff9500), ("黄色", 0xffcc00), ("绿色", 0x28b54a),
    ("蓝色", 0x007aff), ("紫色", 0xaf52de), ("白色", 0xffffff), ("黑色", 0x000000),
  ]
  static func current(_ defaults: UserDefaults) -> Int {
    defaults.object(forKey: key) as? Int ?? palette[0].1
  }
  static func color(_ rgb: Int) -> NSColor {
    NSColor(
      srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
      blue: CGFloat(rgb & 255) / 255, alpha: 1)
  }
  static func rgb(_ color: NSColor) -> Int {
    guard let c = color.usingColorSpace(.sRGB) else { return palette[0].1 }
    func byte(_ v: CGFloat) -> Int { min(255, max(0, Int((v * 255).rounded()))) }
    return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
  }
}

struct Mark {
  var tool: Int
  var points: [CGPoint]
  var text = ""
  var color = Ink.color(Ink.palette[0].1)
  func relative(to origin: CGPoint) -> Mark {
    guard origin != .zero else { return self }
    var result = self
    result.points = points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
    return result
  }
  func paint(image: CGImage, canvas: CGSize) {
    guard let a = points.first, let b = points.last else { return }
    let r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
    color.set()
    let path = NSBezierPath()
    path.lineWidth = 3
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    switch tool {
    case 0: path.appendRect(r)
    case 1:
      path.move(to: a)
      path.line(to: b)
      let angle = atan2(b.y - a.y, b.x - a.x)
      for t in [angle - 0.5, angle + 0.5] {
        path.move(to: b)
        path.line(to: CGPoint(x: b.x - 14 * cos(t), y: b.y - 14 * sin(t)))
      }
    case 2:
      (text as NSString).draw(
        at: a, withAttributes: [.font: NSFont.boldSystemFont(ofSize: 20), .foregroundColor: color])
    case 3:
      path.move(to: a)
      for p in points.dropFirst() { path.line(to: p) }
    case 4:
      guard r.width > 0, r.height > 0, let part = image.cropping(to: pixelRect(r, canvas, image)),
        let small = CGContext(
          data: nil, width: max(1, Int(r.width / 12)), height: max(1, Int(r.height / 12)),
          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return }
      small.interpolationQuality = .high
      small.draw(part, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
      if let cg = small.makeImage() {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.imageInterpolation = .none
        NSImage(cgImage: cg, size: r.size).draw(
          in: r, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
          hints: [.interpolation: NSImageInterpolation.none.rawValue])
        NSGraphicsContext.restoreGraphicsState()
      }
      return
    default: return
    }
    path.stroke()
  }
}

func encodePNG(_ image: CGImage, pointSize: CGSize) -> Data? {
  guard pointSize.width > 0, pointSize.height > 0 else { return nil }
  let data = NSMutableData()
  guard
    let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
  else { return nil }
  let props: [CFString: Any] = [
    kCGImagePropertyDPIWidth: 72 * CGFloat(image.width) / pointSize.width,
    kCGImagePropertyDPIHeight: 72 * CGFloat(image.height) / pointSize.height,
  ]
  CGImageDestinationAddImage(output, image, props as CFDictionary)
  guard CGImageDestinationFinalize(output) else { return nil }
  return Data(referencing: data)
}

func render(
  _ source: CGImage, canvas: CGSize, selection: CGRect, marks: [Mark], detachCrop: Bool = false
) -> CGImage? {
  let rect = pixelRect(selection, canvas, source)
  let full = rect == CGRect(x: 0, y: 0, width: source.width, height: source.height)
  if marks.isEmpty && full && !detachCrop { return source }
  guard let part = full ? source : source.cropping(to: rect) else { return nil }
  if marks.isEmpty && !detachCrop { return part }
  let rgb =
    part.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(
      name: CGColorSpace.sRGB)!
  guard
    let ctx = CGContext(
      data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: rgb,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return nil }
  ctx.interpolationQuality = .none
  ctx.setBlendMode(.copy)
  ctx.draw(part, in: CGRect(origin: .zero, size: rect.size))
  ctx.setBlendMode(.normal)
  ctx.interpolationQuality = .default
  if marks.isEmpty { return ctx.makeImage() }
  ctx.translateBy(x: -rect.minX, y: rect.maxY)
  ctx.scaleBy(x: CGFloat(source.width) / canvas.width, y: -CGFloat(source.height) / canvas.height)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
  for mark in marks { mark.paint(image: source, canvas: canvas) }
  NSGraphicsContext.restoreGraphicsState()
  return ctx.makeImage()
}
