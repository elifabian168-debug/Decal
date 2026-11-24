// Loads the built screen saver bundle the way macOS's screen saver host does, in a fresh process (so its
// classes aren't also compiled in), and checks it shows what Decal wrote for it.
//   saverload "<path to Decal Now Playing.saver>" [picture.png]
// DECAL_SAVER_FOLDER says where the snapshot is; DECAL_SAVER_EXPECT, which song it names.
import AppKit
import ScreenSaver

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "PASS" : "FAIL", what)
    if !ok { failures += 1 }
}
func pump(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: saverload <bundle> [picture.png]")
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let bundle = Bundle(path: arguments[1])
check(bundle?.load() == true, "the built screen saver bundle loads")
let principal = bundle?.principalClass as? ScreenSaverView.Type
check(principal.map { NSStringFromClass($0) } == "DecalNowPlayingSaverView", "its main class is the screen saver view Info.plist names")
// As a preview (which only needs a window): off screen, a full screen saver would see it can't be seen, and rest.
guard let kind = principal, let view = kind.init(frame: NSRect(x: 0, y: 0, width: 1440, height: 900), isPreview: true) else {
    print("FAIL the screen saver view can't be made")
    exit(1)
}
let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
window.contentView = view
window.orderFrontRegardless()
view.startAnimation()
pump(2)
let expected = ProcessInfo.processInfo.environment["DECAL_SAVER_EXPECT"]
check((view.value(forKey: "currentTitle") as? String) == expected && (view.value(forKey: "isReading") as? Bool) == true,
      "it shows the song Decal wrote for it (\(view.value(forKey: "currentTitle") as? String ?? "nothing"))")
if arguments.count >= 3, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[2]))
}
view.stopAnimation()
check((view.value(forKey: "isReading") as? Bool) == false, "and stops when the screen saver ends")
window.orderOut(nil)
print(failures == 0 ? "SCREEN SAVER BUNDLE CHECKS PASSED" : "\(failures) SCREEN SAVER BUNDLE CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
