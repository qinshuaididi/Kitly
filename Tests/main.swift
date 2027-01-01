import AppKit
import SwiftUI

func preview(_ win: NSWindow, _ name: String) {
  guard CommandLine.arguments.contains("--preview") else { return }
  for (mode, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
    win.appearance = NSAppearance(named: mode)
    win.makeKeyAndOrderFront(nil)
    run(0.7)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-x", "-o", "-l", String(win.windowNumber), "build/\(name)-\(suffix).png"]
    try! proc.run()
    proc.waitUntilExit()
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let suite = "kitly.test." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
let board = NSPasteboard.withUniqueName()
let store = History(folder: folder, defaults: defaults, board: board)
defer {
  store.clear()
  defaults.removePersistentDomain(forName: suite)
  board.releaseGlobally()
}
func check(_ value: Bool, _ name: String) {
  if !value {
    print("FAIL", name)
    fflush(stdout)
    exit(1)
  }
  print("PASS", name)
}
func fixture() -> CGImage {
  let ctx = CGContext(
    data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.setFillColor(NSColor.white.cgColor)
  ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 1000))
  ctx.setFillColor(NSColor.blue.cgColor)
  ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 350))
  ctx.setFillColor(NSColor.black.cgColor)
  for x in stride(from: 220, to: 500, by: 8) {
    ctx.fill(CGRect(x: x, y: 600, width: 4, height: 170))
  }
  return ctx.makeImage()!
}
let canvas = CGSize(width: 800, height: 500)
let region = CGRect(x: 80, y: 50, width: 540, height: 360)
let source = fixture()
let png = NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:])!
let mask = Mark(tool: 4, points: [CGPoint(x: 105, y: 110), CGPoint(x: 255, y: 205)])
let box = Mark(tool: 0, points: [CGPoint(x: 310, y: 95), CGPoint(x: 530, y: 260)])
func editor() -> Editor {
  let e = Editor(frame: CGRect(origin: .zero, size: canvas), image: source)
  e.selection = region
  e.ready = true
  e.copyImage = { store.copy($0) }
  e.marks = [mask, box]
  return e
}
func run(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
func mem(_ name: String) {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
  _ = withUnsafeMutablePointer(to: &info) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  print(name, Double(info.phys_footprint) / 1_048_576)
  fflush(stdout)
}
func waitForExport(_ editor: Editor) {
  let deadline = Date().addingTimeInterval(5)
  while editor.exporting && Date() < deadline { run(0.01) }
  precondition(!editor.exporting)
}
if CommandLine.arguments.contains("--bench") {
  let pins = Pins()
  store.watch()
  run(1)
  mem("start")
  for i in 0..<20 { store.add(text: "fixture \(i)") }
  for _ in 0..<5 { store.add(data: png) }
  for _ in 0..<10 {
    autoreleasepool {
      let e = editor()
      e.performTool(8)
      waitForExport(e)
      mem("copy")
    }
    run(0.06)
  }
  for i in 0..<3 {
    autoreleasepool {
      let e = editor()
      let host = KeyPanel(
        contentRect: e.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      host.contentView = e
      e.pin = { image, _ in
        pins.add(image, rect: CGRect(x: 10 + i * 30, y: 30, width: 270, height: 180))
      }
      e.performTool(6)
      host.contentView = nil
    }
  }
  run(0.8)
  check(pins.windows.count == 3, "created three pins")
  mem("pins")
  for w in Array(pins.windows.values) { w.escape?() }
  check(pins.windows.isEmpty, "close three pins")
  run(2)
  mem("closed")
  run(298)
  mem("closed300")
} else {
  for i in 0...50 { store.add(text: "\(i)") }
  check(store.rows.count == 50 && store.rows.last?.text == "1", "default 50")
  store.limit = 2
  check(store.rows.count == 2, "reduce count")
  store.select(store.rows[1])
  store.poll()
  check(
    board.string(forType: .string) == "49" && store.rows.count == 2, "restore without duplication")
  store.add(text: "49")
  check(store.rows.map(\.text) == ["49", "50"], "duplicate promoted")
  store.add(text: "50")
  let cancelled = editor()
  cancelled.performTool(8)
  check(cancelled.exporting, "export returns before PNG completion")
  cancelled.performTool(9)
  run(0.15)
  check(board.string(forType: .string) == "49", "cancel pending export")
  let e = editor()
  check(
    e.toolbar.arrangedSubviews.count == 11
      && e.toolbar.arrangedSubviews.allSatisfy { (($0 as? NSButton)?.image?.size.width ?? 0) > 0 },
    "toolbar icons")
  print("toolbar size", e.toolbar.fittingSize)
  e.performTool(5)
  check(e.marks.count == 1 && e.marks.first?.tool == 4, "undo")
  let orig = board.changeCount
  e.performTool(9)
  check(board.changeCount == orig, "cancel unchanged")
  e.performTool(8)
  waitForExport(e)
  store.poll()
  let picture = store.rows.first!
  check(
    picture.picture && picture.thumbnail() != nil && store.rows.last?.text == "50",
    "copy once and thumbnail")
  let data = board.data(forType: .png)!
  store.add(text: "Kitly 测试")
  store.add(data: data)
  check(store.rows.count == 2 && store.rows.first?.id == picture.id, "reuse duplicate image file")
  check(
    store.matching("kit").count == 1 && store.matching("测试").count == 1
      && store.matching("图片").first?.picture == true && store.matching("xyz").isEmpty,
    "filter history")
  var cached = false
  Task { @MainActor in
    let a = await store.thumbnails.load(picture)
    let b = await store.thumbnails.load(picture)
    cached = a != nil && a === b && a!.width <= 96
  }
  run(0.2)
  check(cached, "reuse decoded thumbnail")
  let bitmap = NSBitmapImageRep(data: data)!
  check(bitmap.pixelsWide == 1080 && bitmap.pixelsHigh == 720, "2x crop")
  check(
    abs(bitmap.size.width - region.width) < 0.15 && abs(bitmap.size.height - region.height) < 0.15,
    "Retina PNG logical dimensions")
  let col = bitmap.colorAt(x: 100, y: 200)!.usingColorSpace(.deviceRGB)!
  print("mask", col)
  check(col.redComponent > 0.1 && col.redComponent < 0.9, "mosaic location")
  check(
    bitmap.colorAt(x: 80, y: 680)!.blueComponent > 0.8
      && bitmap.colorAt(x: 80, y: 680)!.redComponent < 0.2, "orientation")
  let marks = [
    mask, box, Mark(tool: 1, points: [.init(x: 285, y: 340), .init(x: 380, y: 240)]),
    Mark(tool: 2, points: [.init(x: 350, y: 150)], text: "Kitly 测试"),
    Mark(tool: 3, points: [.init(x: 190, y: 290), .init(x: 210, y: 320), .init(x: 260, y: 250)]),
  ]
  let result = render(source, canvas: canvas, selection: region, marks: marks)!
  try! NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])!.write(
    to: URL(fileURLWithPath: "build/fixture.png"))
  store.select(picture)
  check(board.data(forType: .png) == data, "restore png")
  store.add(text: "a")
  store.add(text: "b")
  check(!FileManager.default.fileExists(atPath: picture.file!.path), "file eviction")
  store.add(data: png)
  let stale = store.rows[0].file!
  let next = History(folder: folder, defaults: defaults, board: board, textLimit: 4, imageLimit: 10)
  check(
    !FileManager.default.fileExists(atPath: stale.path) && next.rows.isEmpty && next.limit == 2,
    "relaunch cleanup/settings")
  next.add(text: "123")
  next.add(data: png)
  next.add(text: "123456")
  next.add(text: "45")
  check(next.rows.count == 1 && next.rows[0].text == "45", "capacity and oversize")
  next.clear()
  check(!FileManager.default.fileExists(atPath: folder.path), "exit cleanup")
}

if !CommandLine.arguments.contains("--bench") {
  let host = KeyPanel(
    contentRect: CGRect(origin: .zero, size: canvas),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  let ed = Editor(frame: host.frame, image: source, defaults: defaults)
  host.contentView = ed
  if CommandLine.arguments.contains("--preview") { preview(host, "initial") }
  func checkBrightness(_ stage: String) {
    ed.layoutSubtreeIfNeeded()
    ed.displayIfNeeded()
    let bitmap = ed.bitmapImageRepForCachingDisplay(in: ed.bounds)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    context.translateBy(x: 0, y: CGFloat(bitmap.pixelsHigh))
    context.scaleBy(
      x: CGFloat(bitmap.pixelsWide) / ed.bounds.width,
      y: -CGFloat(bitmap.pixelsHigh) / ed.bounds.height)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    ed.draw(ed.bounds)
    NSGraphicsContext.restoreGraphicsState()
    let white = bitmap.colorAt(x: 10, y: 10)!.usingColorSpace(.deviceRGB)!
    check(white.redComponent > 0.98 && white.greenComponent > 0.98, stage)
  }
  checkBrightness("undimmed before selection")
  func event(_ kind: NSEvent.EventType, _ x: Double, _ y: Double, _ clicks: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(
      with: kind, location: NSPoint(x: x, y: canvas.height - y), modifierFlags: [], timestamp: 0,
      windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1
    )!
  }
  ed.mouseDown(with: event(.leftMouseDown, 620, 410))
  ed.mouseDragged(with: event(.leftMouseDragged, 100, 90))
  ed.mouseUp(with: event(.leftMouseUp, 80, 50))
  checkBrightness("undimmed outside selection")
  ed.layoutSubtreeIfNeeded()
  check(ed.selection == region && !ed.toolbar.isHidden, "reverse drag / toolbar")
  let button = ed.toolbar.arrangedSubviews[0] as! NSButton
  button.performClick(nil)
  check(ed.active == 0, "select rectangle")
  ed.mouseDown(with: event(.leftMouseDown, 300, 130))
  ed.mouseDragged(with: event(.leftMouseDragged, 455, 222))
  ed.mouseUp(with: event(.leftMouseUp, 455, 222))
  check(ed.marks.last?.points.last == CGPoint(x: 455, y: 222), "rectangle drag")
  ed.performTool(2)
  ed.mouseDown(with: event(.leftMouseDown, 335, 159))
  ed.input?.stringValue = "Kitly"
  ed.commitText()
  check(ed.marks.last?.text == "Kitly", "text commit")
  ed.performTool(4)
  ed.mouseDown(with: event(.leftMouseDown, 103, 105))
  ed.mouseUp(with: event(.leftMouseUp, 255, 205))
  ed.layoutSubtreeIfNeeded()
  if let rep = ed.bitmapImageRepForCachingDisplay(in: ed.bounds) {
    ed.cacheDisplay(in: ed.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/editor.png"))
  }
  for case let button as NSButton in ed.toolbar.arrangedSubviews {
    let point = button.convert(NSPoint(x: 17, y: 17), to: ed.superview)
    check(ed.hitTest(point) === button, "toolbar hit \(button.tag)")
  }
  preview(host, "editor")
  host.orderOut(nil)
  let pins = Pins()
  ed.pin = { pins.add($0, rect: $1) }
  ed.performTool(6)
  let w = pins.windows.values.first!
  check(w.frame.size == region.size, "pin dimensions")
  let scroll = CGEvent(
    scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
  (w.contentView as! PinView).scrollWheel(with: NSEvent(cgEvent: scroll)!)
  check(w.frame.size.width > region.width && w.frame.size.height > region.height, "pin scroll zoom")
  (w.contentView as! PinView).mouseDown(with: event(.leftMouseDown, 300, 150, 2))
  check(pins.windows.isEmpty, "double-click closes")
  let key = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
    windowNumber: host.windowNumber, context: nil, characters: "\u{1b}",
    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
  var escaped = false
  host.escape = { escaped = true }
  host.sendEvent(key)
  check(escaped, "Esc")
  let prior = board.changeCount
  pins.add(source, rect: region)
  pins.add(source, rect: region.offsetBy(dx: 20, dy: 20))
  let first = pins.windows.values.first!
  first.sendEvent(key)
  check(
    pins.windows.count == 1 && !first.isVisible && board.changeCount == prior,
    "Esc closes only current pin")
  pins.windows.values.first?.escape?()
  check(pins.windows.isEmpty, "all pins closed")
  let crop = render(source, canvas: canvas, selection: region, marks: ed.marks)!
  let previewBitmap = NSBitmapImageRep(cgImage: crop)
  let file = folder.appendingPathComponent("annotation.png")
  try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try! previewBitmap.representation(using: .png, properties: [:])!.write(to: file, options: .atomic)
  let loaded = NSBitmapImageRep(data: try! Data(contentsOf: file))!
  check(
    loaded.pixelsWide == 1080 && loaded.pixelsHigh == 720
      && loaded.colorAt(x: 440, y: 180)!.greenComponent < 0.6, "PNG save and rectangle")
  check(CaptureMode.current(defaults) == .live, "default live region")
  defaults.set("frozen", forKey: CaptureMode.key)
  check(CaptureMode.current(defaults) == .frozen, "persist frozen screen")
  let picker = Editor(frame: CGRect(origin: .zero, size: canvas), image: nil, defaults: defaults)
  host.contentView = picker
  let front = CGRect(x: 30, y: 40, width: 220, height: 110)
  picker.targets = [front, picker.bounds]
  var chosen: CGRect?
  picker.requestRegion = { chosen = $0 }
  picker.previewWindow(at: CGPoint(x: 90, y: 60))
  check(picker.selection == front && chosen == nil, "preview frontmost window")
  picker.mouseDown(with: event(.leftMouseDown, 90, 60))
  picker.mouseUp(with: event(.leftMouseUp, 90, 60))
  check(chosen == front, "single click picks window")
  check(
    WindowTargets.clip(
      CGRect(x: -200, y: 10, width: 350, height: 400),
      to: CGRect(x: -800, y: 0, width: 800, height: 300))
      == CGRect(x: 600, y: 10, width: 200, height: 290), "clip on secondary display")
  let live = Editor(frame: CGRect(origin: .zero, size: canvas), image: nil, defaults: defaults)
  host.contentView = live
  var requested: CGRect?
  live.targets = [front]
  live.requestRegion = { requested = $0 }
  live.mouseDown(with: event(.leftMouseDown, 80, 50))
  live.mouseDragged(with: event(.leftMouseDragged, 620, 410))
  check(requested == nil, "no capture until mouse release")
  live.mouseUp(with: event(.leftMouseUp, 620, 410))
  check(requested == region && !live.ready, "request precise live selection")
  live.installRegion(source.cropping(to: pixelRect(region, canvas, source))!)
  live.layoutSubtreeIfNeeded()
  check(live.ready, "live selection becomes editable")
  live.performTool(0)
  live.mouseDown(with: event(.leftMouseDown, 300, 130))
  live.mouseUp(with: event(.leftMouseUp, 455, 222))
  live.performTool(10)
  live.layoutSubtreeIfNeeded()
  check(!live.palette.isHidden && live.palette.arrangedSubviews.count == 8, "color palette opens")
  let blue = live.palette.arrangedSubviews[4] as! NSButton
  check(
    live.hitTest(blue.convert(CGPoint(x: 15, y: 15), to: live.superview)) === blue, "swatch hit")
  blue.performClick(nil)
  check(live.palette.isHidden && Ink.current(defaults) == 0x007aff, "blue persists")
  live.mouseDown(with: event(.leftMouseDown, 480, 260))
  live.mouseUp(with: event(.leftMouseUp, 540, 320))
  live.performTool(2)
  live.mouseDown(with: event(.leftMouseDown, 320, 152))
  live.input?.stringValue = "Kitly"
  live.commitText()
  check(
    Ink.rgb(live.marks[0].color) == 0xff3b30 && Ink.rgb(live.marks[1].color) == 0x007aff
      && Ink.rgb(live.marks[2].color) == 0x007aff, "independent ink and text")
  live.performTool(4)
  live.mouseDown(with: event(.leftMouseDown, 103, 105))
  live.mouseUp(with: event(.leftMouseUp, 255, 205))
  live.performTool(10)
  live.layoutSubtreeIfNeeded()
  if CommandLine.arguments.contains("--preview") {
    live.targets = [front]
    live.requestRegion = nil
    host.backgroundColor = .white
    preview(host, "palette")
    host.orderOut(nil)
  }
  var liveData: Data?
  live.copyImage = { liveData = $0 }
  live.performTool(8)
  waitForExport(live)
  let out = NSBitmapImageRep(data: liveData!)!
  check(out.pixelsWide == 1080 && out.pixelsHigh == 720, "region captured at native pixels")
  check(abs(out.size.width - region.width) < 0.15, "live PNG logical width")
  let redPixel = out.colorAt(x: 440, y: 180)!.usingColorSpace(.deviceRGB)!
  let bluePixel = out.colorAt(x: 800, y: 440)!.usingColorSpace(.deviceRGB)!
  let mosaic = out.colorAt(x: 100, y: 200)!.usingColorSpace(.deviceRGB)!
  check(
    redPixel.redComponent > 0.8 && redPixel.greenComponent < 0.55 && bluePixel.blueComponent > 0.8
      && bluePixel.redComponent < 0.3, "two colors at correct offsets")
  check(mosaic.redComponent > 0.1 && mosaic.redComponent < 0.9, "live mosaic offset")
  check(Ink.rgb(Ink.color(0x5279ce)) == 0x5279ce, "custom RGB round trip")
  for _ in 0..<3 {
    weak var released: Editor?
    autoreleasepool {
      let capture = Capture()
      let view = editor()
      released = view
      let win = KeyPanel(
        contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      win.contentView = view
      capture.panel = win
      capture.close()
    }
    run(0.04)
    check(released == nil, "release editor")
  }
}

if !CommandLine.arguments.contains("--bench") {
  let d = AppDelegate()
  d.history = History(folder: folder, defaults: defaults, board: board)
  board.clearContents()
  board.setString("private", forType: .string)
  board.setString("1", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
  d.history.poll()
  check(d.history.rows.isEmpty, "skip concealed")
  board.clearContents()
  board.setString("hello", forType: .string)
  d.history.poll()
  board.clearContents()
  board.setData(png, forType: .png)
  d.history.poll()
  check(d.history.rows.count == 2 && d.history.rows[0].picture, "external text/png")
  d.showHistory()
  run(0.35)
  let p = d.popup!
  check(p.frame.height == 192, "compact two-row panel")
  if let view = p.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
    view.cacheDisplay(in: view.bounds, to: rep)
    let x = rep.pixelsWide * 240 / 390
    let first = rep.colorAt(x: x, y: rep.pixelsHigh * 80 / Int(view.bounds.height))!
    let second = rep.colorAt(x: x, y: rep.pixelsHigh * 125 / Int(view.bounds.height))!
    check(abs(first.redComponent - second.redComponent) < 0.02, "no initial row highlight")
    try! rep.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/history.png"))
  }
  preview(p, "clipboard")
  var keyPanel = p
  func keyEvent(_ key: UInt16, _ chars: String) {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: keyPanel.windowNumber, context: nil, characters: chars,
      charactersIgnoringModifiers: chars, isARepeat: false, keyCode: key)!
    keyPanel.sendEvent(event)
    run(0.08)
  }
  keyEvent(125, "\u{f701}")
  keyEvent(125, "\u{f701}")
  keyEvent(36, "\r")
  check(d.popup == nil && board.string(forType: .string) == "hello", "history keyboard")
  board.clearContents()
  d.showHistory()
  run(0.25)
  keyPanel = d.popup!
  keyEvent(4, "h")
  keyEvent(14, "e")
  keyEvent(36, "\r")
  check(d.popup == nil && board.string(forType: .string) == "hello", "type to filter then return")
  func clickRow(_ x: CGFloat, _ y: CGFloat) {
    d.showHistory()
    run(0.2)
    let panel = d.popup!
    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let click = NSEvent.mouseEvent(
        with: kind, location: CGPoint(x: x, y: panel.frame.height - y),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      if kind == .leftMouseDown, let root = panel.contentView?.superview {
        let hit = root.hitTest(click.locationInWindow)
        check(hit?.acceptsFirstMouse(for: click) == true, "row accepts first click")
      }
      panel.sendEvent(click)
      run(0.04)
    }
  }
  clickRow(36, 80)
  check(d.popup == nil && board.data(forType: .png) == png, "click thumbnail")
  clickRow(345, 125)
  check(
    d.popup == nil && board.string(forType: .string) == "hello", "click empty space on text row")
  if CommandLine.arguments.contains("--preview") {
    let prefs = NSWindow(
      contentViewController: NSHostingController(rootView: Preferences(store: d.history)))
    prefs.title = "Kitly 设置"
    prefs.styleMask = [.titled, .closable]
    prefs.center()
    preview(prefs, "prefs")
    prefs.orderOut(nil)
  }
  d.history.clear()
}
if !CommandLine.arguments.contains("--bench") {
  check(
    render(source, canvas: canvas, selection: CGRect(origin: .zero, size: canvas), marks: [])
      === source, "no pixel copy for unmarked full image")
  let selector = Editor(
    frame: CGRect(origin: .zero, size: canvas), image: source, defaults: defaults,
    selectionOnly: true)
  let shot = selector.takeFrozenRegion(region)!
  check(shot.width == 1080 && shot.height == 720, "detached frozen crop")
  let capture = Capture()
  let screen = NSScreen.screens.first!.frame
  let rect = CGRect(
    x: screen.minX + 6, y: screen.minY + 6, width: region.width + 4, height: region.height + 4)
  let win = KeyPanel(
    contentRect: rect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  win.isReleasedWhenClosed = false
  win.ignoresMouseEvents = true
  let local = Editor(frame: CGRect(origin: .zero, size: rect.size), image: nil, defaults: defaults)
  win.contentView = local
  capture.panel = win
  win.orderFrontRegardless()
  let inner = local.bounds.insetBy(dx: 2, dy: 2)
  local.editLocal(shot, selection: inner, screen: screen)
  run(0.1)
  let tools = local.toolbar.window!
  check(tools !== win && tools.parent === win && tools.isVisible, "separate toolbar")
  check(
    screen.contains(tools.frame) && !tools.frame.intersects(win.frame),
    "bottom edge toolbar flips above selection")
  let colorButton = local.toolbar.arrangedSubviews.first { $0.tag == 10 } as! NSButton
  colorButton.performClick(nil)
  run(0.04)
  check(
    local.palette.window?.parent === win && local.palette.window?.isVisible == true,
    "detached color picker")
  let swatch = local.palette.arrangedSubviews[0] as! NSButton
  swatch.performClick(nil)
  check(local.palette.window == nil && tools.isVisible, "dismiss only palette")
  colorButton.performClick(nil)
  check(local.palette.window?.isVisible == true, "reopen palette")
  var pinned: CGRect?
  local.pin = { _, r in pinned = r }
  local.performTool(6)
  check(pinned == win.frame.insetBy(dx: 2, dy: 2), "pin preserves global placement")
  var copied: Data?
  local.copyImage = { copied = $0 }
  local.finish = { capture.close() }
  local.performTool(8)
  waitForExport(local)
  let decoded = NSBitmapImageRep(data: copied!)!
  check(
    decoded.pixelsWide == 1080 && decoded.pixelsHigh == 720 && abs(decoded.size.width - 540) < 0.15,
    "direct PNG with Retina metadata")
  check(
    !win.isVisible && !tools.isVisible && local.palette.window == nil && capture.panel == nil,
    "close dependent windows")
  // SelectionDrag & cursor state tests
  let boxScreen = CGRect(x: 0, y: 0, width: 1000, height: 800)
  let baseRect = CGRect(x: 100, y: 120, width: 200, height: 150)
  check(SelectionDrag.hit(CGPoint(x: 200, y: 195), in: baseRect) == (0, 0), "hit center")
  check(SelectionDrag.hit(CGPoint(x: 100, y: 270), in: baseRect) == (-1, 1), "hit top-left")
  check(SelectionDrag.hit(CGPoint(x: 300, y: 120), in: baseRect) == (1, -1), "hit bottom-right")
  let moved = SelectionDrag(original: baseRect, start: CGPoint(x: 200, y: 195), x: 0, y: 0)
    .rect(at: CGPoint(x: 1900, y: 195), within: boxScreen, scale: 2)
  check(moved.maxX == boxScreen.maxX && moved.size == baseRect.size, "move clamps to screen")
  let resized = SelectionDrag(original: baseRect, start: CGPoint(x: 300, y: 120), x: 1, y: -1)
    .rect(at: CGPoint(x: 310.26, y: 110.26), within: boxScreen, scale: 2)
  check(
    resized == CGRect(x: 100, y: 110.5, width: 210.5, height: 159.5),
    "resize aligns to Retina pixels")
  let selectorCursor = Editor(
    frame: CGRect(origin: .zero, size: canvas), image: nil, defaults: defaults, selectionOnly: true)
  check(
    selectorCursor.cursor(at: CGPoint(x: 100, y: 100)) == .crosshair,
    "selector triggers crosshair cursor")
  let localCursor = Editor(
    frame: CGRect(origin: .zero, size: CGSize(width: 212, height: 162)), image: nil,
    defaults: defaults)
  localCursor.editLocal(
    shot, selection: CGRect(x: 6, y: 6, width: 200, height: 150), screen: boxScreen)
  check(localCursor.cursor(at: CGPoint(x: 106, y: 81)) == .openHand, "adjust center openHand")
  check(
    localCursor.cursor(at: CGPoint(x: 6, y: 81)) == .resizeLeftRight, "adjust left edge cursor")
  check(localCursor.cursor(at: CGPoint(x: 106, y: 6)) == .resizeUpDown, "adjust top edge cursor")
  localCursor.performTool(0)
  check(
    localCursor.cursor(at: CGPoint(x: 106, y: 81)) == .crosshair,
    "drawing tool center crosshair")
  check(
    localCursor.cursor(at: CGPoint(x: 6, y: 81)) == .resizeLeftRight,
    "drawing tool midpoint handle resize")
  localCursor.marks = [box]
  check(!localCursor.canAdjust, "mark locks selection adjustment")
  check(
    localCursor.cursor(at: CGPoint(x: 6, y: 81)) == .crosshair, "locked edge returns crosshair")
  localCursor.performTool(5)
  check(
    localCursor.canAdjust && localCursor.cursor(at: CGPoint(x: 106, y: 81)) == .openHand,
    "undo all marks unlocks adjustment and openHand")
  localCursor.dismissTools()
}
