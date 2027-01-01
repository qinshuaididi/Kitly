import AppKit
import ScreenCaptureKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let suite = "Kitly.memory." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
let board = NSPasteboard.withUniqueName()
let store = History(folder: folder, defaults: defaults, board: board)
defer {
  store.clear()
  board.releaseGlobally()
  defaults.removePersistentDomain(forName: suite)
}

func mem(_ label: String) {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
  _ = withUnsafeMutablePointer(to: &info) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  print(
    label, Double(info.phys_footprint) / 1_048_576,
    Double(info.ledger_phys_footprint_peak) / 1_048_576, store.rows.count)
  fflush(stdout)
}
let screen = NSScreen.screens.first!
let canvas = CGRect(origin: .zero, size: screen.frame.size)
let capture = Capture()
let base = NSPanel(
  contentRect: screen.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
  defer: false)
base.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
base.ignoresMouseEvents = true
base.backgroundColor = NSColor(calibratedWhite: 0.93, alpha: 1)
let label = NSTextField(labelWithString: "Kitly   ·   截图内存测试")
label.font = NSFont.systemFont(ofSize: 24, weight: .medium)
label.textColor = .black
label.sizeToFit()
label.setFrameOrigin(CGPoint(x: canvas.midX - label.frame.width / 2, y: canvas.midY))
base.contentView?.addSubview(label)
let mode = CommandLine.arguments.dropFirst().first ?? "live"
let frozen = mode == "freeze"
let hold = CommandLine.arguments.contains("--hold")
let region = mode == "large" ? canvas : CGRect(x: 120, y: 80, width: 800, height: 500)
func later(_ t: Double, _ fn: @escaping () -> Void) {
  DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: fn)
}
var count = 0
let adjustCount = CommandLine.arguments.contains("--adjust") ? 4 : 0
var moves = 0
func waitForRegion() {
  guard let ed = capture.panel?.contentView as? Editor else { exit(2) }
  if !ed.ready {
    later(0.02, waitForRegion)
    return
  }
  if moves < adjustCount {
    let win = ed.window!
    let origin =
      moves < 2
      ? CGPoint(x: ed.selection.maxX, y: ed.selection.maxY)
      : CGPoint(x: ed.selection.midX, y: ed.selection.midY)
    let delta: CGFloat = moves.isMultiple(of: 2) ? -16 : 16
    func mouse(_ type: NSEvent.EventType, _ pt: CGPoint) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: ed.convert(pt, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    let target = CGPoint(x: origin.x + delta, y: origin.y + delta)
    ed.mouseDown(with: mouse(.leftMouseDown, origin))
    ed.mouseDragged(with: mouse(.leftMouseDragged, target))
    later(0.1) {
      mem("adjust")
      ed.mouseUp(with: mouse(.leftMouseUp, target))
      precondition(capture.panel !== win)
      moves += 1
      later(0.03, waitForRegion)
    }
    return
  }
  precondition(ed.selection.size == region.size)
  print("editor", ed.bounds.size)
  mem("received")
  let offset = CGPoint(x: region.minX - ed.selection.minX, y: region.minY - ed.selection.minY)
  if mode != "plain" {
    ed.marks = [
      Mark(tool: 0, points: [CGPoint(x: 185, y: 145), CGPoint(x: 400, y: 300)]),
      Mark(tool: 4, points: [CGPoint(x: 198, y: 183), CGPoint(x: 310, y: 222)]),
    ]
    .map { $0.relative(to: offset) }
  }
  ed.needsDisplay = true
  later(hold ? 1.2 : 0.12) {
    precondition(ed.window?.isVisible == true && ed.toolbar.window?.isVisible == true)
    precondition(
      ed.window?.frame.contains(ed.window!.convertToScreen(ed.convert(ed.selection, to: nil)))
        == true)
    mem("drawn")
    let previous = board.changeCount
    ed.performTool(8)
    waitForCopy(ed, previous)
  }
}
func waitForCopy(_ ed: Editor, _ previous: Int) {
  if ed.exporting {
    later(0.01) { waitForCopy(ed, previous) }
    return
  }
  precondition(board.changeCount != previous && store.rows.count == 1)
  mem("copied")
  base.orderOut(nil)
  later(0.4) {
    mem("closed")
    count += 1
    if count < 2 {
      cycle()
    } else {
      later(2) {
        mem("2s")
        later(13) {
          mem("15s")
          app.stop(nil)
          app.postEvent(
            NSEvent.otherEvent(
              with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
              windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: false)
        }
      }
    }
  }
}
func cycle() {
  moves = 0
  base.orderFrontRegardless()
  later(0.15) {
    mem("fixture")
    Task { @MainActor in
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() })!
        mem("enumerate")
        let image =
          frozen ? try await Capture.grab(d, region: canvas, scale: screen.backingScaleFactor) : nil
        capture.show(image, on: screen, display: d)
        capture.panel?.ignoresMouseEvents = true
        later(0.1) {
          let host = capture.panel!
          let ed = host.contentView as! Editor
          mem("overlay")
          @MainActor func event(_ kind: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(
              with: kind, location: CGPoint(x: p.x, y: canvas.height - p.y), modifierFlags: [],
              timestamp: 0, windowNumber: host.windowNumber, context: nil, eventNumber: 1,
              clickCount: 1, pressure: 1)!
          }
          ed.mouseDown(with: event(.leftMouseDown, region.origin))
          let end = CGPoint(x: region.maxX, y: region.maxY)
          if hold { ed.mouseDragged(with: event(.leftMouseDragged, end)) }
          later(hold ? 0.6 : 0) {
            ed.mouseUp(with: event(.leftMouseUp, end))
            waitForRegion()
          }
        }
      } catch {
        print(error)
        exit(1)
      }
    }
  }
}
guard CGPreflightScreenCaptureAccess() else { exit(3) }
capture.copyImage = { store.copy($0) }
later(0.15) {
  mem("initial")
  cycle()
}
later(25) { exit(4) }
app.run()
