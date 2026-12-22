// A second monitor that only AI agents use, so the windows they open stay off the owner's screen.
//
// One rule decides where a window belongs. An app that an agent opened is the agent's until the owner takes it,
// and its windows live on the AI display. Every other window lives on the real display.
import Cocoa

let usage = """
  ai-display open [-a app | -b bundle-id] [file ...] [--args ...]   open an app, like the Mac's own `open`
  ai-display show <pid>   give the app to the owner: its windows go to the real display
  ai-display take <pid>   take it back: its windows go to the AI display
  ai-display list         the apps on the AI display and their windows
  ai-display off          remove the AI display; open windows go to the real display
  """

let connection = CGSMainConnectionID()
let vendor: UInt32 = 0xA1D1
/// Larger than the owner's screen. Apps open where they were last on that screen, so their windows stay clear of the corner that both screens share.
let size = (width: UInt32(2560), height: UInt32(1440))
let service = "local.ai-display" as CFString

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("ai-display: \(message)\n".utf8))
  exit(1)
}

// MARK: Displays and windows

func displays() -> [CGDirectDisplayID] {
  var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
  CGGetOnlineDisplayList(16, &ids, &count)
  return Array(ids.prefix(Int(count)))
}

func realDisplays() -> [CGDirectDisplayID] { displays().filter { CGDisplayVendorNumber($0) != vendor } }

/// The desktop (space) that a display shows now.
func desktop(of display: CGDirectDisplayID) -> UInt64? {
  guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
  let name = CFUUIDCreateString(nil, uuid) as String
  let all = CGSCopyManagedDisplaySpaces(connection).takeRetainedValue() as? [[String: Any]] ?? []
  let mine = all.first { $0["Display Identifier"] as? String == name }
  return (mine?["Current Space"] as? [String: Any])?["id64"] as? UInt64
}

struct Window {
  let id: CGWindowID, pid: pid_t, app: String, title: String, layer: Int, frame: CGRect
}

func windows(_ which: CGWindowListOption) -> [Window] {
  let list = CGWindowListCopyWindowInfo([which, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return list.compactMap { info in
    guard let id = info[kCGWindowNumber as String] as? CGWindowID, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
      let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
      frame.width > 1, frame.height > 1
    else { return nil }
    return Window(
      id: id, pid: pid, app: info[kCGWindowOwnerName as String] as? String ?? "", title: info[kCGWindowName as String] as? String ?? "",
      layer: info[kCGWindowLayer as String] as? Int ?? 0, frame: frame)
  }
}

/// Set before the AI display goes on, so the guard knows it from its first moment.
private var aiDisplay: CGDirectDisplayID?

/// The real display that the AI display touches: the leftmost one.
func neighbor() -> CGRect? { realDisplays().map(CGDisplayBounds).min { ($0.minX, -$0.maxY) < ($1.minX, -$1.maxY) } }

/// Where the AI display goes: it touches only the bottom left corner of its neighbor. macOS allows no gap between displays,
/// and this is the one corner where macOS puts nothing to click.
func aiArea() -> CGRect? {
  guard let real = neighbor() else { return nil }
  return CGRect(x: real.minX - CGFloat(size.width), y: real.maxY, width: CGFloat(size.width), height: CGFloat(size.height))
}

// MARK: Windows that other programs hide outside every display

func hiddenWindows() -> [Window] {
  let areas = realDisplays().map(CGDisplayBounds) + [aiArea() ?? .null]
  return windows(.optionAll).filter { window in
    let desktops = CGSCopySpacesForWindows(connection, 7, [window.id] as CFArray)?.takeRetainedValue() as? [UInt64] ?? []
    return !desktops.isEmpty && !areas.contains { $0.intersects(window.frame) }
  }
}

/// macOS pulls hidden windows onto a screen when a display comes or goes. This puts them back for as long as that takes.
func keepHidden(_ hidden: [Window]) {
  let end = Date() + 3
  while !hidden.isEmpty && Date() < end {
    for window in hidden {
      var now = CGRect.zero, origin = window.frame.origin
      if SLSGetWindowBounds(connection, window.id, &now) == .success && now.origin != origin { SLSMoveWindow(connection, window.id, &origin) }
    }
    usleep(1000)
  }
}

func move(_ window: Window, toMiddleOf screen: CGRect, step: Int) {
  var origin = CGPoint(
    x: max(screen.minX, screen.midX - window.frame.width / 2) + CGFloat(step * 30),
    y: max(screen.minY + 30, screen.midY - window.frame.height / 2) + CGFloat(step * 30))
  SLSMoveWindow(connection, window.id, &origin)
}

// MARK: The keeper, one background process that holds the display and knows which apps are the agents'

final class Keeper: NSObject {
  private var agents: Set<pid_t> = []
  /// Apps that an agent gave to the owner. Only these can be taken back.
  private var given: Set<pid_t> = []
  /// Apps that may not come to the front yet, and until when.
  private var starting: [pid_t: Date] = [:]
  private var ownerApp = FrontProcess()
  private var lastUse = Date()
  private var display: CGVirtualDisplay?
  /// A place that macOS did not accept. Asking again and again would make the real screen flicker.
  private var refusedArea: CGRect?
  private let afterwards = Pipe()

  override init() {
    super.init()
    let helper = Process()
    helper.executableURL = Bundle.main.executableURL
    helper.arguments = ["afterwards"]
    helper.standardInput = afterwards
    do { try helper.run() } catch { fail("cannot start the helper: \(error.localizedDescription)") }
    // The guard starts before the display and ends with the same process, so the display never exists without it.
    let pointerGuard = Thread { guardPointer() }
    pointerGuard.qualityOfService = .userInteractive
    pointerGuard.start()
    addDisplay()
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(self, selector: #selector(appStarted), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
    center.addObserver(self, selector: #selector(frontChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in self.look() }
  }

  private func addDisplay() {
    let hidden = hiddenWindows()
    Thread { keepHidden(hidden) }.start()
    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.setDispatchQueue(.main)
    descriptor.name = "AI 작업 화면"
    (descriptor.maxPixelsWide, descriptor.maxPixelsHigh) = size
    descriptor.sizeInMillimeters = CGSize(width: 677, height: 381)
    (descriptor.vendorID, descriptor.productID, descriptor.serialNum) = (vendor, 1, 1)
    descriptor.redPrimary = CGPoint(x: 0.6797, y: 0.3203)
    descriptor.greenPrimary = CGPoint(x: 0.2559, y: 0.6983)
    descriptor.bluePrimary = CGPoint(x: 0.1494, y: 0.0557)
    descriptor.whitePoint = CGPoint(x: 0.3125, y: 0.3291)
    guard let display = CGVirtualDisplay(descriptor: descriptor) else { fail("macOS refused to create the display") }
    aiDisplay = display.displayID
    let settings = CGVirtualDisplaySettings()
    settings.modes = [CGVirtualDisplayMode(width: size.width, height: size.height, refreshRate: 60)]
    guard display.apply(settings) else { fail("macOS refused to create the display") }
    self.display = display
    let end = Date() + 5
    while desktop(of: display.displayID) == nil {
      if end < Date() { fail("the AI display got no desktop. System Settings > Desktop & Dock > \"Displays have separate Spaces\" must be on.") }
      usleep(5000)
    }
    place()
  }

  /// Keeps the display in its place when the real displays change. Without a real display it goes off.
  private func place() {
    guard let display else { return }
    guard let area = aiArea() else { removeDisplay() }
    if CGDisplayBounds(display.displayID).origin == area.origin || area == refusedArea { return }
    var change: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&change)
    CGConfigureDisplayOrigin(change, display.displayID, Int32(area.minX), Int32(area.minY))
    CGCompleteDisplayConfiguration(change, .forAppOnly)
    refusedArea = CGDisplayBounds(display.displayID).origin == area.origin ? nil : area
  }

  func removeDisplay() -> Never {
    let hidden = hiddenWindows()
    Thread { keepHidden(hidden) }.start()
    display = nil
    for _ in 0..<200 where displays().count > realDisplays().count { usleep(10_000) }
    exit(0)
  }

  /// Answers a command. An empty answer means it is done.
  func answer(_ request: [String]) -> String {
    let pid = request.count > 1 ? pid_t(request[1]) ?? 0 : 0
    switch request[0] {
    case "claim": claim(pid)
    case "take" where given.contains(pid): claim(pid)
    case "show" where agents.contains(pid) || given.contains(pid):
      giveToOwner(pid)
      // The window is in front now, but the keyboard stays with the owner's app, so what the owner types cannot answer it.
      BringToFront(ownerApp, 0, false)
    case "take", "show": return "\(pid) is not an app that an agent opened"
    case "list": return agents.sorted().map(String.init).joined(separator: " ")
    case "off": DispatchQueue.main.async { self.removeDisplay() }
    default: break
    }
    return ""
  }

  private func claim(_ pid: pid_t) {
    guard let display, let desktop = desktop(of: display.displayID) else { return }
    afterwards.fileHandleForWriting.write(Data("\(pid)\n".utf8))
    agents.insert(pid)
    given.remove(pid)
    SLSProcessAssignToSpace(connection, pid, desktop)
    // Chromium apps bring themselves to the front when they start. macOS refuses that to an app that is not ready yet,
    // once the owner has used the Mac after the app was started. So these two items say: not ready, started long ago.
    SetRecord(pid, _kLSLaunchEventRecordTimeKey, 1 as CFNumber)
    SetRecord(pid, _kLSApplicationHasSignalledItIsReadyKey, kCFBooleanFalse)
    starting[pid] = Date() + 30
  }

  private func isAgents(_ pid: pid_t) -> Bool { agents.contains(responsibility_get_pid_responsible_for_pid(pid)) }

  private func giveToOwner(_ pid: pid_t) {
    guard let display, let ownerDesktop = desktop(of: CGMainDisplayID()) else { return }
    agents.remove(pid)
    given.insert(pid)
    starting[pid] = nil
    let screen = CGDisplayBounds(CGMainDisplayID()), area = CGDisplayBounds(display.displayID)
    let mine = windows(.optionAll).filter { $0.pid == pid && area.intersects($0.frame) }
    SLSProcessAssignToSpace(connection, pid, ownerDesktop)
    for (n, window) in mine.enumerated() { move(window, toMiddleOf: screen, step: n) }
    releaseApp(pid)
    BringToFront(pid, mine.first?.id ?? 0, true)
  }

  @objc private func appStarted(_ note: Notification) {
    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
    if isAgents(app.processIdentifier) { claim(app.processIdentifier) }
  }

  /// Only the owner may bring an agents' app to the front, and that makes it the owner's. Otherwise the owner's app gets the front back.
  @objc private func frontChanged() {
    let front = FrontProcess()
    if !isAgents(front) { ownerApp = front } else if ownerActed() { giveToOwner(front) } else { BringToFront(ownerApp, 0, false) }
  }

  /// A click by hand within the last second, or the Command or Return key. Agents' clicks and keys do not count: they never pass the hardware.
  private func ownerActed() -> Bool {
    let clicks: [CGEventType] = [.leftMouseDown, .leftMouseUp]
    return clicks.contains { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < 1 } || ownerKey.timeIntervalSinceNow > -1
  }

  private func look() {
    place()
    agents = agents.filter { kill($0, 0) == 0 }
    for pid in agents {
      // An app that wants attention makes its Dock icon jump on the owner's screen until somebody answers it.
      SetRecord(pid, _kLSApplicationDesiresAttentionKey, kCFBooleanFalse)
      if let end = starting[pid], end < Date() {
        starting[pid] = nil
        SetRecord(pid, _kLSApplicationHasSignalledItIsReadyKey, kCFBooleanTrue)
      }
    }
    let area = CGDisplayBounds(display!.displayID)
    for window in windows(.optionOnScreenOnly) where area.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) {
      // Layers below 20 are ordinary windows and permission prompts, 1000 is the password window. The rest is the display's own menu bar and Dock.
      let ordinary = (0..<20).contains(window.layer) || window.layer == 1000
      if ordinary && !isAgents(window.pid) { move(window, toMiddleOf: CGDisplayBounds(CGMainDisplayID()), step: 0) }
    }
    if !agents.isEmpty { lastUse = Date() } else if lastUse.timeIntervalSinceNow < -3600 { removeDisplay() }
  }
}

/// Lets an app open its windows and come to the front like any other app.
func releaseApp(_ pid: pid_t) {
  SLSProcessAssignToSpace(connection, pid, 0)
  SetRecord(pid, _kLSApplicationHasSignalledItIsReadyKey, kCFBooleanTrue)
}

private var ownerKey = Date.distantPast

/// Sends the pointer back from the AI display. It has its own thread, so nothing else in the keeper can hold it up.
func guardPointer() {
  let anyInput = CGEventType(rawValue: ~0)!, command: CGKeyCode = 55, enter: CGKeyCode = 36
  while true {
    if let aiDisplay, let pointer = CGEvent(source: nil)?.location, CGDisplayBounds(aiDisplay).contains(pointer), let real = neighbor() {
      CGWarpMouseCursorPosition(CGPoint(x: min(max(pointer.x, real.minX), real.maxX - 1), y: min(max(pointer.y, real.minY), real.maxY - 1)))
      CGAssociateMouseAndMouseCursorPosition(1)
    }
    if [command, enter].contains(where: { CGEventSource.keyState(.hidSystemState, key: $0) }) { ownerKey = Date() }
    usleep(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 1 ? 3000 : 30_000)
  }
}

// MARK: Talking to the keeper

private var keeper: Keeper!

func keep() -> Never {
  let answer: CFMessagePortCallBack = { _, _, data, _ in
    let request = try? JSONDecoder().decode([String].self, from: data! as Data)
    return Unmanaged.passRetained(Data(keeper.answer(request ?? ["list"]).utf8) as CFData)
  }
  // The name exists once per login session, so there is never a second keeper.
  guard let port = CFMessagePortCreateLocal(nil, service, answer, nil, nil) else { exit(0) }
  NSApplication.shared.setActivationPolicy(.prohibited)
  keeper = Keeper()
  CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, port, 0), .commonModes)
  signal(SIGTERM, SIG_IGN)
  let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
  stop.setEventHandler { keeper.removeDisplay() }
  stop.resume()
  NSApplication.shared.run()
  exit(0)
}

func ask(_ request: [String]) -> String? {
  guard let port = CFMessagePortCreateRemote(nil, service), let data = try? JSONEncoder().encode(request) else { return nil }
  var reply: Unmanaged<CFData>?
  let result = CFMessagePortSendRequest(port, 0, data as CFData, 10, 10, CFRunLoopMode.defaultMode.rawValue, &reply)
  guard result == kCFMessagePortSuccess, let reply else { return nil }
  return String(decoding: reply.takeRetainedValue() as Data, as: UTF8.self)
}

func turnOn() {
  if ask(["list"]) != nil { return }
  let path = Bundle.main.executablePath!
  var attributes: posix_spawnattr_t?, files: posix_spawn_file_actions_t?, pid: pid_t = 0
  posix_spawnattr_init(&attributes)
  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
  posix_spawn_file_actions_init(&files)
  posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
  posix_spawn_file_actions_addopen(&files, 1, path + ".log", O_WRONLY | O_CREAT | O_TRUNC, 0o600)
  posix_spawn_file_actions_adddup2(&files, 1, 2)
  let words: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("keep"), nil]
  guard posix_spawn(&pid, path, &files, &attributes, words, environ) == 0 else { fail("cannot start") }
  for _ in 0..<100 {
    if ask(["list"]) != nil { return }
    usleep(100_000)
  }
  fail("the AI display did not start, see \(path).log")
}

// MARK: Commands

func findApp(_ name: String) -> URL? {
  if name.contains("/") { return URL(fileURLWithPath: name) }
  let file = name.hasSuffix(".app") ? name : name + ".app"
  let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
  return folders.map { "\($0)/\(file)" }.first(where: FileManager.default.fileExists).map(URL.init(fileURLWithPath:))
}

/// Chromium and Electron apps hand everything over to the copy that is already open for the same user-data folder. They all carry this text table.
func runsOnlyOnce(_ app: URL) -> Bool {
  var found = glob_t()
  defer { globfree(&found) }
  return glob(app.path + "/Contents/Frameworks/*.framework/Versions/*/Resources/icudtl.dat", 0, nil, &found) == 0
    || Bundle(url: app)?.object(forInfoDictionaryKey: "LSMultipleInstancesProhibited") as? Bool == true
}

func open(_ arguments: [String]) {
  var app: URL?, items: [URL] = [], extra: [String] = [], rest = arguments[...]
  while let word = rest.popFirst() {
    switch word {
    case "-a", "-b":
      guard let name = rest.popFirst() else { fail(usage) }
      app = word == "-a" ? findApp(name) : NSWorkspace.shared.urlForApplication(withBundleIdentifier: name)
      if app == nil { fail("there is no app \(name)") }
    case "-g", "-n", "-j", "-F": break
    case "--args":
      extra = Array(rest)
      rest = []
    case _ where word.hasPrefix("-"): fail("open does not know \(word)\n\(usage)")
    case _ where word.contains("://"): items.append(URL(string: word) ?? URL(fileURLWithPath: word))
    default:
      guard FileManager.default.fileExists(atPath: word) else { fail("there is no file \(word)") }
      items.append(URL(fileURLWithPath: word))
    }
  }
  if app == nil, let first = items.first, first.pathExtension == "app" { app = items.removeFirst() }
  if app == nil, let first = items.first { app = NSWorkspace.shared.urlForApplication(toOpen: first) }
  guard let app else { fail(usage) }
  let name = app.deletingPathExtension().lastPathComponent, id = Bundle(url: app)?.bundleIdentifier ?? ""
  // Tests set this to the only apps they may start, so a mistake in a test cannot start an app of the owner.
  if let allowed = ProcessInfo.processInfo.environment["AI_DISPLAY_TEST_APPS"], !allowed.split(separator: ":").contains(Substring(app.path)) {
    fail("a test may not start \(app.path)")
  }
  if id == "com.apple.finder" { fail("the Finder and its windows belong to the owner. Use the shell for folders.") }
  if !extra.isEmpty && InSandbox() { fail("macOS drops --args when the caller runs in a sandbox") }
  if runsOnlyOnce(app) && !extra.contains(where: { $0.hasPrefix("--user-data-dir=") })
    && !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
  {
    fail("\(name) is already open and runs only once, so this would open in the owner's copy. Use ego-browser for web pages and the shell for files, or get a copy of your own with: --args --user-data-dir=<empty folder>")
  }
  turnOn()

  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = false
  configuration.addsToRecentItems = false
  configuration.createsNewApplicationInstance = true
  configuration.arguments = extra
  // The app starts stopped and goes on only when its windows are bound to the AI display.
  configuration._setAdditionalLSOpenOptions([_kLSOpenOptionStopProcessKey!: true, _kLSOpenOptionLaunchWithoutRestoringStateKey!: true])
  let opened = { (running: NSRunningApplication?, error: Error?) in
    guard let running else { fail(error?.localizedDescription ?? "\(app.path) did not start") }
    let pid = running.processIdentifier
    _ = ask(["claim", "\(pid)"])
    kill(pid, SIGCONT)
    report(pid, name: name)
  }
  if items.isEmpty {
    NSWorkspace.shared.openApplication(at: app, configuration: configuration, completionHandler: opened)
  } else {
    NSWorkspace.shared.open(items, withApplicationAt: app, configuration: configuration, completionHandler: opened)
  }
  RunLoop.main.run()
}

func report(_ pid: pid_t, name: String) -> Never {
  for _ in 0..<200 {
    let mine = windows(.optionOnScreenOnly).filter { $0.pid == pid && $0.layer >= 0 }
    if !mine.isEmpty {
      printApp(pid, name, mine)
      print("Use it with: orca computer get-app-state --app pid:\(pid) --json")
      print("The owner cannot see it. To give it to the owner: ai-display show \(pid). When you are done: kill \(pid)")
      exit(0)
    }
    if kill(pid, 0) != 0 { fail("\(name) closed again without a window") }
    usleep(50_000)
  }
  print("pid \(pid) \(name) is running but shows no window after 10 s")
  exit(0)
}

func printApp(_ pid: pid_t, _ name: String, _ windows: [Window]) {
  print("pid \(pid) \(name)")
  for window in windows { print("  window \(window.id) \"\(window.title)\" \(Int(window.frame.width))x\(Int(window.frame.height))") }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "open": open(Array(arguments.dropFirst()))
case "show", "take":
  guard arguments.count == 2, let pid = pid_t(arguments[1]), kill(pid, 0) == 0 else { fail(usage) }
  guard let problem = ask(arguments) else { fail("the AI display is off") }
  if !problem.isEmpty { fail(problem) }
case "list":
  guard let apps = ask(["list"]) else {
    print("off")
    break
  }
  let all = windows(.optionOnScreenOnly).filter { $0.layer >= 0 }
  for pid in apps.split(separator: " ").compactMap({ pid_t($0) }) {
    printApp(pid, NSRunningApplication(processIdentifier: pid)?.localizedName ?? "", all.filter { $0.pid == pid })
  }
case "off": _ = ask(["off"])
case "keep": keep()
case "afterwards":
  // Runs beside the keeper and gets the process id of every app it binds. The end of that list means the keeper is gone, however it ended.
  var apps: [pid_t] = []
  while let line = readLine() { apps.append(pid_t(line)!) }
  let hidden = hiddenWindows()
  for app in apps { releaseApp(app) }
  keepHidden(hidden)
default: print(usage)
}
