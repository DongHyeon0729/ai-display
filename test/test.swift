// Uses the AI display the way agents do, and measures what the owner would notice. Start it with test/run.sh while nobody uses the Mac.
// It opens only its own two test apps, TextEdit and a page in ego lite. What it puts on the real display is transparent.
import Cocoa

if Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") != nil { DocumentApp.run() }
if Bundle.main.bundleIdentifier != nil || CommandLine.arguments.contains("window") { TestApp.run() }
setvbuf(stdout, nil, _IOLBF, 0)

// MARK: The test app: a text field and a button that counts

final class TestApp: NSObject, NSApplicationDelegate {
  private let window = NSWindow(contentRect: NSRect(x: 300, y: 400, width: 480, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
  private var button: NSButton!, count = 0

  static func run() -> Never {
    let delegate = TestApp()
    NSApplication.shared.delegate = delegate
    if Bundle.main.bundleIdentifier == nil { NSApplication.shared.setActivationPolicy(.accessory) }
    NSApplication.shared.run()
    exit(0)
  }

  func applicationDidFinishLaunching(_ note: Notification) {
    let field = NSTextField(frame: NSRect(x: 20, y: 120, width: 440, height: 24))
    button = NSButton(title: "count 0", target: self, action: #selector(add))
    button.frame = NSRect(x: 20, y: 20, width: 120, height: 32)
    [field, button].forEach(window.contentView!.addSubview)
    let words = CommandLine.arguments
    if words.contains("transparent") { window.alphaValue = 0 }
    if words.contains("faint") { window.alphaValue = 0.01 }
    if let i = words.firstIndex(of: "at") {
      // macOS puts a window with a title bar on a display when it opens outside all of them. This one stays where it is, like the windows of hidden browsers.
      window.styleMask = .borderless
      window.setFrameTopLeftPoint(NSPoint(x: Double(words[i + 1])!, y: NSScreen.screens[0].frame.height - Double(words[i + 2])!))
      window.orderFrontRegardless()
    } else {
      window.makeKeyAndOrderFront(nil)
      // Chromium apps bring themselves to the front like this.
      for delay in [0, 0.05, 0.5] + (words.contains("transparent") ? [] : [3]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { NSRunningApplication.current.activate(options: .activateAllWindows) }
      }
    }
  }

  func application(_ app: NSApplication, open files: [URL]) {}

  @objc private func add() {
    count += 1
    button.title = "count \(count)"
  }
}

// MARK: The second test app: macOS keeps the unsaved text of its documents

@objc(TestDocument) final class TestDocument: NSDocument {
  var text = ""
  override class var autosavesInPlace: Bool { true }
  override func makeWindowControllers() {}
  override func data(ofType type: String) throws -> Data { Data(text.utf8) }
  override func read(from data: Data, ofType type: String) throws { text = String(decoding: data, as: UTF8.self) }
}

/// Keeps the files of the test out of the owner's lists of recent items.
final class TestDocuments: NSDocumentController {
  override func noteNewRecentDocumentURL(_ url: URL) {}
}

/// Without a word it prints the texts of its documents and closes them. The words begin with a dash, because an app like this takes others for files.
final class DocumentApp: NSObject, NSApplicationDelegate {
  private static let words = UserDefaults.standard
  private let documents = TestDocuments()
  private let window = NSWindow(contentRect: NSRect(x: 300, y: 400, width: 480, height: 200), styleMask: [.titled], backing: .buffered, defer: false)

  static func run() -> Never {
    let delegate = DocumentApp()
    NSApplication.shared.delegate = delegate
    if words.string(forKey: "agent") == nil { NSApplication.shared.setActivationPolicy(.prohibited) }
    NSApplication.shared.run()
    exit(0)
  }

  func applicationShouldOpenUntitledFile(_ app: NSApplication) -> Bool { false }

  func applicationDidFinishLaunching(_ note: Notification) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: start) }

  private func start() {
    let documents = NSDocumentController.shared.documents as! [TestDocument]
    let texts = documents.map(\.text).sorted().joined(separator: ", ")
    if let report = DocumentApp.words.string(forKey: "agent") {
      try! texts.write(toFile: report, atomically: true, encoding: .utf8)
      window.makeKeyAndOrderFront(nil)
    } else if let text = DocumentApp.words.string(forKey: "write") {
      let new = try! NSDocumentController.shared.openUntitledDocumentAndDisplay(false) as! TestDocument
      new.text = text
      new.updateChangeCount(.changeDone)
      new.autosave(withImplicitCancellability: false) { _ in kill(getpid(), SIGKILL) }
    } else {
      print(texts)
      for document in documents { document.close() }
      exit(0)
    }
  }
}

// MARK: Looking

let real = CGDisplayBounds(CGMainDisplayID())

struct Win { let id: Int, pid: pid_t, frame: CGRect, layer: Int }

func windows(_ which: CGWindowListOption) -> [Win] {
  (CGWindowListCopyWindowInfo([which, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { info in
    guard let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 1, frame.height > 1
    else { return nil }
    return Win(
      id: info[kCGWindowNumber as String] as? Int ?? 0, pid: info[kCGWindowOwnerPID as String] as? pid_t ?? 0, frame: frame,
      layer: info[kCGWindowLayer as String] as? Int ?? 0)
  }
}

let realDesktops: Set<UInt64> = {
  let all = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()).takeRetainedValue() as? [[String: Any]] ?? []
  return Set(all.flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }.compactMap { $0["id64"] as? UInt64 })
}()

/// macOS draws a window only on the display that its desktop belongs to, also where its frame reaches over the edge.
func isDrawnOnReal(_ window: Win) -> Bool {
  let desktops = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [window.id] as CFArray)?.takeRetainedValue() as? [UInt64] ?? []
  return window.frame.intersects(real) && !realDesktops.isDisjoint(with: desktops)
}

func isOnReal(_ pid: pid_t) -> Bool { windows(.optionOnScreenOnly).contains { $0.pid == pid && $0.frame.intersects(real) } }

/// The longest time that a window of this process was on the real display while `work` ran, measured from the last look without it to the next one.
func longestOnReal(_ pid: pid_t, while work: () -> Void) -> Double {
  var longest = 0.0, running = true
  let watcher = DispatchGroup()
  watcher.enter()
  Thread.detachNewThread {
    var lastWithout = CFAbsoluteTimeGetCurrent(), seen = false
    while running {
      let visible = isOnReal(pid), now = CFAbsoluteTimeGetCurrent()
      if visible || seen { longest = max(longest, now - lastWithout) }
      if !visible { lastWithout = now }
      seen = visible
      usleep(500)
    }
    watcher.leave()
  }
  work()
  running = false
  watcher.wait()
  return longest
}

func displays() -> [CGDirectDisplayID] {
  var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
  CGGetOnlineDisplayList(16, &ids, &count)
  return Array(ids.prefix(Int(count)))
}

/// The real displays with place, mode and number of desktops, and the ordinary windows with their places.
func layout() -> (displays: [String], windows: [Int: CGRect]) {
  let desktops = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()).takeRetainedValue() as? [[String: Any]] ?? []
  let shown = displays().filter { CGDisplayVendorNumber($0) != 0xA1D1 }.map { id in
    let mode = CGDisplayCopyDisplayMode(id)!, name = CFUUIDCreateString(nil, CGDisplayCreateUUIDFromDisplayID(id)!.takeRetainedValue()) as String
    let count = (desktops.first { $0["Display Identifier"] as? String == name }?["Spaces"] as? [Any])?.count ?? 0
    return "\(id) \(CGDisplayBounds(id)) \(mode.pixelWidth)x\(mode.pixelHeight) \(mode.refreshRate) Hz main \(CGDisplayIsMain(id)) desktops \(count)"
  }
  let ordinary = windows(.optionAll).filter { (0..<20).contains($0.layer) }
  return (shown, Dictionary(uniqueKeysWithValues: ordinary.map { ($0.id, $0.frame) }))
}

func pointer() -> CGPoint { CGEvent(source: nil)!.location }

/// The tested app that a process belongs to.
func testedApp(_ pid: pid_t) -> String? {
  let name = NSRunningApplication(processIdentifier: pid)?.bundleURL?.deletingPathExtension().lastPathComponent
  return testedApps.first { $0 == name }
}

/// The app that gets the keys. Nil when this terminal has no accessibility right.
func keyboardApp() -> pid_t? {
  var app: CFTypeRef?, pid: pid_t = 0
  // It can return an error together with the right answer.
  AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &app)
  guard let app else { return nil }
  AXUIElementGetPid(app as! AXUIElement, &pid)
  return pid
}

/// Watches from outside: new windows of the tested apps on the real display, the front app, the keyboard and the pointer.
final class Watch {
  private let old = Set(windows(.optionAll).map(\.id)), front = FrontProcess(), start = pointer()
  private(set) var longest: [String: Double] = [:], overTheEdge = 0.0, away = 0.0, fronts: [String] = [], keyboard: [String] = [], pointerMoves = 0, longestGap = 0.0
  private var since: [Int: Double] = [:], frontLeft: Double?, last: Double?, keyboardPid: pid_t?, running = true
  private let threads = DispatchGroup()

  init() {
    for (pause, look) in [(300, lookAtFront), (4000, lookAtWindows), (20_000, lookAtKeyboard)] as [(UInt32, (Double) -> Void)] {
      threads.enter()
      let thread = Thread { [self] in
        while running {
          look(CFAbsoluteTimeGetCurrent())
          usleep(pause)
        }
        threads.leave()
      }
      thread.qualityOfService = .userInteractive
      thread.start()
    }
  }

  private func lookAtFront(_ now: Double) {
    let pid = FrontProcess()
    if pid != front && frontLeft == nil {
      frontLeft = now
      fronts.append(NSRunningApplication(processIdentifier: pid)?.localizedName ?? "\(pid)")
    } else if pid == front, let left = frontLeft {
      away += now - left
      frontLeft = nil
    }
  }

  private func lookAtWindows(_ now: Double) {
    longestGap = max(longestGap, now - (last ?? now))
    last = now
    if pointer() != start { pointerMoves += 1 }
    let there = windows(.optionOnScreenOnly).filter { !old.contains($0.id) && $0.frame.intersects(real) }
    since = since.filter { id, _ in there.contains { $0.id == id } }
    for window in there {
      guard let app = testedApp(window.pid) else { continue }
      since[window.id] = since[window.id] ?? now
      let time = now - since[window.id]!
      if isDrawnOnReal(window) { longest[app] = max(longest[app] ?? 0, time) } else { overTheEdge = max(overTheEdge, time) }
    }
  }

  private func lookAtKeyboard(_: Double) {
    guard let pid = keyboardApp(), pid != keyboardPid else { return }
    keyboardPid = pid
    keyboard.append(NSRunningApplication(processIdentifier: pid)?.localizedName ?? "\(pid)")
  }

  func stop() {
    running = false
    threads.wait()
  }
}

// MARK: Acting

let testApp = CommandLine.arguments[1], documentApp = CommandLine.arguments[2], tool = CommandLine.arguments[3], textEdit = "/System/Applications/TextEdit.app"
let testFile = FileManager.default.temporaryDirectory.appendingPathComponent("ai-display-test.txt").path
let testedApps = ["AIDisplayTest", "AIDisplayTestDocuments", "TextEdit", "ego lite"]
let lock = NSLock(), opening = DispatchGroup()
var started: [pid_t] = []
setenv("AI_DISPLAY_TEST_APPS", "\(testApp):\(documentApp):\(textEdit)", 1)

func stop(_ message: String) -> Never {
  print(message)
  opening.wait()
  for pid in started { kill(pid, SIGKILL) }
  exit(1)
}

@discardableResult func run(_ command: [String], input: String = "") -> String {
  let process = Process(), output = Pipe(), into = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = command
  (process.standardInput, process.standardOutput, process.standardError) = (into, output, output)
  try! process.run()
  into.fileHandleForWriting.write(Data(input.utf8))
  into.fileHandleForWriting.closeFile()
  return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}

func open(_ arguments: String...) -> pid_t {
  opening.enter()
  let text = run([tool, "open"] + arguments), pid = text.firstMatch(of: #/pid (\d+)/#).map { pid_t($0.1)! }
  if let pid { lock.withLock { started.append(pid) } }
  opening.leave()
  guard let pid else { stop("could not open: \(text)") }
  return pid
}

/// Ends an app of an agent. Answers whether it is gone.
@discardableResult func end(_ pid: pid_t) -> Bool {
  run([tool, "close", "\(pid)"])
  return kill(pid, 0) != 0
}

func isListed(_ pid: pid_t) -> Bool { run([tool, "list"]).contains("pid \(pid) ") }

/// Opens a window that nobody can see without the tool, the way a program of the owner does.
func ownersWindow(_ look: String = "transparent", at x: Int, _ y: Int) -> pid_t {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
  process.arguments = ["window", look, "at", "\(x)", "\(y)"]
  try! process.run()
  started.append(process.processIdentifier)
  return process.processIdentifier
}

func orca(_ command: String, _ pid: pid_t, _ more: String...) -> [String: Any] {
  let text = run(["orca", "computer", command, "--app", "pid:\(pid)", "--session", "test-\(pid)", "--json"] + more)
  let answer = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
  guard let result = answer?["result"] as? [String: Any] else { stop("orca \(command): \(text)") }
  return result
}

func tree(_ pid: pid_t) -> String { ((orca("get-app-state", pid, "--no-screenshot")["snapshot"] as? [String: Any])?["treeText"] as? String) ?? "" }

func element(_ pattern: String, in tree: String) -> String {
  guard let range = tree.range(of: "\\d+ (?=\(pattern))", options: .regularExpression) else { stop("no \(pattern) in \(tree)") }
  return tree[range].trimmingCharacters(in: .whitespaces)
}

func wait(_ seconds: Double, until done: () -> Bool) -> Double? {
  let start = CFAbsoluteTimeGetCurrent()
  while !done() {
    if CFAbsoluteTimeGetCurrent() - start > seconds { return nil }
    usleep(2000)
  }
  return CFAbsoluteTimeGetCurrent() - start
}

func ms(_ seconds: Double?) -> String { seconds.map { "\(Int(($0 * 1000).rounded())) ms" } ?? "not in time" }

var failed = false
func check(_ item: String, _ good: Bool, _ measured: String) {
  print("\(good ? "OK    " : "FAILED") \(item): \(measured)")
  if !good { failed = true }
}

// MARK: The parts of the test

/// One agent in the test app: types its own name, clicks three times on the button and twice on its place in the window, and takes a picture.
func agentInTestApp(_ name: String) -> String? {
  let pid = open(testApp)
  defer { end(pid) }
  let first = tree(pid)
  _ = orca("type-text", pid, "--element-index", element("text field", in: first), "--text", "I am \(name)", "--no-screenshot")
  for _ in 0..<3 { _ = orca("click", pid, "--element-index", element("button count", in: first), "--no-screenshot") }
  let height = windows(.optionOnScreenOnly).first { $0.pid == pid }?.frame.height ?? 0
  for _ in 0..<2 { _ = orca("click", pid, "--x", "80", "--y", "\(Int(height) - 36)", "--no-screenshot") }
  let picture = orca("get-app-state", pid)["screenshot"] as? [String: Any]
  let last = tree(pid)
  return last.contains("I am \(name)") && last.contains("button count 5") && picture?["path"] != nil ? nil : "agent \(name) sees: \(last)"
}

func agentInTextEdit() -> String? {
  try! "first line\n".write(toFile: testFile, atomically: true, encoding: .utf8)
  let pid = open("-a", "TextEdit", testFile)
  defer { end(pid) }
  _ = orca("type-text", pid, "--element-index", element("text entry area", in: tree(pid)), "--text", "typed by an agent", "--no-screenshot")
  _ = orca("hotkey", pid, "--key", "CmdOrCtrl+S", "--no-screenshot")
  let saved = wait(3) { (try? String(contentsOfFile: testFile, encoding: .utf8))?.contains("typed by an agent") == true }
  return saved == nil ? "TextEdit did not save the typed line" : nil
}

/// The owner has text in a document app that they did not save. An agent opens a file in the same app and types nothing.
/// The file has the mark of a download, so macOS checks it first and then lets the app go on by itself.
func agentInDocumentApp() -> String? {
  func owner(_ words: String...) -> String { run([documentApp + "/Contents/MacOS/AIDisplayTest"] + words).trimmingCharacters(in: .whitespacesAndNewlines) }
  let file = testFile.replacingOccurrences(of: ".txt", with: "-download.txt"), report = testFile + "-report"
  let mark = "0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));AIDisplayTest;"
  try! "the file".write(toFile: file, atomically: true, encoding: .utf8)
  setxattr(file, "com.apple.quarantine", mark, mark.utf8.count, 0, 0)
  _ = owner("-write", "the owner's text")
  let pid = open("-a", documentApp, file, "--args", "-agent", report)
  end(pid)
  let agent = (try? String(contentsOfFile: report, encoding: .utf8)) ?? "", later = owner()
  return agent == "the file" && later == "the owner's text" ? nil : "the agent's copy had open: \(agent). The owner found later: \(later)"
}

func agentInBrowser() -> String? {
  run([tool, "browser"])
  let text = run(["ego-browser", "nodejs"], input: """
    const task = await createTaskSpace("ai-display test \(getpid())");
    const page = task.page("p1");
    await page.goto("data:text/html,<input id=a><button onclick='document.title=a.value'>go</button>");
    await page.fill("#a", "typed in a page");
    await page.click("button");
    console.log("title:", await page.title(), "picture:", await page.screenshot());
    await task.finish({ keep: [] });
    """)
  return text.contains("title: typed in a page picture: /") ? nil : "ego lite said: \(text)"
}

/// Pushes the pointer into a corner the way macOS moves it for a real mouse: old place plus step, and only a point on another display changes the display.
func push(left: Bool, top: Bool, step: Double, times: Int, pause: UInt32) -> Double {
  CGWarpMouseCursorPosition(CGPoint(x: left ? real.minX + 200 : real.maxX - 200, y: top ? real.minY + 200 : real.maxY - 200))
  CGAssociateMouseAndMouseCursorPosition(1)
  var longest = 0.0, left_ = CFAbsoluteTimeGetCurrent(), pushing = true
  let watcher = DispatchGroup()
  watcher.enter()
  Thread.detachNewThread {
    while pushing {
      let now = CFAbsoluteTimeGetCurrent()
      if real.contains(pointer()) { left_ = now } else { longest = max(longest, now - left_) }
      usleep(200)
    }
    watcher.leave()
  }
  for _ in 0..<times {
    var point = pointer(), count: UInt32 = 0
    point.x += left ? -step : step
    point.y += top ? -step : step
    CGGetDisplaysWithPoint(point, 0, nil, &count)
    if count == 0 { point = CGPoint(x: min(max(point.x, real.minX), real.maxX - 1), y: min(max(point.y, real.minY), real.maxY - 1)) }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)!.post(tap: .cghidEventTap)
    usleep(pause)
  }
  usleep(100_000)
  pushing = false
  watcher.wait()
  return longest
}

func click() {
  for type in [CGEventType.leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pointer(), mouseButton: .left)!.post(tap: .cghidEventTap)
    usleep(30_000)
  }
}

/// Opens and closes the Apple menu with a push into the top left corner and a click.
func appleMenu(step: Double, times: Int, pause: UInt32) -> Bool {
  func bar() -> Bool { windows(.optionOnScreenOnly).contains { $0.layer == 24 && $0.frame.origin == real.origin } }
  func menu() -> Bool { windows(.optionOnScreenOnly).contains { $0.layer == 101 && $0.frame.minX < 60 && $0.frame.height > 100 } }
  _ = push(left: true, top: true, step: step, times: times, pause: pause)
  guard wait(2, until: bar) != nil else { return false }
  usleep(60_000)
  click()
  let opened = wait(1, until: menu) != nil
  if opened {
    click()
    _ = wait(2) { !menu() }
  }
  return opened
}

/// Opens a file like a click in a mail does: macOS chooses the copy of the app that already runs, and brings it to the front.
func openLikeOwner(_ file: String, in app: String) {
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.addsToRecentItems = false
  NSWorkspace.shared.open([URL(fileURLWithPath: file)], withApplicationAt: URL(fileURLWithPath: app), configuration: configuration)
}

/// Clicks the icon of an app in the Dock. A hidden Dock comes up when the pointer pushes against its edge.
func clickInDock(_ name: String) {
  func get(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
    var value: AnyObject?
    AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return value
  }
  // In the moment when some program ends, macOS can answer that the Dock does not run.
  var found: NSRunningApplication?
  _ = wait(1) {
    found = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
    return found != nil
  }
  let dock = AXUIElementCreateApplication(found!.processIdentifier)
  let icons = (get(dock, kAXChildrenAttribute) as? [AXUIElement] ?? []).flatMap { get($0, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
  guard let icon = icons.first(where: { get($0, kAXTitleAttribute) as? String == name }) else { return }
  var last = CGPoint.zero
  _ = wait(4) {
    var place = CGPoint.zero, size = CGSize.zero
    guard let point = get(icon, kAXPositionAttribute), let area = get(icon, kAXSizeAttribute) else { return true }
    AXValueGetValue(point as! AXValue, .cgPoint, &place)
    AXValueGetValue(area as! AXValue, .cgSize, &size)
    let middle = CGPoint(x: place.x + size.width / 2, y: place.y + size.height / 2)
    let nearest = CGPoint(x: min(max(middle.x, real.minX), real.maxX - 1), y: min(max(middle.y, real.minY), real.maxY - 1))
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: nearest, mouseButton: .left)!.post(tap: .cghidEventTap)
    usleep(100_000)
    defer { last = middle }
    return middle == last && middle == nearest
  }
  click()
}

// MARK: The test

// These apps are not in AI_DISPLAY_TEST_APPS, so the tool never starts them, also when this check fails.
let this = ProcessInfo.processInfo.operatingSystemVersion, next = "needs macOS \(this.majorVersion).\(this.minorVersion).\(this.patchVersion + 1),"
let refusals = ["ThisMacOS": "a test may not start", "NewerInfo": next, "NewerProgram": next].map { app, reason in
  let answer = run([tool, "open", "-a", testApp.replacingOccurrences(of: "AIDisplayTest.app", with: "AIDisplayTest\(app).app")])
  return (app: app, good: answer.contains(reason), answer: answer.trimmingCharacters(in: .newlines))
}
check("7 apps for a newer macOS", refusals.allSatisfy(\.good), refusals.allSatisfy(\.good) ? "refused before macOS could show a window about them, and an app for exactly this macOS was not" : refusals.filter { !$0.good }.map { "\($0.app): \($0.answer)" }.joined(separator: "\n"))
if CommandLine.arguments.contains("--refusals") { exit(failed ? 1 : 0) }

let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
if idle < 60 && !CommandLine.arguments.contains("--now") { stop("Somebody uses this Mac. Try again when nobody has touched it for a minute.") }
if !run([tool, "list"]).hasPrefix("off") { stop("The AI display is in use. Try again when `ai-display list` prints off.") }

let before = layout(), pointerBefore = pointer()
func compare(_ now: (displays: [String], windows: [Int: CGRect])) -> (Bool, String) {
  let moved = before.windows.filter { now.windows[$0.key] != nil && now.windows[$0.key] != $0.value }.count
  let gone = before.windows.filter { now.windows[$0.key] == nil }.count
  return (now.displays == before.displays && moved == 0, "real display \(now.displays == before.displays ? "unchanged" : "CHANGED to \(now.displays)"), \(moved) of \(before.windows.count) windows moved, \(gone) closed")
}

/// Hides a window outside every display, like the browsers that test web pages. A display that comes or goes would bring it onto the real one.
func hideWindow() -> pid_t {
  let pid = ownersWindow("faint", at: -9000, -9000)
  _ = wait(5) { windows(.optionAll).contains { $0.pid == pid && $0.frame.minX == -9000 } }
  return pid
}

/// Waits until no program has hidden a window for a second. A keeper that is killed cannot wait for that itself.
func waitUntilNothingIsHidden() {
  var last = CFAbsoluteTimeGetCurrent()
  _ = wait(60) {
    let areas = displays().map(CGDisplayBounds)
    for window in windows(.optionAll) where (0..<20).contains(window.layer) && !areas.contains(where: { $0.intersects(window.frame) }) {
      var open = false
      if SLSWindowIsOrderedIn(CGSMainConnectionID(), CGWindowID(window.id), &open) == .success && open { last = CFAbsoluteTimeGetCurrent() }
    }
    return CFAbsoluteTimeGetCurrent() - last > 1
  }
}

func hiddenWindow(_ waited: Bool, _ shown: Double) -> String {
  "the AI display \(waited ? "waited" : "DID NOT WAIT") until the hidden window of another program was gone, which was on the real display for \(ms(shown))"
}

var problems: [String] = [], waitedToStart = false
// An app in full screen keeps its title bar above the screen, transparent. That must not stop the AI display.
_ = ownersWindow(at: 0, -200)
let watch = Watch(), hiddenAtStart = hideWindow()
let shownAtStart = longestOnReal(hiddenAtStart) {
  DispatchQueue.concurrentPerform(iterations: 6) { i in
    if i == 5 {
      sleep(3)
      waitedToStart = displays().count == before.displays.count
      kill(hiddenAtStart, SIGTERM)
      return
    }
    let problem = [{ agentInTestApp("red") }, { agentInTestApp("blue") }, agentInTextEdit, agentInDocumentApp, agentInBrowser][i]()
    lock.withLock { problems += problem.map { [$0] } ?? [] }
  }
}
watch.stop()
check("1 not visible", watch.longest.isEmpty, "longest time on the real display: \(testedApps.map { "\($0) \(ms(watch.longest[$0] ?? 0))" }.joined(separator: ", ")) (looked every 5 ms, longest gap \(ms(watch.longestGap))), a frame reached over the shared corner, where macOS does not draw it, for \(ms(watch.overTheEdge))")
check("2 no interruption", watch.fronts.isEmpty && watch.keyboard.count == 1 && watch.pointerMoves == 0, "other apps in front \(watch.fronts.count) times for \(ms(watch.away)) \(watch.fronts), keyboard \(watch.keyboard.isEmpty ? "not measured, this terminal has no accessibility right" : "with \(watch.keyboard.joined(separator: ", "))"), pointer moved \(watch.pointerMoves) times")
check("3 usable, 5 shared", problems.isEmpty, problems.isEmpty ? "five agents at once opened, typed, clicked and took pictures, one of them a download, and the unsaved text of the owner stayed out of their copy" : problems.joined(separator: "\n"))

check("6 turning on", waitedToStart && shownAtStart == 0, hiddenWindow(waitedToStart, shownAtStart))
let whileOn = compare(layout())
let ai = displays().first { CGDisplayVendorNumber($0) == 0xA1D1 }.map(CGDisplayBounds) ?? .zero, aiPlace = CGRect(x: real.minX - real.width, y: real.maxY, width: real.width, height: real.height)
check("6 while it is on", whileOn.0 && ai == aiPlace, "\(whileOn.1), the AI display is \(ai == aiPlace ? "in its place" : "AT \(ai)")")
let pushes = [(12.0, 14, 8000), (6, 40, 2000), (8, 125, 8000)].map { step, times, pause -> Double in
  let away = push(left: true, top: false, step: step, times: times, pause: UInt32(pause))
  return real.contains(pointer()) ? away : .infinity
}
let menus = [(6.0, 40, 8000), (25, 30, 2000), (60, 20, 1000)].map { appleMenu(step: $0, times: $1, pause: UInt32($2)) }
CGWarpMouseCursorPosition(pointerBefore)
CGAssociateMouseAndMouseCursorPosition(1)
check("6 pointer", pushes.max()! < 0.02 && !menus.contains(false), "pushed into the shared corner it was back after \(ms(pushes.max())) at most, the Apple menu opened \(menus.filter { $0 }.count) of \(menus.count) times")

let stray = ownersWindow(at: -700, 1900)
_ = wait(5) { windows(.optionOnScreenOnly).contains { $0.pid == stray && !$0.frame.intersects(real) } }
let rescued = wait(2) { isOnReal(stray) }
kill(stray, SIGTERM)
let control = Watch(), asking = open(testApp, "--args", "transparent"), front = FrontProcess()
func isOnTop() -> Bool { windows(.optionOnScreenOnly).first { $0.layer == 0 && $0.frame.intersects(real) }?.pid == asking }
func take() -> Double? {
  run([tool, "take", "\(asking)"])
  return wait(2) { !isOnReal(asking) && isListed(asking) && FrontProcess() != asking }
}
run([tool, "show", "\(asking)"])
let shown = wait(2, until: isOnTop)
usleep(300_000)
let keyboardStayed = FrontProcess() == front && keyboardApp() == front, taken = take()
control.stop()
if control.longest["AIDisplayTest"] == nil { stop("The watch of check 1 does not see a window that is on the real display.") }
check("4 the owner's windows", rescued != nil && shown != nil && keyboardStayed && taken != nil, "a window of the owner's own app that opened on the AI display was on the real one after \(ms(rescued)). `show` put a window on top of the real display after \(ms(shown)), which had the keyboard for \(ms(control.away)) and then \(keyboardStayed ? "gave it back" : "KEPT IT"). `take` took it back after \(ms(taken))")

func isOwners() -> Bool { isOnTop() && FrontProcess() == asking && !isListed(asking) }
openLikeOwner(testFile, in: testApp)
let opened = wait(2, until: isOwners), takenAgain = take()
clickInDock("AIDisplayTest")
let clicked = wait(2, until: isOwners), refused = !end(asking), closed = take() != nil && end(asking)
CGWarpMouseCursorPosition(pointerBefore)
CGAssociateMouseAndMouseCursorPosition(1)
check("4 the owner takes an app", opened != nil && takenAgain != nil && clicked != nil && refused && closed, "a file that the owner opened in the agents' app was in front of them after \(ms(opened)). `take` took the app back and the keyboard returned after \(ms(takenAgain)). A click in the Dock put it in front again after \(ms(clicked)). `close` \(refused ? "refused then" : "ENDED IT"), and \(closed ? "ended it" : "DID NOT END IT") when an agent had it again")

let frontWindow = windows(.optionOnScreenOnly).first { $0.pid == front && $0.layer == 0 }?.id ?? 0
var earlier: pid_t?
for way in ["off", "kill -9"] {
  if let earlier {
    run([tool, "take", "\(earlier)"])
    let taken = wait(2) { !isOnReal(earlier) && isListed(earlier) }, closed = end(earlier)
    check("6 on again", taken != nil && closed, "`take` took the app of the round before back after \(ms(taken)), and `close` \(closed ? "ended it" : "DID NOT END IT")")
  }
  let left = open(testApp, "--args", "transparent")
  earlier = left
  if way == "off" {
    let hidden = hideWindow()
    var waited = false
    let shown = longestOnReal(hidden) {
      run([tool, "off"])
      waited = displays().count > before.displays.count
      kill(hidden, SIGTERM)
    }
    check("6 turning off", waited && shown == 0, hiddenWindow(waited, shown))
  } else {
    waitUntilNothingIsHidden()
    run(["pkill", "-9", "-f", "ai-display keep"])
  }
  let gone = wait(60) { displays().count == before.displays.count }
  _ = wait(2) { isOnReal(left) }
  sleep(1)
  let after = compare(layout()), safe = isOnReal(left) && isListed(left)
  check("6 after \(way)", gone != nil && after.0 && safe, "the AI display was gone after \(ms(gone)), \(after.1), the agents' window \(safe ? "is on the real display and in the list" : "IS LOST")")
  clickInDock("AIDisplayTest")
  let used = wait(2) { FrontProcess() == left }
  usleep(500_000)
  BringToFront(front, CGWindowID(frontWindow))
  CGWarpMouseCursorPosition(pointerBefore)
  CGAssociateMouseAndMouseCursorPosition(1)
  let away = wait(2) { FrontProcess() == front }, forgotten = !isListed(left), refused = !end(left)
  check("6 used after \(way)", used != nil && away != nil && forgotten && refused, "a click in the Dock put the agents' app in front after \(ms(used)). When the owner was in another app again, it was \(forgotten ? "not in the list any more" : "STILL IN THE LIST"), and `close` \(refused ? "refused" : "ENDED IT")")
}
for pid in started { kill(pid, SIGTERM) }
exit(failed ? 1 : 0)
