import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
struct Kitly {
  static func main() {
    let app = NSApplication.shared
    if CommandLine.arguments.contains("--check-frame") {
      app.setActivationPolicy(.accessory)
      Task { @MainActor in
        await Capture.verifyScreen()
        fflush(stdout)
        app.terminate(nil)
      }
      app.run()
      return
    }
    if CommandLine.arguments.contains("--check-screen") {
      print("Kitly ScreenCapture preflight:", CGPreflightScreenCaptureAccess())
      return
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }
}

// Same three strokes as Tools/Icon.swift, without the app icon's background.
func kitlyStatusIcon() -> NSImage {
  let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
    let path = NSBezierPath()
    path.lineCapStyle = .round
    path.lineWidth = 112 / 36
    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
      NSPoint(x: 9 + (x - 505) / 36, y: 9 + (y - 512) / 36)
    }
    path.move(to: point(324, 316))
    path.line(to: point(324, 708))
    path.move(to: point(442, 512))
    path.line(to: point(686, 306))
    path.move(to: point(335, 426))
    path.line(to: point(680, 718))
    NSColor.black.setStroke()
    path.stroke()
    return true
  }
  icon.isTemplate = true
  icon.accessibilityDescription = "Kitly"
  return icon
}

final class HotKeys {
  var refs: [EventHotKeyRef] = []
  var conflicts: [String] = []
  var action: (UInt32) -> Void = { _ in }
  init() {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, e, ctx in
        guard let ctx else { return noErr }
        var key = EventHotKeyID()
        GetEventParameter(
          e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &key)
        Unmanaged<HotKeys>.fromOpaque(ctx).takeUnretainedValue().action(key.id)
        return noErr
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    register()
  }
  func register() {
    refs.forEach { UnregisterEventHotKey($0) }
    refs.removeAll()
    conflicts.removeAll()
    for (key, mods, id, title) in [
      (kVK_ANSI_C, cmdKey, 1, "⇧⌘C"), (kVK_ANSI_S, controlKey, 2, "⌃⇧S"),
    ] {
      var ref: EventHotKeyRef?
      let status = RegisterEventHotKey(
        UInt32(key), UInt32(mods | shiftKey), EventHotKeyID(signature: 0x4B69_746C, id: UInt32(id)),
        GetApplicationEventTarget(), 0, &ref)
      if status == noErr, let ref { refs.append(ref) } else { conflicts.append(title) }
    }
  }
}

func notifyUser(_ title: String, _ message: String) {
  NSApp.activate(ignoringOtherApps: true)
  let alert = NSAlert()
  alert.messageText = title
  alert.informativeText = message
  alert.runModal()
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  let keys = HotKeys()
  let capture = Capture()
  lazy var history = History(
    folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("local.kitly.app/Session"))
  var popup: KeyPanel?
  var settings: NSWindow?
  func applicationWillTerminate(_ notification: Notification) { if started { history.clear() } }
  var started = false
  @objc func preferences() {
    if settings == nil {
      let win = NSWindow(
        contentViewController: NSHostingController(rootView: Preferences(store: history)))
      win.title = "Kitly 设置"
      win.styleMask = [.titled, .closable]
      win.isReleasedWhenClosed = false
      win.center()
      settings = win
    }
    NSApp.activate(ignoringOtherApps: true)
    settings?.makeKeyAndOrderFront(nil)
  }
  func hideHistory() {
    let old = popup
    popup = nil
    old?.resign = nil
    old?.orderOut(nil)
    old?.contentView = nil
  }
  @objc func showHistory() {
    if popup != nil {
      hideHistory()
      return
    }
    guard capture.panel == nil else { return }
    history.poll()
    let point = NSEvent.mouseLocation
    guard let f = NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame else {
      return
    }
    let size = HistoryView.panelSize(count: history.rows.count)
    let rect = NSRect(
      x: max(f.minX, min(f.maxX - size.width, point.x - 100)),
      y: max(f.minY, min(f.maxY - size.height, point.y - size.height)), width: size.width,
      height: size.height)
    let panel = KeyPanel(
      contentRect: NSRect(
        origin: CGPoint(x: rect.minX.rounded(), y: rect.minY.rounded()), size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    let host = NSHostingView(
      rootView: HistoryView(store: history) { [weak self] row in
        self?.history.select(row)
        self?.hideHistory()
      })
    host.sizingOptions = []
    panel.contentView = host
    panel.level = .popUpMenu
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.escape = { [weak self] in self?.hideHistory() }
    panel.resign = panel.escape
    popup = panel
    panel.makeKeyAndOrderFront(nil)
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    guard
      NSRunningApplication.runningApplications(
        withBundleIdentifier: Bundle.main.bundleIdentifier ?? ""
      ).count <= 1
    else {
      NSApp.terminate(nil)
      return
    }
    let diagnostics = CommandLine.arguments.contains("--diagnostics")
    if diagnostics {
      history = History(
        folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
        board: NSPasteboard.withUniqueName())
    }
    started = true
    history.watch()
    capture.showPermissionMenu = { [weak self] in self?.status.button?.performClick(nil) }
    capture.copyImage = { [weak self] in self?.history.copy($0) }
    status.button?.image = kitlyStatusIcon()
    let menu = NSMenu()
    menu.delegate = self
    status.menu = menu
    keys.action = { [weak self] id in
      if id == 2 { self?.snap() } else { self?.showHistory() }
    }
    updateStatus()
    if CommandLine.arguments.contains("--setup-screen"), !CGPreflightScreenCaptureAccess() {
      DispatchQueue.main.async { self.capture.requestAccess() }
    }
    if diagnostics {
      menuNeedsUpdate(menu)
      print("Kitly menu:", menu.items.map { $0.title }.joined(separator: " | "))
      print("Screen access:", CGPreflightScreenCaptureAccess())
      print("Registered hotkeys:", keys.refs.count, "Conflicts:", keys.conflicts)
      fflush(stdout)
      DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
        self.history.board.releaseGlobally()
        NSApp.terminate(nil)
      }
    }
  }
  func updateStatus() {
    status.button?.toolTip =
      keys.conflicts.isEmpty ? "Kitly" : "Kitly · 快捷键被占用 " + keys.conflicts.joined(separator: "、")
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    func add(_ label: String, _ action: Selector?, _ symbol: String) {
      let item = menu.addItem(withTitle: label, action: action, keyEquivalent: "")
      item.target = self
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    menu.addItem(.sectionHeader(title: "Kitly"))
    if !keys.conflicts.isEmpty {
      add("被占用  " + keys.conflicts.joined(separator: "、"), nil, "exclamationmark.triangle")
      add("重新注册快捷键", #selector(retry), "arrow.clockwise")
    }
    add("剪贴板历史", #selector(showHistory), "clipboard")
    menu.items.last?.keyEquivalent = "c"
    menu.items.last?.keyEquivalentModifierMask = [.command, .shift]
    add("区域截图", #selector(snap), "viewfinder")
    menu.items.last?.keyEquivalent = "s"
    menu.items.last?.keyEquivalentModifierMask = [.control, .shift]
    if !CGPreflightScreenCaptureAccess() {
      add("检查屏幕录制权限…", #selector(openScreenSettings), "lock.shield")
    }
    menu.addItem(.separator())
    add("设置…", #selector(preferences), "gearshape")
    add("退出 Kitly", #selector(quit), "power")
  }
  @objc func openScreenSettings() { capture.requestAccess() }
  @objc func retry() {
    keys.register()
    updateStatus()
  }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func snap() {
    hideHistory()
    capture.start()
  }
}
