import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

final class KeyPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  var escape: (() -> Void)?
  var resign: (() -> Void)?
  override func cancelOperation(_ sender: Any?) { escape?() }
  override func resignKey() {
    super.resignKey()
    resign?()
  }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown && event.keyCode == 53 {
      escape?()
      return
    }
    super.sendEvent(event)
  }
}

// Quartz supplies front-to-back bounds in the same top-left coordinate system as SCDisplay.
enum WindowTargets {
  static func frames(on display: CGRect) -> [CGRect] {
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    return windows.compactMap { info in
      guard info[kCGWindowLayer as String] as? Int == 0,
        (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
        let bounds = info[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds),
        let local = clip(frame, to: display)
      else { return nil }
      return local
    }
  }
  static func clip(_ frame: CGRect, to display: CGRect) -> CGRect? {
    let visible = display.intersection(frame)
    guard visible.width >= 2, visible.height >= 2 else { return nil }
    return visible.offsetBy(dx: -display.minX, dy: -display.minY)
  }
}

final class Capture {
  var panel: KeyPanel?
  private var selector: KeyPanel?
  private var queuedTool: Int?
  private var preferredTool = -1
  let pins = Pins()
  var copyImage: (Data) -> Void = { _ in }
  var busy = false
  var showPermissionMenu: () -> Void = {}
  // Explicit local diagnostic. No authorization prompt, editor, pasteboard access or saved pixels.
  @MainActor static func verifyScreen() async {
    guard CGPreflightScreenCaptureAccess() else {
      print("ScreenCapture: not authorized")
      return
    }
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      guard let display = content.displays.first else {
        print("ScreenCapture: no display")
        return
      }
      for n in 1...2 {
        let frame = try await grab(
          display, region: CGRect(x: 32 * n, y: 24 * n, width: 8, height: 8), scale: 2)
        print("ScreenCapture sample", n, frame.width, frame.height)
      }
    } catch { print("ScreenCapture error:", error.localizedDescription) }
  }
  private let accessKey = "screenPermissionRequested.stable.v1"
  func requestAccess() {
    if CGPreflightScreenCaptureAccess() { return }
    if !UserDefaults.standard.bool(forKey: accessKey) {
      UserDefaults.standard.set(true, forKey: accessKey)
      if CGRequestScreenCaptureAccess() {
        DispatchQueue.main.async { self.start() }
        return
      }
    }
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
  }
  func start() {
    guard panel == nil, !busy else { return }
    busy = true
    Task { @MainActor in
      defer { busy = false }
      try? await Task.sleep(nanoseconds: 160_000_000)
      guard CGPreflightScreenCaptureAccess() else {
        if UserDefaults.standard.bool(forKey: accessKey) {
          showPermissionMenu()
        } else {
          requestAccess()
        }
        return
      }
      do {
        guard
          let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
          let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
            as? NSNumber
        else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == number.uint32Value })
        else { throw CocoaError(.fileReadUnknown) }
        if CaptureMode.current() == .live {
          show(nil, on: screen, display: display)
        } else {
          let image = try await Self.grab(
            display, region: CGRect(origin: .zero, size: screen.frame.size),
            scale: screen.backingScaleFactor)
          show(image, on: screen, display: display)
        }
      } catch { notifyUser("截图失败", error.localizedDescription) }
    }
  }
  static func grab(_ display: SCDisplay, region: CGRect, scale: CGFloat) async throws -> CGImage {
    // The rect API captures the compositor's image, including window decorations.
    // Give it whole points so it never expands a half-point request asymmetrically.
    if #available(macOS 15.2, *) {
      let box = region.integral
      let global = box.offsetBy(dx: display.frame.minX, dy: display.frame.minY)
      let frame = try await SCScreenshotManager.captureImage(in: global)
      guard frame.width == Int((box.width * scale).rounded()),
        frame.height == Int((box.height * scale).rounded())
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      if box == region { return frame }
      let offset = region.offsetBy(dx: -box.minX, dy: -box.minY)
      guard let crop = frame.cropping(to: pixelRect(offset, box.size, frame)) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return crop
    }

    // Older macOS releases can resample small sourceRect captures. Crop at native resolution.
    let cfg = SCStreamConfiguration()
    cfg.width = Int((display.frame.width * scale).rounded())
    cfg.height = Int((display.frame.height * scale).rounded())
    cfg.captureResolution = .best
    cfg.showsCursor = false
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filter, configuration: cfg)
    guard let crop = image.cropping(to: pixelRect(region, display.frame.size, image)) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return crop
  }
  private static var backgroundCursorReady = false
  private static func enableBackgroundCursor() {
    guard !backgroundCursorReady else { return }
    backgroundCursorReady = true
    typealias ConnFn = @convention(c) () -> UInt32
    typealias SetPropFn = @convention(c) (UInt32, UInt32, CFString, CFTypeRef) -> Int32
    guard
      let handle = dlopen(
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
      let connSym = dlsym(handle, "CGSMainConnectionID"),
      let setSym = dlsym(handle, "CGSSetConnectionProperty")
    else { return }
    let conn = unsafeBitCast(connSym, to: ConnFn.self)()
    let setProp = unsafeBitCast(setSym, to: SetPropFn.self)
    _ = setProp(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
  }
  private func makePanel(_ rect: CGRect) -> KeyPanel {
    let win = KeyPanel(
      contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    win.setFrame(rect, display: false)
    win.level = .screenSaver
    win.animationBehavior = .none
    win.hasShadow = false
    win.isOpaque = false
    win.backgroundColor = .clear
    win.hidesOnDeactivate = false
    win.acceptsMouseMovedEvents = true
    win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    win.isReleasedWhenClosed = false
    win.escape = { [weak self] in self?.close() }
    return win
  }

  func show(_ image: CGImage?, on screen: NSScreen, display: SCDisplay) {
    Self.enableBackgroundCursor()
    let scale = screen.backingScaleFactor
    let win = makePanel(screen.frame)
    let view = Editor(
      frame: NSRect(origin: .zero, size: screen.frame.size), image: image, selectionOnly: true)
    view.targets = WindowTargets.frames(on: display.frame)
    selector = win
    view.queueTool = { [weak self] tag in self?.queuedTool = tag }
    view.requestRegion = { [weak self, weak win, weak view] region in
      guard let self, let win, let view, self.panel === win else { return }
      let screenRect = win.convertToScreen(view.convert(region, to: nil))
      // Reuse a view of the original frozen frame while adjustments are possible.
      // Only long-lived pins need storage independent of the screen image.
      let frozen = image.flatMap { $0.cropping(to: pixelRect(region, view.bounds.size, $0)) }
      let ignoreClicks = win.ignoresMouseEvents
      // Only the cleared selection layer stays key while the compositor takes
      // the snapshot. Ordering an empty editor before the grab allocates
      // extra graphics surfaces. Keep Escape working until the frame arrives.
      CATransaction.flush()
      Task { @MainActor [weak self, weak win] in
        guard let self, let win, self.panel === win else { return }
        do {
          let shot: CGImage
          if image == nil {
            shot = try await Self.grab(display, region: region, scale: scale)
          } else if let frozen {
            shot = frozen
          } else {
            throw CocoaError(.fileReadCorruptFile)
          }
          guard self.panel === win else { return }
          win.orderOut(nil)
          self.presentEditor(
            shot, screenRect: screenRect, screen: screen.frame, ignoreClicks: ignoreClicks)
        } catch {
          guard self.panel === win else { return }
          self.close()
          notifyUser("选区截图失败", error.localizedDescription)
        }
      }
    }
    win.contentView = view
    panel = win
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(view)
    view.refreshCursor()
    view.previewWindow(at: view.convert(win.mouseLocationOutsideOfEventStream, from: nil))
  }

  private func presentEditor(
    _ shot: CGImage, screenRect: CGRect, screen: CGRect, ignoreClicks: Bool
  ) {
    let local = makePanel(screenRect.insetBy(dx: -6, dy: -6).integral)
    local.ignoresMouseEvents = ignoreClicks
    let editor = Editor(frame: NSRect(origin: .zero, size: local.frame.size), image: nil)
    local.contentView = editor
    panel = local
    editor.finish = { [weak self] in self?.close() }
    editor.copyImage = copyImage
    editor.detachPin = (selector?.contentView as? Editor)?.hasFrozenSource == true
    editor.pin = { [weak self] image, rect in self?.pins.add(image, rect: rect) }
    editor.queueTool = { [weak self] tag in self?.queuedTool = tag }
    editor.adjust = { [weak self, weak local] rect, final in
      guard let self, let local, self.panel === local, let guide = self.selector,
        let view = guide.contentView as? Editor
      else { return }
      if rect.isNull {
        local.contentView?.layer?.opacity = 1
        guide.orderOut(nil)
        return
      }
      if final {
        self.preferredTool = (local.contentView as? Editor)?.active ?? -1
        self.panel = guide
        self.dispose(local)
        guide.ignoresMouseEvents = ignoreClicks
        guide.makeKeyAndOrderFront(nil)
        guide.makeFirstResponder(view)
      } else if !guide.isVisible {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        local.contentView?.layer?.opacity = 0
        CATransaction.commit()
        guide.ignoresMouseEvents = true
        guide.orderFrontRegardless()
        local.orderFrontRegardless()
      }
      view.previewRegion(rect, final: final)
    }
    let selection = editor.convert(local.convertFromScreen(screenRect), from: nil)
    local.makeKeyAndOrderFront(nil)
    local.makeFirstResponder(editor)
    editor.editLocal(shot, selection: selection, screen: screen)
    if preferredTool >= 0 { editor.performTool(preferredTool) }
    if let tag = queuedTool {
      queuedTool = nil
      editor.performTool(tag)
    }
  }

  func close() {
    guard let win = panel else { return }
    let restoreCursor = !win.ignoresMouseEvents
    panel = nil
    queuedTool = nil
    preferredTool = -1
    if let selector, selector !== win { dispose(selector) }
    selector = nil
    dispose(win)
    if restoreCursor { NSCursor.arrow.set() }
  }
  private func dispose(_ win: KeyPanel) {
    (win.contentView as? Editor)?.dismissTools()
    win.orderOut(nil)
    win.contentView = nil
    win.close()
  }
}

func pixelRect(_ rect: CGRect, _ size: CGSize, _ image: CGImage) -> CGRect {
  let sx = CGFloat(image.width) / size.width
  let sy = CGFloat(image.height) / size.height
  return CGRect(
    x: rect.minX * sx, y: rect.minY * sy, width: rect.width * sx, height: rect.height * sy
  ).integral
}

// Keep the controls legible even when a saturated image shows through the glass.
final class ToolStrip: NSStackView {
  override func draw(_ dirtyRect: NSRect) {
    let dark = window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    NSColor(white: dark ? 0.11 : 1, alpha: dark ? 0.63 : 0.49).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    super.draw(dirtyRect)
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
    for button in arrangedSubviews { button.needsDisplay = true }
  }
}

private final class ToolButton: NSButton {
  var picked = false {
    didSet {
      contentTintColor = picked ? .white : .labelColor
      needsDisplay = true
    }
  }
  private var over = false { didSet { needsDisplay = true } }
  private var tracker: NSTrackingArea?
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracker { removeTrackingArea(tracker) }
    let area = NSTrackingArea(
      rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self)
    addTrackingArea(area)
    tracker = area
  }
  override func mouseEntered(with event: NSEvent) {
    over = true
    if window?.ignoresMouseEvents == false { NSCursor.arrow.set() }
  }
  override func mouseExited(with event: NSEvent) { over = false }
  override func draw(_ rect: NSRect) {
    if picked || over || isHighlighted {
      let tint =
        picked
        ? NSColor.controlAccentColor
        : NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.18 : 0.09)
      tint.setFill()
      let side = min(bounds.width, bounds.height) - 2
      NSBezierPath(
        ovalIn: CGRect(
          x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
      ).fill()
    }
    super.draw(rect)
  }
}

private final class ColorStrip: NSStackView {
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
  }
}

private final class ToolPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  init(parent: NSWindow, content: NSView, rect: CGRect) {
    super.init(
      contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    animationBehavior = .none
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    hidesOnDeactivate = false
    level = parent.level
    ignoresMouseEvents = parent.ignoresMouseEvents
    content.removeFromSuperview()
    content.frame = CGRect(origin: .zero, size: rect.size)
    contentView = content
    setFrame(rect, display: false)
    parent.addChildWindow(self, ordered: .above)
    orderFrontRegardless()
  }
  func dismiss() {
    parent?.removeChildWindow(self)
    orderOut(nil)
    contentView = nil
    close()
  }
}

/// Operates in macOS screen coordinates (positive Y points up).
struct SelectionDrag {
  let original: CGRect
  let start: CGPoint
  let x: Int
  let y: Int
  static func hit(_ p: CGPoint, in r: CGRect) -> (Int, Int) {
    func axis(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int {
      let reach = min(6, (high - low) / 3)
      if value <= low + reach { return -1 }
      if value >= high - reach { return 1 }
      return 0
    }
    return (axis(p.x, r.minX, r.maxX), axis(p.y, r.minY, r.maxY))
  }
  func rect(at p: CGPoint, within screen: CGRect, scale: CGFloat) -> CGRect {
    let dx = ((p.x - start.x) * scale).rounded() / scale
    let dy = ((p.y - start.y) * scale).rounded() / scale
    func clamp(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { min(b, max(a, v)) }
    if x == 0 && y == 0 {
      return CGRect(
        x: clamp(original.minX + dx, screen.minX, screen.maxX - original.width),
        y: clamp(original.minY + dy, screen.minY, screen.maxY - original.height),
        width: original.width, height: original.height)
    }
    let left = x < 0 ? clamp(original.minX + dx, screen.minX, original.maxX - 2) : original.minX
    let right = x > 0 ? clamp(original.maxX + dx, original.minX + 2, screen.maxX) : original.maxX
    let bottom = y < 0 ? clamp(original.minY + dy, screen.minY, original.maxY - 2) : original.minY
    let top = y > 0 ? clamp(original.maxY + dy, original.minY + 2, screen.maxY) : original.maxY
    return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
  }
}

class Editor: NSView {
  var queueTool: ((Int) -> Void)?
  var adjust: ((CGRect, Bool) -> Void)?
  private var drag: SelectionDrag?
  private var pendingMove: CGRect?
  private var moveTask: DispatchWorkItem?
  var canAdjust: Bool {
    ready && !waiting && !exporting && marks.isEmpty && draft == nil && input == nil
      && desktop != nil
  }
  private var globalRect: CGRect? {
    window?.convertToScreen(convert(selection, to: nil))
  }
  private func invalidatedTools() {
    needsDisplay = true
    window?.invalidateCursorRects(for: self)
    refreshCursor()
  }
  private func beginAdjust(_ event: NSEvent) -> Bool {
    guard canAdjust, adjust != nil, let window, let rect = globalRect else { return false }
    let p = window.convertPoint(toScreen: event.locationInWindow)
    let (x, y) = SelectionDrag.hit(p, in: rect)
    if active >= 0 && rect.contains(p) {
      // The visible handles still resize; the rest of the interior draws.
      let handleX = [rect.minX, rect.midX, rect.maxX].contains { abs($0 - p.x) <= 4 }
      let handleY = [rect.minY, rect.midY, rect.maxY].contains { abs($0 - p.y) <= 4 }
      if !(handleX && handleY && (x != 0 || y != 0)) { return false }
    }
    drag = SelectionDrag(original: rect, start: p, x: x, y: y)
    refreshCursor(for: convert(event.locationInWindow, from: nil))
    return true
  }
  private var priorPreview: CGRect?
  private func updateAdjust(_ event: NSEvent, done: Bool) {
    guard let drag, let window, let desktop else { return }
    let rect = drag.rect(
      at: window.convertPoint(toScreen: event.locationInWindow), within: desktop,
      scale: window.backingScaleFactor)
    if done { self.drag = nil }
    if !done && priorPreview == rect { return }
    guard rect != drag.original || priorPreview != nil else { return }
    priorPreview = rect
    if done {
      commitAdjustment(rect)
    } else {
      if layer == nil { needsDisplay = true }
      adjust?(rect, false)
      if let bar = toolPanel {
        let frame = place(
          bar.frame.size, below: rect, x: rect.maxX - bar.frame.width, gap: 8, screen: desktop)
        bar.setFrameOrigin(frame.origin)
      }
    }
  }
  private func commitAdjustment(_ rect: CGRect) {
    moveTask?.cancel()
    moveTask = nil
    pendingMove = nil
    priorPreview = nil
    if rect == globalRect {
      adjust?(.null, false)
      needsDisplay = true
      refreshCursor()
      return
    }
    waiting = true
    adjust?(rect, true)
  }
  override func keyDown(with event: NSEvent) {
    guard canAdjust, adjust != nil, drag == nil, let desktop, let window,
      let rect = pendingMove ?? globalRect
    else {
      super.keyDown(with: event)
      return
    }
    let delta: CGPoint
    switch event.keyCode {
    case 123: delta = CGPoint(x: -1, y: 0)
    case 124: delta = CGPoint(x: 1, y: 0)
    case 125: delta = CGPoint(x: 0, y: -1)
    case 126: delta = CGPoint(x: 0, y: 1)
    default:
      super.keyDown(with: event)
      return
    }
    let scale = window.backingScaleFactor
    let next = SelectionDrag(original: rect, start: .zero, x: 0, y: 0).rect(
      at: CGPoint(x: delta.x / scale, y: delta.y / scale), within: desktop, scale: scale)
    guard next != rect else { return }
    hidePalette()
    pendingMove = next
    if layer == nil { needsDisplay = true }
    adjust?(next, false)
    moveTask?.cancel()
    let task = DispatchWorkItem { [weak self] in
      guard let self, let next = self.pendingMove else { return }
      self.commitAdjustment(next)
    }
    moveTask = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: task)
  }
  func previewRegion(_ screenRect: CGRect, final: Bool) {
    guard let window else { return }
    selection = convert(window.convertFromScreen(screenRect), from: nil)
    waiting = final
    needsDisplay = true
    displayIfNeeded()
    if final { requestRegion?(selection) }
  }

  private var toolPanel: ToolPanel?
  private var palettePanel: ToolPanel?
  private var desktop: CGRect?
  func dismissTools() {
    exporting = false
    moveTask?.cancel()
    pendingMove = nil
    hidePalette()
    toolPanel?.dismiss()
    toolPanel = nil
  }
  private func hidePalette() {
    palettePanel?.dismiss()
    palettePanel = nil
    palette.isHidden = true
  }
  func takeFrozenRegion(_ rect: CGRect) -> CGImage? {
    guard let source = image else { return nil }
    defer {
      background = nil
      image = nil
    }
    // An ordinary CGImage subimage retains its full parent. Detach it once here.
    return render(source, canvas: bounds.size, selection: rect, marks: [], detachCrop: true)
  }
  func editLocal(_ shot: CGImage, selection: CGRect, screen: CGRect) {
    self.selection = selection
    self.desktop = screen
    waiting = true
    installRegion(shot)
  }
  private func place(_ size: CGSize, below anchor: CGRect, x: CGFloat, gap: CGFloat, screen: CGRect)
    -> CGRect
  {
    let left = min(screen.maxX - size.width - 4, max(screen.minX + 4, x))
    let below = anchor.minY - gap - size.height
    let y = below >= screen.minY + 4 ? below : min(screen.maxY - size.height - 4, anchor.maxY + gap)
    return CGRect(origin: CGPoint(x: left.rounded(), y: y.rounded()), size: size)
  }
  var detachPin = false
  var hasFrozenSource: Bool { image != nil }
  private var image: CGImage?
  private var background: NSImage?
  private var imageFrame: CGRect
  var requestRegion: ((CGRect) -> Void)?
  private var waiting = false
  private let defaults: UserDefaults
  private var inkRGB: Int
  private var inkColor: NSColor { Ink.color(inkRGB) }
  var copyImage: (Data) -> Void = { _ in }
  var finish: () -> Void = {}
  var start = CGPoint.zero
  var selection = CGRect.zero
  var ready = false
  let toolbar = ToolStrip()
  let palette: NSStackView = ColorStrip()
  private let inkButton = ToolButton()
  private func swatch(_ rgb: Int, selected: Bool = false) -> NSImage {
    let color = Ink.color(rgb)
    return NSImage(size: NSSize(width: 24, height: 24), flipped: false) { box in
      let dot = NSBezierPath(ovalIn: box.insetBy(dx: 3, dy: 3))
      color.setFill()
      dot.fill()
      NSColor.gray.withAlphaComponent(0.55).setStroke()
      dot.stroke()
      if selected {
        let ring = NSBezierPath(ovalIn: box.insetBy(dx: 1, dy: 1))
        NSColor.controlAccentColor.setStroke()
        ring.lineWidth = 1.5
        ring.stroke()
      }
      return true
    }
  }
  private func setupPalette() {
    inkButton.tag = 10
    inkButton.toolTip = "标注颜色"
    inkButton.setAccessibilityLabel("标注颜色")
    inkButton.image = swatch(inkRGB)
    inkButton.isBordered = false
    inkButton.target = self
    inkButton.action = #selector(choose(_:))
    inkButton.widthAnchor.constraint(equalToConstant: 34).isActive = true
    inkButton.heightAnchor.constraint(equalToConstant: 34).isActive = true
    toolbar.insertArrangedSubview(inkButton, at: 4)
    palette.orientation = .horizontal
    palette.spacing = 2
    palette.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
    palette.wantsLayer = true
    palette.layer?.cornerRadius = 20
    palette.layer?.borderWidth = 0.5
    palette.layer?.borderColor = NSColor.gray.cgColor
    palette.isHidden = true
    addSubview(palette)
  }
  private func togglePalette() {
    if !palette.isHidden {
      hidePalette()
      return
    }
    for b in palette.arrangedSubviews {
      palette.removeArrangedSubview(b)
      b.removeFromSuperview()
    }
    var colors = Ink.palette
    if let saved = defaults.object(forKey: "customInkRGB") as? Int,
      !colors.contains(where: { $0.1 == saved })
    {
      colors.append(("自定义颜色", saved))
    }
    for (name, rgb) in colors {
      let button = ToolButton(
        image: swatch(rgb, selected: rgb == inkRGB), target: self, action: #selector(pickInk(_:)))
      button.tag = rgb
      button.toolTip = name
      button.setAccessibilityLabel(name)
      button.isBordered = false
      button.widthAnchor.constraint(equalToConstant: 30).isActive = true
      button.heightAnchor.constraint(equalToConstant: 30).isActive = true
      palette.addArrangedSubview(button)
    }
    effectiveAppearance.performAsCurrentDrawingAppearance {
      palette.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
    palette.setFrameSize(palette.fittingSize)
    if let desktop, let toolPanel, let window {
      let x = toolPanel.convertToScreen(inkButton.convert(inkButton.bounds, to: nil)).midX
      let rect = place(
        palette.frame.size, below: toolPanel.frame, x: x - palette.frame.width / 2, gap: 5,
        screen: desktop)
      palette.isHidden = false
      palettePanel = ToolPanel(parent: window, content: palette, rect: rect)
      return
    }
    let b = barSurface.frame
    let x = inkButton.convert(CGPoint(x: 17, y: 17), to: self).x - palette.frame.width / 2
    let below = b.maxY + 5
    let y = below + palette.frame.height < bounds.height ? below : b.minY - palette.frame.height - 5
    palette.setFrameOrigin(
      CGPoint(x: min(bounds.width - palette.frame.width - 4, max(4, x)), y: max(4, y)))
    palette.isHidden = false
    window?.invalidateCursorRects(for: self)
  }
  @objc func pickInk(_ button: NSButton) {
    inkRGB = button.tag
    defaults.set(inkRGB, forKey: Ink.key)
    inkButton.image = swatch(inkRGB)
    hidePalette()
    window?.invalidateCursorRects(for: self)
  }
  // Reuse the original frozen pixels as layer contents. Only the border moves while dragging.
  private var lightweightSelector = false
  private lazy var selectionEdge = CALayer()
  private lazy var outline = CALayer()
  override var wantsUpdateLayer: Bool { lightweightSelector }
  override func updateLayer() {
    guard lightweightSelector else {
      super.updateLayer()
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if image != nil || waiting { layer?.contents = waiting ? nil : image }
    layer?.backgroundColor =
      (waiting || image != nil)
      ? NSColor.clear.cgColor : NSColor.black.withAlphaComponent(0.005).cgColor
    selectionEdge.isHidden = waiting || selection.isEmpty
    if !selectionEdge.isHidden {
      selectionEdge.frame = selection.insetBy(dx: -1, dy: -1)
      outline.frame = selectionEdge.bounds.insetBy(dx: -1, dy: -1)
    }
    CATransaction.commit()
  }
  private var barSurface: NSView!
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  init(
    frame: NSRect, image: CGImage?, defaults: UserDefaults = .standard, selectionOnly: Bool = false
  ) {
    self.defaults = defaults
    inkRGB = Ink.current(defaults)
    self.image = image
    imageFrame = CGRect(origin: .zero, size: frame.size)
    background = selectionOnly ? nil : image.map { NSImage(cgImage: $0, size: frame.size) }
    super.init(frame: frame)
    if selectionOnly {
      lightweightSelector = true
      wantsLayer = true
      layer?.contentsGravity = .resize
      layer?.magnificationFilter = .nearest
      layer?.minificationFilter = .nearest
      layer?.backgroundColor =
        image != nil ? NSColor.clear.cgColor : NSColor.black.withAlphaComponent(0.005).cgColor
      layer?.addSublayer(selectionEdge)
      selectionEdge.borderColor = NSColor.systemTeal.cgColor
      selectionEdge.borderWidth = 1
      selectionEdge.addSublayer(outline)
      outline.borderWidth = 1
      outline.borderColor = NSColor.black.withAlphaComponent(0.48).cgColor
      return
    }
    toolbar.orientation = .horizontal
    toolbar.spacing = 2
    toolbar.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
    if #available(macOS 26, *) {
      let glass = NSGlassEffectView()
      glass.style = .regular
      glass.cornerRadius = 23
      // The interactive glass property is introduced with the macOS 27 SDK.
      // Xcode 26.x (Swift 6.3) still compiles the regular glass appearance.
      #if compiler(>=6.4)
      if #available(macOS 27, *) { glass.effectIsInteractive = true }
      #endif
      barSurface = NSView()
      glass.autoresizingMask = [.width, .height]
      barSurface.addSubview(glass)
      barSurface.addSubview(toolbar)
    } else {
      let material = NSVisualEffectView()
      material.blendingMode = .withinWindow
      material.material = .popover
      material.state = .active
      material.wantsLayer = true
      material.layer?.cornerRadius = 23
      material.layer?.masksToBounds = true
      material.addSubview(toolbar)
      barSurface = material
    }
    toolbar.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      toolbar.topAnchor.constraint(equalTo: barSurface.topAnchor),
      toolbar.bottomAnchor.constraint(equalTo: barSurface.bottomAnchor),
      toolbar.leadingAnchor.constraint(equalTo: barSurface.leadingAnchor),
      toolbar.trailingAnchor.constraint(equalTo: barSurface.trailingAnchor),
    ])
    for (id, icon, title) in [
      (0, "rectangle", "矩形框"), (1, "arrow.up.right", "箭头"), (2, "textformat", "文字"),
      (3, "pencil.tip", "自由画笔"), (4, "checkerboard.rectangle", "马赛克"),
      (5, "arrow.uturn.backward", "撤销 ⌘Z"), (6, "pin", "置顶"), (7, "square.and.arrow.down", "保存 ⌘S"),
      (8, "doc.on.doc", "复制"), (9, "xmark", "取消"),
    ] {
      let button = ToolButton(
        image: NSImage(systemSymbolName: icon, accessibilityDescription: title) ?? NSImage(),
        target: self, action: #selector(choose(_:)))
      button.tag = id
      button.toolTip = title
      button.isBordered = false

      button.symbolConfiguration = .init(pointSize: 15, weight: .medium)
      button.setAccessibilityLabel(title)
      button.widthAnchor.constraint(equalToConstant: 34).isActive = true
      button.heightAnchor.constraint(equalToConstant: 34).isActive = true
      toolbar.addArrangedSubview(button)
      if id == 4 || id == 7 { toolbar.setCustomSpacing(14, after: button) }
    }
    barSurface.isHidden = true
    addSubview(barSurface)
    setupPalette()
    for id in [5, 8] {
      let divider = NSBox()
      divider.boxType = .separator
      divider.translatesAutoresizingMaskIntoConstraints = false
      toolbar.addSubview(divider)
      NSLayoutConstraint.activate([
        divider.widthAnchor.constraint(equalToConstant: 1),
        divider.heightAnchor.constraint(equalToConstant: 18),
        divider.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
        divider.centerXAnchor.constraint(
          equalTo: toolbar.arrangedSubviews[id].trailingAnchor, constant: 7),
      ])
    }
  }
  required init?(coder: NSCoder) { fatalError() }
  private var cursorArea: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let cursorArea { removeTrackingArea(cursorArea) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [
        .inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
        .enabledDuringMouseDrag,
      ], owner: self)
    addTrackingArea(area)
    cursorArea = area
  }
  func cursor(at point: CGPoint) -> NSCursor {
    if !ready { return .crosshair }
    if let drag {
      if drag.x == 0 && drag.y == 0 { return .closedHand }
      if drag.x != 0 && drag.y != 0 {
        if #available(macOS 15, *) {
          let position: NSCursor.FrameResizePosition
          switch (drag.x < 0, drag.y > 0) {
          case (true, true): position = .topLeft
          case (false, true): position = .topRight
          case (true, false): position = .bottomLeft
          case (false, false): position = .bottomRight
          }
          return .frameResize(position: position, directions: .all)
        }
        return .crosshair
      }
      return drag.x != 0 ? .resizeLeftRight : .resizeUpDown
    }
    if desktop == nil {
      if !palette.isHidden && palette.frame.contains(point) { return .arrow }
      if barSurface.frame.contains(point) { return .arrow }
    }
    if canAdjust {
      if #available(macOS 15, *) {
        let corners: [(CGFloat, CGFloat, NSCursor.FrameResizePosition)] = [
          (selection.minX, selection.minY, .topLeft), (selection.maxX, selection.minY, .topRight),
          (selection.minX, selection.maxY, .bottomLeft),
          (selection.maxX, selection.maxY, .bottomRight),
        ]
        for (x, y, position) in corners where abs(point.x - x) <= 5 && abs(point.y - y) <= 5 {
          return .frameResize(position: position, directions: .all)
        }
      }
      if active < 0 {
        if selection.insetBy(dx: -6, dy: -6).contains(point) {
          let rx = min(6, selection.width / 3)
          let ry = min(6, selection.height / 3)
          if point.x <= selection.minX + rx || point.x >= selection.maxX - rx {
            return .resizeLeftRight
          }
          if point.y <= selection.minY + ry || point.y >= selection.maxY - ry {
            return .resizeUpDown
          }
          return .openHand
        }
      } else {
        if (abs(point.x - selection.minX) <= 4 || abs(point.x - selection.maxX) <= 4)
          && abs(point.y - selection.midY) <= 4
        {
          return .resizeLeftRight
        }
        if (abs(point.y - selection.minY) <= 4 || abs(point.y - selection.maxY) <= 4)
          && abs(point.x - selection.midX) <= 4
        {
          return .resizeUpDown
        }
      }
    }
    return .crosshair
  }
  func refreshCursor(for point: CGPoint? = nil) {
    guard let window, window.isVisible, !window.ignoresMouseEvents else { return }
    let local: CGPoint
    if let point {
      local = point
    } else {
      let screenPoint = NSEvent.mouseLocation
      guard window.frame.contains(screenPoint) else { return }
      local = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    }
    guard bounds.contains(local) else { return }
    cursor(at: local).set()
  }
  override func cursorUpdate(with event: NSEvent) {
    refreshCursor(for: convert(event.locationInWindow, from: nil))
  }
  override func mouseEntered(with event: NSEvent) {
    refreshCursor(for: convert(event.locationInWindow, from: nil))
  }
  var targets: [CGRect] = []
  private var selecting = false
  func previewWindow(at point: CGPoint) {
    guard !ready, !waiting, !selecting, !targets.isEmpty else { return }
    let target = targets.first { $0.contains(point) } ?? .zero
    if target != selection {
      selection = target
      needsDisplay = true
    }
  }
  override func mouseMoved(with event: NSEvent) {
    previewWindow(at: convert(event.locationInWindow, from: nil))
    refreshCursor(for: convert(event.locationInWindow, from: nil))
  }
  override func mouseExited(with event: NSEvent) {
    guard let window, !window.ignoresMouseEvents, drag == nil else { return }
    NSCursor.arrow.set()
  }
  override func resetCursorRects() {
    if canAdjust, active < 0 {
      let inner = selection.insetBy(
        dx: min(6, selection.width / 3), dy: min(6, selection.height / 3))
      addCursorRect(inner, cursor: .openHand)
      for x in [selection.minX, selection.maxX] {
        addCursorRect(
          CGRect(x: x - 6, y: selection.minY, width: 12, height: selection.height),
          cursor: .resizeLeftRight)
      }
      for y in [selection.minY, selection.maxY] {
        addCursorRect(
          CGRect(x: selection.minX, y: y - 6, width: selection.width, height: 12),
          cursor: .resizeUpDown)
      }
    } else {
      addCursorRect(bounds, cursor: .crosshair)
      if canAdjust {
        for x in [selection.minX, selection.maxX] {
          addCursorRect(
            CGRect(x: x - 4, y: selection.midY - 4, width: 8, height: 8), cursor: .resizeLeftRight)
        }
        for y in [selection.minY, selection.maxY] {
          addCursorRect(
            CGRect(x: selection.midX - 4, y: y - 4, width: 8, height: 8), cursor: .resizeUpDown)
        }
      }
    }
    if canAdjust, #available(macOS 15, *) {
      let corners: [(CGFloat, CGFloat, NSCursor.FrameResizePosition)] = [
        (selection.minX, selection.minY, .topLeft), (selection.maxX, selection.minY, .topRight),
        (selection.minX, selection.maxY, .bottomLeft),
        (selection.maxX, selection.maxY, .bottomRight),
      ]
      for (x, y, position) in corners {
        addCursorRect(
          CGRect(x: x - 5, y: y - 5, width: 10, height: 10),
          cursor: .frameResize(position: position, directions: .all))
      }
    }
    if desktop != nil { return }
    if ready { addCursorRect(barSurface.frame, cursor: .arrow) }
    if !palette.isHidden { addCursorRect(palette.frame, cursor: .arrow) }
  }
  override func draw(_ dirtyRect: NSRect) {
    if desktop != nil {
      NSColor.clear.setFill()
      bounds.fill(using: .copy)
      if priorPreview != nil || pendingMove != nil { return }
    }
    // A nearly transparent fill keeps mouse hit testing active over the desktop.
    if requestRegion != nil {
      NSColor.clear.setFill()
      bounds.fill(using: .copy)
      if waiting { return }
      NSColor.black.withAlphaComponent(0.005).setFill()
      bounds.fill()
    }
    background?.draw(
      in: imageFrame, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
    guard !selection.isEmpty, !waiting else { return }
    if let image {
      NSGraphicsContext.saveGraphicsState()
      NSBezierPath(rect: selection).addClip()
      NSGraphicsContext.current?.cgContext.translateBy(x: imageFrame.minX, y: imageFrame.minY)
      for mark in marks {
        mark.relative(to: imageFrame.origin).paint(image: image, canvas: imageFrame.size)
      }
      draft?.relative(to: imageFrame.origin).paint(image: image, canvas: imageFrame.size)
      NSGraphicsContext.restoreGraphicsState()
    }
    NSColor.black.withAlphaComponent(0.48).setStroke()
    NSBezierPath(rect: selection.insetBy(dx: -1.5, dy: -1.5)).stroke()
    NSColor.systemTeal.setStroke()
    NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5)).stroke()
    if canAdjust {
      let radius = min(3.5, selection.width / 5, selection.height / 5)
      for x in [selection.minX, selection.midX, selection.maxX] {
        for y in [selection.minY, selection.midY, selection.maxY]
        where x != selection.midX || y != selection.midY {
          let dot = NSBezierPath(
            ovalIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
          NSColor.white.setFill()
          dot.fill()
          NSColor.systemTeal.setStroke()
          dot.lineWidth = 1.5
          dot.stroke()
        }
      }
    }
  }
  override func mouseDown(with event: NSEvent) {
    guard !waiting, !exporting else { return }
    if !palette.isHidden {
      hidePalette()
      window?.invalidateCursorRects(for: self)
    }
    guard !ready else {
      guard pendingMove == nil, !beginAdjust(event) else { return }
      beginMark(event)
      return
    }
    selecting = true
    start = convert(event.locationInWindow, from: nil)
    selection = .zero
  }
  override func mouseDragged(with event: NSEvent) {
    guard !waiting, !exporting else { return }
    guard !ready else {
      if drag != nil {
        updateAdjust(event, done: false)
        return
      }
      moveMark(event)
      return
    }
    let p = convert(event.locationInWindow, from: nil)
    selection = CGRect(x: start.x, y: start.y, width: p.x - start.x, height: p.y - start.y)
      .standardized.intersection(bounds)
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    guard !waiting, !exporting else { return }
    guard !ready else {
      if drag != nil {
        updateAdjust(event, done: true)
        return
      }
      moveMark(event)
      if let draft {
        let hasLength = draft.points.contains { $0 != draft.points.first }
        let hasArea =
          draft.points.first?.x != draft.points.last?.x
          && draft.points.first?.y != draft.points.last?.y
        if draft.tool == 4 ? hasArea : hasLength { marks.append(draft) }
        self.draft = nil
        needsDisplay = true
      }
      return
    }
    mouseDragged(with: event)
    selecting = false
    if selection.width < 2 && selection.height < 2 {
      previewWindow(at: start)
    }
    guard selection.width >= 2, selection.height >= 2 else { return }
    if window != nil {
      selection = backingAlignedRect(selection, options: .alignAllEdgesNearest).intersection(bounds)
    }
    if let requestRegion {
      targets.removeAll()
      waiting = true
      needsDisplay = true
      displayIfNeeded()
      requestRegion(selection)
    } else {
      showTools()
    }
  }
  func installRegion(_ shot: CGImage) {
    guard waiting else { return }
    imageFrame = selection
    image = shot
    background = NSImage(cgImage: shot, size: selection.size)
    waiting = false
    needsDisplay = true
    showTools()
  }
  private func showTools() {
    ready = true
    barSurface.isHidden = false
    barSurface.setFrameSize(toolbar.fittingSize)
    if let desktop, let window {
      let anchor = window.convertToScreen(convert(selection, to: nil))
      let rect = place(
        barSurface.frame.size, below: anchor, x: anchor.maxX - barSurface.frame.width, gap: 8,
        screen: desktop)
      toolPanel = ToolPanel(parent: window, content: barSurface, rect: rect)
      window.invalidateCursorRects(for: self)
      refreshCursor()
      return
    }
    let y = selection.maxY + 8
    barSurface.setFrameOrigin(
      CGPoint(
        x: max(
          4, min(selection.maxX - barSurface.frame.width, bounds.width - barSurface.frame.width - 4)
        ),
        y: y + barSurface.frame.height < bounds.height
          ? y : max(4, selection.minY - barSurface.frame.height - 8)))
    window?.invalidateCursorRects(for: self)
  }
  var active = -1 { didSet { invalidatedTools() } }
  var marks: [Mark] = [] { didSet { invalidatedTools() } }
  var draft: Mark?
  var input: NSTextField? { didSet { invalidatedTools() } }
  var pin: (CGImage, CGRect) -> Void = { _, _ in }
  func point(_ event: NSEvent) -> CGPoint {
    let p = convert(event.locationInWindow, from: nil)
    return CGPoint(
      x: min(selection.maxX, max(selection.minX, p.x)),
      y: min(selection.maxY, max(selection.minY, p.y)))
  }
  func beginMark(_ event: NSEvent) {
    commitText()
    let p = convert(event.locationInWindow, from: nil)
    guard selection.contains(p), active >= 0 else { return }
    if active == 2 {
      let field = NSTextField(
        frame: CGRect(x: p.x, y: p.y, width: min(320, max(48, selection.maxX - p.x)), height: 30))
      field.font = .boldSystemFont(ofSize: 20)
      field.textColor = inkColor
      field.target = self
      field.action = #selector(commitText)
      input = field
      addSubview(field)
      window?.makeFirstResponder(field)
    } else {
      draft = Mark(tool: active, points: [p, p], color: inkColor)
    }
  }
  @objc func commitText() {
    guard let field = input else { return }
    input = nil
    if !field.stringValue.isEmpty {
      marks.append(
        Mark(tool: 2, points: [field.frame.origin], text: field.stringValue, color: inkColor))
    }
    field.removeFromSuperview()
    window?.makeFirstResponder(self)
    needsDisplay = true
  }
  func moveMark(_ event: NSEvent) {
    guard draft != nil else { return }
    if active == 3 { draft?.points.append(point(event)) } else { draft?.points[1] = point(event) }
    needsDisplay = true
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.contains(.command), input == nil {
      switch event.charactersIgnoringModifiers {
      case "z": performTool(5)
      case "c": performTool(8)
      case "s": performTool(7)
      default: return false
      }
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
  @objc func choose(_ button: NSButton) { performTool(button.tag) }
  private(set) var exporting = false
  func performTool(_ tag: Int) {
    if exporting {
      if tag == 9 {
        exporting = false
        finish()
      }
      return
    }
    if waiting {
      if (6...8).contains(tag) { queueTool?(tag) }
      return
    }
    if let pendingMove, pendingMove != globalRect, tag != 9 {
      queueTool?(tag)
      commitAdjustment(pendingMove)
      return
    }
    guard ready, drag == nil else { return }
    if tag == 9 {
      finish()
      return
    }
    commitText()
    if tag == 10 {
      togglePalette()
      return
    }
    hidePalette()
    if tag < 5 {
      active = active == tag ? -1 : tag
      for case let button as ToolButton in toolbar.arrangedSubviews {
        button.picked = button.tag == active
      }
      return
    }
    if tag == 5 {
      if marks.popLast() != nil && marks.isEmpty {
        active = -1
        for case let button as ToolButton in toolbar.arrangedSubviews { button.picked = false }
      }
      needsDisplay = true
      return
    }
    let region = selection.offsetBy(dx: -imageFrame.minX, dy: -imageFrame.minY)
    guard let image else { return }
    if tag == 6 {
      guard let rect = window?.convertToScreen(convert(selection, to: nil)),
        let output = autoreleasepool(invoking: {
          render(
            image, canvas: imageFrame.size, selection: region,
            marks: marks.map { $0.relative(to: imageFrame.origin) }, detachCrop: detachPin)
        })
      else {
        NSSound.beep()
        return
      }
      pin(output, rect)
      finish()
      return
    }
    // AppKit drawing stays on main. Only immutable output pixels go to ImageIO.
    guard
      let output = autoreleasepool(invoking: {
        render(
          image, canvas: imageFrame.size, selection: region,
          marks: marks.map { $0.relative(to: imageFrame.origin) })
      })
    else {
      NSSound.beep()
      return
    }
    exporting = true
    let size = selection.size
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let data = autoreleasepool { encodePNG(output, pointSize: size) }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.exporting else { return }
        self.exporting = false
        guard let data else {
          NSSound.beep()
          return
        }
        self.completeExport(data, tag: tag)
      }
    }
  }
  private func completeExport(_ data: Data, tag: Int) {
    finish()
    if tag == 8 { autoreleasepool { copyImage(data) } }
    if tag == 7 {
      DispatchQueue.main.async {
        NSApp.activate(ignoringOtherApps: true)
        let save = NSSavePanel()
        save.allowedContentTypes = [.png]
        save.nameFieldStringValue = "Kitly-\(Int(Date().timeIntervalSince1970)).png"
        if save.runModal() == .OK, let url = save.url {
          do { try data.write(to: url, options: .atomic) } catch {
            notifyUser("保存失败", error.localizedDescription)
          }
        }
      }
    }
  }
}
