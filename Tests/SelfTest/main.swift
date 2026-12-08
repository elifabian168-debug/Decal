import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Drives the real widget windows and the arrange canvas with scripted mouse and key events, and checks
// the results. Run through Scripts/selftest.sh, which points DECAL_DATA_DIR at a throwaway folder.
// Usage: selftest <work-dir>

setvbuf(stdout, nil, _IOLBF, 0) // print each line at once, so a crash can't swallow the results so far
let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func waitFor(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end { if condition() { return true }; pump(0.05) }
    return condition()
}
func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow,
           clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
    let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                   clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)!
    window.sendEvent(event)
}
func click(_ point: NSPoint, in window: NSWindow, flags: NSEvent.ModifierFlags = []) {
    mouse(.leftMouseDown, point, in: window, flags: flags)
    mouse(.leftMouseUp, point, in: window, flags: flags)
}
func key(_ code: UInt16, in window: NSWindow, flags: NSEvent.ModifierFlags = [], chars: String = "") {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                 isARepeat: false, keyCode: code)!
    window.sendEvent(event)
}
/// Press at `from`, drag to `to` in two steps, run `beforeRelease` while still held, then let go.
func drag(_ window: NSWindow, from: CGPoint, to: CGPoint, flags: NSEvent.ModifierFlags = [], beforeRelease: (() -> Void)? = nil) {
    mouse(.leftMouseDown, from, in: window, flags: flags)
    mouse(.leftMouseDragged, CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), in: window, flags: flags)
    mouse(.leftMouseDragged, to, in: window, flags: flags)
    beforeRelease?()
    mouse(.leftMouseUp, to, in: window, flags: flags)
}
func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

/// Writes a picture file of `width` × `height` pixels, painted by `draw`.
func makePicture(_ name: String, width: Int, height: Int, type: UTType = .png, orientation: Int? = nil,
                 draw: (CGRect) -> Void) -> URL {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    let url = work.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    var properties: [CFString: Any] = [:]
    if let orientation = orientation { properties[kCGImagePropertyOrientation] = orientation }
    CGImageDestinationAddImage(destination, rep.cgImage!, properties as CFDictionary)
    CGImageDestinationFinalize(destination)
    return url
}
/// The color of one pixel (counted from the top-left) of a picture.
func pixel(_ image: NSImage?, _ x: Int, _ y: Int) -> NSColor? {
    guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    return NSBitmapImageRep(cgImage: cg).colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
}
func pixelWidth(_ image: NSImage?) -> Int { image?.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width ?? 0 }
/// Which window a click at a screen point would land in, as the window server sees it.
func windowHit(_ point: NSPoint) -> Int { NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) }
/// While the screen is locked, the lock screen covers every window, so click checks can't be made.
var screenLocked: Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}
/// A check of where the window server sends a click; skipped while the screen is locked.
func checkClick(_ ok: @autoclosure () -> Bool, _ what: @autoclosure () -> String) {
    if screenLocked { print("SKIP (screen locked)", what()) } else { check(ok(), what()) }
}
/// Names a window by its owner and layer, for messages.
func describeWindow(_ number: Int) -> String {
    if let own = NSApp.windows.first(where: { $0.windowNumber == number }) { return "our \(type(of: own)) at level \(own.level.rawValue)" }
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let info = list.first(where: { $0[kCGWindowNumber as String] as? Int == number }) else { return "window \(number)" }
    return "\(info[kCGWindowOwnerName as String] as? String ?? "?") at layer \(info[kCGWindowLayer as String] as? Int ?? 0)"
}

// A 400x240 test picture with a transparent background.
let imageURL = makePicture("test-car.png", width: 400, height: 240) { _ in
    NSColor.systemRed.setFill()
    NSBezierPath(roundedRect: NSRect(x: 20, y: 60, width: 360, height: 110), xRadius: 30, yRadius: 30).fill()
    // A black dot at the right end and a white one at the left, so a snapshot shows which way it was turned.
    NSColor.black.setFill()
    NSBezierPath(ovalIn: NSRect(x: 320, y: 95, width: 40, height: 40)).fill()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: 45, y: 100, width: 30, height: 30)).fill()
}

// The wallpaper: the self-test never touches the real one. Decal reads and "sets" a pretend wallpaper,
// and glass tiles are drawn against it. Red grows to the right and blue upward, so every spot differs.
func makeWallpaper(_ name: String, green: CGFloat) -> URL {
    let size = NSScreen.main!.frame.size
    return makePicture(name, width: Int(size.width), height: Int(size.height)) { rect in
        let ctx = NSGraphicsContext.current!.cgContext
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let across = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0, green: green, blue: 0, alpha: 1),
                                                             CGColor(srgbRed: 1, green: green, blue: 0, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(across, start: .zero, end: CGPoint(x: rect.width, y: 0), options: [])
        ctx.setBlendMode(.plusLighter)
        let up = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
                                                         CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(up, start: .zero, end: CGPoint(x: 0, y: rect.height), options: [])
    }
}
let wallpaperA = makeWallpaper("wallpaper-a.png", green: 0.3)
let wallpaperB = makeWallpaper("wallpaper-b.png", green: 0.6)
let wallpaperC = makeWallpaper("wallpaper-c.png", green: 0.9)
var pretendWallpaper: URL? = wallpaperA
var wallpaperWrites: [URL] = []
var pretendChoice: SystemWallpaper.Choice? // what System Settings would say was chosen
SystemWallpaper.read = { pretendChoice }
WidgetStore.readWallpaper = { pretendWallpaper }
WidgetStore.writeWallpaper = { url in
    wallpaperWrites.append(url)
    pretendWallpaper = url
}
DesktopPicture.shared.screens = {
    let screen = NSScreen.main!
    return [DesktopPicture.Screen(frame: screen.frame, scale: 1, url: pretendWallpaper, options: [:])]
}

// The network: the self-test never reaches Spotify or LRCLIB. A stand-in answers instead, and the Spotify
// sign-in is kept in memory rather than the keychain.
final class FakeTransport: HTTPTransport {
    private let queue = DispatchQueue(label: "fake-network")
    private var log: [URLRequest] = []
    var handler: (URLRequest) throws -> (Int, [String: String], Data) = { _ in (404, [:], Data()) }
    var requests: [URLRequest] { queue.sync { log } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let answer: (URLRequest) throws -> (Int, [String: String], Data) = queue.sync {
            log.append(request)
            return handler
        }
        let (status, headers, body) = try answer(request)
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
    }
}
/// The Spotify sign-in, kept in memory instead of the keychain.
final class MemoryVault: TokenVault {
    var data: Data?
    func load() -> Data? { data }
    func save(_ data: Data) -> Bool {
        self.data = data
        return true
    }
    func delete() { data = nil }
}
let fakeNet = FakeTransport()
let spotifyVault = MemoryVault()
WidgetStore.makeTransport = { fakeNet }
WidgetStore.makeSpotifyVault = { _ in spotifyVault }

let store = WidgetStore()
store.mergeWindow = 0.5
// Safety: never run these checks (which add and delete widgets) against the real widget list.
guard let dataDir = ProcessInfo.processInfo.environment["DECAL_DATA_DIR"],
      store.folder.standardizedFileURL.path == URL(fileURLWithPath: dataDir).standardizedFileURL.path,
      store.widgets.isEmpty else {
    print("ABORT: DECAL_DATA_DIR must point at an empty throwaway folder.")
    exit(2)
}
let manager = WidgetWindowManager(store: store)
// The test plays the screens' sleep and lock itself; the Mac's own display dozing off mid-run mustn't pause it.
store.nowPlaying.stopFollowingScreens()
// Arranging hides other apps; here a stand-in records it instead (the self-test never hides your apps).
var desktopClears = 0, desktopRestores = 0
manager.clearDesktop = { desktopClears += 1; return ClearedDesktop(hidden: [], front: nil) }
manager.restoreDesktop = { _ in desktopRestores += 1 }
var studioRequests: [UUID?] = []
manager.onOpenStudio = { studioRequests.append($0) }

func panel(_ id: UUID) -> WidgetPanel? {
    NSApp.windows.compactMap { $0 as? WidgetPanel }
        .first { $0.isVisible && ($0.contentView as? WidgetView)?.widget.id == id }
}
func model(_ id: UUID) -> Widget { store.widgets.first { $0.id == id }! }
func has(_ id: UUID) -> Bool { store.widgets.contains { $0.id == id } }
let desktopLevel = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
let visible = NSScreen.main!.visibleFrame

// With DECAL_SNAPSHOT_DIR set, pictures of the UI are saved for a visual check. The app renders its
// own views, so this needs no screen-recording permission. Glass and blur come out blank in them.
var snapshotFolder: URL?
if let snapshotPath = ProcessInfo.processInfo.environment["DECAL_SNAPSHOT_DIR"], !snapshotPath.isEmpty {
    snapshotFolder = URL(fileURLWithPath: snapshotPath, isDirectory: true)
    try fm.createDirectory(at: snapshotFolder!, withIntermediateDirectories: true)
}
func snapshot(_ view: NSView, _ name: String, rect: CGRect? = nil) {
    let area = (rect ?? view.bounds).intersection(view.bounds).integral
    guard let folder = snapshotFolder, !area.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: area) else { return }
    view.cacheDisplay(in: area, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
}

/// Starts arranging and returns the canvas (and its window) that covers the main screen.
func enterArrange() -> (ArrangeCanvasView, NSWindow) {
    store.isArranging = true
    pump(0.3)
    guard let canvas = manager.arrangeCanvases.first, let window = canvas.window else {
        print("FAIL no arrange canvas appeared"); exit(1)
    }
    canvas.systemWidgetFrames = { [] } // leave Apple's real widgets out, so snapping here is predictable
    return (canvas, window)
}

// 1. Creating a widget from an image
let id = store.addWidget(imageAt: imageURL).id
pump(0.2)
guard let p = panel(id), let view = p.contentView as? WidgetView else {
    print("FAIL no window appeared for a new widget"); exit(1)
}
check(abs(model(id).width - 220) < 1 && abs(model(id).height - 132) < 1,
      "new widget takes the image's 400:240 shape (got \(model(id).width)x\(model(id).height))")
check(p.frame == model(id).frame, "window frame matches the saved frame")
check(p.level.rawValue == desktopLevel, "window sits one level above the desktop icons")
check(!p.ignoresMouseEvents && !p.hidesOnDeactivate && !p.canHide && !p.isOpaque,
      "window is clickable, transparent, and stays visible when Decal is inactive or hidden")
check(p.collectionBehavior.contains([.canJoinAllSpaces, .stationary]), "window shows on every Space and stays put")
let imageFile = store.imagesFolder.appendingPathComponent(model(id).imageFile ?? "missing")
check(exists(imageFile), "image was copied into Decal's own folder")
check(view.accessibilityRole() == .button && view.accessibilityLabel() == model(id).name
      && view.accessibilityHelp() == "No action yet",
      "VoiceOver reads a widget as a button with its name and what it does")

// 2. Clicking on the desktop
let center = NSPoint(x: p.frame.width / 2, y: p.frame.height / 2)
var pointer = NSPoint(x: 500, y: 500)
view.mouseLocation = { pointer }
func clickWidget(flags: NSEvent.ModifierFlags = []) {
    pointer = NSPoint(x: 500, y: 500)
    click(center, in: p, flags: flags)
}
clickWidget()
pump(0.1)
check(studioRequests.count == 1 && studioRequests[0] == id, "clicking a widget with no action opens its editor")

let marker = work.appendingPathComponent("clicked-marker")
store.update(id) { $0.action = WidgetAction(kind: .shell, target: "touch '\(marker.path)'") }
clickWidget()
check(waitFor(8) { exists(marker) }, "clicking runs the widget's shell command")
check(view.accessibilityHelp() == "Runs a shell command", "VoiceOver hears the new action")

try? fm.removeItem(at: marker)
mouse(.leftMouseDown, center, in: p)
pointer.x += 40
mouse(.leftMouseDragged, center, in: p)
mouse(.leftMouseUp, center, in: p)
pump(0.6)
check(!exists(marker), "pressing then dragging away cancels the click")

var before = p.frame
pointer = NSPoint(x: 500, y: 500)
mouse(.leftMouseDown, center, in: p, flags: .command)
pointer = NSPoint(x: 520, y: 520)
mouse(.leftMouseDragged, center, in: p, flags: .command)
mouse(.leftMouseUp, center, in: p, flags: .command)
check(p.frame.origin == NSPoint(x: before.minX + 20, y: before.minY + 20) && model(id).frame == p.frame,
      "⌘-drag moves a widget without arrange mode")
store.undo()
pump(0.1)
check(p.frame == before && model(id).frame == before, "Undo puts a ⌘-dragged widget back")
store.redo()
pump(0.1)

// 3. Arranging on the canvas
store.selection = []
var (canvas, canvasWindow) = enterArrange()
func onCanvas(_ point: CGPoint) -> CGPoint {
    CGPoint(x: point.x - canvas.screenFrame.minX, y: point.y - canvas.screenFrame.minY)
}
func onCanvasRect(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -canvas.screenFrame.minX, dy: -canvas.screenFrame.minY) }
func handlePoint(_ handle: Handle) -> CGPoint {
    guard let point = canvas.position(of: handle) else { print("FAIL nothing is selected on the canvas"); exit(1) }
    return point
}
check(panel(id) == nil && view.window === canvasWindow, "arranging moves the widget from its own window onto the canvas")
check(NSApp.windows.contains { $0.isVisible && $0.level == .statusBar }, "arranging shows the Done bar")
let emptySpot = NSPoint(x: visible.minX + visible.width * 0.22, y: visible.midY + 40)
checkClick(windowHit(emptySpot) == canvasWindow.windowNumber,
      "while arranging, the dimmed canvas takes clicks on empty space (for drag-selecting) (hit \(describeWindow(windowHit(emptySpot))))")

var middle = model(id).box.center
click(onCanvas(middle), in: canvasWindow)
pump(0.6)
check(!exists(marker) && store.selection == [id], "clicking a widget on the canvas selects it and does not run its action")

before = model(id).frame
drag(canvasWindow, from: onCanvas(middle), to: onCanvas(CGPoint(x: middle.x + 60, y: middle.y - 30)), flags: .command)
check(model(id).frame == before.offsetBy(dx: 60, dy: -30), "with ⌘ held, dragging moves the widget by exactly the drag distance")
check(store.undoTitle == "Undo Move", "the move is offered as \"Undo Move\" (got \(store.undoTitle ?? "nothing"))")

let screen = canvas.screenFrame
store.update(id) { $0.x = Double(screen.midX) - $0.width / 2 + 40; $0.y = Double(screen.midY) - $0.height / 2 + 40 }
pump(0.1)
middle = model(id).box.center
var linesWhileHeld = 0
drag(canvasWindow, from: onCanvas(middle), to: onCanvas(CGPoint(x: middle.x - 37, y: middle.y - 38))) {
    linesWhileHeld = canvas.guides.filter { $0.kind == .line }.count
}
check(abs(model(id).box.center.x - screen.midX) < 0.6 && abs(model(id).box.center.y - screen.midY) < 0.6,
      "a widget dropped a few points from the middle of the screen snaps to the exact center (got \(model(id).box.center))")
check(linesWhileHeld == 2, "both center guides show while it is lined up (got \(linesWhileHeld))")

drag(canvasWindow, from: onCanvas(model(id).box.center), to: onCanvas(CGPoint(x: model(id).box.center.x + 47, y: model(id).box.center.y)),
     flags: .shift)
check(abs(model(id).box.center.y - screen.midY) < 0.6 && abs(model(id).box.center.x - screen.midX - 47) < 0.6,
      "holding Shift keeps a move dead straight (got \(model(id).box.center))")
store.undo()

before = model(id).frame
var grip = handlePoint(.resize(sx: 1, sy: 1))
drag(canvasWindow, from: grip, to: CGPoint(x: grip.x + 110, y: grip.y + 10), flags: .command)
check(model(id).frame.size == CGSize(width: 330, height: 198) && model(id).frame.origin == before.origin,
      "a corner handle resizes in proportion, anchored at the opposite corner (got \(model(id).frame))")

before = model(id).frame
grip = handlePoint(.resize(sx: 1, sy: 0))
drag(canvasWindow, from: grip, to: CGPoint(x: grip.x + 30, y: grip.y + 50), flags: .command)
check(model(id).frame.size == CGSize(width: 360, height: 198) && model(id).frame.origin == before.origin,
      "a side handle stretches one direction only (got \(model(id).frame))")

before = model(id).frame
grip = handlePoint(.resize(sx: 0, sy: 1))
drag(canvasWindow, from: grip, to: CGPoint(x: grip.x, y: grip.y + 10), flags: [.command, .option])
check(model(id).frame.size == CGSize(width: 360, height: 218)
      && model(id).frame.midX == before.midX && model(id).frame.midY == before.midY,
      "holding Option resizes from the center (got \(model(id).frame))")

before = model(id).frame
grip = handlePoint(.resize(sx: -1, sy: -1))
drag(canvasWindow, from: grip, to: CGPoint(x: grip.x - 30, y: grip.y - 20), flags: [.command, .shift])
check(model(id).frame.size == CGSize(width: 390, height: 238)
      && model(id).frame.maxX == before.maxX && model(id).frame.maxY == before.maxY,
      "holding Shift lets a corner stretch freely (got \(model(id).frame))")

before = model(id).frame
key(124, in: canvasWindow) // right arrow
key(126, in: canvasWindow, flags: .shift) // Shift + up arrow
check(model(id).frame == before.offsetBy(dx: 1, dy: 10), "arrow keys nudge the selected widget by 1 point, or 10 with Shift")
key(6, in: canvasWindow, flags: .command, chars: "z") // ⌘Z
check(model(id).frame == before, "⌘Z undoes a run of nudges in one step")
key(6, in: canvasWindow, flags: [.command, .shift], chars: "Z") // ⇧⌘Z
check(model(id).frame == before.offsetBy(dx: 1, dy: 10), "⇧⌘Z redoes it")
snapshot(canvas, "canvas-selected.png", rect: onCanvasRect(model(id).boundingBox.insetBy(dx: -70, dy: -80)))

key(53, in: canvasWindow) // Esc
pump(0.3)
check(!store.isArranging && panel(id) === p && p.contentView === view && p.frame == model(id).windowFrame,
      "Esc finishes arranging and puts the widget back in its own window at its new frame")
check(p.level.rawValue == desktopLevel && !NSApp.windows.contains { $0.isVisible && $0.level == .statusBar },
      "after arranging the widget is back on the desktop layer and the Done bar is gone")

(canvas, canvasWindow) = enterArrange()
click(CGPoint(x: 30, y: 300), in: canvasWindow) // nothing here
pump(0.2)
check(store.isArranging && store.selection.isEmpty, "a click on empty space first just deselects")
click(CGPoint(x: 30, y: 300), in: canvasWindow)
pump(0.3)
check(!store.isArranging, "a second click on empty space finishes arranging")

// 4. Several widgets at once
let m1 = store.addWidget().id, m2 = store.addWidget().id, m3 = store.addWidget().id
let mx = Double(visible.minX) + 120, my = Double(visible.minY) + 160
store.update(m1) { $0.frame = CGRect(x: mx, y: my, width: 100, height: 100) }
store.update(m2) { $0.frame = CGRect(x: mx + 160, y: my + 7, width: 100, height: 100) }
store.update(m3) { $0.frame = CGRect(x: mx + 380, y: my - 5, width: 100, height: 100) }
store.selection = [m1]
(canvas, canvasWindow) = enterArrange()
click(onCanvas(model(m2).box.center), in: canvasWindow, flags: .shift)
check(store.selection == [m1, m2], "Shift-click adds a widget to the selection")
let b1 = model(m1).frame, b2 = model(m2).frame
drag(canvasWindow, from: onCanvas(model(m1).box.center),
     to: onCanvas(CGPoint(x: model(m1).box.center.x + 40, y: model(m1).box.center.y + 25)), flags: .command)
check(model(m1).frame == b1.offsetBy(dx: 40, dy: 25) && model(m2).frame == b2.offsetBy(dx: 40, dy: 25)
      && store.selection == [m1, m2], "dragging one of two selected widgets moves both")
check(store.undoTitle == "Undo Move 2 Widgets", "a group move is one undo step (got \(store.undoTitle ?? "nothing"))")
store.undo()
check(model(m1).frame == b1 && model(m2).frame == b2, "one Undo puts both back")
store.redo()
check(model(m1).frame == b1.offsetBy(dx: 40, dy: 25) && model(m2).frame == b2.offsetBy(dx: 40, dy: 25), "Redo moves both again")
click(onCanvas(model(m2).box.center), in: canvasWindow, flags: .shift)
check(store.selection == [m1], "Shift-clicking a selected widget takes it out of the selection")
click(onCanvas(model(m2).box.center), in: canvasWindow, flags: .shift)
check(store.selection == [m1, m2], "and Shift-clicking it again puts it back")
click(onCanvas(model(m1).box.center), in: canvasWindow)
check(store.selection == [m1], "a plain click on one of several selected widgets selects just that one")

let r2 = model(m2).boundingBox, r3 = model(m3).boundingBox
let lassoFrom = CGPoint(x: r2.minX - 15, y: min(r2.minY, r3.minY) - 20)
let lassoTo = CGPoint(x: r3.maxX + 15, y: max(r2.maxY, r3.maxY) + 20)
var lassoShown = false
drag(canvasWindow, from: onCanvas(lassoFrom), to: onCanvas(lassoTo)) { lassoShown = canvas.marquee != nil }
check(store.selection == [m2, m3] && lassoShown, "dragging across empty space draws a rectangle and selects what it covers")
snapshot(canvas, "canvas-multi.png", rect: onCanvasRect(r2.union(r3).union(model(m1).boundingBox).insetBy(dx: -40, dy: -40)))

key(51, in: canvasWindow) // Delete
check(!has(m2) && !has(m3) && has(m1), "Delete removes the selected widgets")
key(6, in: canvasWindow, flags: .command, chars: "z")
check(has(m2) && has(m3) && store.selection == [m2, m3], "⌘Z brings them back, still selected")
let countBefore = store.widgets.count
key(2, in: canvasWindow, flags: .command, chars: "d") // ⌘D
let copies = store.selection
check(store.widgets.count == countBefore + 2 && copies.count == 2 && !copies.contains(m2) && !copies.contains(m3),
      "⌘D duplicates the selection and selects the copies")
key(6, in: canvasWindow, flags: .command, chars: "z")
check(store.widgets.count == countBefore, "⌘Z removes the copies again")
key(0, in: canvasWindow, flags: .command, chars: "a") // ⌘A
check(store.selection == Set(store.widgets.map { $0.id }), "⌘A selects every widget")
key(53, in: canvasWindow)
pump(0.2)

let trio: Set<UUID> = [m1, m2, m3]
store.align(trio, .top)
let tops = [m1, m2, m3].map { model($0).boundingBox.maxY }
check(Set(tops).count == 1, "Align Top lines their top edges up (got \(tops))")
store.distribute(trio, .horizontal)
let lefts = [m1, m2, m3].map { model($0).boundingBox }.sorted { $0.minX < $1.minX }
check(abs((lefts[1].minX - lefts[0].maxX) - (lefts[2].minX - lefts[1].maxX)) <= 1,
      "Space Evenly leaves equal gaps (got \(lefts.map { $0.minX }))")
store.undo()
store.undo()

func stackIndex(_ id: UUID) -> Int {
    guard let window = panel(id),
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return -1 }
    return list.firstIndex { $0[kCGWindowNumber as String] as? Int == window.windowNumber } ?? -1
}
store.bringToFront([m1])
pump(0.3)
check(store.widgets.last?.id == m1 && stackIndex(m1) >= 0 && stackIndex(m1) < stackIndex(m2) && stackIndex(m1) < stackIndex(m3),
      "Bring to Front moves the widget to the end of the list and its window in front of the others")
store.sendToBack([m1])
pump(0.3)
check(store.widgets.first?.id == m1 && stackIndex(m1) > stackIndex(m2) && stackIndex(m1) > stackIndex(m3),
      "Send to Back puts it behind the others")
store.delete(trio)
pump(0.1)

// 5. Undo in general
let undoName = model(id).name
store.update(id) { $0.name = "A" }
store.update(id) { $0.name = "AB" }
check(store.undoTitle == "Undo Rename", "typing a name is offered as \"Undo Rename\"")
store.update(id) { $0.opacity = 0.6 }
check(store.undoTitle == "Undo Change Look", "a different kind of change starts a new step")
store.undo()
check(model(id).opacity == 1 && model(id).name == "AB", "Undo takes back only the last step")
store.undo()
check(model(id).name == undoName, "quick typing undoes as one step")
check(store.redoTitle == "Redo Rename", "Redo is offered after Undo")
store.update(id) { $0.shadow = false }
check(store.redoTitle == nil, "a new change clears Redo")
store.undo()

// 6. Appearance settings reach the window
store.update(id) { $0.layer = .floating; $0.opacity = 0.5; $0.shadow = false }
pump(0.1)
check(p.level == .floating && abs(p.alphaValue - 0.5) < 0.01 && !p.hasShadow, "placement, opacity and shadow apply live")

// 7. Hiding
store.isHidden = true
pump(0.2)
check(panel(id) == nil, "Hide Widgets takes them off the desktop")
check(WidgetStore().isHidden, "hidden is remembered for next time")
store.isArranging = true
pump(0.3)
check(!store.isHidden && store.isArranging, "arranging shows hidden widgets again")
store.isArranging = false
pump(0.2)
check(desktopClears >= 1 && desktopRestores == desktopClears, "arranging hides other apps so the widgets are seen on the bare desktop, and brings them back when done")
pump(0.3)
check(panel(id) != nil, "after arranging, they stay on the desktop")

// 8. Saving, reloading, backups, off-screen rescue
store.saveNow()
check(WidgetStore().widgets == store.widgets, "widgets reload from disk unchanged")
let today: String = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date())
}()
check(exists(store.folder.appendingPathComponent("Backups/layouts-\(today).json")), "opening the list keeps a dated backup")
let legacyFolder = work.appendingPathComponent("legacy", isDirectory: true)
try fm.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
let twin = UUID()
try Data(#"[{"id":"\#(twin.uuidString)","name":"One"},{"id":"\#(twin.uuidString)","name":"Two"}]"#.utf8)
    .write(to: legacyFolder.appendingPathComponent("widgets.json"))
let migrated = WidgetStore(folder: legacyFolder)
check(migrated.layouts.count == 1 && migrated.layouts[0].name == "My Desktop" && migrated.widgets.count == 2
      && Set(migrated.widgets.map { $0.id }).count == 2,
      "a widget list from an older version becomes the first layout, and a repeated id gets one of its own")
check(migrated.layouts[0].wallpaper?.path == wallpaperA.path && exists(legacyFolder.appendingPathComponent("layouts.json"))
      && exists(legacyFolder.appendingPathComponent("Backups/widgets-before-layouts.json"))
      && !exists(legacyFolder.appendingPathComponent("widgets.json")),
      "it is paired with the wallpaper showing, saved the new way, and the old file is kept with the backups")
check(WidgetStore(folder: legacyFolder).widgets.map { $0.id } == migrated.widgets.map { $0.id }, "the moved list loads the same next time")
store.update(id) { $0.x = 99_999 }
store.fitToScreens()
check(NSScreen.screens.contains { $0.frame.intersects(model(id).frame) }, "a widget stranded off-screen is brought back")
// A second display, made up: unplugging it and plugging it back in
let realScreens = WidgetStore.currentScreens
let screensNow = realScreens()
let farX = (screensNow.map { $0.frame.maxX }.max() ?? 2000) + 400
let extraScreen = KnownScreen(frame: CGRect(x: farX, y: 0, width: 1920, height: 1080), visible: CGRect(x: farX, y: 0, width: 1920, height: 1055))
WidgetStore.currentScreens = { screensNow + [extraScreen] }
store.update(id) { $0.away = nil; $0.x = Double(farX) + 1920 - $0.width - 40; $0.y = 1055 - $0.height - 40 } // top right of the extra display
store.fitToScreens()
let ownPlace = (model(id).x, model(id).y)
check(model(id).away == nil, "a widget on a display that's there stays put")
WidgetStore.currentScreens = { screensNow }
store.fitToScreens()
let mainArea = screensNow[0].visible
let parked = model(id).boundingBox
check(model(id).away != nil && mainArea.contains(parked) && mainArea.maxX - parked.maxX < 80 && mainArea.maxY - parked.maxY < 80,
      "with its display unplugged, it waits on the main display, in the same corner (\(parked) in \(mainArea))")
WidgetStore.currentScreens = { screensNow + [extraScreen] }
store.fitToScreens()
check(model(id).x == ownPlace.0 && model(id).y == ownPlace.1 && model(id).away == nil,
      "plugged back in, the display gets its widget back, in its own place")
WidgetStore.currentScreens = { screensNow }
store.fitToScreens()
store.update(id) { $0.x -= 30 }
WidgetStore.currentScreens = { screensNow + [extraScreen] }
store.fitToScreens()
check(model(id).x != ownPlace.0 && model(id).away == nil && mainArea.intersects(model(id).boundingBox),
      "a waiting widget moved by hand has a new mainArea, and stays there")
store.update(id) { $0.x = Double(mainArea.maxX) - $0.width - 20; $0.y = Double(mainArea.minY) + 20 } // bottom right of the main display
store.move([id], toScreen: extraScreen.visible)
let movedBox = model(id).boundingBox
check(extraScreen.visible.contains(movedBox) && extraScreen.visible.maxX - movedBox.maxX < 40 && movedBox.minY - extraScreen.visible.minY < 40,
      "Move to Display takes it to the other display, keeping its corner (\(movedBox))")
store.undo()
check(mainArea.contains(model(id).boundingBox), "and Undo brings it back")
WidgetStore.currentScreens = realScreens
store.fitToScreens()
// With a second display really connected: dragging a widget across to it while arranging.
if NSScreen.screens.count > 1 {
    store.selection = [id]
    let (fromCanvas, fromWindow) = enterArrange()
    if let toCanvas = manager.arrangeCanvases.first(where: { $0 !== fromCanvas }) {
        let start = model(id).box.center
        let target = CGPoint(x: toCanvas.screenFrame.midX, y: toCanvas.screenFrame.midY)
        func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - fromCanvas.screenFrame.minX, y: point.y - fromCanvas.screenFrame.minY) }
        var ghostsWhileCrossing = 0
        drag(fromWindow, from: local(start), to: local(target), flags: .command) { ghostsWhileCrossing = toCanvas.ghostCount }
        pump(0.3)
        let landed = model(id).box.center
        check(ghostsWhileCrossing == 1 && toCanvas.ghostCount == 0 && toCanvas.screenFrame.contains(landed),
              "dragging a widget across to the other display shows it there as it crosses, and drops it there (\(landed))")
        store.undo()
    } else {
        check(false, "each display gets its own arrange canvas")
    }
    store.isArranging = false
    pump(0.3)
} else {
    print("INFO only one display is connected, so dragging across displays wasn't tried")
}
let old = try JSONDecoder().decode([Widget].self, from: Data(#"[{"name":"Old"}]"#.utf8))
check(old.count == 1 && old[0].name == "Old" && old[0].width == 160 && old[0].style == .plain && old[0].rotation == 0
      && old[0].text.isEmpty && !old[0].mirrored,
      "files from older versions still load, as upright picture-only widgets")

// 9. Other action types
check(ActionRunner.normalizedURL("claude.ai")?.absoluteString == "https://claude.ai", "bare domain gets https://")
check(ActionRunner.normalizedURL("https://claude.ai/new")?.absoluteString == "https://claude.ai/new", "full URL is kept")
check(ActionRunner.normalizedURL("mailto:a@example.com")?.scheme == "mailto", "mailto: links are kept")
check(ActionRunner.normalizedURL("obsidian://open?vault=School")?.scheme == "obsidian", "app links are kept")
check(ActionRunner.normalizedURL("localhost:3000")?.host == "localhost", "host:port is not mistaken for a scheme")
check(ActionRunner.normalizedURL("   ") == nil, "empty address is rejected")

var failure: String?? = nil
ActionRunner.run(WidgetAction(kind: .app, target: "/Applications/No Such App.app")) { failure = .some($0) }
check(waitFor(3) { failure != nil } && (failure ?? nil) != nil, "a missing app is reported instead of failing silently")
failure = nil
ActionRunner.run(WidgetAction(kind: .shell, target: "echo broken >&2; exit 3")) { failure = .some($0) }
check(waitFor(8) { failure != nil } && (failure ?? nil) == "broken", "a failing command reports its error text")

// A tiny throwaway app proves "Open an App" really launches an app bundle.
let probe = work.appendingPathComponent("Probe.app")
let probeMarker = work.appendingPathComponent("probe-launched")
try fm.createDirectory(at: probe.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
try """
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundleIdentifier</key><string>dev.decal.selftest.probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
""".write(to: probe.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
let probeBinary = probe.appendingPathComponent("Contents/MacOS/Probe")
try "#!/bin/sh\ntouch '\(probeMarker.path)'\n".write(to: probeBinary, atomically: true, encoding: .utf8)
try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: probeBinary.path)
let appWidget = store.addWidget().id
store.update(appWidget) { $0.action = WidgetAction(kind: .app, target: probe.path) }
pump(0.2)
check(store.image(for: model(appWidget)) != nil, "an app widget with no image shows the app's icon")
check(model(appWidget).action.summary == "Opens Probe", "an app action is described by the app's name")
if let appPanel = panel(appWidget) {
    click(NSPoint(x: appPanel.frame.width / 2, y: appPanel.frame.height / 2), in: appPanel)
}
check(waitFor(15) { exists(probeMarker) }, "clicking an app widget launches the app")

// 10. Changing and removing a widget's picture
check(store.setImage(from: imageURL, for: appWidget), "an existing widget accepts a new image")
let reshaped = model(appWidget)
check(reshaped.width == 180 && reshaped.height == 108,
      "a new image reshapes the widget to the image's proportions (got \(reshaped.width)x\(reshaped.height))")
let replacedFile = store.imagesFolder.appendingPathComponent(reshaped.imageFile ?? "missing")
check(!store.setImage(from: probeBinary, for: appWidget) && model(appWidget).imageFile == reshaped.imageFile,
      "a file that isn't an image is rejected and the old picture stays")
store.removeImage(for: appWidget)
check(model(appWidget).imageFile == nil && exists(replacedFile), "a removed picture's copy is kept while Undo could bring it back")
store.undo()
check(model(appWidget).imageFile == reshaped.imageFile, "Undo brings the picture back")
store.redo()
store.clearHistory()
check(!exists(replacedFile), "once nothing can bring it back, Decal's copy is deleted")
// Image data, as handed over by the Photos picker
check(store.setImage(data: try Data(contentsOf: imageURL), for: appWidget)
      && model(appWidget).imageFile?.hasSuffix(".png") == true && store.image(for: model(appWidget)) != nil,
      "picture data (as from the Photos picker) is saved under its real format")
check(!store.setImage(data: Data("not a picture".utf8), for: appWidget), "data that isn't a picture is rejected")

// The clipboard
let board = NSPasteboard(name: NSPasteboard.Name("dev.decal.selftest.\(UUID().uuidString)"))
board.clearContents()
board.setString("just words", forType: .string)
check(!board.hasPicture && store.addWidget(from: board) == nil, "words on the clipboard aren't taken for a picture")
board.clearContents()
board.setData(try Data(contentsOf: imageURL), forType: .png)
let pastedPNG = store.addWidget(from: board)
check(board.hasPicture && pastedPNG?.imageFile?.hasSuffix(".png") == true, "a copied picture becomes a new widget")
board.clearContents()
board.setData(NSImage(contentsOf: imageURL)!.tiffRepresentation!, forType: .tiff)
let pastedTIFF = store.addWidget(from: board)
check(pastedTIFF?.imageFile?.hasSuffix(".png") == true, "a picture copied as TIFF is kept as a much smaller PNG")
board.clearContents()
board.writeObjects([imageURL as NSURL])
check(store.setImage(from: board, for: appWidget), "a copied picture file can replace a widget's picture")
board.releaseGlobally()
[pastedPNG, pastedTIFF].compactMap { $0?.id }.forEach { store.delete($0) }

// Big photos are shown at the size they're drawn, not decoded whole
let bigURL = makePicture("big.png", width: 3000, height: 2000) { rect in
    NSColor.systemTeal.setFill()
    rect.fill()
}
let big = store.addWidget(imageAt: bigURL).id
pump(0.3)
let bigView = manager.view(for: big)!
check(bigView.loadedPixels <= 1024 && pixelWidth(bigView.shownImage) <= 1024,
      "a 3000-pixel picture shown at \(Int(model(big).width)) points is decoded at \(pixelWidth(bigView.shownImage)) pixels, not 3000")
store.update(big) { $0.width = 1400; $0.height = 933 }
let sharpEnough = min(3000, Int(1400 * (panel(big)?.backingScaleFactor ?? 2)) - 1)
check(waitFor(2) { pixelWidth(bigView.shownImage) >= sharpEnough },
      "made bigger, it is decoded again, sharper (now \(pixelWidth(bigView.shownImage)) pixels)")
store.delete(big)

// A picture reached through a symbolic link
let link = work.appendingPathComponent("link-to-car.png")
try? fm.removeItem(at: link)
try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "test-car.png") // relative, like the system's own
let linked = store.addWidget(imageAt: link).id
let linkedCopy = store.images.url(for: model(linked).imageFile ?? "missing")
let copyType = (try? fm.attributesOfItem(atPath: linkedCopy.path)[.type] as? FileAttributeType) ?? nil
check(copyType == .typeRegular && store.images.facts(for: model(linked).imageFile ?? "") != nil,
      "a picture chosen through a symbolic link is copied as a real file")
store.delete(linked)

// A camera photo taken sideways
let sideways = makePicture("sideways.jpg", width: 300, height: 200, type: .jpeg, orientation: 6) { rect in
    NSColor.systemOrange.setFill()
    rect.fill()
}
let turned = store.addWidget(imageAt: sideways).id
check(model(turned).height > model(turned).width, "a photo the camera marked as sideways is shown upright (got \(model(turned).width)x\(model(turned).height))")
store.delete(turned)

// Flipping
let file = model(appWidget).imageFile!
let leftDot = pixel(store.images.picture(file, maxPixel: 512), 60, 125)
let leftDotFlipped = pixel(store.images.picture(file, maxPixel: 512, mirrored: true), 60, 125)
check((leftDot?.brightnessComponent ?? 0) > 0.8 && (leftDotFlipped?.brightnessComponent ?? 1) < 0.2,
      "Flip Horizontally shows the picture as in a mirror")
store.update(appWidget) { $0.mirrored = true }
pump(0.1)
check(manager.view(for: appWidget)?.source == .still(file, mirrored: true), "a flipped widget shows the flipped picture")

// Lifting a subject off its background (needs photos of things; macOS includes a few)
let penguin = URL(fileURLWithPath: "/Library/User Pictures/Animals/Penguin.heic")
let gingerbread = URL(fileURLWithPath: "/Library/User Pictures/Fun/Gingerbread Man.heic")
func waitForCut(_ id: UUID, mainOnly: Bool? = nil) -> String? {
    var outcome: String?? = nil
    store.removeBackground(for: id, mainOnly: mainOnly) { outcome = .some($0) }
    guard waitFor(30, { outcome != nil }) else { return "timed out" }
    return outcome ?? "timed out"
}
if SubjectCutout.isSupported && exists(penguin) && exists(gingerbread) {
    let lifted = store.addWidget(imageAt: penguin).id
    check(manager.view(for: lifted)?.source == .still(model(lifted).imageFile ?? "", mirrored: false),
          "a picture chosen through a symbolic link is copied for real and shows")
    store.update(lifted) { $0.frame = CGRect(x: 400, y: 300, width: 300, height: 300) }
    let photoFrame = model(lifted).frame
    let problem = waitForCut(lifted)
    check(problem == nil && model(lifted).cutout != nil, "Remove Background works (\(problem ?? "fine"))")
    if let cut = model(lifted).cutout {
        let cutImage = store.images.picture(model(lifted).imageFile ?? "", maxPixel: 512)
        let w = pixelWidth(cutImage), h = cutImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)?.height ?? 0
        let clearCorners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
            .filter { (pixel(cutImage, $0.0, $0.1)?.alphaComponent ?? 1) < 0.05 }.count
        check(model(lifted).imageFile?.hasSuffix(".png") == true && clearCorners >= 2,
              "the result is a PNG whose background is see-through (\(clearCorners) clear corners)")
        let expected = CGRect(x: photoFrame.minX + cut.crop.minX * photoFrame.width, y: photoFrame.minY + cut.crop.minY * photoFrame.height,
                              width: cut.crop.width * photoFrame.width, height: cut.crop.height * photoFrame.height)
        let got = model(lifted).frame
        check(abs(got.minX - expected.minX) <= 1 && abs(got.minY - expected.minY) <= 1
              && abs(got.width - expected.width) <= 1 && abs(got.height - expected.height) <= 1 && cut.crop.width < 0.95,
              "the subject stays where it was and the widget shrinks to hug it (expected \(expected), got \(got))")
        store.restoreBackground(for: lifted)
        let back = model(lifted).frame
        check(model(lifted).imageFile?.hasSuffix(".heic") == true && model(lifted).cutout == nil
              && abs(back.minX - photoFrame.minX) <= 1.5 && abs(back.minY - photoFrame.minY) <= 1.5
              && abs(back.width - photoFrame.width) <= 1.5 && abs(back.height - photoFrame.height) <= 1.5,
              "Restore Background puts the whole photo back where it was (got \(back))")
        store.undo()
        check(model(lifted).cutout != nil, "Undo takes Restore Background back")
        store.undo()
        check(model(lifted).imageFile?.hasSuffix(".heic") == true && model(lifted).frame == photoFrame,
              "and Undo again brings the original photo back exactly")
    }
    // Turned and flipped, the subject still stays put
    store.update(lifted) { $0.rotation = 90; $0.mirrored = true }
    let turnedPhoto = model(lifted).box
    if waitForCut(lifted) == nil, let cut = model(lifted).cutout {
        let crop = CGRect(x: 1 - cut.crop.maxX, y: cut.crop.minY, width: cut.crop.width, height: cut.crop.height)
        let expectedCenter = turnedPhoto.point((crop.midX - 0.5) * turnedPhoto.size.width, (crop.midY - 0.5) * turnedPhoto.size.height)
        let center = model(lifted).box.center
        check(hypot(center.x - expectedCenter.x, center.y - expectedCenter.y) <= 1.5 && model(lifted).rotation == 90 && model(lifted).mirrored,
              "on a turned, flipped widget the subject stays put too (off by \(hypot(center.x - expectedCenter.x, center.y - expectedCenter.y)))")
    } else {
        check(false, "Remove Background works on a turned, flipped widget")
    }
    store.delete(lifted)

    // Two subjects: keep both, or only the larger
    let liftedPenguin = (try? SubjectCutout.cut(penguin)).flatMap { NSImage(data: $0.png) }
    let liftedCookie = (try? SubjectCutout.cut(gingerbread)).flatMap { NSImage(data: $0.png) }
    let pairURL = makePicture("pair.png", width: 1200, height: 600) { rect in
        NSColor(white: 0.92, alpha: 1).setFill()
        rect.fill()
        liftedCookie?.draw(in: CGRect(x: 60, y: 60, width: 460, height: 480))
        liftedPenguin?.draw(in: CGRect(x: 760, y: 170, width: 300, height: 300))
    }
    let pair = store.addWidget(imageAt: pairURL).id
    if waitForCut(pair) == nil, let all = model(pair).cutout, all.subjects > 1 {
        let main = waitForCut(pair, mainOnly: true)
        check(main == nil && model(pair).cutout?.mainOnly == true && (model(pair).cutout?.crop.width ?? 1) < all.crop.width - 0.2,
              "with \(all.subjects) subjects, Keep Only the Main Subject keeps just the larger one (\(all.crop.width) → \(model(pair).cutout?.crop.width ?? 0))")
        _ = waitForCut(pair, mainOnly: false)
        check(model(pair).cutout?.mainOnly == false && abs((model(pair).cutout?.crop.width ?? 0) - all.crop.width) < 0.01,
              "and turning it off brings every subject back")
    } else {
        print("SKIP Keep Only the Main Subject (the test picture was seen as \(model(pair).cutout?.subjects ?? 0) subject)")
    }
    store.delete(pair)
} else {
    print("SKIP Remove Background (needs macOS 14 and the system's sample animal pictures)")
}

// 11. Words on widgets
var moment = LiveText.Context()
moment.locale = Locale(identifier: "en_US")
moment.timeZone = TimeZone(identifier: "America/New_York")!
var newYork = Calendar(identifier: .gregorian)
newYork.timeZone = moment.timeZone
moment.date = newYork.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 21, minute: 5, second: 9))!
moment.battery = 80
func say(_ template: String) -> String {
    LiveText.render(template, moment).replacingOccurrences(of: "\u{202F}", with: " ")
}
check(say("{time}") == "9:05" && say("{time ampm}") == "9:05 PM", "{time} is 9:05 and {time ampm} is 9:05 PM (got \(say("{time}")), \(say("{time ampm}")))")
check(say("{weekday}, {month} {day}") == "Monday, November 16" && say("{weekday short}") == "Mon" && say("{date}") == "November 16",
      "dates read naturally (got \(say("{weekday}, {month} {day}")) / \(say("{date}")))")
check(say("{year} {seconds} {greeting} {battery}") == "2026 09 Good evening 80%", "year, seconds, greeting and battery fill in (got \(say("{year} {seconds} {greeting} {battery}")))")
check(say("{days until 2026-12-25}") == "39" && say("{Days Until 2026-12-25}") == "39" && say("{days since 2026-11-01}") == "15",
      "day counts work, whatever the capitals")
check(say("{nonsense} and {") == "{nonsense} and {", "unknown words and stray braces are left as typed")
moment.locale = Locale(identifier: "en_GB")
check(say("{time}") == "21:05", "the clock follows the Mac's 24-hour setting (got \(say("{time}")))")
check(LiveText.cadence(of: "{time}") == .minute && LiveText.cadence(of: "{seconds}") == .second
      && LiveText.cadence(of: "Hello") == .never && LiveText.cadence(of: "{nonsense}") == .never,
      "only text with live words gets a timer, and only as often as it needs")

let fitted = TextOverlayView.layout("12:34", spec: WidgetText("12:34"), in: CGRect(x: 0, y: 0, width: 300, height: 120), onTile: false)!
check(fitted.used.width <= 300 && fitted.used.height <= 120 && (fitted.used.width > 270 || fitted.used.height > 108),
      "fitted text grows to fill its box without spilling (got \(fitted.used) at \(fitted.fontSize) pt)")
let captioned = TextOverlayView.layout("Hi\n^there", spec: WidgetText("Hi\n^there"), in: CGRect(x: 0, y: 0, width: 200, height: 200), onTile: false)!
let captionFont = captioned.text.attribute(.font, at: captioned.text.length - 1, effectiveRange: nil) as? NSFont
check(captioned.text.string == "Hi\nthere" && abs((captionFont?.pointSize ?? 0) - captioned.fontSize * TextOverlayView.smallLineScale) < 0.5,
      "a line starting with ^ is drawn as a small caption")
var fixed = WidgetText("Big")
fixed.size = 20
check(TextOverlayView.layout("Big", spec: fixed, in: CGRect(x: 0, y: 0, width: 300, height: 100), onTile: false)?.fontSize == 20,
      "a chosen text size is kept")

let clock = store.addWidget(template: .clock).id
pump(0.2)
let clockView = manager.view(for: clock)!
let expected = [LiveText.render("{time}"), LiveText.render("{time}", LiveText.Context(date: Date().addingTimeInterval(-60)))]
check(model(clock).style == .glass && model(clock).width == 344 && model(clock).height == 164 && model(clock).isTextOnly
      && expected.contains(clockView.shownText),
      "the Clock template is a medium glass tile showing the time (got \"\(clockView.shownText)\")")
check(manager.liveTextCadence == .minute, "a clock sets a once-a-minute timer")
snapshot(clockView, "widget-clock.png")
store.update(clock) { $0.text.content = "{time}:{seconds}" }
pump(0.05)
let firstReading = clockView.shownText
check(manager.liveTextCadence == .second && waitFor(2.5) { clockView.shownText != firstReading },
      "with seconds showing, the words change by themselves (\(firstReading) → \(clockView.shownText))")
store.delete(clock)
pump(0.1)
check(manager.liveTextCadence == .never, "with no live words left, the timer stops")

// 12. Clicks pass through what isn't drawn (checked with the window server itself)
let squareURL = makePicture("square.png", width: 200, height: 200) { rect in
    NSColor.systemPurple.setFill()
    rect.fill()
}
let turnedSquare = store.addWidget(imageAt: squareURL).id
store.update(turnedSquare) {
    $0.layer = .floating
    $0.cornerRadius = 0
    $0.rotation = 45
    $0.x = Double(visible.minX) + 300
    $0.y = Double(visible.minY) + 260
}
let label = store.addWidget(template: .label).id
store.update(label) {
    $0.layer = .floating
    $0.x = Double(visible.minX) + 720
    $0.y = Double(visible.minY) + 300
}
pump(0.6)
if let squarePanel = panel(turnedSquare), let labelPanel = panel(label) {
    let f = squarePanel.frame
    checkClick(windowHit(NSPoint(x: f.midX, y: f.midY)) == squarePanel.windowNumber,
          "the middle of a turned picture takes the click (hit \(describeWindow(windowHit(NSPoint(x: f.midX, y: f.midY)))))")
    checkClick(windowHit(NSPoint(x: f.minX + 8, y: f.minY + 8)) != squarePanel.windowNumber,
          "the empty corners around a turned picture let clicks through to what's underneath")
    let lf = labelPanel.frame
    checkClick(windowHit(NSPoint(x: lf.minX + 5, y: lf.midY)) == labelPanel.windowNumber,
          "a text-only widget takes clicks across its whole box, not just on its letters (hit \(describeWindow(windowHit(NSPoint(x: lf.minX + 5, y: lf.midY)))))")
} else {
    check(false, "the click-through widgets have windows")
}
store.delete([turnedSquare, label])

// 13. Rotation
let turnID = store.addWidget(imageAt: imageURL).id // 220 x 132
pump(0.2)
guard let tp = panel(turnID), let tview = tp.contentView as? WidgetView else {
    print("FAIL no window appeared for the rotation widget"); exit(1)
}
let upright = tp.frame
store.update(turnID) { $0.rotation = 90 }
pump(0.1)
check(tp.frame.size == NSSize(width: 132, height: 220)
      && abs(tp.frame.midX - upright.midX) <= 0.5 && abs(tp.frame.midY - upright.midY) <= 0.5,
      "a quarter turn swaps the window's width and height around the same center (got \(tp.frame))")
check(model(turnID).width == 220 && model(turnID).height == 132, "turning keeps the picture's own size")
store.update(turnID) { $0.rotation = 30 }
pump(0.2)
check(tp.frame.size == NSSize(width: 257, height: 225),
      "at 30° the window is the turned picture's outline box (got \(tp.frame.size))")
snapshot(tview, "widget-rotated-30.png")
store.update(turnID) { $0.rotation = 400 }
check(model(turnID).rotation == 40, "angles wrap around (400° becomes 40°)")

// Rotating and resizing a turned picture on the canvas
store.update(turnID) { $0.rotation = 0 }
store.selection = [turnID]
(canvas, canvasWindow) = enterArrange()
func turnedClockwise(_ v: CGVector, _ degrees: Double) -> CGVector {
    let r = CGFloat(degrees * .pi / 180)
    return CGVector(dx: v.dx * cos(r) + v.dy * sin(r), dy: -v.dx * sin(r) + v.dy * cos(r))
}
/// Grabs the rotate handle and swings it clockwise around the widget's center.
func swing(_ degrees: Double, flags: NSEvent.ModifierFlags = []) {
    let start = handlePoint(.rotate)
    let centre = onCanvas(model(turnID).box.center)
    let arm = turnedClockwise(CGVector(dx: start.x - centre.x, dy: start.y - centre.y), degrees)
    drag(canvasWindow, from: start, to: CGPoint(x: centre.x + arm.dx, y: centre.y + arm.dy), flags: flags)
}
swing(90)
check(model(turnID).rotation == 90, "swinging the rotate handle a quarter circle clockwise turns the picture 90° (got \(model(turnID).rotation))")
check(store.undoTitle == "Undo Rotate", "turning is offered as \"Undo Rotate\"")
store.update(turnID) { $0.rotation = 0 }
swing(43)
check(model(turnID).rotation == 45, "the angle eases onto 45° when released within 3° of it (got \(model(turnID).rotation))")
store.update(turnID) { $0.rotation = 0 }
swing(43, flags: .command)
check(model(turnID).rotation == 43, "with ⌘ held the angle is left exactly where it was put (got \(model(turnID).rotation))")
store.update(turnID) { $0.rotation = 0 }
swing(53, flags: .shift)
check(model(turnID).rotation == 60, "with Shift held the angle moves in 15° steps (got \(model(turnID).rotation))")

store.update(turnID) { $0.rotation = 30 }
pump(0.1)
let turnedBox = model(turnID).box
let anchor = turnedBox.point(-turnedBox.size.width / 2, -turnedBox.size.height / 2)
grip = handlePoint(.resize(sx: 1, sy: 1))
snapshot(canvas, "canvas-rotated-selected.png", rect: onCanvasRect(model(turnID).boundingBox.insetBy(dx: -70, dy: -80)))
drag(canvasWindow, from: grip, to: CGPoint(x: grip.x + 80, y: grip.y + 10), flags: .command)
let grownBox = model(turnID).box
let grownAnchor = grownBox.point(-grownBox.size.width / 2, -grownBox.size.height / 2)
check(hypot(grownAnchor.x - anchor.x, grownAnchor.y - anchor.y) < 1.5 && grownBox.size.width > turnedBox.size.width + 20
      && abs(grownBox.size.width / grownBox.size.height - 220.0 / 132.0) < 0.02 && model(turnID).rotation == 30,
      "resizing a turned picture keeps its opposite corner in place and its shape (corner moved \(hypot(grownAnchor.x - anchor.x, grownAnchor.y - anchor.y)), size \(grownBox.size))")
store.isArranging = false
pump(0.3)
check(tp.contentView === tview && tp.isVisible && tp.frame == model(turnID).windowFrame,
      "after arranging, the turned widget is back in its own window")

// 14. Tile styles
store.update(turnID) { $0.style = .glass; $0.rotation = 30; $0.width = 164; $0.height = 164; $0.cornerRadius = 28 }
pump(0.3)
check(tp.frame == model(turnID).frame && tp.frame.size == NSSize(width: 164, height: 164),
      "a glass tile stays upright when its picture is turned (got \(tp.frame))")
if #available(macOS 26.0, *) {
    let glass = tview.backdrop as? NSGlassEffectView
    let look = GlassLook.make(for: .glass, system: DesktopPicture.shared.systemStyle,
                              darkMode: tview.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    check(glass != nil && glass?.style == (look.clear ? .clear : .regular) && glass?.cornerRadius == 28,
          "Liquid Glass uses the system glass material, as this Mac's widgets look (\(DesktopPicture.shared.systemStyle.title)), with the chosen corners")
    check(glass?.contentView?.frame.size == tview.bounds.size,
          "the glass tile gives its content the whole tile (got \(String(describing: glass?.contentView?.frame)))")
}
let content = tview.bounds.insetBy(dx: 13.5, dy: 13.5) // padding 14, with half a point of slack
check(content.contains(tview.pictureFrame) && abs(tview.pictureFrame.width - 136) < 1.5,
      "the turned picture fits inside the tile's padding (got \(tview.pictureFrame))")
store.update(turnID) { $0.text = WidgetText("Car") }
pump(0.1)
check(tview.shownText == "Car" && content.contains(tview.textFrame), "words on a tile stay inside its padding")
store.update(turnID) { $0.text = WidgetText(); $0.style = .clearGlass }
pump(0.2)
if #available(macOS 26.0, *) {
    check((tview.backdrop as? NSGlassEffectView)?.style == .clear, "Clear Glass uses the clear variant")
}
store.update(turnID) { $0.style = .frosted; $0.fit = .fill }
pump(0.2)
check(tview.backdrop is NSVisualEffectView, "Frosted uses a behind-window blur")
check(abs(tview.pictureFrame.width - 136) < 0.5 && abs(tview.pictureFrame.height - 136) < 0.5,
      "Fill covers the tile's whole content area (got \(tview.pictureFrame))")
snapshot(tview, "widget-tile-fill.png")
store.update(turnID) { $0.style = .plain; $0.rotation = 0; $0.fit = .fit }
pump(0.2)
check(tview.backdrop == nil && tp.frame == model(turnID).frame, "Picture Only removes the tile")
store.delete(turnID)
pump(0.1)

// 15. The snapping rules on their own (two 164-point tiles 16 apart, like Apple's small widgets)
let tiles = [CGRect(x: 1289, y: 893, width: 164, height: 164), CGRect(x: 1469, y: 893, width: 164, height: 164)]
let engine = SnapEngine(targets: tiles, screen: CGRect(x: 0, y: 0, width: 1710, height: 1112),
                        visible: CGRect(x: 0, y: 70, width: 1710, height: 1003))
let nearCentre = engine.move(CGRect(x: 809, y: 503, width: 100, height: 100))
check(nearCentre.offset == CGVector(dx: -4, dy: 3) && nearCentre.guides.filter { $0.kind == .line }.count == 2,
      "snapping: a box near the screen center is pulled onto both center lines (got \(nearCentre.offset))")
let nowhere = engine.move(CGRect(x: 300, y: 300, width: 100, height: 100))
check(nowhere.offset == .zero && !nowhere.guides.contains { $0.kind == .line }, "snapping: nothing pulls a box that is near nothing")
let beside = engine.move(CGRect(x: 1112, y: 895, width: 164, height: 164))
check(beside.offset == CGVector(dx: -3, dy: -2),
      "snapping: a box beside two tiles takes the same 16-point gap and lines up with them (got \(beside.offset))")
check(beside.guides.contains { $0.kind == .distance && abs($0.value - 16) < 0.5 && $0.matched },
      "snapping: the matching 16-point gap is measured and marked as equal")
let between = SnapEngine(targets: [CGRect(x: 100, y: 100, width: 100, height: 100), CGRect(x: 500, y: 100, width: 100, height: 100)],
                         screen: engine.screen, visible: engine.visible).move(CGRect(x: 302, y: 100, width: 100, height: 100))
check(between.offset.dx == -2 && between.guides.filter { $0.kind == .distance && $0.matched && abs($0.value - 100) < 0.5 }.count == 2,
      "snapping: a box between two others is centered, with equal distances both sides (got \(between.offset))")
let widened = engine.resize(CGRect(x: 1109, y: 893, width: 160, height: 164), sx: 1, sy: 0, aspect: nil)
check(widened.rect.width == 164 && widened.rect.minX == 1109 && widened.guides.contains { $0.matched && abs($0.value - 164) < 0.5 },
      "snapping: dragging a side to nearly another tile's width matches it exactly (got \(widened.rect))")
let scaled = engine.resize(CGRect(x: 1109, y: 893, width: 160, height: 160), sx: 1, sy: 1, aspect: 1)
check(scaled.rect.size == CGSize(width: 164, height: 164) && scaled.rect.origin == CGPoint(x: 1109, y: 893),
      "snapping: a proportional resize matches size without changing shape (got \(scaled.rect))")

// 16. Guides on the canvas: drag a third tile in beside two others
let tileA = store.addWidget().id, tileB = store.addWidget().id, tileC = store.addWidget().id
let ax = Double(screen.maxX) - 421, ay = Double(screen.maxY) - 300
store.update(tileA) { $0.frame = CGRect(x: ax, y: ay, width: 164, height: 164) }
store.update(tileB) { $0.frame = CGRect(x: ax + 180, y: ay, width: 164, height: 164) }
store.update(tileC) { $0.frame = CGRect(x: ax - 220, y: ay + 30, width: 164, height: 164) }
store.selection = [tileC]
(canvas, canvasWindow) = enterArrange()
middle = model(tileC).box.center
var heldGuides: [SnapGuide] = []
drag(canvasWindow, from: onCanvas(middle), to: onCanvas(CGPoint(x: middle.x + 37, y: middle.y - 28))) {
    heldGuides = canvas.guides
    snapshot(canvas, "canvas-guides.png", rect: onCanvasRect(CGRect(x: ax - 300, y: ay - 80, width: 740, height: 330)))
}
check(model(tileC).frame.origin == CGPoint(x: ax - 180, y: ay),
      "on the canvas, a tile dragged near two others snaps into the same row with the same gap (got \(model(tileC).frame.origin))")
check(heldGuides.contains { $0.kind == .distance && $0.matched && abs($0.value - 16) < 0.5 }
      && heldGuides.filter { $0.kind == .line }.count >= 2,
      "while held there, alignment lines and the equal 16-point gap are shown (\(heldGuides.count) guides)")
store.isArranging = false
pump(0.2)
store.delete([tileA, tileB, tileC])
pump(0.1)

// 17. Glass bends the real wallpaper: each glass tile carries the slice of wallpaper right behind it
check(GlassLook.make(for: .glass, system: .clear(dark: false), darkMode: false).clear
      && GlassLook.make(for: .glass, system: .clear(dark: false), darkMode: false).lightText
      && !GlassLook.make(for: .glass, system: .standard, darkMode: false).clear
      && !GlassLook.make(for: .glass, system: .standard, darkMode: false).lightText
      && GlassLook.make(for: .clearGlass, system: .standard, darkMode: false).clear,
      "Liquid Glass follows the Mac's widget style (clear and white text when set to Clear); Clear Glass is always clear")
let glassTile = store.addWidget().id
store.update(glassTile) {
    $0.style = .clearGlass
    $0.cornerRadius = 28
    $0.frame = CGRect(x: visible.minX + 210, y: visible.minY + 130, width: 164, height: 164)
}
pump(0.4)
if #available(macOS 26.0, *), let tileView = manager.view(for: glassTile),
   let backdrop = DesktopPicture.shared.backdrop(for: model(glassTile).frame) {
    let wanted = backdrop.unitRect(for: model(glassTile).frame)
    let slice = tileView.wallpaperSlice ?? .zero
    check(abs(slice.minX - wanted.minX) < 0.0005 && abs(slice.minY - wanted.minY) < 0.0005
          && abs(slice.width - wanted.width) < 0.0005 && abs(slice.height - wanted.height) < 0.0005,
          "a glass tile carries the slice of wallpaper right behind it (got \(slice))")
    // Compare a spot in the tile's padding with the wallpaper at the same place on screen.
    let spot = CGPoint(x: 18, y: 82)
    let onScreen = CGPoint(x: model(glassTile).frame.minX + spot.x, y: model(glassTile).frame.minY + spot.y)
    let wallpaperPixels = NSBitmapImageRep(cgImage: backdrop.image)
    let wx = Int((onScreen.x - backdrop.screenFrame.minX) / backdrop.screenFrame.width * CGFloat(backdrop.image.width))
    let wy = backdrop.image.height - 1 - Int((onScreen.y - backdrop.screenFrame.minY) / backdrop.screenFrame.height * CGFloat(backdrop.image.height))
    let wanted0 = wallpaperPixels.colorAt(x: wx, y: wy)?.usingColorSpace(.sRGB)
    // The glass itself draws plain white off screen, so look at the wallpaper layer under it.
    var shown: NSColor?
    if let layer = tileView.wallpaperLayer,
       let context = CGContext(data: nil, width: Int(layer.bounds.width), height: Int(layer.bounds.height), bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        layer.render(in: context)
        let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
        shown = rep.colorAt(x: Int(spot.x), y: rep.pixelsHigh - 1 - Int(spot.y))?.usingColorSpace(.sRGB)
        if let folder = snapshotFolder {
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("widget-glass-slice.png"))
        }
    }
    if let a = wanted0, let b = shown {
        check(abs(a.redComponent - b.redComponent) < 0.06 && abs(a.blueComponent - b.blueComponent) < 0.06,
              "behind the glass, the tile shows exactly the wallpaper that is there (wanted \(a), got \(b))")
    } else {
        check(false, "the glass tile and the wallpaper can be compared")
    }
    store.update(glassTile) { $0.x += 100 }
    pump(0.1)
    check(abs((tileView.wallpaperSlice?.minX ?? 0) - backdrop.unitRect(for: model(glassTile).frame).minX) < 0.0005,
          "moving the tile moves the slice with it")
    store.update(glassTile) { $0.x -= 100 }
    check(tileView.glassLook?.clear == true && tileView.glassLook?.lightText == true, "Clear Glass is clear, with white text")
} else {
    print("SKIP the wallpaper behind glass (needs macOS 26)")
}

// 18. Layouts: each its own set of widgets, paired with its own wallpaper
let home = store.activeLayoutID
check(store.layouts.count == 1 && store.activeLayout.name == "My Desktop" && store.activeLayout.wallpaper?.path == wallpaperA.path,
      "everything starts in one layout, \"My Desktop\", paired with the wallpaper that was showing")
let homeIDs = store.widgets.map { $0.id }
let backdropBefore = DesktopPicture.shared.backdrops.first?.image
let school = store.addLayout(named: "School").id
pump(0.2)
check(store.activeLayoutID == school && store.widgets.isEmpty && homeIDs.allSatisfy { panel($0) == nil },
      "a new layout starts empty, and switching to it takes the other layout's widgets off the desktop")
check(store.activeLayout.wallpaper == store.layouts.first { $0.id == home }?.wallpaper,
      "a new layout keeps the wallpaper that is showing")
check(store.setWallpaper(fileAt: wallpaperB, for: school) && pretendWallpaper?.lastPathComponent == store.activeLayout.wallpaper?.file,
      "choosing a wallpaper for the layout showing puts it on at once, as Decal's own copy")
let schoolWidget = store.addWidget(imageAt: imageURL).id
let schoolPicture = store.images.url(for: model(schoolWidget).imageFile ?? "missing")
store.switchToLayout(home)
pump(0.3)
check(store.widgets.map { $0.id } == homeIDs && homeIDs.allSatisfy { panel($0) != nil } && panel(schoolWidget) == nil,
      "switching back brings that layout's widgets back, windows and all")
check(pretendWallpaper?.lastPathComponent == store.activeLayout.wallpaper?.file, "and puts its wallpaper back on")
store.clearHistory()
check(exists(schoolPicture), "the pictures of a layout that isn't showing are kept")
pretendWallpaper = wallpaperC // as if changed in System Settings
store.switchToLayout(school)
let homeWallpaper = store.layouts.first { $0.id == home }?.wallpaper
check(homeWallpaper?.path == wallpaperC.path && pretendWallpaper?.lastPathComponent == store.activeLayout.wallpaper?.file,
      "a wallpaper set in System Settings while a layout showed stays with that layout")
store.switchToLayout(home)
pump(0.2)
check(pretendWallpaper?.lastPathComponent == homeWallpaper?.file, "and comes back with it")
check(DesktopPicture.shared.backdrops.first?.image !== backdropBefore, "glass tiles follow the new wallpaper")
store.saveNow()
let reloaded = WidgetStore()
check(reloaded.layouts.map { $0.name } == ["My Desktop", "School"] && reloaded.activeLayoutID == home
      && reloaded.widgets.map { $0.id } == homeIDs && reloaded.widgetCount(in: school) == 1,
      "layouts, their widgets and which one is showing are saved")
store.renameLayout(school, to: "  Class  ")
check(store.layouts.first { $0.id == school }?.name == "Class", "renaming a layout trims spaces")
let copyOfHome = store.addLayout(copying: home).id
check(store.activeLayoutID == copyOfHome && store.widgets.count == homeIDs.count && Set(store.widgets.map { $0.id }).isDisjoint(with: homeIDs)
      && store.activeLayout.name == "My Desktop copy" && store.activeLayout.wallpaper == homeWallpaper,
      "duplicating a layout copies its widgets (as new ones) and its wallpaper")
store.deleteLayout(copyOfHome)
check(store.activeLayoutID == home && store.layouts.count == 2, "deleting the layout showing switches to its neighbor")
store.deleteLayout(school)
pump(0.1)
check(store.layouts.count == 1 && !exists(schoolPicture), "deleting a layout deletes Decal's copies of its pictures")
store.deleteLayout(home)
check(store.layouts.count == 1, "the last layout can't be deleted")

// Colors and moving wallpapers chosen in System Settings, which macOS names only by a stand-in file
func fakeWallpaperStore(_ entries: [(provider: String, configuration: [String: Any], set: Date)]) -> URL {
    var displays: [String: Any] = [:]
    for (index, entry) in entries.enumerated() {
        let configuration = try! PropertyListSerialization.data(fromPropertyList: entry.configuration, format: .binary, options: 0)
        let choice: [String: Any] = ["Provider": entry.provider, "Configuration": configuration, "Files": [Any]()]
        displays["DISPLAY-\(index)"] = ["Desktop": ["Content": ["Choices": [choice]], "LastSet": entry.set], "Type": "individual"]
    }
    let url = work.appendingPathComponent("wallpaper-store-\(UUID().uuidString).plist")
    try! PropertyListSerialization.data(fromPropertyList: ["Displays": displays], format: .binary, options: 0).write(to: url)
    return url
}
let blackChoice = SystemWallpaper.latest(in: fakeWallpaperStore([
    ("com.apple.wallpaper.choice.aerials", ["assetID": "X"], Date(timeIntervalSinceNow: -3600)),
    ("com.apple.wallpaper.choice.color", ["type": "systemColor", "systemColor": ["black": [String: Any]()]], Date()),
]))
check(blackChoice?.isColor == true && blackChoice?.colorName == "black" && blackChoice?.title == "Black",
      "the wallpaper chosen last in System Settings is read back: \(blackChoice?.title ?? "nothing")")
let aerialChoice = SystemWallpaper.latest(in: fakeWallpaperStore([("com.apple.wallpaper.choice.aerials", ["assetID": "X"], Date())]))
check(aerialChoice?.isColor == false && aerialChoice?.title.contains("Aerial") == true, "a moving (Aerial) wallpaper is recognized as one")
let ownColor = SystemWallpaper.latest(in: fakeWallpaperStore([
    ("com.apple.wallpaper.choice.color", ["type": "custom", "custom": ["color": ["components": [0.2, 0.4, 0.6, 1.0]]]], Date()),
]))
check(ownColor?.colorComponents == [0.2, 0.4, 0.6], "a color of your own is read with its exact shade")
let blackPicture = SystemWallpaper.picture(forColor: "black")
if blackPicture != nil, let blackChoice = blackChoice, let aerialChoice = aerialChoice {
    check(blackPicture?.lastPathComponent == "Black.png" && SystemWallpaper.picture(forColor: "spaceGray")?.lastPathComponent == "Space Gray.png"
          && SystemWallpaper.displayName("spaceGray") == "Space Gray", "Apple's colors map to Apple's own pictures of them")
    let standIn = URL(fileURLWithPath: SystemWallpaper.standInPath)
    store.wallpaperProblem = nil
    let other = store.addLayout(named: "Other").id
    store.setWallpaper(fileAt: wallpaperB, for: other)
    store.switchToLayout(home)
    pretendWallpaper = standIn // you pick Black in System Settings
    pretendChoice = blackChoice
    store.syncWallpaper()
    check(store.activeLayout.wallpaper?.path == blackPicture?.path && store.activeLayout.wallpaper?.label == "Black",
          "a color picked in System Settings is kept as that color, not as the stand-in macOS names for it")
    store.switchToLayout(other)
    store.switchToLayout(home)
    check(pretendWallpaper?.path == blackPicture?.path, "switching back to the layout puts black back on")
    pretendWallpaper = standIn // then a moving wallpaper
    pretendChoice = aerialChoice
    store.switchToLayout(other)
    let kept = store.layouts.first { $0.id == home }?.wallpaper
    check(kept?.systemOnly == true && kept?.label == aerialChoice.title, "a moving wallpaper is remembered by name, as one apps can't switch to")
    let writesBefore = wallpaperWrites.count
    store.switchToLayout(home)
    check(wallpaperWrites.count == writesBefore && store.wallpaperProblem == nil,
          "switching back to that layout leaves the wallpaper alone, without complaint")
    pretendWallpaper = standIn
    pretendChoice = blackChoice
    store.useCurrentWallpaper(for: home)
    check(store.activeLayout.wallpaper?.path == blackPicture?.path && pretendWallpaper?.path == blackPicture?.path,
          "\"Use the Current Wallpaper\" with a color pairs that color and keeps it on screen")
    if let stone = SystemWallpaper.colors().first(where: { $0.name == "Stone" }) {
        store.useColor(stone.url, named: stone.name, for: home)
        check(pretendWallpaper?.path == stone.url.path && store.activeLayout.wallpaper?.label == "Stone",
              "Choose a Color pairs one of Apple's colors with the layout and puts it on")
    }
    check(!wallpaperWrites.contains(where: SystemWallpaper.isStandIn), "Decal never puts the stand-in (Apple's default wallpaper) on")
    pretendWallpaper = standIn
    pretendChoice = blackChoice
    DesktopPicture.shared.refresh()
    if let backdrop = DesktopPicture.shared.backdrops.first {
        let rep = NSBitmapImageRep(cgImage: backdrop.image)
        let middle = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        check((middle?.brightnessComponent ?? 1) < 0.08, "glass in front of a black desktop shows black, not Apple's default wallpaper")
    } else {
        check(false, "glass in front of a black desktop has a backdrop")
    }
    pretendChoice = aerialChoice
    DesktopPicture.shared.refresh()
    check(DesktopPicture.shared.backdrops.isEmpty, "in front of a moving wallpaper, glass shows the desktop through it instead")
    // Layouts saved by the version that recorded the stand-in are repaired
    let repairFolder = work.appendingPathComponent("repair", isDirectory: true)
    try fm.createDirectory(at: repairFolder, withIntermediateDirectories: true)
    let shownID = UUID(), otherID = UUID()
    try Data("""
    {"version":2,"active":"\(shownID.uuidString)","layouts":[
     {"id":"\(shownID.uuidString)","name":"Shown","widgets":[],"wallpaper":{"path":"\(SystemWallpaper.standInPath)"}},
     {"id":"\(otherID.uuidString)","name":"Other","widgets":[],"wallpaper":{"path":"\(SystemWallpaper.standInPath)"}}]}
    """.utf8).write(to: repairFolder.appendingPathComponent("layouts.json"))
    pretendWallpaper = standIn
    pretendChoice = blackChoice
    let repaired = WidgetStore(folder: repairFolder)
    let savedText = String(data: (try? Data(contentsOf: repairFolder.appendingPathComponent("layouts.json"))) ?? Data(), encoding: .utf8) ?? ""
    check(repaired.layouts.first { $0.id == shownID }?.wallpaper?.path == blackPicture?.path
          && repaired.layouts.first { $0.id == otherID }?.wallpaper == nil && !savedText.contains("DefaultDesktop"),
          "a layout saved with the stand-in is repaired: the one showing gets the color chosen now, the other none")
    store.deleteLayout(other)
    pretendChoice = nil
    pretendWallpaper = wallpaperA
    DesktopPicture.shared.refresh()
} else {
    print("SKIP colors from System Settings (Apple's Solid Colors pictures aren't on this Mac)")
}

// Layouts per desktop. The self-test plays macOS: each desktop mark sits on a pretend desktop, and a swipe
// changes which desktop is showing (so which marks macOS would say are on it).
let tracker = store.desktops
var currentDesk = "D1"
var markDesk: [Int: String] = [:] // the pretend desktop each mark was put on
var desktopWallpapers: [String: URL] = [:] // macOS keeps a wallpaper per desktop
var questions = 0
var answer: UUID?
/// The desktop Decal is assigned to in the Dock, if any: macOS puts every new window of Decal's there.
var assignedDesk: String?
func playMacOS(_ desktops: DesktopTracker, marks: @escaping () -> [Int: String], put: @escaping (Int) -> Void) {
    desktops.landingTime = 0 // the pretend macOS shows a new window at once
    desktops.assignedInDock = { assignedDesk != nil }
    desktops.markers.makeWindow = { _ in nil }
    desktops.markers.onCreate = { put($0.id) }
    desktops.markers.isShowing = { marks()[$0.id] == currentDesk }
    desktops.fullScreenAppShowing = { currentDesk.hasPrefix("FS") }
    desktops.screenKey = { "Main" }
    desktops.ask = { choices in
        questions += 1
        return choices.contains { $0.id == answer } ? answer : nil
    }
}
playMacOS(tracker, marks: { markDesk }, put: { markDesk[$0] = assignedDesk ?? currentDesk })
/// A three-finger swipe to another desktop, looked at by `desktops`.
func swipe(to desk: String, _ desktops: DesktopTracker? = nil) {
    desktopWallpapers[currentDesk] = pretendWallpaper
    currentDesk = desk
    pretendWallpaper = desktopWallpapers[desk] ?? wallpaperC // a desktop not visited yet has a wallpaper of its own
    (desktops ?? tracker).check()
    pump(0.3)
}
func showing(_ wallpaper: Wallpaper?) -> Bool {
    guard let shown = pretendWallpaper, let wallpaper = wallpaper, let url = store.wallpaperURL(wallpaper) else { return false }
    return shown.standardizedFileURL.path == url.standardizedFileURL.path
}
tracker.start(observing: false)
let everywhere = store.activeLayoutID
store.setWallpaper(fileAt: wallpaperA, for: everywhere)
let everywhereWallpaper = store.activeLayout.wallpaper
let study = store.addLayout(named: "Study").id
store.setWallpaper(fileAt: wallpaperB, for: study)
let studyWallpaper = store.layouts.first { $0.id == study }?.wallpaper
check(store.layouts.allSatisfy { $0.showOn == .allDesktops }, "layouts show on all desktops unless told otherwise")
store.switchToLayout(everywhere)
swipe(to: "D2")
check(store.activeLayoutID == everywhere && showing(everywhereWallpaper),
      "swiping to another desktop puts the all-desktops layout's wallpaper there too")
check(store.showOnlyOnDesktopShowing(study, screen: nil) == nil && store.layouts.first { $0.id == study }!.showOn == .oneDesktop
      && store.activeLayoutID == study && store.desktopLabel(for: store.layouts.first { $0.id == study }!) == "one desktop",
      "Only This Desktop ties the layout to the desktop showing, and puts it on")
swipe(to: "D1")
check(store.activeLayoutID == everywhere && showing(everywhereWallpaper),
      "a desktop without a layout of its own gets the layout for all desktops, and its wallpaper")
swipe(to: "D2")
check(store.activeLayoutID == study && showing(studyWallpaper), "going back to that desktop puts its own layout and wallpaper on")
swipe(to: "D3")
check(store.activeLayoutID == everywhere && showing(everywhereWallpaper), "a desktop not seen before gets the layout for all desktops and its wallpaper")
let writesThen = wallpaperWrites.count
swipe(to: "D1")
check(store.activeLayoutID == everywhere && wallpaperWrites.count == writesThen, "a desktop that already has that wallpaper isn't set again")
check(store.layouts.first { $0.id == everywhere }?.wallpaper == everywhereWallpaper
      && store.layouts.first { $0.id == study }?.wallpaper == studyWallpaper,
      "each desktop's own wallpaper is never mistaken for one chosen in System Settings")
swipe(to: "FS1")
check(store.activeLayoutID == everywhere && wallpaperWrites.count == writesThen && !markDesk.values.contains("FS1"),
      "a full-screen app is ignored: nothing changes, and it isn't marked as a desktop")
swipe(to: "D2")
check(store.activeLayoutID == study, "coming back from a full-screen app to that desktop puts its layout on")
// What went wrong on macOS 27: a layout set to All desktops while showing goes onto the other desktops as you swipe.
store.setShowOn(.allDesktops, for: study)
swipe(to: "D1")
check(store.activeLayoutID == study && showing(studyWallpaper),
      "after choosing All desktops, swiping to another desktop puts that layout's wallpaper there")
swipe(to: "D3")
check(store.activeLayoutID == study && showing(studyWallpaper), "and on every other desktop too")
// One layout per desktop
swipe(to: "D2")
_ = store.showOnlyOnDesktopShowing(study, screen: nil)
let side = store.addLayout(named: "Side").id
_ = store.showOnlyOnDesktopShowing(side, screen: nil)
check(store.layouts.first { $0.id == study }?.showOn == .allDesktops && store.layouts.first { $0.id == side }!.showOn == .oneDesktop
      && store.activeLayoutID == side, "a desktop has one layout of its own at most: choosing another moves the first to all desktops")
// A deleted desktop: macOS moves its windows, and so its mark, to the desktop beside it.
for (mark, desk) in markDesk where desk == "D2" { markDesk[mark] = "D1" }
swipe(to: "D1")
check(store.layouts.first { $0.id == side }?.showOn == .allDesktops && tracker.markers.showing(on: "Main").count == 1,
      "a deleted desktop's layout goes back to showing on all desktops")
// After a restart there are no marks: a desktop is recognized by its wallpaper (Decal put it there).
let wallpaperD = makeWallpaper("wallpaper-d.png", green: 0.15)
store.setWallpaper(fileAt: wallpaperD, for: side)
swipe(to: "D4")
_ = store.showOnlyOnDesktopShowing(side, screen: nil)
check(showing(store.layouts.first { $0.id == side }?.wallpaper), "(its layout's wallpaper is on that desktop)")
let olderShowOn = Data(#"{"kind": "oneDesktop", "desktop": {"display": "Main", "uuid": ""}}"#.utf8)
check((try? JSONDecoder().decode(ShowOn.self, from: olderShowOn)) == .oneDesktop
      && String(data: (try? JSONEncoder().encode(ShowOn.oneDesktop)) ?? Data(), encoding: .utf8) == #"{"kind":"oneDesktop"}"#,
      "a layout saved by an older Decal (naming its desktop the Dock's way) still loads as shown on one desktop")
let plain = store.addLayout(named: "Plain").id
store.leaveWallpaperAlone(for: plain)
store.setShowOn(.oneDesktop, for: plain) // set up in an earlier session: its desktop isn't marked now
swipe(to: "D1") // (desktop 4 keeps the Side layout's wallpaper)
var restartMarks: [Int: String] = [:]
let restarted = DesktopTracker(store: store)
playMacOS(restarted, marks: { restartMarks }, put: { restartMarks[$0] = assignedDesk ?? currentDesk })
let askedBefore = questions
answer = nil
swipe(to: "D4", restarted)
check(store.activeLayoutID == side && questions == askedBefore,
      "after a restart, a desktop is recognized by its layout's wallpaper, without asking")
answer = plain
swipe(to: "D5", restarted)
check(store.activeLayoutID == plain && questions == askedBefore + 1,
      "a layout with no wallpaper of its own can't be recognized that way: Decal asks once, and keeps the answer")
swipe(to: "D4", restarted)
swipe(to: "D5", restarted)
check(store.activeLayoutID == plain && questions == askedBefore + 1, "and recognizes both desktops after that, without asking again")
swipe(to: "D1", restarted)
check(store.activeLayoutID == everywhere && questions == askedBefore + 1, "with every layout placed, other desktops aren't asked about")
// Assigned to a desktop in the Dock (Options › Assign To), macOS puts every new window of Decal's on that desktop, so a
// mark made anywhere else lands there. (On 2026-12-07 that made three marks a second, and kept the window server busy.)
restarted.check() // a moment on desktop 1: its new mark is seen there
assignedDesk = "D1"
let marksBefore = restarted.markers.marks.count
func marksOnD1() -> Int { restarted.markers.marks.filter { restartMarks[$0.id] == "D1" }.count }
let d1Marks = marksOnD1()
swipe(to: "D6", restarted) // a desktop not seen before
for _ in 0..<6 { restarted.check() }
check(store.activeLayoutID == everywhere && restarted.markers.marks.count == marksBefore
      && restarted.markers.marks.allSatisfy { restartMarks[$0.id] != "D6" },
      "assigned to a desktop in the Dock, a desktop Decal can't mark gets the layout for all desktops, and marks don't pile up")
let refusal = store.showOnlyOnDesktopShowing(study, screen: nil)
check(refusal?.contains("Assign To") == true && store.layouts.first { $0.id == study }?.showOn == .allDesktops,
      "Only This Desktop says how to undo the Dock assignment, instead of marking the wrong desktop")
swipe(to: "D1", restarted)
check(store.activeLayoutID == everywhere && restarted.markers.showing(on: "Main").count == 1
      && marksOnD1() == d1Marks,
      "back on the desktop Decal is assigned to, its own mark is left as it was")
assignedDesk = nil
store.deleteLayout(plain)
store.deleteLayout(side)
store.deleteLayout(study)
store.switchToLayout(everywhere)
pump(0.2)

// 19. Editing from the desktop: buttons over the selection while arranging
store.selection = [glassTile]
(canvas, canvasWindow) = enterArrange()
pump(0.3)
let tileOnCanvas = onCanvasRect(model(glassTile).boundingBox)
if let bar = canvas.toolbarFrame {
    check(bar.minY >= tileOnCanvas.maxY && bar.minY - tileOnCanvas.maxY < 40 && bar.minX <= tileOnCanvas.maxX && bar.maxX >= tileOnCanvas.minX,
          "while arranging, buttons appear just above the selected widget (bar \(bar), widget \(tileOnCanvas))")
    snapshot(canvas, "canvas-toolbar.png", rect: bar.union(tileOnCanvas).insetBy(dx: -20, dy: -50))
    let requests = studioRequests.count
    // A button follows the mouse until it is let go, taking the release from the event queue: queue the
    // release first, then deliver the press.
    let editButton = CGPoint(x: bar.minX + CanvasToolbar.padding + CanvasToolbar.buttonSize.width / 2, y: bar.midY)
    // (The release is stamped after the press: macOS 27 drops a click whose release comes first.)
    let pressedAt = ProcessInfo.processInfo.systemUptime
    func buttonEvent(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: editButton, modifierFlags: [], timestamp: pressedAt + (type == .leftMouseUp ? 0.05 : 0),
                           windowNumber: canvasWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                           pressure: type == .leftMouseUp ? 0 : 1)!
    }
    NSApp.postEvent(buttonEvent(.leftMouseUp), atStart: false)
    canvasWindow.sendEvent(buttonEvent(.leftMouseDown))
    _ = waitFor(2) { studioRequests.count > requests }
    let hit = canvasWindow.contentView?.hitTest(canvasWindow.contentView?.superview?.convert(editButton, from: canvasWindow.contentView) ?? editButton)
    print("INFO a click on the toolbar's first button lands in \(hit.map { "\(type(of: $0))" } ?? "nothing"), inside the toolbar: \(hit.map { canvas.toolbarView.map($0.isDescendant) ?? false } ?? false)")
    check(studioRequests.count == requests + 1 && studioRequests.last == glassTile, "clicking its first button opens the widget in the Studio")
} else {
    check(false, "buttons appear over the selected widget")
}
var barWhileDragging: CGRect? = .zero
let tileMiddle = model(glassTile).box.center
drag(canvasWindow, from: onCanvas(tileMiddle), to: onCanvas(CGPoint(x: tileMiddle.x + 30, y: tileMiddle.y)), flags: .command) {
    barWhileDragging = canvas.toolbarFrame
}
check(barWhileDragging == nil && canvas.toolbarFrame != nil, "the buttons step aside during a drag and come back after it")
canvas.perform(.rotate(90))
canvas.perform(.appleSize(1))
canvas.perform(.style(.glass))
check(model(glassTile).rotation == 90 && model(glassTile).width == 344 && model(glassTile).height == 164 && model(glassTile).style == .glass,
      "the buttons rotate, set Apple's sizes and change the style")
let countBeforeCopy = store.widgets.count
canvas.perform(.duplicate)
check(store.widgets.count == countBeforeCopy + 1 && !store.selection.contains(glassTile), "Duplicate copies the widget and selects the copy")
canvas.perform(.delete)
check(store.widgets.count == countBeforeCopy, "Delete removes it")
key(53, in: canvasWindow)
pump(0.2)
store.delete(glassTile)

// 20. Now Playing: Spotify, lyrics and the player, all through the stand-in network
func runAsync<T>(_ timeout: TimeInterval = 10, _ body: @escaping () async -> T) -> T? {
    var result: T?
    Task { @MainActor in result = await body() }
    _ = waitFor(timeout) { result != nil }
    return result
}
func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
func queryItems(_ url: URL?) -> [String: String] {
    Dictionary((url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
               uniquingKeysWith: { first, _ in first })
}
typealias Answer = (Int, [String: String], Data)
func trackAnswer(id: String = "track1", title: String = "Test Song", playing: Bool = true, progress: Int = 61_500) -> Answer {
    let images: [[String: Any]] = [["url": "https://i.scdn.co/image/big-\(id)", "width": 640, "height": 640],
                                   ["url": "https://i.scdn.co/image/small-\(id)", "width": 64, "height": 64]]
    let album: [String: Any] = ["name": "Test Album", "images": images]
    let item: [String: Any] = ["id": id, "name": title, "duration_ms": 200_000,
                               "artists": [["name": "Artist One"], ["name": "Artist Two"]], "album": album]
    let reply: [String: Any] = ["is_playing": playing, "progress_ms": progress, "currently_playing_type": "track", "item": item]
    return (200, ["Content-Type": "application/json"], json(reply))
}
let paletteURL = makePicture("palette.png", width: 40, height: 40) { _ in
    NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 30, height: 40).fill()
    NSColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1).setFill()
    NSRect(x: 30, y: 0, width: 10, height: 40).fill()
}
let artPNG = try Data(contentsOf: paletteURL)
var playerAnswers: [Answer] = [] // each used once, except the last, which repeats
var tokenAnswers: [Answer] = []
var lyricsAnswer: Answer = (404, [:], Data())
var searchAnswer: Answer = (200, [:], json([Any]()))
var networkDown = false
/// The fake Spotify's Liked Songs, by URI ("spotify:track:…"), and an answer that refuses any change or question.
var likedSongs: Set<String> = []
var libraryRefusal: Answer?
/// How long the fake Spotify takes to say whether songs are liked (answering as things stood when asked).
var libraryDelay: TimeInterval = 0
fakeNet.handler = { request in
    if networkDown { throw URLError(.notConnectedToInternet) }
    let url = request.url!
    switch (url.host ?? "", url.path) {
    case ("accounts.spotify.com", "/api/token"):
        return tokenAnswers.count > 1 ? tokenAnswers.removeFirst() : (tokenAnswers.first ?? (400, [:], json(["error": "invalid_request"])))
    case ("api.spotify.com", "/v1/me/player"):
        return playerAnswers.count > 1 ? playerAnswers.removeFirst() : (playerAnswers.first ?? (204, [:], Data()))
    case ("api.spotify.com", "/v1/me/library"), ("api.spotify.com", "/v1/me/library/contains"):
        if let refusal = libraryRefusal { return refusal }
        let uris = (queryItems(url)["uris"] ?? "").split(separator: ",").map(String.init)
        switch request.httpMethod ?? "GET" {
        case "PUT": likedSongs.formUnion(uris)
        case "DELETE": likedSongs.subtract(uris)
        default:
            let answer = json(uris.map { likedSongs.contains($0) })
            if libraryDelay > 0 { Thread.sleep(forTimeInterval: libraryDelay) }
            return (200, ["Content-Type": "application/json"], answer)
        }
        return (200, [:], Data())
    case ("i.scdn.co", _):
        return (200, ["Content-Type": "image/png"], artPNG)
    case ("lrclib.net", "/api/get"):
        return lyricsAnswer
    case ("lrclib.net", "/api/search"):
        return searchAnswer
    default:
        return (404, [:], Data())
    }
}

// The pieces on their own
check(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
      "PKCE: the code challenge matches the standard's worked example")
let freshVerifier = PKCE.makeVerifier()
check((43...128).contains(freshVerifier.count) && freshVerifier.allSatisfy { $0.isLetter || $0.isNumber || "-_".contains($0) }
      && freshVerifier != PKCE.makeVerifier(), "PKCE: each sign-in gets a new verifier of 43 to 128 safe characters")
let signInAddress = SpotifyAuth.authorizeURL(clientID: "CLIENT", redirectURI: SpotifyAuth.redirectURI(port: 50123), challenge: "CH", state: "ST")
let signInItems = queryItems(signInAddress)
check(signInAddress.host == "accounts.spotify.com" && signInItems["response_type"] == "code" && signInItems["client_id"] == "CLIENT"
      && signInItems["code_challenge_method"] == "S256" && signInItems["code_challenge"] == "CH" && signInItems["state"] == "ST"
      && signInItems["redirect_uri"] == "http://127.0.0.1:50123/callback"
      && signInItems["scope"] == "user-read-currently-playing user-read-playback-state user-library-read user-library-modify",
      "the sign-in asks for a code with PKCE, the two read scopes and Liked Songs, and returns to 127.0.0.1")
let lrc = "[ar:Someone]\n[offset:+500]\n[00:01.00]First\n[00:05.50][00:20.00]Chorus <00:06.00>word\n[00:10]\n[00:12:50]Old style\n"
let parsedLRC = LRC.parse(lrc)
check(parsedLRC.map { $0.text } == ["First", "Chorus word", "", "Old style", "Chorus word"]
      && abs(parsedLRC[0].time - 0.5) < 0.001 && abs(parsedLRC[1].time - 5.0) < 0.001 && abs(parsedLRC[3].time - 12.0) < 0.001
      && abs(parsedLRC[4].time - 19.5) < 0.001,
      "LRC: repeated lines, word timings, the offset and old-style times are read (got \(parsedLRC.map { "\($0.time) \($0.text)" }))")
check(LRC.currentIndex(in: parsedLRC, at: 0.4) == nil && LRC.currentIndex(in: parsedLRC, at: 0.5) == 0
      && LRC.currentIndex(in: parsedLRC, at: 9.9) == 2 && LRC.currentIndex(in: parsedLRC, at: 300) == 4,
      "LRC: the line being sung is the last one that has started")
check(parsedLRC[1].words?.map { $0.text } == ["Chorus ", "word"] && abs((parsedLRC[1].words?[1].time ?? 0) - 5.5) < 0.001
      && abs((parsedLRC[4].words?[1].time ?? 0) - 20.0) < 0.001,
      "LRC: word timings are kept (moved along with a line sung again, and by the offset)")
let syllables = LRC.parse("[00:05.00]<00:05.00>Hel<00:05.40>lo <00:06.00>world")
check(syllables.first?.text == "Hello world" && syllables.first?.words?.map { $0.text } == ["Hel", "lo ", "world"],
      "LRC: syllable timings make whole words again (got \(syllables.first?.words?.map { $0.text } ?? []))")
let karaoke = Karaoke.lines([LyricLine(time: 10, text: "Hi there wonderful"), LyricLine(time: 14, text: "")], songLength: 60)
let sung = karaoke.count == 3 ? karaoke[1].words.flatMap { $0.pieces } : []
check(karaoke.count == 3 && karaoke[0].isGap && !karaoke[1].isGap && karaoke[2].isGap && sung.count == 3
      && sung.first?.start == 10 && zip(sung, sung.dropFirst()).allSatisfy { $0.end <= $1.start + 0.0001 } && (sung.last?.end ?? 99) <= 14,
      "word by word: a line's time is shared out among its words, in order, within the line (a long intro gets dots)")
if sung.count == 3 {
    let middle = (sung[1].start + sung[1].end) / 2
    check(karaoke[1].fill(sung[1], at: sung[1].start - 0.1) == 0 && karaoke[1].fill(sung[1], at: sung[1].end) == 1
          && (0.3...0.7).contains(karaoke[1].fill(sung[1], at: middle)) && sung[2].end - sung[2].start > sung[1].end - sung[1].start,
          "each word fills with light as it's sung, and longer words take longer")
}
let timedLine = Karaoke.line(syllables[0], next: 8, songLength: 60)
check(timedLine.words.count == 2 && timedLine.words[0].pieces.count == 2 && abs(timedLine.words[0].pieces[1].start - 5.4) < 0.001,
      "timed syllables stay one word on screen, each lighting up at its own time")
let hanzi = Karaoke.line(LyricLine(time: 0, text: "你好世界"), next: 4, songLength: 60)
check(hanzi.words.count == 4 && hanzi.words.allSatisfy { !$0.spaced }, "Chinese or Japanese lyrics light up a character at a time")
let code = SpotifyAppRemote.code
let playPauseEvent = SpotifyAppRemote.appleEvent(for: .playPause, to: 4242)
let seekEvent = SpotifyAppRemote.appleEvent(for: .seek(42.5), to: 4242)
check(playPauseEvent.eventClass == code("spfy") && playPauseEvent.eventID == code("PlPs")
      && SpotifyAppRemote.appleEvent(for: .next, to: 4242).eventID == code("Next")
      && SpotifyAppRemote.appleEvent(for: .previous, to: 4242).eventID == code("Prev"),
      "the buttons send the Spotify app its own playpause, next track and previous track commands")
check(seekEvent.eventClass == code("core") && seekEvent.eventID == code("setd")
      && seekEvent.paramDescriptor(forKeyword: code("data"))?.doubleValue == 42.5
      && seekEvent.paramDescriptor(forKeyword: code("----"))?.descriptorType == code("obj "),
      "dragging the progress bar sets Spotify's player position, in seconds")
let eventAddress = playPauseEvent.attributeDescriptor(forKeyword: code("addr"))
let addressedPID = eventAddress.flatMap { $0.data.count == 4 ? $0.data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) } : nil }
check(eventAddress?.descriptorType == code("kpid") && addressedPID == 4242,
      "commands go to the running Spotify app's process, not to whatever macOS has on file as \"Spotify\"")

// The real remote's asking, waiting and giving up, with stand-ins for macOS and Spotify.
final class MacOSStandIn {
    private let lock = NSLock()
    /// What macOS says when it isn't asking the user, and what the user says when asked.
    private var answer: OSStatus = noErr, userAnswer: OSStatus = noErr
    /// Never answers, until `release`.
    private var stuck = false
    private let userAnswered = DispatchSemaphore(value: 0), unstuck = DispatchSemaphore(value: 0)
    private var sentSoFar: [PlayerCommand] = [], pidsSoFar: [pid_t] = []
    var sent: [PlayerCommand] { lock.lock(); defer { lock.unlock() }; return sentSoFar }
    var pids: [pid_t] { lock.lock(); defer { lock.unlock() }; return pidsSoFar }
    func says(_ status: OSStatus) { lock.lock(); answer = status; lock.unlock() }
    func userSays(_ status: OSStatus) { lock.lock(); userAnswer = status; lock.unlock(); userAnswered.signal() }
    func getsStuck(_ isStuck: Bool) { lock.lock(); stuck = isStuck; lock.unlock() }
    func release() { unstuck.signal() }
    func permission(_ pid: pid_t, _ command: PlayerCommand, _ ask: Bool) -> OSStatus {
        lock.lock(); let isStuck = stuck, status = answer; lock.unlock()
        if isStuck { unstuck.wait(); return noErr }
        guard ask, status == SpotifyAppRemote.needsConsent else { return status }
        userAnswered.wait()
        lock.lock(); defer { lock.unlock() }; return userAnswer
    }
    func post(_ command: PlayerCommand, _ pid: pid_t) -> PlayerCommandFailure? {
        lock.lock(); sentSoFar.append(command); pidsSoFar.append(pid); lock.unlock()
        return nil
    }
}
let macOS = MacOSStandIn()
let appRemote = SpotifyAppRemote()
appRemote.answerWait = 0.4
appRemote.findSpotify = { 4242 }
appRemote.permission = macOS.permission
appRemote.post = macOS.post
var remoteAnswers: [PlayerCommandFailure?] = []
appRemote.send(.next) { remoteAnswers.append($0) }
check(waitFor(2) { remoteAnswers.count == 1 } && remoteAnswers == [nil] && macOS.sent == [.next] && macOS.pids == [4242],
      "once macOS says Decal may control Spotify, a press goes straight to the Spotify app")
remoteAnswers = []
macOS.says(SpotifyAppRemote.needsConsent)
appRemote.send(.playPause) { remoteAnswers.append($0) }
let askedFirst = waitFor(2) { remoteAnswers == [.asking] }
appRemote.send(.next) { remoteAnswers.append($0) }
check(askedFirst && remoteAnswers == [.asking, .asking] && macOS.sent == [.next],
      "the first time, macOS asks the user, and presses meanwhile are told so instead of piling up")
macOS.userSays(noErr)
macOS.says(noErr)
check(waitFor(2) { remoteAnswers.count == 3 } && remoteAnswers[2] == nil && macOS.sent == [.next, .playPause],
      "once the user allows it, the press that asked goes through")
remoteAnswers = []
macOS.says(SpotifyAppRemote.needsConsent)
appRemote.send(.playPause) { remoteAnswers.append($0) }
_ = waitFor(2) { remoteAnswers == [.asking] }
macOS.userSays(OSStatus(errAEEventNotPermitted))
macOS.says(OSStatus(errAEEventNotPermitted))
check(waitFor(2) { remoteAnswers == [.asking, .notAllowed] } && macOS.sent.count == 2,
      "if the user doesn't allow it, nothing is sent and the widget says so")
remoteAnswers = []
macOS.says(noErr)
macOS.getsStuck(true)
appRemote.send(.next) { remoteAnswers.append($0) }
check(waitFor(2) { remoteAnswers == [.noAnswer] }, "when no answer comes (macOS can get stuck on Spotify), the press says so instead of waiting forever")
macOS.getsStuck(false)
appRemote.send(.playPause) { remoteAnswers.append($0) }
check(waitFor(2) { remoteAnswers == [.noAnswer, nil] } && macOS.sent.last == .playPause,
      "and the next press still goes through, instead of waiting behind the stuck one")
macOS.release()
pump(0.3)
check(remoteAnswers.count == 2, "an answer that comes after giving up changes nothing")
appRemote.findSpotify = { nil }
appRemote.send(.next) { remoteAnswers.append($0) }
check(remoteAnswers.last == .notRunning && !appRemote.isAvailable, "with Spotify closed, a press says so at once")
let palette = ArtPalette.from(NSImage(contentsOf: paletteURL))
let mainColor = palette.primary.usingColorSpace(.sRGB)!, otherColor = palette.secondary.usingColorSpace(.sRGB)!
check(mainColor.redComponent > 0.6 && mainColor.blueComponent < 0.35 && otherColor.blueComponent > 0.6,
      "the art's main color is the one covering most of it, and the second color is the other one")

// Lyrics from LRCLIB
let lyricsFolder = work.appendingPathComponent("lyrics-cache", isDirectory: true)
let lyricsService = LyricsService(transport: fakeNet, cacheFolder: lyricsFolder)
lyricsAnswer = (200, [:], json(["syncedLyrics": "[00:01.00]Hello\n[00:02.00]World", "plainLyrics": "Hello\nWorld", "instrumental": false] as [String: Any]))
let hello = runAsync { await lyricsService.lyrics(key: "k1", title: "Song", artists: ["Someone"], album: "Album", duration: 180) }
check(hello == Lyrics.synced([LyricLine(time: 1, text: "Hello"), LyricLine(time: 2, text: "World")]), "LRCLIB's time-synced lyrics are read")
let askedSoFar = fakeNet.requests.count
let helloAgain = runAsync {
    await LyricsService(transport: fakeNet, cacheFolder: lyricsFolder).lyrics(key: "k1", title: "Song", artists: ["Someone"], album: "Album", duration: 180)
}
check(helloAgain == hello && fakeNet.requests.count == askedSoFar, "a song's lyrics are kept on disk, so each song is looked up once")
lyricsAnswer = (404, [:], json(["code": 404, "name": "TrackNotFound"] as [String: Any]))
searchAnswer = (200, [:], json([["duration": 240, "syncedLyrics": "[00:01.00]Wrong song"],
                                ["duration": 181, "syncedLyrics": NSNull(), "plainLyrics": "Right\nSong"]] as [[String: Any]]))
let searched = runAsync {
    await lyricsService.lyrics(key: "k2", title: "Song (feat. Guest) - Remastered 2011", artists: ["Someone", "Guest"], album: "", duration: 180)
}
let searchItems = queryItems(fakeNet.requests.last { $0.url?.path == "/api/search" }?.url)
check(searched == Lyrics.plain(["Right", "Song"]) && searchItems["track_name"] == "Song" && searchItems["artist_name"] == "Someone",
      "no exact match: a search by the plain title and main artist, keeping only a result of the same length")
searchAnswer = (200, [:], json([Any]()))
check(runAsync { await lyricsService.lyrics(key: "k3", title: "Unknown", artists: ["Nobody"], album: "", duration: 100) } == Lyrics.notFound,
      "no lyrics anywhere: simply not available")
networkDown = true
let unreachable = runAsync { await lyricsService.lyrics(key: "k4", title: "Later", artists: ["Someone"], album: "", duration: 100) }
networkDown = false
lyricsAnswer = (200, [:], json(["syncedLyrics": "[00:03.00]Later"] as [String: Any]))
let reached = runAsync { await lyricsService.lyrics(key: "k4", title: "Later", artists: ["Someone"], album: "", duration: 100) }
check(unreachable == Lyrics.notFound && reached == Lyrics.synced([LyricLine(time: 3, text: "Later")]),
      "when LRCLIB can't be reached the lyrics are just not available, and the song is tried again next time")
lyricsAnswer = (200, [:], json(["instrumental": true, "syncedLyrics": NSNull(), "plainLyrics": NSNull()] as [String: Any]))
check(runAsync { await lyricsService.lyrics(key: "k5", title: "Tune", artists: ["Band"], album: "", duration: 100) } == Lyrics.instrumental,
      "an instrumental is recognized as one")

// The widget, signing in, and following what plays
let player = store.nowPlaying
player.cadence = (playing: 60, paused: 60, nothing: 60) // the self-test asks for updates itself
// The buttons go to a stand-in for the Spotify app on this Mac.
final class FakeRemote: SpotifyRemoteControl {
    var isAvailable = true
    var failure: PlayerCommandFailure?
    private(set) var sent: [PlayerCommand] = []
    /// Times Spotify was opened, and whether each brought it forward.
    private(set) var opens: [Bool] = []
    func send(_ command: PlayerCommand, completion: @escaping (PlayerCommandFailure?) -> Void) {
        sent.append(command)
        let failure = self.failure
        DispatchQueue.main.async { completion(failure) }
    }
    func openApp(activate: Bool, completion: @escaping (Bool) -> Void) {
        opens.append(activate)
        isAvailable = true
        DispatchQueue.main.async { completion(true) }
    }
}
let remote = FakeRemote()
player.remote = remote
check(player.status == .needsSetup && !player.isSignedIn, "before it's set up, Now Playing asks for a Spotify Client ID")
let np = store.addWidget(template: .nowPlaying).id
pump(0.3)
check(model(np).kind == .nowPlaying && model(np).style == .glass && model(np).width == 344 && model(np).height == 164,
      "the Now Playing template is Apple's medium widget size, on glass")
check(panel(np) != nil, "not connected yet, the widget is on the desktop, asking to connect Spotify")
let studioBefore = studioRequests.count
if let p = panel(np) { click(NSPoint(x: p.frame.width / 2, y: p.frame.height / 2), in: p) }
check(studioRequests.count == studioBefore + 1 && studioRequests.last == np, "clicking it then opens the Studio, to set Spotify up")
player.clientID = "test-client-id"
check(player.status == .signedOut(nil) && exists(store.folder.appendingPathComponent("spotify.json")),
      "with a Client ID it's ready to sign in, and the Client ID (not a secret) is remembered")
var sentToBrowser: URL?
check(SpotifyAuth.dashboardRedirectURI == "http://127.0.0.1:43821/callback" && player.callbackPort == 43821,
      "the app signs in through the fixed address registered with Spotify, http://127.0.0.1:43821/callback")
player.callbackPort = nil // the self-test listens on any free port, so it never gets in the way of a real sign-in
player.openBrowser = { url in // the self-test plays the browser: Spotify sends it straight back with a code
    sentToBrowser = url
    let items = queryItems(url)
    var back = URLComponents(string: items["redirect_uri"] ?? "")!
    back.queryItems = [URLQueryItem(name: "code", value: "THE-CODE"), URLQueryItem(name: "state", value: items["state"])]
    URLSession.shared.dataTask(with: back.url!) { _, _, _ in }.resume()
}
tokenAnswers = [(200, [:], json(["access_token": "A1", "token_type": "Bearer", "expires_in": 3600, "refresh_token": "R1",
                                 "scope": "user-read-currently-playing user-read-playback-state"] as [String: Any]))]
playerAnswers = [trackAnswer()]
lyricsAnswer = (200, [:], json(["trackName": "Test Song", "duration": 200, "instrumental": false, "plainLyrics": "Line one\nLine two\nLine three",
                                "syncedLyrics": "[00:59.00]Line one\n[01:01.00]Line two\n[01:10.00]Line three"] as [String: Any]))
player.signIn()
check(waitFor(10) { player.status == .playing }, "signing in through the browser connects, and the song playing shows up (\(player.status))")
let tokenRequest = fakeNet.requests.first { $0.url?.path == "/api/token" }
let tokenForm = HTTPForm.fields(of: tokenRequest?.httpBody)
check(tokenForm["grant_type"] == "authorization_code" && tokenForm["code"] == "THE-CODE" && (tokenForm["code_verifier"]?.count ?? 0) >= 43
      && tokenForm["client_id"] == "test-client-id" && tokenForm["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true
      && tokenForm["client_secret"] == nil && tokenRequest?.value(forHTTPHeaderField: "Authorization") == nil,
      "the code is exchanged with the PKCE verifier, and no client secret")
check(queryItems(sentToBrowser)["code_challenge"] == PKCE.challenge(for: tokenForm["code_verifier"] ?? ""),
      "the verifier matches the challenge the sign-in page was given")
func savedTokens() -> SpotifyTokens? { spotifyVault.data.flatMap { try? JSONDecoder().decode(SpotifyTokens.self, from: $0) } }
check(savedTokens()?.accessToken == "A1" && savedTokens()?.refreshToken == "R1", "the sign-in is kept in the vault (the keychain, in the app)")
check(player.playback?.title == "Test Song" && player.playback?.artist == "Artist One, Artist Two" && player.playback?.isPlaying == true
      && player.playback?.artworkURL?.absoluteString == "https://i.scdn.co/image/big-track1",
      "the title, artists, largest album art and play state are read")
let firstAsk = fakeNet.requests.last { $0.url?.host == "api.spotify.com" }
check(firstAsk?.value(forHTTPHeaderField: "Authorization") == "Bearer A1" && firstAsk?.url?.query?.contains("additional_types=episode") == true,
      "Spotify is asked with the access token, podcasts included")
check(waitFor(5) { player.artwork != nil }, "the album art loads")
check(waitFor(5) { if case .ready(.synced(let lines)) = player.lyrics { return lines.count == 3 }; return false },
      "the time-synced lyrics load from LRCLIB")
let songLookup = fakeNet.requests.first { $0.url?.host == "lrclib.net" && queryItems($0.url)["track_name"] == "Test Song" }
let songItems = queryItems(songLookup?.url)
check(songItems["artist_name"] == "Artist One, Artist Two" && songItems["album_name"] == "Test Album" && songItems["duration"] == "200"
      && songLookup?.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Decal/") == true,
      "lyrics are looked up by title, artists, album and length, with Decal named as the asker")
pump(0.3)
check(panel(np) != nil, "while something plays, the widget shows the player")
let progressThen = player.playback?.progress(at: Date()) ?? 0
pump(1.1)
check((player.playback?.progress(at: Date()) ?? 0) - progressThen > 0.9, "the progress moves on by itself between Spotify's updates")
if case .ready(.synced(let lines)) = player.lyrics {
    check(LRC.currentIndex(in: lines, at: player.playback?.progress(at: Date()) ?? 0) == 1, "a minute in, the second line is the one being sung")
}
check((manager.view(for: np)?.accessibilityValue() as? String) == "Test Song, Artist One, Artist Two", "VoiceOver hears the song and artists")
store.update(np) { $0.style = .plain } // a picture-only player brings its own dark tile, which snapshots can show
pump(0.6)
if let playerView = manager.view(for: np) { snapshot(playerView, "widget-now-playing.png") }
store.update(np) { $0.style = .glass }
pump(0.2)

manager.nowPlayingViewer.activates = false
if let p = panel(np) { click(NSPoint(x: p.frame.width / 2, y: p.frame.height / 2), in: p) }
check(waitFor(3) { manager.nowPlayingViewer.isOpen }, "clicking the playing widget opens the full view")
pump(1.0)
if let viewer = manager.nowPlayingViewer.currentWindow {
    let home = NSScreen.screens.first { $0.frame.contains(CGPoint(x: model(np).frame.midX, y: model(np).frame.midY)) } ?? NSScreen.main!
    check(viewer.frame == home.frame && viewer.level == .statusBar, "the full view covers the screen, above the menu bar and the Dock")
    if let content = viewer.contentView { snapshot(content, "now-playing-full.png") }
    key(53, in: viewer) // Esc
}
check(waitFor(2) { !manager.nowPlayingViewer.isOpen && manager.nowPlayingViewer.currentWindow == nil }, "Esc closes the full view")

playerAnswers = [(204, [:], Data())]
player.refreshNow()
check(waitFor(5) { player.status == .nothingPlaying }, "Spotify saying nothing is playing is understood")
pump(0.4)
check(panel(np) != nil && player.playback?.title == "Test Song" && player.playback?.isPlaying == false && player.artwork != nil,
      "with nothing playing, the widget keeps showing the last song, paused")
check(exists(store.folder.appendingPathComponent("last-song.json")) && exists(store.folder.appendingPathComponent("last-song-art.jpg")),
      "and keeps it on disk")
let restartedPlayer = NowPlayingCenter(folder: store.folder, vault: spotifyVault, transport: fakeNet)
check(restartedPlayer.status == .nothingPlaying && restartedPlayer.playback?.title == "Test Song" && restartedPlayer.playback?.isPlaying == false
      && restartedPlayer.artwork != nil, "so after a restart it shows at once, before Spotify has answered")
player.keepsLastSong = false
check(waitFor(2) { panel(np) == nil }, "with that turned off, the widget fades away while nothing plays")
store.isArranging = true
pump(0.3)
check(manager.arrangeCanvases.contains { $0.window != nil && $0.window === manager.view(for: np)?.window },
      "while arranging it shows anyway, so it can be placed")
store.isArranging = false
pump(0.3)
check(panel(np) == nil, "and it leaves again when arranging ends")
player.keepsLastSong = true
check(waitFor(2) { panel(np) != nil } && (try? String(contentsOf: store.folder.appendingPathComponent("spotify.json"), encoding: .utf8))?.contains("keepsLastSong") == true,
      "turned back on (and remembered), the last song is back")

let episode: [String: Any] = ["is_playing": true, "progress_ms": 5000, "currently_playing_type": "episode",
                              "item": ["id": "ep1", "name": "Episode One", "duration_ms": 1_800_000,
                                       "images": [["url": "https://i.scdn.co/image/ep1", "width": 640, "height": 640]],
                                       "show": ["name": "The Show", "publisher": "Someone"]] as [String: Any]]
playerAnswers = [(200, [:], json(episode))]
player.refreshNow()
check(waitFor(5) { player.playback?.kind == .episode }, "a podcast episode is understood")
check(!player.canLike && !player.menuButtons.contains(.like), "an episode has no heart (Liked Songs holds songs)")
pump(0.3)
check(player.playback?.title == "Episode One" && player.playback?.artist == "The Show" && player.lyrics == .none && panel(np) != nil,
      "it shows the episode and the show, without looking for lyrics")
playerAnswers = [(200, [:], json(["is_playing": true, "progress_ms": 3000, "currently_playing_type": "ad", "item": NSNull()] as [String: Any]))]
player.refreshNow()
check(waitFor(5) { player.playback?.kind == .ad } && player.playback?.title == "Advertisement" && player.lyrics == .none
      && waitFor(2) { player.artwork == nil }, "an ad shows as an advertisement, without art or lyrics")

playerAnswers = [(401, [:], Data()), trackAnswer(id: "track2", title: "Second Song")]
tokenAnswers = [(200, [:], json(["access_token": "A2", "expires_in": 3600] as [String: Any]))]
player.refreshNow()
check(waitFor(5) { player.playback?.title == "Second Song" }, "when Spotify turns the access token down, it is renewed and the ask repeated")
let renewRequest = fakeNet.requests.last { $0.url?.path == "/api/token" }
let renewForm = HTTPForm.fields(of: renewRequest?.httpBody)
check(fakeNet.requests.last { $0.url?.host == "api.spotify.com" }?.value(forHTTPHeaderField: "Authorization") == "Bearer A2"
      && savedTokens()?.accessToken == "A2" && savedTokens()?.refreshToken == "R1",
      "the new access token is used and kept, and the refresh token stays when Spotify sends no new one")
check(renewForm["grant_type"] == "refresh_token" && renewForm["refresh_token"] == "R1" && renewForm["client_id"] == "test-client-id"
      && renewForm["client_secret"] == nil, "renewing sends the refresh token and the Client ID, and no secret")
playerAnswers = [(401, [:], Data()), trackAnswer(id: "track2", title: "Second Song")]
tokenAnswers = [(200, [:], json(["access_token": "A3", "expires_in": 3600, "refresh_token": "R2"] as [String: Any]))]
player.refreshNow()
check(waitFor(5) { savedTokens()?.refreshToken == "R2" }, "a new refresh token from Spotify replaces the old one")
check(savedTokens()?.scope == "user-read-currently-playing user-read-playback-state",
      "renewals that don't name the permissions keep the sign-in's own (not whatever Decal asks for now)")
check(player.canLike && player.liked == nil && !fakeNet.requests.contains { $0.url?.path.hasPrefix("/v1/me/library") == true },
      "with a sign-in from before the heart, Spotify isn't asked about Liked Songs: the heart starts empty")
tokenAnswers = [(200, [:], json(["access_token": "A4", "expires_in": 3600, "refresh_token": "R3",
                                 "scope": SpotifyAuth.scopes.joined(separator: " ")] as [String: Any]))]
sentToBrowser = nil
let songToLike = player.playback?.id ?? ""
var sawSigningIn = false
player.press(.like)
check(waitFor(5) { sawSigningIn = sawSigningIn || player.status == .signingIn; return player.liked == true }
      && likedSongs.contains("spotify:track:\(songToLike)") && !sawSigningIn && player.status == .playing
      && queryItems(sentToBrowser)["scope"]?.contains("user-library-modify") == true,
      "the first like asks Spotify (in the browser) to allow Liked Songs, then likes the song; the player stays up meanwhile")
let likeRequest = fakeNet.requests.last { $0.url?.path == "/v1/me/library" }
check(likeRequest?.httpMethod == "PUT" && queryItems(likeRequest?.url)["uris"] == "spotify:track:\(songToLike)"
      && likeRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer A4",
      "liking puts the song's Spotify URI in the library (PUT /me/library), with the new sign-in")

player.cadence = (playing: 3, paused: 8, nothing: 12)
playerAnswers = [(429, ["Retry-After": "7"], Data())]
player.refreshNow()
check(waitFor(5) { player.nextPollDelay == 7 } && player.status == .playing, "when Spotify asks Decal to slow down, it waits as long as asked")
player.cadence = (playing: 60, paused: 60, nothing: 60)
playerAnswers = [trackAnswer(id: "track2", title: "Second Song")]
networkDown = true
player.refreshNow()
check(waitFor(5) { player.status == .offline } && player.playback?.title == "Second Song" && player.playback?.isPlaying == false,
      "with no network, the last song stays up, paused and marked offline")
pump(0.3)
check(panel(np) != nil, "the widget stays on the desktop while offline")
networkDown = false
player.refreshNow()
check(waitFor(5) { player.status == .playing && player.playback?.isPlaying == true }, "and it picks up again when the network is back")
playerAnswers = [(403, [:], json(["error": ["status": 403, "message": "User not registered in the Developer Dashboard"]] as [String: Any]))]
player.refreshNow()
check(waitFor(5) { if case .problem(let text) = player.status { return text.contains("User Management") }; return false },
      "an account missing from the app's user list is told where to add it")
playerAnswers = [(401, [:], Data())]
tokenAnswers = [(400, [:], json(["error": "invalid_grant", "error_description": "Refresh token revoked"] as [String: Any]))]
player.refreshNow()
check(waitFor(5) { if case .signedOut(let reason) = player.status { return reason != nil }; return false }
      && !player.isSignedIn && spotifyVault.data == nil,
      "when Spotify ends the sign-in, Decal says so, forgets the tokens and asks to sign in again")
pump(0.3)
check(panel(np) != nil, "the widget then asks to connect again")
// Signing in through a decal:// link instead (for a Spotify app that won't take the http address)
player.returnAddress = .appLink
check((try? String(contentsOf: store.folder.appendingPathComponent("spotify.json"), encoding: .utf8))?.contains("appLink") == true,
      "the chosen redirect address is remembered")
tokenAnswers = [(200, [:], json(["access_token": "L1", "expires_in": 3600, "refresh_token": "LR1"] as [String: Any]))]
playerAnswers = [trackAnswer()]
player.openBrowser = { url in // Spotify sends the browser to decal://spotify-callback, which macOS hands to Decal
    let items = queryItems(url)
    var back = URLComponents(string: items["redirect_uri"] ?? "")!
    back.queryItems = [URLQueryItem(name: "code", value: "LINK-CODE"), URLQueryItem(name: "state", value: items["state"])]
    DispatchQueue.main.async { _ = player.receiveLink(back.url!) }
}
player.signIn()
check(waitFor(5) { player.status == .playing }, "signing in through a decal:// link works too (\(player.status))")
let linkForm = HTTPForm.fields(of: fakeNet.requests.last { $0.url?.path == "/api/token" }?.httpBody)
check(linkForm["redirect_uri"] == "decal://spotify-callback" && linkForm["code"] == "LINK-CODE" && savedTokens()?.refreshToken == "LR1",
      "the code from the link is exchanged, naming the same decal:// address")
check(!player.receiveLink(URL(string: "decal://spotify-callback?code=X&state=Y")!), "a decal:// sign-in link Decal isn't waiting for is ignored")
player.returnAddress = .loopback

// The widget's buttons and progress bar
_ = waitFor(5) { player.artwork != nil }
pump(0.5)
check(player.canControl, "with Spotify open on this Mac, the player's buttons work")
if let p = panel(np), let tileView = manager.view(for: np), let content = tileView.playerContentFrame(), let playing = player.playback {
    let tile = NowPlayingTile.Layout(size: content.size, hasLength: playing.durationMs > 0, likeable: player.canLike)
    func onTile(_ point: CGPoint) -> NSPoint { NSPoint(x: content.minX + point.x, y: content.maxY - point.y) }
    func onTile(_ rect: CGRect) -> NSPoint { onTile(CGPoint(x: rect.midX, y: rect.midY)) }
    check(PlayerButton.transport.allSatisfy { tile.buttons[$0] != nil } && tile.bar != nil && tile.art.width >= content.height - 1,
          "the medium player keeps its big art, with back, play/pause and next and a progress bar beside it")
    snapshot(tileView, "widget-now-playing-glass.png")
    let wasPlaying = playing.isPlaying
    click(onTile(tile.buttons[.playPause]!), in: p)
    check(remote.sent.last == .playPause && player.playback?.isPlaying == !wasPlaying && !manager.nowPlayingViewer.isOpen,
          "the widget's play/pause button pauses at once, without opening the full view")
    click(onTile(tile.buttons[.next]!), in: p)
    check(remote.sent.last == .next, "its next button skips to the next song")
    if let heart = tile.buttons[.like] {
        check(heart.minX >= tile.text.maxX && heart.midY < tile.text.minY + 20 && heart.maxX <= content.width + 0.5
              && !tile.buttons.filter({ $0.key != .like }).values.contains { $0.intersects(heart) },
              "a song that can be liked has a heart at the end of its name, apart from the other buttons")
        _ = waitFor(3) { player.liked != nil } // Spotify is asked about the song when it shows
        let wasLiked = player.liked == true
        let song = "spotify:track:\(player.playback?.id ?? "")"
        func clickHeart() {
            _ = waitFor(3) { !player.liking } // (a press while the last one is still on its way is ignored)
            click(onTile(heart), in: p)
        }
        clickHeart()
        check(waitFor(3) { player.liked == !wasLiked && likedSongs.contains(song) == !wasLiked },
              "clicking the heart \(wasLiked ? "takes the song out of" : "puts the song in") Liked Songs")
        clickHeart()
        check(waitFor(3) { player.liked == wasLiked && likedSongs.contains(song) == wasLiked }, "and clicking it again changes it back")
        libraryRefusal = (500, [:], Data())
        clickHeart()
        check(waitFor(3) { player.controlNote?.contains("500") == true } && player.liked == wasLiked && likedSongs.contains(song) == wasLiked,
              "when Spotify won't change Liked Songs, the heart goes back and the widget says so")
        // Spotify saying the sign-in lacks the permission after all: asked about once, never round and round.
        var browserOpens = 0
        let linkBrowser = player.openBrowser
        player.openBrowser = { url in // the browser comes straight back, allowed
            browserOpens += 1
            let items = queryItems(url)
            var back = URLComponents(string: items["redirect_uri"] ?? "")!
            back.queryItems = [URLQueryItem(name: "code", value: "MORE"), URLQueryItem(name: "state", value: items["state"])]
            URLSession.shared.dataTask(with: back.url!) { _, _, _ in }.resume()
        }
        tokenAnswers = [(200, [:], json(["access_token": "L2", "expires_in": 3600, "refresh_token": "LR2",
                                         "scope": SpotifyAuth.scopes.joined(separator: " ")] as [String: Any]))]
        libraryRefusal = (403, [:], json(["error": ["status": 403, "message": "Insufficient client scope"]] as [String: Any]))
        clickHeart()
        check(waitFor(8) { player.controlNote?.contains("Insufficient client scope") == true } && browserOpens == 1
              && player.liked == wasLiked && player.status == .playing,
              "when Spotify says the sign-in can't change Liked Songs, Decal asks to allow it once (not over and over), then says why")
        player.openBrowser = linkBrowser
        libraryRefusal = nil
    } else {
        check(false, "the playing widget shows a heart")
    }
    let playingNow = player.playback?.isPlaying == true
    let menu = manager.contextMenu(for: np)
    let menuTitles = menu.items.map { $0.title }
    let voiceOver = tileView.accessibilityCustomActions()?.map { $0.name } ?? []
    let playerTitles = [playingNow ? "Pause" : "Play", "Next", "Previous", player.liked == true ? "Remove from Liked Songs" : "Add to Liked Songs"]
    let sentBeforeMenu = remote.sent.count
    if let next = menu.items.firstIndex(where: { $0.title == "Next" }) { menu.performActionForItem(at: next) }
    check(menuTitles.firstIndex(of: playerTitles[0]).map { Array(menuTitles[$0..<min($0 + 4, menuTitles.count)]) } == playerTitles
          && voiceOver == playerTitles && remote.sent.count == sentBeforeMenu + 1 && remote.sent.last == .next,
          "its right-click menu and VoiceOver offer play or pause, next, previous and the heart, and they work (menu: \(menuTitles))")
    click(onTile(tile.buttons[.previous]!), in: p)
    check(remote.sent.last == .seek(0), "back, partway into a song, starts it again")
    click(onTile(tile.buttons[.previous]!), in: p)
    check(remote.sent.last == .previous, "and back again at its start goes to the song before")
    let bar = tile.bar!
    var scrubShown: Double?
    drag(p, from: onTile(CGPoint(x: bar.minX + bar.width * 0.2, y: bar.midY)), to: onTile(CGPoint(x: bar.minX + bar.width * 0.75, y: bar.midY))) {
        scrubShown = tileView.playerInteraction.scrub
    }
    if case .seek(let seconds)? = remote.sent.last {
        check(abs(seconds - 150) < 3 && abs((player.playback?.progress(at: Date()) ?? 0) - 150) < 3 && abs((scrubShown ?? 0) - 0.75) < 0.03,
              "dragging along its progress bar jumps there (3/4 of the way: \(seconds) s), showing the spot while dragging")
    } else {
        check(false, "dragging along its progress bar jumps there (sent \(String(describing: remote.sent.last)))")
    }
    remote.isAvailable = false
    player.refreshControlAvailability()
    player.launchWait = 0.1
    let sentBefore = remote.sent.count
    click(onTile(tile.buttons[.playPause]!), in: p)
    check(remote.opens == [false] && waitFor(2) { remote.sent.count == sentBefore + 1 } && remote.sent.last == .playPause && player.canControl,
          "with Spotify closed on this Mac, a button opens it (in the background), then does its job")
    remote.isAvailable = true
    player.refreshControlAvailability()
    remote.failure = .notAllowed
    player.playPause()
    check(waitFor(2) { player.controlNote?.contains("Automation") == true }, "if Decal isn't allowed to control Spotify, it says where to allow it")
    remote.failure = .asking
    player.playPause()
    check(waitFor(2) { player.controlNote?.contains("Click Allow") == true }, "while macOS asks whether Decal may control Spotify, the widget says to click Allow")
    remote.isAvailable = false
    let sentBeforeAsking = remote.sent.count
    player.playPause()
    pump(0.8)
    check(remote.sent.count == sentBeforeAsking + 1, "a just-opened Spotify isn't sent the press again while macOS is asking")
    remote.failure = nil
} else {
    check(false, "the playing widget shows the player's buttons")
}
// An answer from Spotify on its way before a button press doesn't undo the press.
playerAnswers = [trackAnswer(playing: true)]
pump(1.2)
player.refreshNow()
_ = waitFor(5) { player.playback?.isPlaying == true }
pump(1.2)
player.refreshNow()
player.playPause()
pump(0.4)
check(player.playback?.isPlaying == false, "an answer from Spotify asked for before a press doesn't undo it")
// The Spotify app's own announcement shows at once.
player.spotifyAnnounced(Notification(name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
                                     userInfo: ["Track ID": "spotify:track:track1", "Player State": "Paused", "Playback Position": 42.0]))
check(player.playback?.isPlaying == false && abs((player.playback?.progress(at: Date()) ?? 0) - 42) < 0.5,
      "when the Spotify app says it paused (and where), the player shows it straight away"
      + " (showing \(player.playback?.id ?? "nothing"), \(player.playback?.isPlaying == true ? "playing" : "paused") at \(Int(player.playback?.progress(at: Date()) ?? -1)) s, \(player.status))")
// Skipping: the new song shows as soon as the Spotify app says so, and the art stays until the new art comes.
_ = waitFor(5) { player.artwork != nil }
let artBefore = player.artwork
likedSongs.insert("spotify:track:track9")
playerAnswers = [trackAnswer(id: "track1", title: "Test Song")] // Spotify's servers haven't caught up yet
player.spotifyAnnounced(Notification(name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
                                     userInfo: ["Track ID": "spotify:track:track9", "Name": "Next Song", "Artist": "Someone Else",
                                                "Album": "Other Album", "Duration": 180_000, "Playback Position": 0.4, "Player State": "Playing"]))
check(player.playback?.title == "Next Song" && player.playback?.id == "track9" && player.playback?.durationMs == 180_000
      && player.artwork != nil && player.artwork === artBefore,
      "on a skip, the new song's name shows at once (from the Spotify app), and the old art stays until the new art comes")
check(waitFor(5) { player.playback?.id == "track9" && player.liked == true }, "a song already in Liked Songs shows a full heart")
pump(1.2)
check(player.playback?.title == "Next Song", "an answer from Spotify's servers that hasn't caught up doesn't bring the old song back")
playerAnswers = [trackAnswer(id: "track9", title: "Next Song")]
check(waitFor(3) { player.playback?.artworkURL?.absoluteString.hasSuffix("track9") == true && player.artwork != nil && player.artwork !== artBefore },
      "once they have, the new song's art fades in, without waiting for the next regular ask")
// After pressing next, Decal keeps asking (quickly) until Spotify's servers have the new song.
playerAnswers = [trackAnswer(id: "track9", title: "Next Song"), trackAnswer(id: "track9", title: "Next Song"),
                 trackAnswer(id: "track10", title: "Third Song")]
player.next()
check(waitFor(4) { player.playback?.title == "Third Song" }, "after pressing next, the new song shows within a second or two")
// Skipping through songs in Spotify: each new song is asked about, even while the answer about the last is on its way.
func announce(_ id: String, _ name: String) {
    player.spotifyAnnounced(Notification(name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
                                         userInfo: ["Track ID": "spotify:track:\(id)", "Name": name, "Artist": "Someone", "Album": "Album",
                                                    "Duration": 180_000, "Playback Position": 0.5, "Player State": "Playing"]))
}
libraryDelay = 0.6
likedSongs.insert("spotify:track:track20")
playerAnswers = [trackAnswer(id: "track20", title: "Liked One")]
announce("track19", "Skipped One")
pump(0.1)
announce("track20", "Liked One")
check(waitFor(5) { player.playback?.id == "track20" && player.liked == true },
      "skipping quickly, a song already in Liked Songs still shows a full heart")
// Liking a song while Decal is still asking about it: the answer, from before the like, doesn't undo it.
playerAnswers = [trackAnswer(id: "track21", title: "New One")]
announce("track21", "New One")
pump(0.1)
player.press(.like)
pump(1.5)
check(player.playback?.id == "track21" && player.liked == true && likedSongs.contains("spotify:track:track21"),
      "a like made while Decal is asking about the song isn't undone by the answer")
libraryDelay = 0
let libraryAsk = fakeNet.requests.last { $0.url?.path == "/v1/me/library/contains" }?.url
check(libraryAsk?.absoluteString.contains("uris=spotify%3Atrack%3A") == true,
      "songs are named to Spotify's library as its own examples do (spotify%3Atrack%3A…)")
// Nothing is asked of Spotify while nothing could show it.
check(player.isWanted, "with a Now Playing widget on screen, Spotify is asked")
player.screensSleepChanged(asleep: true)
check(!player.isWanted, "while the screens sleep, Spotify isn't asked")
player.screensSleepChanged(asleep: false)
player.screenLockChanged(locked: true)
check(!player.isWanted, "nor while the Mac is locked")
player.saverWatchWindow = 0.3
player.screenSaverIsShowing()
check(player.isWanted, "unless Decal's screen saver is showing")
player.screenLockChanged(locked: false)
_ = waitFor(2) { !player.saverWatching }
player.saverWatchWindow = ScreenSaverLink.watchFor
store.isHidden = true
pump(0.2)
check(!player.isWanted, "nor while the widgets are hidden")
store.isHidden = false
pump(0.3)
check(player.isWanted, "and it starts again as soon as they show")
playerAnswers = [trackAnswer(playing: true, progress: 100_000)]
pump(1.2)
player.refreshNow()
_ = waitFor(5) { player.playback?.isPlaying == true }

// Popping in and out (for a widget set to leave the desktop while nothing plays)
player.keepsLastSong = false
playerAnswers = [(204, [:], Data())]
player.refreshNow()
check(waitFor(5) { player.status == .nothingPlaying } && waitFor(2) { panel(np) == nil }, "when the music stops, the widget fades away")
playerAnswers = [trackAnswer(playing: true, progress: 100_000)]
player.refreshNow()
check(waitFor(5) { panel(np) != nil }, "when music starts, it comes back")
let springing = manager.view(for: np)?.isSpringingIn == true
let fadingIn = (panel(np)?.alphaValue ?? 1) < 1
check(springing && fadingIn, "springing in and fading up, rather than just appearing")
check(waitFor(2) { panel(np)?.alphaValue == 1 }, "and settling, fully there")
player.keepsLastSong = true
_ = waitFor(5) { player.artwork != nil }
_ = waitFor(5) { if case .ready = player.lyrics { return true }; return false }

// The full view's controls
manager.nowPlayingViewer.activates = false
func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}
func cpuShare(over seconds: TimeInterval) -> Double {
    let cpu = cpuSeconds(), wall = Date()
    pump(seconds)
    return (cpuSeconds() - cpu) / Date().timeIntervalSince(wall) * 100
}
let closedCPU = cpuShare(over: 3)
if let p = panel(np) { click(NSPoint(x: p.frame.width / 2, y: p.frame.height / 2), in: p) }
check(waitFor(3) { manager.nowPlayingViewer.isOpen }, "clicking the widget away from its buttons opens the full view")
pump(1.0)
// How much the full view costs while a song plays and its lyrics light up (a rough figure, for battery).
let openCPU = cpuShare(over: 3)
print("INFO the self-test used \(Int(closedCPU.rounded()))% of one core before the full view opened, and \(Int(openCPU.rounded()))% with it open, playing with lyrics")
check(manager.nowPlayingViewer.showsLyrics, "with lyrics, the full view shows them beside the art")
if let viewer = manager.nowPlayingViewer.currentWindow, let content = viewer.contentView {
    let size = content.bounds.size
    let full = NowPlayingFullView.Layout(size: size, withLyrics: true, likeable: player.canLike)
    func inView(_ point: CGPoint) -> NSPoint { NSPoint(x: point.x, y: size.height - point.y) }
    func press(_ point: CGPoint) {
        // SwiftUI follows the mouse until it is let go, taking the release from the event queue.
        // (The release is stamped after the press: macOS 27 drops a click whose release comes first.)
        let pressedAt = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: inView(point), modifierFlags: [], timestamp: pressedAt + (type == .leftMouseUp ? 0.05 : 0),
                               windowNumber: viewer.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                               pressure: type == .leftMouseUp ? 0 : 1)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        viewer.sendEvent(event(.leftMouseDown))
        // A SwiftUI gesture (unlike a button's tracking loop) waits for the release to be delivered.
        if let release = NSApp.nextEvent(matching: [.leftMouseUp], until: Date(), inMode: .default, dequeue: true) {
            viewer.sendEvent(release)
        }
        pump(0.15)
    }
    let button = full.button(.next)
    var before = remote.sent.count
    press(CGPoint(x: button.midX, y: button.midY))
    check(remote.sent.count == before + 1 && remote.sent.last == .next && manager.nowPlayingViewer.isOpen,
          "in the full view, next skips, and the view stays open")
    before = remote.sent.count
    let pauseButton = full.button(.playPause)
    press(CGPoint(x: pauseButton.midX, y: pauseButton.midY))
    check(remote.sent.count == before + 1 && remote.sent.last == .playPause, "its play/pause button works")
    playerAnswers = [trackAnswer(playing: false, progress: 100_000)]
    press(CGPoint(x: full.progress.minX + full.progress.width * 0.5, y: full.progress.minY + NowPlayingFullView.Layout.barArea / 2))
    if case .seek(let seconds)? = remote.sent.last {
        check(abs(seconds - 100) < 3, "clicking halfway along its progress bar jumps to the middle of the song (\(seconds) s)")
    } else {
        check(false, "clicking its progress bar jumps there (sent \(String(describing: remote.sent.last)))")
    }
    key(49, in: viewer, chars: " ")
    check(remote.sent.last == .playPause, "Space plays or pauses")
    key(124, in: viewer)
    check(remote.sent.last == .next, "→ skips to the next song")
    key(123, in: viewer)
    check(remote.sent.last == .seek(0) || remote.sent.last == .previous, "← goes back")
    check(full.heart.minX >= full.text.maxX && full.heart.maxX <= full.info.maxX + 0.5 && abs(full.heart.midY - (full.text.minY + 17)) < 6,
          "the full view has the heart at the end of the title's line")
    let likedBeforeKey = player.liked == true
    key(37, in: viewer, chars: "l")
    check(waitFor(3) { player.liked == !likedBeforeKey }, "L likes the song (or unlikes it)")
    key(37, in: viewer, chars: "l")
    _ = waitFor(3) { player.liked == likedBeforeKey }
    // Paused just into "Line three" (from 70 s): its first word is part lit, for the picture.
    playerAnswers = [trackAnswer(playing: false, progress: 70_500)]
    pump(1.2)
    player.refreshNow()
    _ = waitFor(5) { abs((player.playback?.progress(at: Date()) ?? 0) - 70.5) < 0.2 }
    pump(1.2)
    snapshot(content, "now-playing-full.png")
    check(abs(full.art.minX - (size.width - full.lyrics.maxX)) < 2 && abs((full.lyrics.minY + full.lyrics.height * full.lyricsAnchor) - full.art.midY) < 1,
          "the art and lyrics sit together in the middle, the line being sung level with the art's middle")
    // Clicking a line of the lyrics jumps there: the line being sung sits at the lyrics' anchor.
    before = remote.sent.count
    press(CGPoint(x: full.lyrics.minX + 40, y: full.lyrics.minY + full.lyrics.height * full.lyricsAnchor))
    if case .seek(let seconds)? = remote.sent.last, remote.sent.count == before + 1 {
        check(abs(seconds - 70) < 0.6, "clicking a line of the lyrics jumps to it (\(seconds) s)")
    } else {
        check(false, "clicking a line of the lyrics jumps to it (sent \(String(describing: remote.sent.last)))")
    }
    press(CGPoint(x: 30, y: size.height - 30))
    check(waitFor(2) { !manager.nowPlayingViewer.isOpen }, "clicking the background closes the full view")
} else {
    check(false, "the full view opens with its controls")
}
// A song without lyrics: the art sits alone in the middle, bigger.
lyricsAnswer = (404, [:], json(["code": 404, "name": "TrackNotFound"] as [String: Any]))
searchAnswer = (200, [:], json([Any]()))
playerAnswers = [trackAnswer(id: "track11", title: "Quiet Song", playing: true, progress: 30_000)]
pump(1.2)
player.refreshNow()
_ = waitFor(5) { player.playback?.id == "track11" && player.lyrics == .ready(.notFound) }
_ = waitFor(5) { player.playback?.artworkURL?.absoluteString.hasSuffix("track11") == true && player.artwork != nil }
if let p = panel(np) { click(NSPoint(x: p.frame.width / 2, y: p.frame.height / 2), in: p) }
check(waitFor(3) { manager.nowPlayingViewer.isOpen } && waitFor(2) { !manager.nowPlayingViewer.showsLyrics },
      "a song without lyrics gets the art alone in the middle")
pump(1.2)
if let content = manager.nowPlayingViewer.currentWindow?.contentView {
    let centered = NowPlayingFullView.Layout(size: content.bounds.size, withLyrics: false, likeable: player.canLike)
    let split = NowPlayingFullView.Layout(size: content.bounds.size, withLyrics: true, likeable: player.canLike)
    check(abs(centered.art.midX - content.bounds.width / 2) < 1 && centered.art.width > split.art.width,
          "centered, and bigger than beside lyrics")
    check(!centered.likeable || (abs(centered.text.midX - centered.art.midX) < 1 && centered.heart.minX >= centered.text.maxX),
          "centered, the title stays in the middle, with the heart at the end of its line")
    snapshot(content, "now-playing-centered.png")
}
manager.nowPlayingViewer.close()
_ = waitFor(2) { !manager.nowPlayingViewer.isOpen }
playerAnswers = [trackAnswer()] // back to the song with lyrics, for what follows
pump(1.2)
player.refreshNow()
_ = waitFor(5) { if case .ready(.synced) = player.lyrics, player.playback?.id == "track1" { return true }; return false }
_ = waitFor(5) { player.playback?.artworkURL?.absoluteString.hasSuffix("track1") == true && player.artwork != nil }

// The screen saver's copy of what's playing
let feed = store.saverFeed
feed.start()
let feedFile = feed.folder.appendingPathComponent(NowPlayingSnapshot.fileName)
check(!exists(feedFile) && !player.saverWatching, "nothing is written for the screen saver while it isn't showing")
player.saverWatchWindow = 2
DistributedNotificationCenter.default().postNotificationName(ScreenSaverLink.showingNotification, object: nil, userInfo: nil, deliverImmediately: true)
check(waitFor(3) { exists(feedFile) } && player.saverWatching, "when the screen saver says it's showing, Decal writes what's playing for it")
let snapshotOut = (try? Data(contentsOf: feedFile)).flatMap(NowPlayingSnapshot.decode)
var syncedOut = false
if case .synced(let lines)? = snapshotOut?.lyrics { syncedOut = lines.count == 3 }
check(snapshotOut?.state == .playing && snapshotOut?.playback?.title == "Test Song" && syncedOut
      && snapshotOut.flatMap { $0.artworkFile }.map { exists(feed.folder.appendingPathComponent($0)) } == true,
      "the song, its place, its lyrics and its art (as a file beside it)")
let feedWritesBefore = feed.writes
playerAnswers = [trackAnswer(playing: true, progress: 120_000)]
player.refreshNow()
check(waitFor(3) { feed.writes > feedWritesBefore }, "each answer from Spotify is passed on")
check(waitFor(4) { !player.saverWatching }, "once the screen saver stops saying it's showing, Decal stops")
let feedWritesAfter = feed.writes
player.refreshNow()
pump(0.5)
check(feed.writes == feedWritesAfter, "and writes nothing more")
// The screen saver's side
DistributedNotificationCenter.default().postNotificationName(ScreenSaverLink.showingNotification, object: nil, userInfo: nil, deliverImmediately: true)
_ = waitFor(3) { player.saverWatching }
pump(0.3)
let saverModel = SaverModel(folder: feed.folder)
var heartbeats = 0
saverModel.announce = { heartbeats += 1 }
saverModel.start()
check(saverModel.isRunning && heartbeats == 1 && saverModel.showing(at: Date())?.title == "Test Song" && saverModel.artwork != nil
      && saverModel.syncedLyrics(for: saverModel.showing(at: Date()))?.count == 3,
      "the screen saver reads the song, its art and lyrics, and tells Decal it's showing")
check(saverModel.showing(at: Date().addingTimeInterval(120)) == nil, "news over a minute old isn't shown (Decal has stopped)")
saverModel.stop()
if let saverView = DecalNowPlayingSaverView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900), isPreview: false) {
    let saverWindow = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
    saverWindow.isReleasedWhenClosed = false
    saverWindow.contentView = saverView
    saverWindow.orderFrontRegardless()
    let realVisibility = saverView.model.isOnScreen
    saverView.model.isOnScreen = { true } // this window is off screen, so stand in for "it's showing"
    saverView.startAnimation()
    pump(1.5)
    check(saverView.model.isRunning && saverView.model.showing(at: Date())?.title == "Test Song",
          "the screen saver view, as macOS makes it, shows what's playing (from the folder it's told)")
    snapshot(saverView, "saver-playing.png")
    let idle = NowPlayingSnapshot(writtenAt: Date(), state: .nothing, playback: nil, artworkFile: nil, lyrics: nil)
    player.saverWatchWindow = 0.01 // stop Decal overwriting the made-up snapshot
    _ = waitFor(2) { !player.saverWatching }
    try? idle.encoded().write(to: feedFile, options: .atomic)
    pump(1.5)
    snapshot(saverView, "saver-clock.png")
    check(saverView.model.showing(at: Date()) == nil, "with nothing playing it's just the clock")
    // macOS may hide a screen saver without saying so: then it rests, drawing and saying nothing.
    saverWindow.orderOut(nil)
    check(!realVisibility(), "a hidden screen saver window counts as not showing")
    saverView.model.isOnScreen = realVisibility
    pump(1.3)
    check(saverView.model.dormant && saverView.model.isRunning, "hidden, the screen saver rests (nothing drawn, nothing said to Decal)")
    saverView.model.isOnScreen = { true }
    pump(1.3)
    check(!saverView.model.dormant, "and wakes when it's shown again")
    saverView.screenSaverWillStop()
    check(!saverView.model.isRunning, "when macOS says the screen saver is ending, it stops reading")
    saverView.stopAnimation()
} else {
    check(false, "the screen saver view can be made")
}
player.saverWatchWindow = ScreenSaverLink.watchFor
// Installing it
let saversFolder = work.appendingPathComponent("Screen Savers", isDirectory: true)
let bundledSaver = work.appendingPathComponent("bundled/Decal Now Playing.saver", isDirectory: true)
func setSaverVersion(_ version: String) {
    try? fm.createDirectory(at: bundledSaver.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    NSDictionary(dictionary: ["CFBundleVersion": version]).write(to: bundledSaver.appendingPathComponent("Contents/Info.plist"), atomically: true)
}
setSaverVersion("8")
ScreenSaverInstaller.folder = saversFolder
ScreenSaverInstaller.bundled = bundledSaver
check(ScreenSaverInstaller.state() == .notInstalled, "the screen saver starts out not installed")
try? ScreenSaverInstaller.install()
check(ScreenSaverInstaller.state() == .installed && exists(ScreenSaverInstaller.installed.appendingPathComponent("Contents/Info.plist")),
      "Install puts it in Screen Savers")
setSaverVersion("9")
check(ScreenSaverInstaller.state() == .outdated, "a newer Decal sees the installed copy is older")
ScreenSaverInstaller.updateIfOutdated()
check(ScreenSaverInstaller.state() == .installed, "and replaces it at launch")
try? ScreenSaverInstaller.remove()
check(ScreenSaverInstaller.state() == .notInstalled && !exists(ScreenSaverInstaller.installed), "Remove takes it out again")

if snapshotFolder != nil {
    let settingsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
    settingsWindow.isReleasedWhenClosed = false
    settingsWindow.contentViewController = NSHostingController(rootView: Form { SpotifySettings(center: player) }.formStyle(.grouped).frame(width: 600, height: 620))
    settingsWindow.orderFrontRegardless()
    pump(0.8)
    if let content = settingsWindow.contentView { snapshot(content, "studio-spotify.png") }
    settingsWindow.orderOut(nil)
}
// Signed in, nothing playing, nothing remembered: the same player, waiting for music; it starts Spotify.
player.signOut()
check(!exists(store.folder.appendingPathComponent("last-song.json")), "signing out forgets the last song")
playerAnswers = [(204, [:], Data())]
tokenAnswers = [(200, [:], json(["access_token": "W1", "expires_in": 3600, "refresh_token": "WR1"] as [String: Any]))]
player.returnAddress = .appLink // the browser stand-in answers through a decal:// link
player.signIn()
check(waitFor(5) { player.status == .nothingPlaying && player.isSignedIn } && player.playback == nil,
      "signed in with nothing playing, there's no song to show")
pump(0.5)
if let p = panel(np), let tileView = manager.view(for: np), let content = tileView.playerContentFrame() {
    store.update(np) { $0.style = .plain } // a dark tile of its own, which a picture can show
    pump(0.4)
    snapshot(tileView, "widget-waiting.png")
    store.update(np) { $0.style = .glass }
    pump(0.3)
    let waiting = NowPlayingTile.Layout(size: content.size, hasLength: false, likeable: false)
    remote.isAvailable = false
    click(NSPoint(x: content.minX + waiting.text.midX, y: content.maxY - waiting.text.minY - 8), in: p)
    check(remote.opens.last == true && !manager.nowPlayingViewer.isOpen, "the widget still shows, waiting; clicking it opens Spotify")
    remote.isAvailable = false
    let playButton = waiting.buttons[.playPause]!
    click(NSPoint(x: content.minX + playButton.midX, y: content.maxY - playButton.midY), in: p)
    check(remote.opens.last == false && waitFor(2) { remote.sent.last == .play }, "its play button opens Spotify in the background and starts the music")
} else {
    check(false, "the widget still shows while waiting for music")
}
player.returnAddress = .loopback
store.delete(np)
pump(0.2)
check(!player.widgetsPresent, "with no Now Playing widget left, Spotify isn't asked anything")

// Pictures of the Studio, when asked for
if snapshotFolder != nil {
    snapshot(view, "widget.png")
    let blank = store.addWidget().id
    pump(0.3)
    if let blankView = panel(blank)?.contentView { snapshot(blankView, "widget-placeholder.png") }
    // Words alone (dark, so they show on the white snapshot), and words over a picture
    let words = store.addWidget(template: .date).id
    store.update(words) { $0.style = .plain; $0.text.color = "#1D1D1F"; $0.text.shadow = false; $0.width = 200; $0.height = 200 }
    let captioned = store.addWidget(imageAt: imageURL).id
    store.update(captioned) { $0.text = WidgetText("^my car\nVROOM"); $0.text.position = .top; $0.text.color = "#202020" }
    pump(0.4)
    if let wordsView = panel(words)?.contentView { snapshot(wordsView, "widget-text.png") }
    if let captionedView = panel(captioned)?.contentView { snapshot(captionedView, "widget-captioned.png") }
    store.delete([words, captioned])
    let studio = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    studio.isReleasedWhenClosed = false
    studio.contentViewController = NSHostingController(rootView: StudioView(store: store))
    studio.setContentSize(NSSize(width: 860, height: 1420)) // as tall as the screen allows
    studio.center()
    store.selection = [id]
    studio.orderFrontRegardless()
    pump(1.2)
    if let content = studio.contentView { snapshot(content, "studio-editor.png") }
    // The editor is taller than any window, so scroll down for more pictures.
    func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews)
    }
    func scrollEditor(to fraction: CGFloat, _ name: String) {
        guard let content = studio.contentView,
              let editor = scrollViews(in: content).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
              let document = editor.documentView else { return }
        let maxScroll = max(0, document.frame.height - editor.contentView.bounds.height)
        editor.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? maxScroll * fraction : maxScroll * (1 - fraction)))
        editor.reflectScrolledClipView(editor.contentView)
        pump(0.6)
        snapshot(content, name)
    }
    scrollEditor(to: 1, "studio-editor-bottom.png")
    let textWidget = store.addWidget(template: .date).id
    store.selection = [textWidget]
    pump(1)
    scrollEditor(to: 0.3, "studio-editor-text.png")
    store.selection = [id, blank]
    pump(1)
    if let content = studio.contentView { snapshot(content, "studio-multi.png") }
    store.selection = []
    pump(0.8)
    if let content = studio.contentView { snapshot(content, "studio-empty.png") }
    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    sheet.contentViewController = NSHostingController(rootView: LayoutEditor(store: store, layoutID: store.activeLayoutID))
    sheet.orderFrontRegardless()
    pump(0.8)
    if let content = sheet.contentView { snapshot(content, "layout-editor.png") }
    sheet.orderOut(nil)
    let bar = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 56), styleMask: [.titled], backing: .buffered, defer: false)
    bar.isReleasedWhenClosed = false
    bar.contentViewController = NSHostingController(rootView: LayoutBar(store: store, editing: .constant(nil)).frame(width: 260))
    bar.orderFrontRegardless()
    pump(0.6)
    if let content = bar.contentView { snapshot(content, "layout-bar.png") }
    bar.orderOut(nil)
    studio.orderOut(nil)
    store.delete([blank, textWidget])
    pump(0.2)
}

// 21. Duplicate and delete
let copy = store.duplicate(id)!.id
pump(0.1)
check(panel(copy) != nil, "a duplicate gets its own window")
store.delete(id)
pump(0.1)
check(panel(id) == nil && exists(imageFile), "deleting one widget keeps an image its duplicate still uses")
store.delete(copy)
store.delete(appWidget)
pump(0.1)
check(exists(imageFile), "a deleted widget's picture is kept while Undo could bring it back")
store.undo()
pump(0.1)
check(panel(appWidget) != nil, "Undo brings a deleted widget back, window and all")
store.delete(appWidget)
store.finish()
pump(0.1)
check(!exists(imageFile) && NSApp.windows.compactMap { $0 as? WidgetPanel }.allSatisfy { !$0.isVisible },
      "after quitting (which clears Undo), the unused image copies and every window are gone")
let wallpaperCopies = Set(store.layouts.compactMap { $0.wallpaper?.file })
let leftovers = ((try? fm.contentsOfDirectory(atPath: store.imagesFolder.path)) ?? ["unreadable"]).filter { !wallpaperCopies.contains($0) }
check(leftovers.isEmpty, "no stray picture files are left behind, only the layout's wallpaper (found \(leftovers))")

// For the check of the built screen saver that runs next (Tests/SaverLoad): something fresh to show.
let fixtureFolder = work.appendingPathComponent("saver-fixture", isDirectory: true)
try? fm.createDirectory(at: fixtureFolder, withIntermediateDirectories: true)
try? artPNG.write(to: fixtureFolder.appendingPathComponent("art-fixture.jpg"))
let fixtureSong = Playback(kind: .track, id: "fixture", title: "Fixture Song", artists: ["Someone"], album: "An Album", artworkURL: nil,
                           durationMs: 200_000, progressMs: 62_000, isPlaying: true, fetchedAt: Date())
let fixture = NowPlayingSnapshot(writtenAt: Date(), state: .playing, playback: fixtureSong, artworkFile: "art-fixture.jpg",
                                 lyrics: .synced(LRC.parse("[00:59.00]The first line here\n[01:01.00]A second line that is sung\n[01:10.00]And a third")))
try? fixture.encoded().write(to: fixtureFolder.appendingPathComponent(NowPlayingSnapshot.fileName), options: .atomic)

print(failures == 0 ? "\nALL CHECKS PASSED" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
