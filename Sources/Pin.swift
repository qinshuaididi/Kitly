import AppKit

final class Pins {
  var windows: [UUID: KeyPanel] = [:]
  func add(_ image: CGImage, rect: CGRect) {
    let id = UUID()
    let panel = KeyPanel(
      contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isReleasedWhenClosed = false
    panel.setFrame(rect, display: false)
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.hasShadow = true
    panel.escape = { [weak self] in
      guard let window = self?.windows.removeValue(forKey: id) else { return }
      window.orderOut(nil)
      window.contentView = nil
    }
    let view = PinView(frame: NSRect(origin: .zero, size: rect.size))
    view.imageScaling = .scaleAxesIndependently
    view.image = NSImage(cgImage: image, size: rect.size)
    view.original = rect.size
    panel.contentView = view
    windows[id] = panel
    panel.makeKeyAndOrderFront(nil)
  }
}

final class PinView: NSImageView {
  var original = CGSize.zero
  var zoom: CGFloat = 1
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    guard let panel = window as? KeyPanel else { return }
    if event.clickCount >= 2 {
      panel.escape?()
      return
    }
    panel.makeKeyAndOrderFront(nil)
    panel.performDrag(with: event)
  }
  override func scrollWheel(with event: NSEvent) {
    guard let panel = window else { return }
    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.09)
    let next = min(5, max(0.12, zoom * exp(delta)))
    let f = panel.frame
    let point = event.locationInWindow
    let factor = 1 - next / zoom
    panel.setFrame(
      CGRect(
        x: f.minX + point.x * factor, y: f.minY + point.y * factor, width: original.width * next,
        height: original.height * next), display: true)
    zoom = next
  }
}
