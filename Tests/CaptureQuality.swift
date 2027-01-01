import AppKit
import ScreenCaptureKit

final class Pattern: NSView {
  override func draw(_ dirty: NSRect) {
    NSColor.white.setFill()
    bounds.fill()
    NSColor.black.setFill()
    for x in stride(from: 0, to: 140, by: 2) {
      CGRect(x: CGFloat(x) / 2, y: 0, width: 0.5, height: 100).fill()
    }
    for (i, color) in [NSColor.red, .green, .blue, .orange, .purple].enumerated() {
      color.setFill()
      CGRect(x: 80 + i * 25, y: 14, width: 20, height: 18).fill()
    }
    ("测试 Kitly Retina" as NSString).draw(
      at: CGPoint(x: 75, y: 40),
      withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
  }
}
@main struct Probe {
  @MainActor static func main() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    guard CGPreflightScreenCaptureAccess() else {
      print("No existing screen recording authorization for the test runner.")
      exit(2)
    }
    let screen = NSScreen.main!
    let f = screen.frame
    let base = NSPanel(
      contentRect: CGRect(x: f.midX - 230, y: f.midY - 135, width: 460, height: 270),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    base.backgroundColor = .white
    base.level = .normal
    base.orderFrontRegardless()
    let window = NSPanel(
      contentRect: CGRect(x: f.midX - 130, y: f.midY - 50, width: 260, height: 100),
      styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    window.title = "Kitly · 截图清晰度测试"
    window.contentView = Pattern(frame: CGRect(x: 0, y: 0, width: 260, height: 100))
    window.hasShadow = true
    window.level = .normal
    window.orderFrontRegardless()
    let r = CGRect(x: f.width / 2 - 180, y: f.height / 2 - 40, width: 360, height: 80)
    let overlay = NSPanel(
      contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    overlay.isOpaque = false
    overlay.backgroundColor = NSColor.black.withAlphaComponent(0.005)
    overlay.hasShadow = false
    overlay.ignoresMouseEvents = true
    overlay.level = .screenSaver
    overlay.orderFrontRegardless()
    try await Task.sleep(nanoseconds: 450_000_000)
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() })!
    defer {
      overlay.orderOut(nil)
      window.orderOut(nil)
      base.orderOut(nil)
    }
    guard screen.backingScaleFactor == 2 else {
      print("Requires a 2x Retina display")
      return
    }
    let expected = CGRect(
      x: window.frame.minX - f.minX, y: f.maxY - window.frame.maxY,
      width: window.frame.width, height: window.frame.height)
    guard
      WindowTargets.frames(on: d.frame).first(where: {
        $0.contains(CGPoint(x: f.width / 2, y: f.height / 2))
      }) == expected
    else {
      fatalError("Window bounds mismatch")
    }
    print("PASS real window bounds")
    base.level = .floating
    window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    overlay.alphaValue = 0
    CATransaction.flush()
    for (i, region) in [r, CGRect(x: r.minX + 0.5, y: r.minY + 0.5, width: 359.5, height: 79.5)]
      .enumerated()
    {
      let image = try await Capture.grab(d, region: region, scale: 2)
      let bounds = CGRect(origin: .zero, size: region.size)
      let mark = Mark(tool: 0, points: [CGPoint(x: 235, y: 10), CGPoint(x: 270, y: 55)])
      let result = render(
        image, canvas: region.size, selection: bounds, marks: i == 0 ? [] : [mark])!
      let data = encodePNG(result, pointSize: region.size)!
      let rep = NSBitmapImageRep(data: data)!
      func level(_ x: Int) -> Int { Int(rep.colorAt(x: x, y: 80)!.redComponent * 255) }
      let edge = (140...148).map(level)
      let shadow = [10, 50, 80, 93, 98].map(level)
      let src = CGImageSourceCreateWithData(data as CFData, nil)!
      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil)! as NSDictionary
      let dpi = props[kCGImagePropertyDPIWidth] as? Double ?? 0
      print(
        rep.pixelsWide, rep.pixelsHigh, "edge", edge, "shadow", shadow, "dpi", dpi, "ICC",
        rep.colorSpace.iccProfileData?.count ?? 0)
      precondition(
        rep.pixelsWide == Int(region.width * 2) && rep.pixelsHigh == Int(region.height * 2))
      precondition(abs(dpi - 144) < 0.1 && level(10) - level(98) > 10)
      precondition(zip(edge, edge.dropFirst()).allSatisfy { abs($0 - $1) > 240 })
      // Drive the live selector and compare the exported pixels to a direct
      // capture of the stationary test window. Never touch the system pasteboard.
      let capture = Capture()
      var copied: Data?
      capture.copyImage = { copied = $0 }
      capture.show(nil, on: screen, display: d)
      guard let host = capture.panel, let selector = host.contentView as? Editor else {
        fatalError("no selector")
      }
      host.ignoresMouseEvents = true
      @MainActor func event(_ kind: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(
          with: kind, location: CGPoint(x: p.x, y: f.height - p.y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      }
      let end = CGPoint(x: region.maxX, y: region.maxY)
      selector.mouseDown(with: event(.leftMouseDown, region.origin))
      selector.mouseDragged(with: event(.leftMouseDragged, end))
      try await Task.sleep(nanoseconds: 100_000_000)
      selector.mouseUp(with: event(.leftMouseUp, end))
      @MainActor func readyEditor() async throws -> Editor {
        for _ in 0..<150 {
          if let next = capture.panel?.contentView as? Editor, next.ready && next.canAdjust {
            return next
          }
          try await Task.sleep(nanoseconds: 20_000_000)
        }
        fatalError("editor unavailable")
      }
      @MainActor func drag(_ ed: Editor, _ p: CGPoint, _ dx: CGFloat, _ dy: CGFloat) async throws {
        let w = ed.window!
        @MainActor func ev(_ type: NSEvent.EventType, _ local: CGPoint) -> NSEvent {
          NSEvent.mouseEvent(
            with: type, location: ed.convert(local, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let dest = CGPoint(x: p.x + dx, y: p.y + dy)
        ed.mouseDown(with: ev(.leftMouseDown, p))
        ed.mouseDragged(with: ev(.leftMouseDragged, dest))
        try await Task.sleep(nanoseconds: 40_000_000)
        precondition(capture.panel === w, "no capture during drag")
        ed.mouseUp(with: ev(.leftMouseUp, dest))
      }
      var editor = try await readyEditor()
      let initial = editor.selection
      try await drag(editor, CGPoint(x: initial.maxX, y: initial.maxY), -12, -8)
      editor = try await readyEditor()
      precondition(
        editor.selection.width == region.width - 12 && editor.selection.height == region.height - 8)
      try await drag(editor, CGPoint(x: editor.selection.midX, y: editor.selection.midY), -0.5, 0)
      editor = try await readyEditor()
      try await drag(editor, CGPoint(x: editor.selection.maxX, y: editor.selection.maxY), 12, 8)
      editor = try await readyEditor()
      let right = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: editor.window!.windowNumber, context: nil, characters: "\u{f703}",
        charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124)!
      editor.keyDown(with: right)
      try await Task.sleep(nanoseconds: 150_000_000)
      editor = try await readyEditor()
      let selected = editor.window!.convertToScreen(editor.convert(editor.selection, to: nil))
      precondition(
        selected
          == CGRect(
            x: f.minX + region.minX, y: f.maxY - region.maxY, width: region.width,
            height: region.height), "pixel-aligned move")
      precondition(editor.window?.isVisible == true && editor.toolbar.window?.isVisible == true)
      editor.marks = [mark, mark]
      precondition(!editor.canAdjust)
      editor.performTool(5)
      precondition(!editor.canAdjust)
      editor.performTool(5)
      precondition(editor.canAdjust && editor.active == -1)
      print("PASS resize, drag, single-pixel nudge, lock, partial undo and unlock")
      if i != 0 {
        editor.marks = [
          mark.relative(to: CGPoint(x: -editor.selection.minX, y: -editor.selection.minY))
        ]
      }
      editor.needsDisplay = true
      try await Task.sleep(nanoseconds: 180_000_000)
      editor.performTool(8)
      for _ in 0..<500 where editor.exporting { try await Task.sleep(nanoseconds: 10_000_000) }
      guard let copied, let live = NSBitmapImageRep(data: copied) else {
        fatalError("no exported image")
      }
      precondition(live.pixelsWide == rep.pixelsWide && live.pixelsHigh == rep.pixelsHigh)
      precondition(live.colorSpace.iccProfileData == rep.colorSpace.iccProfileData)
      precondition(live.size == rep.size && live.bitsPerPixel == rep.bitsPerPixel)
      let bytes = rep.pixelsWide * rep.bitsPerPixel / 8
      var delta = 0
      for y in 0..<rep.pixelsHigh {
        let a = rep.bitmapData!.advanced(by: y * rep.bytesPerRow)
        let b = live.bitmapData!.advanced(by: y * live.bytesPerRow)
        for x in 0..<bytes where a[x] != b[x] { delta += 1 }
      }
      print("selection vs reference: differing channel values", delta)
      fflush(stdout)
      if delta != 0 { exit(1) }
    }
    // Put frozen pixels over a blank canvas so an invisible or flipped layer fails.
    let rect = r.integral
    let frame = try await Capture.grab(d, region: rect, scale: 2)
    window.orderOut(nil)
    let nativeRect = CGRect(
      x: f.minX + rect.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height)
    let frozen = KeyPanel(
      contentRect: nativeRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    frozen.level = .screenSaver
    frozen.isOpaque = false
    frozen.backgroundColor = .clear
    frozen.hasShadow = false
    frozen.ignoresMouseEvents = true
    let selector = Editor(
      frame: CGRect(origin: .zero, size: rect.size), image: frame, selectionOnly: true)
    frozen.contentView = selector
    frozen.orderFrontRegardless()
    try await Task.sleep(nanoseconds: 350_000_000)
    let visible = try await Capture.grab(d, region: rect, scale: 2)
    frozen.orderOut(nil)
    func bytes(_ img: CGImage) -> [UInt8] {
      var values = [UInt8](repeating: 0, count: img.width * img.height * 4)
      values.withUnsafeMutableBytes { ptr in
        let ctx = CGContext(
          data: ptr.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8,
          bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
      }
      return values
    }
    let ref = bytes(frame)
    let preview = bytes(visible)
    let delta = zip(ref, preview).map { abs(Int($0) - Int($1)) }.max()!
    print("Frozen preview max channel difference", delta)
    guard delta <= 2, let crop = selector.takeFrozenRegion(CGRect(origin: .zero, size: rect.size)),
      bytes(crop) == ref
    else { exit(1) }
    print("Frozen output matches reference")
  }
}
