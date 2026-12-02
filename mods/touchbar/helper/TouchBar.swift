// Native helper for the Herdr Touch Bar mod: Control Strip status button and main Touch Bar
// agent strip. The mod atomically writes state JSON; this helper watches the directory and
// updates buttons. Tapping an agent runs `herdr-app do agent.focus`, long-pressing opens an
// inline action menu (Pin, New Tab, Close), and quick replies for a blocked agent send keys
// via `hc keys`. Permanent Control Strip items require private APIs (DFRFoundation and hidden
// NSTouchBar selectors), the same mechanism used by MTMR and Pock.
import AppKit

// MARK: - Private APIs

private let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

private func dfrSymbol<T>(_ name: String, as _: T.Type) -> T? {
  guard let dfr, let sym = dlsym(dfr, name) else { return nil }
  return unsafeBitCast(sym, to: T.self)
}

private typealias SetPresenceFn = @convention(c) (CFString, Bool) -> Void
private typealias ShowCloseBoxFn = @convention(c) (Bool) -> Void

private let setControlStripPresence = dfrSymbol("DFRElementSetControlStripPresenceForIdentifier", as: SetPresenceFn.self)
private let showCloseBox = dfrSymbol("DFRSystemModalShowsCloseBoxWhenFrontMost", as: ShowCloseBoxFn.self)

private func callClass(_ cls: AnyClass, _ selector: String, _ a: Any? = nil, _ b: Any? = nil) {
  let sel = NSSelectorFromString(selector)
  let target = cls as AnyObject
  guard target.responds(to: sel) else { return }
  if let b { _ = target.perform(sel, with: a, with: b) } else { _ = target.perform(sel, with: a) }
}

// MARK: - Mod state

private struct Agent: Decodable, Equatable {
  let address: String
  let label: String
  let status: String
  let focused: Bool?
  let pinned: Bool?
  let space: String?
  let folder: String?
  let has_pane: Bool?
  // Program SVG icon path and whether it should be tinted as a monochrome template.
  let icon: String?
  let tint: Bool?
}

// Cached program icons loaded once per path/tint pair.
private var iconCache: [String: NSImage] = [:]

private func icon(for agent: Agent) -> NSImage? {
  guard let path = agent.icon else { return nil }
  let key = "\(path)|\(agent.tint == true)"
  if let cached = iconCache[key] { return cached }
  guard let image = NSImage(contentsOfFile: path) else { return nil }
  image.size = NSSize(width: 18, height: 18)
  image.isTemplate = agent.tint == true
  iconCache[key] = image
  return image
}

private struct State: Decodable {
  let agents: [Agent]
  // When the strip fills the main Touch Bar: "herdr" while Herdr is active,
  // "always" across all apps, or "tap" only from the Control Strip button.
  let show: String?
  // How Herdr action buttons appear: "toggle", "always", "empty", or "off".
  let actions: String?
  // Whether to display program icons / status symbols on agent buttons.
  let show_icons: Bool?
}

private let stripId = NSTouchBarItem.Identifier("dev.herdr.touchbar.strip")
private let agentsId = NSTouchBarItem.Identifier("dev.herdr.touchbar.agents")
private let herdrBundle = "dev.herdr.app"

// Status urgency order matching Herdr's sidebar.
private let rank = ["blocked": 4, "done": 3, "working": 2, "idle": 1]

// Writes to stderr; start.sh redirects it to data/touchbar/helper.log.
private func log(_ message: String) {
  FileHandle.standardError.write("\(Date()) \(message)\n".data(using: .utf8)!)
}

private func color(for status: String) -> NSColor? {
  switch status {
  case "blocked": return .systemRed
  case "done": return .systemGreen
  case "working": return .systemBlue
  default: return nil
  }
}

private func symbol(for status: String) -> NSImage? {
  let name: String
  switch status {
  case "blocked": name = "exclamationmark.bubble.fill"
  case "done": name = "checkmark.circle.fill"
  case "working": name = "ellipsis.circle"
  default: name = "moon.zzz"
  }
  return NSImage(systemSymbolName: name, accessibilityDescription: status)
}

private func sfSymbol(_ name: String, _ label: String) -> NSImage {
  NSImage(systemSymbolName: name, accessibilityDescription: label) ?? NSImage()
}

// MARK: - Application

final class Helper: NSObject, NSApplicationDelegate, NSTouchBarDelegate {
  private let statePath: String
  private let herdrPath: String
  private let hcPath: String
  private var agents: [Agent] = []
  private var built = false
  private var show = ""
  private var actionsSetting = "toggle"
  private var showIcons = true
  private var lastHerdrFront = false
  // Shows Herdr action buttons instead of the agent list (when actions == "toggle").
  private var actionsMode = false
  // Address of the agent whose long-press menu is currently open.
  private var menuAddress: String?
  // Second tap on Close confirms terminating the agent's terminal.
  private var confirmClose = false
  private var watcher: DispatchSourceFileSystemObject?
  private var signals: [DispatchSourceSignal] = []

  private var herdrFront: Bool {
    NSWorkspace.shared.frontmostApplication?.bundleIdentifier == herdrBundle
  }

  private let stripButton = NSButton(title: "", target: nil, action: nil)
  private let stack = NSStackView()
  private lazy var actionsBox: NSStackView = {
    let box = NSStackView()
    box.orientation = .horizontal
    box.spacing = 4
    box.alignment = .centerY
    box.setContentHuggingPriority(.required, for: .horizontal)
    box.setContentCompressionResistancePriority(.required, for: .horizontal)
    box.isHidden = true
    return box
  }()
  private lazy var replyBox: NSStackView = {
    let box = NSStackView()
    box.orientation = .horizontal
    box.spacing = 4
    box.alignment = .centerY
    box.setContentHuggingPriority(.required, for: .horizontal)
    box.setContentCompressionResistancePriority(.required, for: .horizontal)
    box.isHidden = true
    return box
  }()
  private lazy var stripItem: NSCustomTouchBarItem = {
    let item = NSCustomTouchBarItem(identifier: stripId)
    stripButton.target = self
    stripButton.action = #selector(tapStrip)
    stripButton.imagePosition = .imageLeading
    item.view = stripButton
    return item
  }()
  private lazy var bar: NSTouchBar = {
    let bar = NSTouchBar()
    bar.delegate = self
    bar.defaultItemIdentifiers = [agentsId]
    return bar
  }()

  init(statePath: String, herdrPath: String, hcPath: String) {
    self.statePath = statePath
    self.herdrPath = herdrPath
    self.hcPath = hcPath
  }

  private func makeDivider() -> NSBox {
    let divider = NSBox()
    divider.boxType = .custom
    divider.borderWidth = 0
    divider.fillColor = NSColor.white.withAlphaComponent(0.25)
    divider.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      divider.widthAnchor.constraint(equalToConstant: 1),
      divider.heightAnchor.constraint(equalToConstant: 20),
    ])
    return divider
  }

  private func makeActionButton(
    _ title: String,
    image: NSImage? = nil,
    color: NSColor? = nil,
    action: Selector
  ) -> NSButton {
    let button: NSButton
    if let image {
      button = NSButton(title: title, image: image, target: self, action: action)
      button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    } else {
      button = NSButton(title: title, target: self, action: action)
    }
    button.bezelColor = color
    button.setContentHuggingPriority(.required, for: .horizontal)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    return button
  }

  func applicationDidFinishLaunching(_: Notification) {
    stack.orientation = .horizontal
    stack.spacing = 6
    stack.alignment = .centerY
    lastHerdrFront = herdrFront

    callClass(NSTouchBarItem.self, "addSystemTrayItem:", stripItem)
    setControlStripPresence?(stripId.rawValue as CFString, true)
    reload()

    watch()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(appActivated(_:)),
      name: NSWorkspace.didActivateApplicationNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(appTerminated(_:)),
      name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    for sig in [SIGTERM, SIGINT, SIGHUP] {
      signal(sig, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler { [weak self] in self?.quit() }
      source.resume()
      signals.append(source)
    }
  }

  // The mod replaces state.json atomically (rename), so watch the parent directory.
  private func watch() {
    let dir = (statePath as NSString).deletingLastPathComponent
    let fd = open(dir, O_EVTONLY)
    guard fd >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
    source.setEventHandler { [weak self] in self?.reload() }
    source.setCancelHandler { close(fd) }
    source.resume()
    watcher = source
  }

  private func reload() {
    guard let data = FileManager.default.contents(atPath: statePath) else { return }
    let state: State
    do {
      state = try JSONDecoder().decode(State.self, from: data)
    } catch {
      log("failed to decode \(statePath): \(error)")
      return
    }
    let show = state.show ?? "herdr"
    if show != self.show {
      self.show = show
      applyShow()
    }
    let nextShowIcons = state.show_icons ?? true
    let nextActions = state.actions ?? "toggle"
    if built, state.agents == agents, nextShowIcons == showIcons, nextActions == actionsSetting { return }
    built = true
    showIcons = nextShowIcons
    actionsSetting = nextActions
    if actionsSetting != "toggle" { actionsMode = false }
    agents = state.agents
    if let addr = menuAddress, !agents.contains(where: { $0.address == addr }) {
      menuAddress = nil
      confirmClose = false
    }
    updateStrip()
    rebuildButtons()
  }

  // Presents the main Touch Bar strip or minimizes it back to the Control Strip button.
  private func applyShow() {
    showCloseBox?(show == "tap")
    switch show {
    case "always": present()
    case "tap": break
    default: herdrFront ? present() : minimize()
    }
  }

  @objc private func appActivated(_: Notification) {
    let front = herdrFront
    if show == "herdr" { applyShow() }
    if front != lastHerdrFront {
      lastHerdrFront = front
      if built {
        if !front {
          menuAddress = nil
          confirmClose = false
          actionsMode = false
        }
        rebuildButtons()
      }
    }
  }

  private func minimize() {
    callClass(NSTouchBar.self, "minimizeSystemModalTouchBar:", bar)
  }

  // Control Strip button: shows urgent count (blocked or done) with matching color,
  // otherwise total agent count in neutral style.
  private func updateStrip() {
    let top = agents.max { (rank[$0.status] ?? 0) < (rank[$1.status] ?? 0) }
    let urgent = top.map { t in agents.filter { $0.status == t.status }.count } ?? 0
    let showCount = top.map { $0.status == "blocked" || $0.status == "done" } ?? false
    stripButton.image = NSImage(systemSymbolName: agents.isEmpty ? "terminal" : "sparkles", accessibilityDescription: "Herdr")
    stripButton.title = showCount ? String(urgent) : (agents.isEmpty ? "" : String(agents.count))
    stripButton.bezelColor = showCount ? color(for: top!.status) : nil
  }

  private func clear(_ viewStack: NSStackView) {
    for view in viewStack.arrangedSubviews {
      viewStack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
  }

  private func addHerdrActionButtons(to target: NSStackView, compact: Bool) {
    target.addArrangedSubview(makeActionButton(
      compact ? "" : "New Tab",
      image: sfSymbol("plus.rectangle.on.rectangle", "New Tab"),
      action: #selector(tapNewTab)
    ))
    target.addArrangedSubview(makeActionButton(
      compact ? "" : "Split",
      image: sfSymbol("rectangle.split.2x1", "Split"),
      action: #selector(tapSplit)
    ))
    target.addArrangedSubview(makeActionButton(
      compact ? "" : "Palette",
      image: sfSymbol("command", "Command Palette"),
      action: #selector(tapPalette)
    ))
  }

  // Right-side Herdr actions box next to the scrollable agent list.
  private func updateActionsBox() {
    clear(actionsBox)
    guard menuAddress == nil, herdrFront, !agents.isEmpty, !actionsMode else {
      actionsBox.isHidden = true
      return
    }
    switch actionsSetting {
    case "toggle":
      let divider = makeDivider()
      let toggle = makeActionButton("", image: sfSymbol("square.grid.2x2", "Herdr Actions"), action: #selector(tapToggleActions))
      actionsBox.addArrangedSubview(divider)
      actionsBox.addArrangedSubview(toggle)
      actionsBox.setCustomSpacing(8, after: divider)
      actionsBox.isHidden = false
    case "always":
      let divider = makeDivider()
      actionsBox.addArrangedSubview(divider)
      actionsBox.setCustomSpacing(8, after: divider)
      addHerdrActionButtons(to: actionsBox, compact: true)
      actionsBox.isHidden = false
    default:
      actionsBox.isHidden = true
    }
  }

  private func shortTargetName(_ label: String) -> String {
    label.count > 12 ? String(label.prefix(11)) + "…" : label
  }

  private func updateReplyBox() {
    clear(replyBox)
    guard menuAddress == nil, let target = blockedTarget() else {
      replyBox.isHidden = true
      return
    }
    let name = NSTextField(labelWithString: shortTargetName(target.label) + ":")
    name.font = .systemFont(ofSize: 13, weight: .medium)
    name.textColor = NSColor.white.withAlphaComponent(0.75)
    name.setContentHuggingPriority(.required, for: .horizontal)
    name.setContentCompressionResistancePriority(.required, for: .horizontal)
    let id = NSUserInterfaceItemIdentifier(target.address)
    let yes = makeActionButton("Yes", color: .systemGreen, action: #selector(tapYes(_:)))
    let no = makeActionButton("No", color: .systemRed, action: #selector(tapNo(_:)))
    let enter = makeActionButton("Enter", color: nil, action: #selector(tapEnter(_:)))
    for button in [yes, no, enter] { button.identifier = id }
    let divider = makeDivider()
    replyBox.addArrangedSubview(name)
    replyBox.addArrangedSubview(yes)
    replyBox.addArrangedSubview(no)
    replyBox.addArrangedSubview(enter)
    replyBox.addArrangedSubview(divider)
    replyBox.setCustomSpacing(6, after: name)
    replyBox.setCustomSpacing(8, after: enter)
    replyBox.isHidden = false
  }

  private func rebuildButtons() {
    updateReplyBox()
    updateActionsBox()
    clear(stack)

    // Inline action menu for an agent opened via long press.
    if let addr = menuAddress, let agent = agents.first(where: { $0.address == addr }) {
      rebuildMenu(for: agent)
      return
    }

    // Show contextual Herdr actions when no agents are listed and Herdr is frontmost.
    if agents.isEmpty {
      if herdrFront, actionsSetting != "off" {
        addHerdrActionButtons(to: stack, compact: false)
      } else {
        let empty = NSTextField(labelWithString: "No agents")
        empty.textColor = .secondaryLabelColor
        stack.addArrangedSubview(empty)
      }
      return
    }

    // Toggled Herdr actions mode (actions == "toggle"): Herdr actions + return to agents.
    if actionsMode {
      let urgent = urgentAgent()
      let back = makeActionButton(
        "Agents (\(agents.count))",
        image: sfSymbol("sparkles", "Agents"),
        color: urgent.flatMap { color(for: $0.status) },
        action: #selector(tapToggleActions)
      )
      stack.addArrangedSubview(back)
      addHerdrActionButtons(to: stack, compact: false)
      return
    }

    for (index, agent) in agents.enumerated() {
      let button: NSButton
      if showIcons, let image = icon(for: agent) ?? symbol(for: agent.status) {
        button = NSButton(title: agent.label, image: image, target: self, action: #selector(tapAgent(_:)))
        button.imagePosition = .imageLeading
      } else {
        button = NSButton(title: agent.label, target: self, action: #selector(tapAgent(_:)))
        button.imagePosition = .noImage
      }
      button.tag = index
      button.bezelColor = color(for: agent.status)
      if agent.focused == true { button.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
      button.setContentHuggingPriority(.required, for: .horizontal)

      let press = NSPressGestureRecognizer(target: self, action: #selector(longPressAgent(_:)))
      press.minimumPressDuration = 0.45
      press.allowedTouchTypes = [.direct]
      button.addGestureRecognizer(press)

      stack.addArrangedSubview(button)
    }
  }

  private func rebuildMenu(for agent: Agent) {
    let back = makeActionButton("", image: sfSymbol("chevron.left", "Back"), action: #selector(tapMenuBack))
    let title = NSTextField(labelWithString: agent.label)
    title.textColor = .secondaryLabelColor
    title.setContentHuggingPriority(.required, for: .horizontal)
    title.setContentCompressionResistancePriority(.required, for: .horizontal)

    let pinned = agent.pinned == true
    let pin = makeActionButton(
      pinned ? "Unpin" : "Pin",
      image: sfSymbol(pinned ? "pin.slash" : "pin", pinned ? "Unpin" : "Pin"),
      action: #selector(tapMenuPin)
    )
    let newTab = makeActionButton(
      "New Tab",
      image: sfSymbol("plus.rectangle.on.rectangle", "Open in New Tab"),
      action: #selector(tapMenuNewTab)
    )
    let close = makeActionButton(
      confirmClose ? "Confirm Close?" : "Close",
      image: sfSymbol(confirmClose ? "trash" : "xmark.circle", "Close"),
      color: .systemRed,
      action: #selector(tapMenuClose)
    )

    stack.addArrangedSubview(back)
    stack.addArrangedSubview(title)
    stack.addArrangedSubview(pin)
    stack.addArrangedSubview(newTab)
    stack.addArrangedSubview(close)
  }

  func touchBar(_: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
    guard identifier == agentsId else { return nil }
    let item = NSCustomTouchBarItem(identifier: identifier)
    let scroll = NSScrollView()
    scroll.hasHorizontalScroller = false
    scroll.hasVerticalScroller = false
    scroll.drawsBackground = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.setContentHuggingPriority(.defaultLow, for: .horizontal)
    scroll.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = stack
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      stack.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
    ])
    let root = NSStackView(views: [replyBox, scroll, actionsBox])
    root.orientation = .horizontal
    root.spacing = 6
    root.alignment = .centerY
    root.detachesHiddenViews = true
    NSLayoutConstraint.activate([
      scroll.heightAnchor.constraint(equalTo: root.heightAnchor),
    ])
    item.view = root
    return item
  }

  // Most urgent agent: first blocked, else first done.
  // Searched explicitly by status because pinned agents sort ahead of others.
  private func urgentAgent() -> Agent? {
    agents.first { $0.status == "blocked" } ?? agents.first { $0.status == "done" }
  }

  // Target agent for quick replies: focused agent if blocked, otherwise first blocked.
  private func blockedTarget() -> Agent? {
    agents.first { $0.status == "blocked" && $0.focused == true }
      ?? agents.first { $0.status == "blocked" }
  }

  private func menuAgent() -> Agent? {
    guard let addr = menuAddress else { return nil }
    return agents.first { $0.address == addr }
  }

  private func closeMenu() {
    menuAddress = nil
    confirmClose = false
    rebuildButtons()
  }

  @objc private func present() {
    callClass(NSTouchBar.self, "presentSystemModalTouchBar:systemTrayItemIdentifier:", bar, stripId)
  }

  // Control Strip tap: opens the strip in "tap" mode; otherwise exits actions mode,
  // ensures the strip is presented, and jumps to the most urgent agent (blocked, then done).
  @objc private func tapStrip() {
    if actionsMode {
      actionsMode = false
      rebuildButtons()
    }
    if show != "tap", let urgent = urgentAgent() {
      present()
      focusAgent(urgent.address)
      return
    }
    present()
  }

  @objc private func tapToggleActions() {
    actionsMode.toggle()
    rebuildButtons()
  }

  private func run(_ executable: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      log("failed to run \(executable): \(error)")
    }
  }

  private func doHerdr(_ command: String, _ payload: [String: Any]? = nil, activate: Bool = false) {
    var args = ["do", command]
    if let payload,
       let data = try? JSONSerialization.data(withJSONObject: payload),
       let json = String(data: data, encoding: .utf8) {
      args.append(json)
    }
    run(herdrPath, args)
    if activate {
      NSRunningApplication.runningApplications(withBundleIdentifier: herdrBundle).first?.activate()
    }
  }

  private func focusAgent(_ address: String) {
    doHerdr("agent.focus", ["terminal": address], activate: true)
  }

  @objc private func tapAgent(_ sender: NSButton) {
    guard menuAddress == nil, agents.indices.contains(sender.tag) else { return }
    // In "tap" mode collapse the strip after picking an agent; otherwise keep it open.
    if show == "tap" { minimize() }
    focusAgent(agents[sender.tag].address)
  }

  @objc private func longPressAgent(_ recognizer: NSPressGestureRecognizer) {
    guard recognizer.state == .began,
          let button = recognizer.view as? NSButton,
          agents.indices.contains(button.tag) else { return }
    menuAddress = agents[button.tag].address
    confirmClose = false
    rebuildButtons()
  }

  @objc private func tapMenuBack() {
    closeMenu()
  }

  @objc private func tapMenuPin() {
    guard let agent = menuAgent() else { closeMenu(); return }
    doHerdr("terminal.pin", ["terminal": agent.address, "pinned": !(agent.pinned == true)])
    closeMenu()
  }

  @objc private func tapMenuNewTab() {
    guard let agent = menuAgent() else { closeMenu(); return }
    if agent.has_pane == false {
      // Pane-less pinned sub-agent: promote it into its own tab.
      doHerdr("terminal.keep", ["terminal": agent.address, "place": "tab"], activate: true)
    } else {
      // Regular agent: open a new tab in its space and working directory.
      var payload: [String: Any] = [:]
      if let space = agent.space, !space.isEmpty { payload["space"] = space }
      if let folder = agent.folder, !folder.isEmpty { payload["folder"] = folder }
      doHerdr("tab.new", payload.isEmpty ? nil : payload, activate: true)
    }
    if show == "tap" { minimize() }
    closeMenu()
  }

  @objc private func tapMenuClose() {
    guard let agent = menuAgent() else { closeMenu(); return }
    if !confirmClose {
      confirmClose = true
      rebuildButtons()
      return
    }
    doHerdr("terminal.kill", ["terminal": agent.address])
    closeMenu()
  }

  // Contextual Herdr actions when Herdr is focused.
  @objc private func tapNewTab() {
    if show == "tap" { minimize() }
    doHerdr("tab.new", activate: true)
  }

  @objc private func tapSplit() {
    if show == "tap" { minimize() }
    doHerdr("pane.split", ["direction": "right"], activate: true)
  }

  @objc private func tapPalette() {
    if show == "tap" { minimize() }
    doHerdr("app.palette", activate: true)
  }

  // Quick reply to a blocked agent's terminal without switching windows:
  // sends strictly to the address bound to the pressed button, and only while still blocked.
  private func sendKeys(_ keys: [String], sender: NSButton) {
    guard let addr = sender.identifier?.rawValue,
          agents.contains(where: { $0.address == addr && $0.status == "blocked" }) else { return }
    if show == "tap" { minimize() }
    run(hcPath, ["keys", addr] + keys)
  }

  @objc private func tapYes(_ sender: NSButton) { sendKeys(["y", "enter"], sender: sender) }
  @objc private func tapNo(_ sender: NSButton) { sendKeys(["esc"], sender: sender) }
  @objc private func tapEnter(_ sender: NSButton) { sendKeys(["enter"], sender: sender) }

  @objc private func appTerminated(_ note: Notification) {
    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    if app?.bundleIdentifier == herdrBundle { quit() }
  }

  private func quit() {
    callClass(NSTouchBar.self, "dismissSystemModalTouchBar:", bar)
    setControlStripPresence?(stripId.rawValue as CFString, false)
    callClass(NSTouchBarItem.self, "removeSystemTrayItem:", stripItem)
    exit(0)
  }
}

let args = CommandLine.arguments
guard args.count >= 4 else {
  FileHandle.standardError.write("usage: HerdrTouchBar <state.json> <herdr-app> <hc>\n".data(using: .utf8)!)
  exit(2)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let helper = Helper(statePath: args[1], herdrPath: args[2], hcPath: args[3])
app.delegate = helper
app.run()
