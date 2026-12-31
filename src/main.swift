// A second monitor that only AI agents use, so the windows they open stay off the owner's screen.
//
// One rule decides where a window belongs. An app that an agent opened is the agent's until the owner takes it,
// and its windows live on the AI display. Every other window lives on the real display.
import Cocoa
import os

let usage = """
  ai-display open [-a app | -b bundle-id] [file ...] [--args ...]   open an app, like the Mac's own `open`
  ai-display show <pid>     give the app to the owner: its windows go to the real display
  ai-display take <pid>     take it back: its windows go to the AI display again
  ai-display close <pid>    end the app, unless the owner has it
  ai-display browser        get ego lite ready for ego-browser, without a window
  ai-display show browser   put ego lite on the owner's screen, after task.handOff()
  ai-display list           the apps of agents and their windows
  ai-display off            remove the AI display; open windows go to the real display
  """

let connection = CGSMainConnectionID()
let vendor: UInt32 = 0xA1D1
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

func isOn() -> Bool { displays().count > realDisplays().count }

/// The desktop (space) that a display shows now, or its first one while a full screen app covers it.
func desktop(of display: CGDirectDisplayID) -> UInt64? {
  guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
  let name = CFUUIDCreateString(nil, uuid) as String
  let all = CGSCopyManagedDisplaySpaces(connection).takeRetainedValue() as? [[String: Any]] ?? []
  guard let mine = all.first(where: { $0["Display Identifier"] as? String == name }) else { return nil }
  let spaces = [mine["Current Space"] as? [String: Any] ?? [:]] + (mine["Spaces"] as? [[String: Any]] ?? [])
  return spaces.first { $0["type"] as? Int == 0 }?["id64"] as? UInt64
}

func desktops(of window: CGWindowID) -> [UInt64] { CGSCopySpacesForWindows(connection, 7, [window] as CFArray)?.takeRetainedValue() as? [UInt64] ?? [] }

struct Window {
  let id: CGWindowID, pid: pid_t, app: String, title: String, layer: Int, frame: CGRect, isTransparent: Bool
  /// A window of an app or a permission prompt. The menu bar, the Dock and open menus have higher layers.
  var isOrdinary: Bool { (0..<20).contains(layer) }
  var middle: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
  var isOnRealDisplay: Bool { realDisplays().contains { CGDisplayBounds($0).contains(middle) } }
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
      layer: info[kCGWindowLayer as String] as? Int ?? 0, frame: frame, isTransparent: info[kCGWindowAlpha as String] as? Double == 0)
  }
}

/// The running copies of an app. In the moment when some program ends, macOS can answer that there are none, so this asks a second time.
func copies(of id: String) -> [NSRunningApplication] {
  let found = NSRunningApplication.runningApplications(withBundleIdentifier: id)
  if !found.isEmpty { return found }
  usleep(20_000)
  return NSRunningApplication.runningApplications(withBundleIdentifier: id)
}

/// Whether a window of this app is in front of all others on the owner's screens.
func isOnTop(_ app: pid_t) -> Bool {
  windows(.optionOnScreenOnly).first { $0.isOnRealDisplay && ($0.layer == 0 || $0.pid == app && $0.isOrdinary) }?.pid == app
}

/// Gives the front and the keyboard to the window of this app that the owner works in. The order of the windows stays as it is.
func giveFront(to app: pid_t) {
  let window = windows(.optionOnScreenOnly).first { $0.pid == app && $0.layer == 0 }
  BringToFront(app, window?.id ?? 0)
}

func isInView(_ app: pid_t) -> Bool {
  windows(.optionOnScreenOnly).contains { $0.pid == app && $0.isOrdinary && $0.isOnRealDisplay }
}

/// Puts the windows of an app on top of the owner's screen, and leaves the keyboard in the app where the owner works. Answers what went wrong.
/// The windows come on top only while the app has the front. They can go behind again some milliseconds later, so they have to stay there for a moment.
func putOnTop(_ app: pid_t, returnTo ownerApp: pid_t) -> String {
  // When its windows are on another desktop, macOS goes there. The app where the owner worked is out of sight then, so the keyboard stays with the windows.
  let isElsewhere = !isInView(app)
  for _ in 0..<3 {
    BringToFront(app, 0)
    let end = Date() + (isElsewhere ? 2 : 0.5), calm = isElsewhere ? 0.5 : 0.03
    var lastBehind = Date()
    while Date() < end && lastBehind.timeIntervalSinceNow > -calm {
      if !isOnTop(app) { lastBehind = Date() }
      usleep(1000)
    }
    if !isElsewhere {
      giveFront(to: ownerApp)
      usleep(50_000)
    }
    if isOnTop(app) { return "" }
  }
  return "macOS did not put its window on top of the owner's screen. Ask the owner to click its icon in the Dock"
}

/// Set before the AI display goes on, so `guardPointer` knows it from its first moment.
private var aiDisplay: CGDirectDisplayID?

/// The real display that the AI display touches: the leftmost one.
func neighbor() -> CGRect? { realDisplays().map(CGDisplayBounds).min { ($0.minX, -$0.maxY) < ($1.minX, -$1.maxY) } }

/// Whether a window is open, also on a desktop that no display shows now. A program can keep a window that it closed.
func isOpen(_ window: CGWindowID) -> Bool {
  var open = false
  return SLSWindowIsOrderedIn(connection, window, &open) == .success && open
}

/// Programs hide windows outside every display, for example browsers that test web pages. When a display comes or goes, their own programs
/// bring these windows onto the owner's screen, and no other program can put them back. Transparent ones do not count: an app in full screen keeps its
/// title bar there.
func hiddenWindows() -> [Window] {
  let areas = displays().map(CGDisplayBounds)
  return windows(.optionAll).filter { window in
    window.isOrdinary && !window.isTransparent && !areas.contains { $0.intersects(window.frame) } && isOpen(window.id)
  }
}

func hiddenWarning() -> String {
  let names = Set(hiddenWindows().map(\.app)).sorted().joined(separator: ", ")
  return "\(names.isEmpty ? "Another program" : names) hides windows outside the screens now, and they would come onto the owner's screen when the AI display comes or goes."
}

// MARK: The apps that agents opened

enum Holder: String, Codable {
  /// An agent has it: its windows live on the AI display.
  case agent
  /// An agent has it, but its windows came onto the owner's screen when the AI display went off, and the owner has not used it since.
  case exposed
  /// An agent showed it to the owner, or the owner took or used it.
  case owner
}

/// The start time tells the app from a later one with the same process id.
struct OpenedApp: Codable, Equatable {
  let start: UInt64
  var holder: Holder
}

/// The start in microseconds since 1970, and whether the process is stopped. Nil when it is gone.
func process(_ pid: pid_t) -> (start: UInt64, isStopped: Bool)? {
  var info = proc_bsdinfo()
  let size = Int32(MemoryLayout<proc_bsdinfo>.size)
  guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
  return (info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec, info.pbi_status == UInt32(SSTOP))
}

/// Who has which app, for the time when the AI display is off.
struct Record: Codable {
  let apps: [pid_t: OpenedApp]
  /// The helper that watches the apps after the keeper ended, and its start time.
  let watcher: pid_t, watcherStart: UInt64

  static let file = URL(fileURLWithPath: Bundle.main.executablePath! + ".apps")

  static func read() -> Record? { try? JSONDecoder().decode(Record.self, from: Data(contentsOf: file)) }

  static func write(_ apps: [pid_t: OpenedApp], watcher: pid_t) -> Bool {
    let record = Record(apps: apps, watcher: watcher, watcherStart: process(watcher)?.start ?? 0)
    return (try? JSONEncoder().encode(record).write(to: file, options: .atomic)) != nil
  }
}

/// The apps that are still open. When the helper is gone, nobody saw whether the owner used them, so they count as the owner's.
func savedApps() -> [pid_t: OpenedApp] {
  guard let record = Record.read() else { return [:] }
  let isWatched = process(record.watcher)?.start == record.watcherStart
  return record.apps.filter { process($0.key)?.start == $0.value.start }
    .mapValues { OpenedApp(start: $0.start, holder: $0.holder == .owner || !isWatched ? .owner : .exposed) }
}

/// An app that came onto the owner's screen is theirs from the moment they use it. No agent may end it then.
func giveUsedAppsToOwner(in apps: inout [pid_t: OpenedApp]) {
  let front = app(of: FrontProcess())
  for (pid, one) in apps where one.holder == .exposed && app(of: pid) == front { apps[pid]?.holder = .owner }
}

/// Lets go of apps that the AI display held.
func letGo(of apps: [pid_t: OpenedApp]) {
  for pid in apps.keys {
    SLSProcessAssignToSpace(connection, pid, 0)
    allowFront(pid, true)
  }
}

func openedApps() -> [pid_t: OpenedApp] {
  guard let reply = ask(["list"]) else { return savedApps() }
  return (try? JSONDecoder().decode([pid_t: OpenedApp].self, from: Data(reply.utf8))) ?? [:]
}

/// Those that the owner does not have. What is in front now is theirs, also when nobody has written that down yet.
func agentsApps() -> [pid_t: OpenedApp] { openedApps().filter { $0.value.holder == .agent || $0.value.holder == .exposed && FrontProcess() != $0.key } }

// MARK: The keeper, one background process that holds the display and knows which apps are the agents'.
// When it ends, in whatever way, macOS removes the display, and its helper `afterwards` does the rest.

final class Keeper: NSObject {
  private var apps = savedApps() {
    didSet { if apps != oldValue { isSaved = Record.write(apps, watcher: helper.processIdentifier) } }
  }
  private var isSaved = true
  private var agents: [pid_t] { apps.filter { $0.value.holder == .agent }.map(\.key) }
  /// Agents' apps that came to the front although they are kept from it.
  private var tookFront: Set<pid_t> = []
  private var ownerApp = FrontProcess()
  /// When the owner last pressed something that can bring an app to the front.
  private var ownerAsked = Date.distantPast
  private var lastUse = Date()
  private var display: CGVirtualDisplay?
  private var lastRounds = 0, looksWithoutGuard = 0
  /// A place that macOS did not accept. Asking again and again would make the real screen flicker.
  private var refusedPlace: CGPoint?
  private var offAsked = false, lastHidden = Date()
  /// Its input ends with this process.
  private let helper = Process(), life = Pipe()

  override init() {
    super.init()
    helper.executableURL = Bundle.main.executableURL
    helper.arguments = ["afterwards"]
    helper.standardInput = life
    do { try helper.run() } catch { fail("cannot start the helper: \(error.localizedDescription)") }
    letGo(of: apps)
    // From here on the helper of the keeper before knows that it is not needed any more.
    if !Record.write(apps, watcher: helper.processIdentifier) { fail("cannot write \(Record.file.path)") }
    // The guards start before the display and end with the same process, so the display never exists without them.
    for work in [guardPointer, guardFront] {
      let thread = Thread(block: work)
      thread.qualityOfService = .userInteractive
      thread.start()
    }
    addDisplay()
    tryCalls()
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(self, selector: #selector(appStarted), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
    center.addObserver(self, selector: #selector(frontChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    // Alone, the AI display would become the main display and could keep a closed Mac awake. So it goes off when the Mac goes to sleep, and `place`
    // turns it off when the last real display goes away.
    center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in exit(0) }
    CGDisplayRegisterReconfigurationCallback({ _, change, _ in if !change.contains(.beginConfigurationFlag) { keeper?.place() } }, nil)
    // `ai-display open` always starts a new copy. So whoever opens something in a copy that runs is the owner, or wants to show it to them.
    guard OnOpenInRunningApp({ pid in if self.isAgents(pid) { self.ownerTakes(pid) } }) else { fail("this macOS no longer tells which files the owner opens. See README.md.") }
    Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in self.look() }
  }

  /// Whether no program has hidden a window for a second. A browser that runs one test after the other hides the next window sooner than that.
  private func nothingIsHidden() -> Bool {
    if !hiddenWindows().isEmpty { lastHidden = Date() }
    return lastHidden.timeIntervalSinceNow < -1
  }

  private func addDisplay() {
    if neighbor() == nil || CGDisplayIsAsleep(CGMainDisplayID()) != 0 { fail("the owner's screen is off, and macOS adds no display then. Try again when it is on.") }
    let patience = Date() + 60
    while !nothingIsHidden() || !ownerPauses() {
      giveUsedAppsToOwner(in: &apps)
      if patience < Date() { fail("\(nothingIsHidden() ? ownerIsBusy : hiddenWarning()) Try again later.") }
      usleep(50_000)
    }
    // The same size as the owner's screen, so that every window fits on both. macOS remembers the settings of a display by its serial number.
    let size = CGDisplayBounds(CGMainDisplayID()).size, (width, height) = (UInt32(size.width), UInt32(size.height)), millimeters = 25.4 / 96
    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.setDispatchQueue(.main)
    descriptor.name = Locale.preferredLanguages.first?.split(separator: "-").first == "ko" ? "AI 작업 화면" : "AI Display"
    (descriptor.maxPixelsWide, descriptor.maxPixelsHigh) = (width, height)
    descriptor.sizeInMillimeters = CGSize(width: size.width * millimeters, height: size.height * millimeters)
    (descriptor.vendorID, descriptor.productID, descriptor.serialNum) = (vendor, 1, width << 16 | height)
    descriptor.redPrimary = CGPoint(x: 0.6797, y: 0.3203)
    descriptor.greenPrimary = CGPoint(x: 0.2559, y: 0.6983)
    descriptor.bluePrimary = CGPoint(x: 0.1494, y: 0.0557)
    descriptor.whitePoint = CGPoint(x: 0.3125, y: 0.3291)
    guard let display = CGVirtualDisplay(descriptor: descriptor) else { fail("macOS refused to create the display") }
    aiDisplay = display.displayID
    let settings = CGVirtualDisplaySettings()
    settings.modes = [CGVirtualDisplayMode(width: width, height: height, refreshRate: 60)]
    guard display.apply(settings) else { fail("macOS refused to create the display") }
    self.display = display
    let end = Date() + 5
    while desktop(of: display.displayID) == nil {
      if end < Date() { fail("the AI display got no desktop. System Settings > Desktop & Dock > \"Displays have separate Spaces\" must be on.") }
      usleep(5000)
    }
    place()
  }

  /// Tries the calls that Apple does not publish on this process and a transparent window of its own. A macOS update can take away what a call does,
  /// and then the next window of an agent would open on the owner's screen.
  private func tryCalls() {
    func require(_ works: Bool, _ what: String) { if !works { fail("this macOS no longer \(what), so nothing was opened. See README.md.") } }
    guard let display, let aiDesktop = desktop(of: display.displayID), let ownerDesktop = desktop(of: CGMainDisplayID()) else { fail("a display has no desktop") }
    require(CGEvent(source: nil) != nil, "tells where the pointer is")

    let me = getpid()
    NSApplication.shared.setActivationPolicy(.accessory)
    keepFromFront(me)
    BringToFront(me, 0)
    usleep(30_000)
    let kept = FrontProcess() != me
    if !kept { giveFront(to: ownerApp) }
    require(kept, "keeps an app from the front")

    SLSProcessAssignToSpace(connection, me, aiDesktop)
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 50, height: 50), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.orderFrontRegardless()
    let id = CGWindowID(window.windowNumber)
    func soon(_ works: () -> Bool) -> Bool {
      for _ in 0..<400 {
        if works() { return true }
        RunLoop.main.run(until: Date() + 0.001)
        usleep(5000)
      }
      return false
    }
    require(soon { isOpen(id) && desktops(of: id) == [aiDesktop] }, "opens the windows of an app on the AI display")
    moveApp(me, to: ownerDesktop)
    require(soon { desktops(of: id) == [ownerDesktop] }, "moves a window to the owner's screen")
    window.close()
    NSApplication.shared.setActivationPolicy(.prohibited)
  }

  /// Keeps the display in its place when the real displays change. Without a real display it goes off.
  /// It touches only the bottom left corner of its neighbor. macOS allows no gap between displays, and this is the one corner where macOS puts nothing to click.
  func place() {
    guard let display else { return }
    guard let real = neighbor() else { exit(0) }
    let now = CGDisplayBounds(display.displayID), place = CGPoint(x: real.minX - now.width, y: real.maxY)
    if now.origin == place || place == refusedPlace { return }
    var change: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&change)
    CGConfigureDisplayOrigin(change, display.displayID, Int32(place.x), Int32(place.y))
    // Until the owner logs out, so that the next AI display comes up in this place at once, and this one stays in it until it is gone.
    CGCompleteDisplayConfiguration(change, .forSession)
    refusedPlace = CGDisplayBounds(display.displayID).origin == place ? nil : place
  }

  private func turnOff() { (offAsked, lastHidden) = (true, Date()) }

  /// Answers a command. An empty answer means it is done.
  func answer(_ request: [String]) -> String {
    let pid = request.count > 1 ? pid_t(request[1]) ?? 0 : 0
    switch request[0] {
    case "claim": return claim(pid, isStarting: true)
    case "take":
      let problem = claim(pid, isStarting: false)
      if FrontProcess() == pid { giveFront(to: nextOwnersApp()) }
      return problem
    case "check": return problem(of: pid)
    case "show":
      giveToOwner(pid)
      return putOnTop(pid, returnTo: ownerApp)
    case "list": return String(decoding: try! JSONEncoder().encode(apps), as: UTF8.self)
    case "on": (offAsked, lastUse) = (false, Date())
    case "off": turnOff()
    default: break
    }
    return ""
  }

  /// Binds an app to the AI display and keeps it from the front. Answers what went wrong, like `answer`.
  private func claim(_ pid: pid_t, isStarting: Bool) -> String {
    guard let display, let desktop = desktop(of: display.displayID) else { return "the AI display has no desktop" }
    guard let start = process(pid)?.start else { return "it is not running" }
    apps[pid] = OpenedApp(start: start, holder: .agent)
    if !isSaved { return "cannot write \(Record.file.path)" }
    tookFront.remove(pid)
    if isStarting { starting.withLock { $0[pid] = .distantFuture } }
    if SLSProcessAssignToSpace(connection, pid, desktop) != .success { return "macOS did not bind it to the AI display" }
    return keepFromFront(pid) ? "" : "macOS did not keep it from the front"
  }

  /// What went wrong with an app that an agent opened and the owner did not take.
  private func problem(of pid: pid_t) -> String {
    if apps[pid]?.holder != .agent { return "" }
    if tookFront.contains(pid) { return "it came to the front by itself" }
    let isOnRealDisplay = windows(.optionOnScreenOnly).contains { $0.pid == pid && $0.isOrdinary && $0.isOnRealDisplay }
    return isOnRealDisplay ? "its window opened on the owner's screen" : ""
  }

  /// The owner clicked, or pressed Command or Return. In the Dock, the app switcher, Spotlight and the Finder that can ask for an app,
  /// so for a second the agents' apps may come to the front.
  func ownerPressed() {
    let places = ["com.apple.dock", "com.apple.Spotlight"].flatMap(copies).map(\.processIdentifier)
    let inFinder = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    guard inFinder || windows(.optionOnScreenOnly).contains(where: { places.contains($0.pid) }) else { return }
    ownerAsked = Date()
    for pid in agents { allowFront(pid, true) }
  }

  /// The app that the owner sees in front when no app of an agent is there.
  private func nextOwnersApp() -> pid_t {
    let next = windows(.optionOnScreenOnly).first { $0.layer == 0 && $0.isOnRealDisplay && apps[app(of: $0.pid)]?.holder ?? .owner == .owner }
    return next?.pid ?? copies(of: "com.apple.finder").first?.processIdentifier ?? ownerApp
  }

  private func isAgents(_ pid: pid_t) -> Bool { apps[app(of: pid)]?.holder == .agent }

  private func giveToOwner(_ front: pid_t) {
    guard let ownerDesktop = desktop(of: CGMainDisplayID()) else { return }
    for (pid, one) in apps where one.holder != .owner && app(of: pid) == app(of: front) {
      apps[pid]?.holder = .owner
      starting.withLock { $0[pid] = nil }
      moveApp(pid, to: ownerDesktop)
      allowFront(pid, true)
    }
  }

  @objc private func appStarted(_ note: Notification) {
    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
    if isAgents(app.processIdentifier) { _ = claim(app.processIdentifier, isStarting: true) }
  }

  private func ownerTakes(_ app: pid_t) {
    giveToOwner(app)
    BringToFront(app, 0)
  }

  /// An agents' app came to the front. If the owner asked for it, it is theirs now. If it did that by itself, the owner's app gets the front back.
  @objc private func frontChanged() {
    let front = FrontProcess()
    if !isAgents(front) {
      ownerApp = front
      return
    }
    if ownerAsked.timeIntervalSinceNow > -1 {
      ownerTakes(front)
    } else {
      giveFront(to: ownerApp)
      tookFront.insert(app(of: front))
    }
  }

  /// Moves windows that are on the wrong display: one of the owner's that opened on the AI display, and one of an agent that its app put on a real display.
  private func putBackWindows() {
    guard let display, let aiDesktop = desktop(of: display.displayID), let ownerDesktop = desktop(of: CGMainDisplayID()) else { return }
    let area = CGDisplayBounds(display.displayID), passwordLayer = 1000
    for window in windows(.optionOnScreenOnly) where window.isOrdinary || window.layer == passwordLayer {
      if area.contains(window.middle) && !isAgents(window.pid) {
        if !moveAlone(window, from: area, to: ownerDesktop) { moveApp(window.pid, to: ownerDesktop) }
      } else if window.isOnRealDisplay && apps[window.pid]?.holder == .agent {
        // macOS moves windows only when the desktop of their app changes.
        SLSProcessAssignToSpace(connection, window.pid, 0)
        SLSProcessAssignToSpace(connection, window.pid, aiDesktop)
      }
    }
  }

  /// Moves one window to the same place on the owner's main display. The other windows of its app stay on their desktops, which `moveApp` cannot do.
  /// It needs the permission for Accessibility. The keeper has it when the app has it that started the keeper, for example Orca.
  private func moveAlone(_ window: Window, from area: CGRect, to desktop: UInt64) -> Bool {
    guard AXIsProcessTrusted() else { return false }
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
    var all: CFTypeRef?, id: CGWindowID = 0
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(window.pid), kAXWindowsAttribute as CFString, &all)
    guard let mine = (all as? [AXUIElement])?.first(where: { _AXUIElementGetWindow($0, &id) == .success && id == window.id }) else { return false }
    let real = CGDisplayBounds(CGMainDisplayID())
    var place = CGPoint(x: window.frame.minX - area.minX + real.minX, y: window.frame.minY - area.minY + real.minY)
    AXUIElementSetAttributeValue(mine, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &place)!)
    for _ in 0..<20 {
      if desktops(of: window.id) == [desktop] { return true }
      usleep(5000)
    }
    return false
  }

  private func look() {
    let rounds = guardRounds.withLock { $0 }
    looksWithoutGuard = rounds == lastRounds ? looksWithoutGuard + 1 : 0
    lastRounds = rounds
    if looksWithoutGuard > 12 { fail("the pointer guard stopped, so the AI display went off") }
    place()
    apps = apps.filter { process($0.key)?.start == $0.value.start }
    giveUsedAppsToOwner(in: &apps)
    if ownerIsPressing() { ownerPressed() }
    for pid in agents {
      // An app that wants attention makes its Dock icon jump on the owner's screen until somebody answers it.
      SetRecord(pid, _kLSApplicationDesiresAttentionKey, kCFBooleanFalse)
      if ownerAsked.timeIntervalSinceNow < -1 { allowFront(pid, false) }
    }
    putBackWindows()
    if !agents.isEmpty { lastUse = Date() } else if lastUse.timeIntervalSinceNow < -600 && !offAsked { turnOff() }
    if offAsked && nothingIsHidden() && ownerPauses() { exit(0) }
  }
}

/// macOS keeps an app from the front, whoever asks for it, while the app is not ready. `keepFromFront` makes sure that this mark alone decides.
@discardableResult func allowFront(_ pid: pid_t, _ allowed: Bool) -> Bool {
  SetRecord(pid, _kLSApplicationHasSignalledItIsReadyKey, allowed ? kCFBooleanTrue : kCFBooleanFalse) == 0
}

/// macOS lets an app to the front, ready or not, when it started after the owner's last click or when it started in quarantine.
/// While the app is held, macOS may still be checking it or its file from the internet, so that mark stays until the app goes on.
@discardableResult func keepFromFront(_ pid: pid_t) -> Bool {
  SetRecord(pid, _kLSLaunchEventRecordTimeKey, 1 as CFNumber)
  if process(pid)?.isStopped == false && !ownerMustDecide(about: NSRunningApplication(processIdentifier: pid)?.bundleURL) {
    SetRecord(pid, _kLSLaunchedInQuarantineKey, kCFBooleanFalse)
  }
  return allowFront(pid, false)
}

/// Whether macOS still has to ask the owner about this app from the internet. The answer is in the attribute that a browser gives to a download.
func ownerMustDecide(about app: URL?) -> Bool {
  guard let app else { return true }
  var text = [CChar](repeating: 0, count: 256)
  let length = getxattr(app.path, "com.apple.quarantine", &text, text.count - 1, 0, 0), approvedByUser: UInt = 0x40
  return length < 0 ? errno != ENOATTR : strtoul(text, nil, 16) & approvedByUser == 0
}

/// The app that a process works for: itself, or the app that started it.
func app(of pid: pid_t) -> pid_t { responsibility_get_pid_responsible_for_pid(pid) }

/// Moves the windows of an app to a desktop once. From then on it opens its windows like any other app.
func moveApp(_ pid: pid_t, to desktop: UInt64) {
  SLSProcessAssignToSpace(connection, pid, desktop)
  SLSProcessAssignToSpace(connection, pid, 0)
}

/// Whether the owner holds the mouse button, Command or Return now. The clicks and keys of agents do not count, because they never pass the hardware.
func ownerIsPressing() -> Bool {
  let enter: CGKeyCode = 36
  return CGEventSource.buttonState(.hidSystemState, button: .left) || CGEventSource.flagsState(.hidSystemState).contains(.maskCommand)
    || CGEventSource.keyState(.hidSystemState, key: enter)
}

/// Whether the owner has not touched the mouse or keyboard for three seconds. When a display comes or goes, macOS stops the pointer for 0.2 s and can lose
/// what is typed in that time, so the AI display waits for such a pause.
func ownerPauses() -> Bool { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) > 3 }

let ownerIsBusy = "The owner has used the mouse or keyboard for a minute without a pause, and this would disturb them."

let anyInput = CGEventType(rawValue: ~0)!

/// How often `guardPointer` has looked. `look` ends the keeper when this stands still.
private let guardRounds = OSAllocatedUnfairLock(initialState: 0)

/// Sends the pointer back from the AI display, and tells the keeper when the owner presses something. It has a thread of its own, because it cannot wait.
func guardPointer() {
  var wasPressed = false, roundsAway = 0
  while true {
    guardRounds.withLock { $0 += 1 }
    if let aiDisplay, let pointer = CGEvent(source: nil)?.location, CGDisplayBounds(aiDisplay).contains(pointer), let real = neighbor() {
      CGWarpMouseCursorPosition(CGPoint(x: min(max(pointer.x, real.minX), real.maxX - 1), y: min(max(pointer.y, real.minY), real.maxY - 1)))
      CGAssociateMouseAndMouseCursorPosition(1)
      roundsAway += 1
      if roundsAway > 100 && !wasPressed { fail("the pointer did not come back from the AI display, so the display went off") }
    } else {
      roundsAway = 0
    }
    let pressed = ownerIsPressing()
    if pressed != wasPressed { DispatchQueue.main.async { keeper?.ownerPressed() } }
    wasPressed = pressed
    usleep(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 1 ? 3000 : 30_000)
  }
}

/// Agents' apps that are starting, and since when they run: in the distant future while they are held.
private let starting = OSAllocatedUnfairLock(initialState: [pid_t: Date]())

/// Keeps starting apps from the front. An app that says it is ready takes the mark of `allowFront` away, and some come to the front right then.
func guardFront() {
  while true {
    let appsStart = starting.withLock { apps in
      apps = apps.filter { $0.value.timeIntervalSinceNow > -5 }
      for (pid, start) in apps where process(pid)?.isStopped != true {
        if start == .distantFuture {
          apps[pid] = Date()
          keepFromFront(pid)
        } else {
          allowFront(pid, false)
        }
      }
      return !apps.isEmpty
    }
    usleep(appsStart ? 1000 : 50_000)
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
  NSApplication.shared.run()
  exit(0)
}

/// The keeper answers once its display is on. Before that it can wait for a minute until it may turn the display on.
func ask(_ request: [String]) -> String? {
  guard isOn(), let port = CFMessagePortCreateRemote(nil, service), let data = try? JSONEncoder().encode(request) else { return nil }
  var reply: Unmanaged<CFData>?
  let result = CFMessagePortSendRequest(port, 0, data as CFData, 10, 10, CFRunLoopMode.defaultMode.rawValue, &reply)
  guard result == kCFMessagePortSuccess, let reply else { return nil }
  return String(decoding: reply.takeRetainedValue() as Data, as: UTF8.self)
}

func turnOn() {
  if ask(["on"]) != nil { return }
  if !hiddenWindows().isEmpty { FileHandle.standardError.write(Data("\(hiddenWarning()) So this waits for up to a minute.\n".utf8)) }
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
  let end = Date() + 75
  while Date() < end {
    if ask(["on"]) != nil { return }
    var status: Int32 = 0
    // A keeper that finds another one ends without an error.
    if waitpid(pid, &status, WNOHANG) == pid && status != 0 { break }
    usleep(100_000)
  }
  let reason = (try? String(contentsOfFile: path + ".log", encoding: .utf8)) ?? ""
  fail("the AI display did not start. " + reason.replacingOccurrences(of: "ai-display: ", with: "").trimmingCharacters(in: .newlines))
}

// MARK: Commands

func findApp(_ name: String) -> URL? {
  if name.contains("/") { return URL(fileURLWithPath: name) }
  let file = name.hasSuffix(".app") ? name : name + ".app"
  let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
  return folders.map { "\($0)/\(file)" }.first(where: FileManager.default.fileExists).map(URL.init(fileURLWithPath:))
}

/// Chromium and Electron apps all carry this text table. They hand everything over to the copy that is already open for the same user-data folder.
func isChromium(_ app: URL) -> Bool {
  var found = glob_t()
  defer { globfree(&found) }
  return glob(app.path + "/Contents/Frameworks/*.framework/Versions/*/Resources/icudtl.dat", 0, nil, &found) == 0
}

func documentTypes(_ app: URL) -> [[String: Any]] { Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? [] }

/// Whether the app leaves its unsaved text to macOS. All copies of the app share that text. Most of these apps name their document class.
/// The others show it by the class of AppKit or SwiftUI that their program builds on.
func isDocumentApp(_ app: URL) -> Bool {
  if documentTypes(app).contains(where: { $0["NSDocumentClass"] != nil }) { return true }
  let programs = try? FileManager.default.contentsOfDirectory(at: app.appendingPathComponent("Contents/MacOS"), includingPropertiesForKeys: nil)
  return programs?.contains { program in
    guard let data = try? Data(contentsOf: program, options: .alwaysMapped) else { return false }
    return ["_OBJC_METACLASS_$_NSDocument\0", "$s7SwiftUI13DocumentGroupV"].contains { data.range(of: Data($0.utf8)) != nil }
  } ?? false
}

/// The macOS that this app needs when this Mac has an older one. macOS reads it from the Info.plist and from the program, and the two can differ.
func newerMacOS(for app: URL) -> String? {
  let bundle = Bundle(url: app)
  var needed = [bundle?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String].compactMap { $0 }
  _ = macho_best_slice(bundle?.executablePath ?? "") { program, _, size in
    // A damaged program can name more commands than it has, or one without a length.
    var next = MemoryLayout<mach_header_64>.size
    let end = min(next + Int(program.pointee.sizeofcmds), size)
    while next + MemoryLayout<build_version_command>.size <= end {
      let command = UnsafeRawPointer(program).loadUnaligned(fromByteOffset: next, as: build_version_command.self)
      if command.cmd == LC_BUILD_VERSION && command.platform == PLATFORM_MACOS { needed.append("\(command.minos >> 16).\(command.minos >> 8 & 0xFF).\(command.minos & 0xFF)") }
      next += max(Int(command.cmdsize), MemoryLayout<load_command>.size)
    }
  }
  return needed.first { version in
    let parts = version.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
    return !ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2]))
  }
}

/// Why a new copy of this app could harm what the owner has in it. Nil when it cannot.
func objection(to app: URL, with arguments: [String], showsFile: Bool) -> String? {
  let name = app.deletingPathExtension().lastPathComponent, bundle = Bundle(url: app), id = bundle?.bundleIdentifier ?? ""
  if id == "com.apple.finder" { return "the Finder and its windows belong to the owner. Use the shell for folders." }
  let isChromium = isChromium(app)
  if isChromium && arguments.contains(where: { $0.hasPrefix("--user-data-dir=") }) { return nil }
  let advice = isChromium ? " Or start a copy of your own with: --args --user-data-dir=<empty folder>" : ""

  // An editor that does not leave its unsaved text to macOS has files of its own for that. The ones of Microsoft do both.
  let isEditor = documentTypes(app).contains { $0["CFBundleTypeRole"] as? String == "Editor" }, isInstalled = app.path.contains("/Applications/")
  if isEditor && (id.hasPrefix("com.microsoft.") || isInstalled && !id.hasPrefix("com.apple.") && !isDocumentApp(app)) {
    return "\(name) keeps unsaved text in files of its own, and nobody has tested whether a second copy leaves the text of the owner alone. Read or convert the file with a program that opens no window, for example textutil, qlmanage -t -o <folder>, soffice --headless or a Python library.\(advice)"
  }
  let copies = copies(of: id)
  if !copies.isEmpty && (isChromium || bundle?.object(forInfoDictionaryKey: "LSMultipleInstancesProhibited") as? Bool == true) {
    return "\(name) is already open and runs only once, so this would open in that copy. Use ego-browser for web pages and the shell for files.\(advice)"
  }
  let agents = agentsApps()
  guard copies.contains(where: { $0.bundleURL == app && agents[$0.processIdentifier] == nil }) else { return nil }
  if isDocumentApp(app) && showsFile { return nil }
  return "the owner has \(name) open, and a second copy would work on the same data. \(isDocumentApp(app) ? "Only a second copy that shows a file is safe: name the file." : "Do this without the app, or ask the owner.")"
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
  let name = app.deletingPathExtension().lastPathComponent
  // macOS would refuse the app too, but in a window on the owner's screen, and once more for every try.
  if let version = newerMacOS(for: app) {
    fail("\(name) needs macOS \(version), and this Mac has an older one, so it cannot run here. If you built it, lower LSMinimumSystemVersion in its Info.plist and build the program for an older macOS, for example with: swiftc -target $(uname -m)-apple-macos13")
  }
  // Tests set this to the only apps they may start, so a mistake in a test cannot start an app of the owner.
  if let allowed = ProcessInfo.processInfo.environment["AI_DISPLAY_TEST_APPS"], !allowed.split(separator: ":").contains(Substring(app.path)) {
    fail("a test may not start \(app.path)")
  }
  if let reason = objection(to: app, with: extra, showsFile: !items.isEmpty) { fail(reason) }
  // With these two words a document app neither opens nor changes the unsaved text of the owner, and the owner never finds that of an agent in the app.
  if isDocumentApp(app) { extra = ["-ApplePersistenceIgnoreState", "YES"] + extra }
  if !extra.isEmpty && InSandbox() { fail("macOS starts an app without its arguments when the caller runs in a sandbox. Run this outside the sandbox.") }
  turnOn()

  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = false
  configuration.addsToRecentItems = false
  configuration.createsNewApplicationInstance = true
  configuration.arguments = extra
  // The app starts stopped and goes on only when its windows are bound to the AI display.
  configuration._setAdditionalLSOpenOptions([_kLSOpenOptionStopProcessKey!: true, _kLSOpenOptionLaunchWithoutRestoringStateKey!: true])
  let launch = UInt64(Date().timeIntervalSince1970 * 1_000_000), end = Date() + 15, id = Bundle(url: app)?.bundleIdentifier ?? ""
  var bound: Set<pid_t> = [], answer: (app: NSRunningApplication?, error: Error?)?
  let answered = { (running: NSRunningApplication?, error: Error?) in DispatchQueue.main.async { answer = (running, error) } }
  if items.isEmpty {
    NSWorkspace.shared.openApplication(at: app, configuration: configuration, completionHandler: answered)
  } else {
    NSWorkspace.shared.open(items, withApplicationAt: app, configuration: configuration, completionHandler: answered)
  }
  // While macOS checks an app or a file from the internet, it holds the app. Then it lets the app go on by itself, before it answers. So this binds each
  // new copy as soon as it exists. A copy that the owner starts in the same moment is not among them, because it comes to the front.
  while answer == nil {
    for pid in NSRunningApplication.runningApplications(withBundleIdentifier: id).map(\.processIdentifier) where !bound.contains(pid) {
      guard let new = process(pid), new.start >= launch, new.isStopped, StartedInBackground(pid) else { continue }
      if ask(["claim", "\(pid)"]) == "" { bound.insert(pid) }
    }
    if Date() > end {
      fail("macOS still holds \(name). It checks an app or a file from the internet, or asks the owner about it in a window, so tell them. Afterwards look at ai-display list, and open it again if it is not there.")
    }
    RunLoop.main.run(until: Date() + 0.002)
  }
  guard let pid = answer?.app?.processIdentifier else { fail(answer?.error?.localizedDescription ?? "\(app.path) did not start") }
  let started = process(pid)
  // Of an app that runs only once, macOS answers with the copy that is already open. That can be the owner's.
  if let started, started.start < launch { fail("\(name) runs only once and was already open, so macOS opened this in that copy. Leave that copy alone.") }
  if started?.isStopped == true {
    let problem = ask(["claim", "\(pid)"]) ?? "the AI display went off"
    if !problem.isEmpty { undo(pid, name, because: problem) }
    kill(pid, SIGCONT)
  } else if !bound.contains(pid) {
    undo(pid, name, because: "macOS did not hold it at the start")
  }
  report(pid, name: name)
}

/// Ends an app that this command started a moment ago, before it can disturb the owner.
func undo(_ pid: pid_t, _ name: String, because problem: String) -> Never {
  kill(pid, SIGKILL)
  fail("\(name) was closed again: \(problem). This macOS may have changed, see README.md.")
}

func report(_ pid: pid_t, name: String) -> Never {
  for _ in 0..<200 {
    let mine = windows(.optionOnScreenOnly).filter { $0.pid == pid && $0.layer >= 0 }
    if !mine.isEmpty {
      let problem = ask(["check", "\(pid)"]) ?? "the AI display went off"
      if !problem.isEmpty { undo(pid, name, because: problem) }
      printApp(pid, name, mine)
      print("Use it with: orca computer get-app-state --app pid:\(pid) --json")
      print("The owner cannot see it. To give it to the owner: ai-display show \(pid). When you are done: ai-display close \(pid)")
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

/// Ends an app of an agent. It asks before each signal who has the app, because the owner can take it at any moment.
func end(_ pid: pid_t, _ app: OpenedApp) {
  func isOpen() -> Bool { process(pid)?.start == app.start }
  for signal in [SIGTERM, SIGKILL] where isOpen() {
    if agentsApps()[pid] == nil && isOpen() { fail("the owner has \(pid) or may have used it, so it stays open") }
    kill(pid, signal)
    for _ in 0..<100 where isOpen() { usleep(50_000) }
  }
}

/// Starts a closed ego lite without a window. `ego-browser` would start it with one, on the owner's screen and in front of everything.
func startBrowser() {
  func answers() -> Bool {
    var port = mach_port_t(MACH_PORT_NULL)
    return bootstrap_look_up(bootstrap_port, "com.citrolabs.ego.lite.ego-browser", &port) == KERN_SUCCESS
  }
  if answers() { return }
  if InSandbox() { fail("run this outside the sandbox, like ego-browser itself") }
  guard let app = findApp("ego lite") else { fail("there is no app ego lite") }
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = false
  // When ego lite is open after all, the new copy hands these arguments over to it and ends. So nothing appears then either.
  configuration.createsNewApplicationInstance = true
  configuration.arguments = ["--no-startup-window"]
  NSWorkspace.shared.openApplication(at: app, configuration: configuration)
  for _ in 0..<200 where !answers() { usleep(50_000) }
  if !answers() { fail("ego lite does not answer 10 s after the start") }
}

/// Puts ego lite on top of the owner's screen. A page that an agent hands over waits in there, and `ego-browser` never brings it onto a screen by itself.
func showBrowser() {
  let ownerApp = FrontProcess()
  func show(_ pid: pid_t) -> Never {
    let problem = putOnTop(pid, returnTo: ownerApp)
    if !problem.isEmpty { fail(problem) }
    print("ego lite is on top of the owner's screen. Tell them to click the yellow number at the top right of its window when the page is not there yet.")
    exit(0)
  }
  // Agents can have copies of their own open. The one that started first is the owner's, and macOS chooses it too.
  let browser = copies(of: "com.citrolabs.ego.lite").min { $0.launchDate ?? .distantPast < $1.launchDate ?? .distantPast }
  if let pid = browser?.processIdentifier, windows(.optionAll).contains(where: { $0.pid == pid && $0.isOrdinary && isOpen($0.id) }) { show(pid) }
  // Without a window it gets what a click on its icon in the Dock sends. It opens a window then, and that shows the page.
  guard let app = findApp("ego lite") else { fail("there is no app ego lite") }
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = false
  NSWorkspace.shared.openApplication(at: app, configuration: configuration) { opened, error in
    guard let pid = opened?.processIdentifier else { fail(error?.localizedDescription ?? "ego lite did not open") }
    for _ in 0..<60 where !isInView(pid) { usleep(50_000) }
    show(pid)
  }
  RunLoop.main.run()
}

/// Lets one agent at a time put something on top, because the keyboard goes back to the app that had it before.
/// It also waits until the owner pauses: an app that comes on top has the keyboard for a moment, and a key or a click right then could answer it.
func waitToShow() {
  flock(Darwin.open(Bundle.main.executablePath! + ".show", O_RDWR | O_CREAT | O_CLOEXEC, 0o600), LOCK_EX)
  let patience = Date() + 60
  while !ownerPauses() {
    if patience < Date() { fail("\(ownerIsBusy) Try again later.") }
    usleep(100_000)
  }
}

let arguments = Array(CommandLine.arguments.dropFirst())
// Some agents run in a sandbox without a way to the screen. `list` and `off` would answer something wrong there.
if connection == 0 { fail("the screen is out of reach from this sandbox. Run the command outside the sandbox.") }
switch arguments.first {
case "open": open(Array(arguments.dropFirst()))
case "browser": startBrowser()
case "show" where arguments.last == "browser":
  waitToShow()
  showBrowser()
case "show", "take", "close":
  guard arguments.count == 2, let pid = pid_t(arguments[1]) else { fail(usage) }
  guard let app = openedApps()[pid] else { fail("\(pid) is not an app that an agent opened, or it has ended") }
  if arguments[0] == "close" {
    end(pid, app)
    break
  }
  turnOn()
  if arguments[0] == "show" { waitToShow() }
  let problem = ask(arguments) ?? "the AI display went off"
  if !problem.isEmpty { fail(problem) }
case "list":
  if !isOn() { print("off") }
  let all = windows(.optionOnScreenOnly).filter { $0.layer >= 0 }
  for (pid, app) in agentsApps().sorted(by: { $0.key < $1.key }) {
    printApp(pid, NSRunningApplication(processIdentifier: pid)?.localizedName ?? "", all.filter { $0.pid == pid })
    if app.holder == .exposed { print("  The owner sees it since the AI display went off. Take it back with: ai-display take \(pid). Or end it with: ai-display close \(pid)") }
  }
case "off":
  guard ask(["off"]) != nil else { break }
  let end = Date() + 5
  while isOn() {
    if end < Date() {
      print(hiddenWindows().isEmpty ? "The AI display goes off when nobody touches the mouse or keyboard for three seconds." : "\(hiddenWarning()) It goes off when they are gone.")
      break
    }
    usleep(20_000)
  }
case "keep": keep()
case "afterwards":
  // Runs beside the keeper. The end of its input means that the keeper is gone, and the owner sees the windows of the agents' apps.
  _ = readLine()
  letGo(of: savedApps())
  while Record.read()?.watcher == getpid() {
    var apps = savedApps()
    if !apps.values.contains(where: { $0.holder == .exposed }) { break }
    let before = apps
    giveUsedAppsToOwner(in: &apps)
    if apps != before && !Record.write(apps, watcher: getpid()) { break }
    usleep(250_000)
  }
default: print(usage)
}
