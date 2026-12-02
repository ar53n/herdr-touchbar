// Хелпер мода touchbar: кнопка в Control Strip и панель агентов Herdr на Touch Bar.
// Мод пишет состояние в JSON (атомарной заменой файла), хелпер следит за папкой и
// перерисовывает кнопки. Нажатие на агента вызывает `herdr-app do agent.focus`,
// долгое нажатие открывает короткое меню (закрепить, новая вкладка, закрыть),
// быстрые ответы для blocked-агента отправляют клавиши через `hc keys`.
// Постоянная кнопка в Control Strip работает только через приватные API
// (DFRFoundation и скрытые методы NSTouchBar), как в MTMR и Pock.
import AppKit

// MARK: - Приватные API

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

// MARK: - Состояние от мода

private struct Agent: Decodable, Equatable {
  let address: String
  let label: String
  let status: String
  let focused: Bool?
  let pinned: Bool?
  let space: String?
  let folder: String?
  let has_pane: Bool?
  // Иконка программы (абсолютный путь к SVG) и нужно ли красить её цветом текста.
  let icon: String?
  let tint: Bool?
}

// Иконки агентов, загруженные один раз.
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
  // Когда лента занимает основную часть Touch Bar: "herdr" — пока Herdr активен,
  // "always" — всегда, "tap" — только по кнопке в Control Strip.
  let show: String?
  // Как показывать кнопки действий Herdr: "toggle", "always", "empty", "off".
  let actions: String?
  // Показывать ли иконки программ/статусов на кнопках агентов.
  let show_icons: Bool?
}

private let stripId = NSTouchBarItem.Identifier("dev.herdr.touchbar.strip")
private let agentsId = NSTouchBarItem.Identifier("dev.herdr.touchbar.agents")
private let herdrBundle = "dev.herdr.app"

// Порядок важности статусов, как в сайдбаре Herdr.
private let rank = ["blocked": 4, "done": 3, "working": 2, "idle": 1]

// Пишет в stderr; start.sh направляет его в data/touchbar/helper.log.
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

// MARK: - Приложение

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
  // Режим кнопок Herdr вместо списка агентов (в actions == "toggle").
  private var actionsMode = false
  // Адрес агента, для которого открыто меню по долгому нажатию.
  private var menuAddress: String?
  // Второе нажатие по «Закрыть» подтверждает завершение терминала агента.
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

  // Мод заменяет файл атомарно (rename), поэтому следим за папкой, а не за файлом.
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
      log("не удалось прочитать \(statePath): \(error)")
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

  // Показывает ленту в основной части Touch Bar или сворачивает её в кнопку Control Strip.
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

  // Кнопка в Control Strip. Если кто-то ждёт ответа или закончил, число таких агентов
  // на цветной кнопке; иначе (все работают или простаивают) — общее число агентов.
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
      compact ? "" : "Новая вкладка",
      image: sfSymbol("plus.rectangle.on.rectangle", "Новая вкладка"),
      action: #selector(tapNewTab)
    ))
    target.addArrangedSubview(makeActionButton(
      compact ? "" : "Сплит",
      image: sfSymbol("rectangle.split.2x1", "Сплит"),
      action: #selector(tapSplit)
    ))
    target.addArrangedSubview(makeActionButton(
      compact ? "" : "Палитра",
      image: sfSymbol("command", "Палитра команд"),
      action: #selector(tapPalette)
    ))
  }

  // Боковая панель действий Herdr справа от прокручиваемого списка агентов.
  private func updateActionsBox() {
    clear(actionsBox)
    guard menuAddress == nil, herdrFront, !agents.isEmpty, !actionsMode else {
      actionsBox.isHidden = true
      return
    }
    switch actionsSetting {
    case "toggle":
      let divider = makeDivider()
      let toggle = makeActionButton("", image: sfSymbol("square.grid.2x2", "Действия Herdr"), action: #selector(tapToggleActions))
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
    let yes = makeActionButton("Да", color: .systemGreen, action: #selector(tapYes(_:)))
    let no = makeActionButton("Нет", color: .systemRed, action: #selector(tapNo(_:)))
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

    // Короткое меню действий для агента (по долгому нажатию).
    if let addr = menuAddress, let agent = agents.first(where: { $0.address == addr }) {
      rebuildMenu(for: agent)
      return
    }

    // Пока Herdr в фокусе и агентов нет — контекстные кнопки вместо пустой ленты
    // (если кнопки Herdr не выключены в настройках).
    if agents.isEmpty {
      if herdrFront, actionsSetting != "off" {
        addHerdrActionButtons(to: stack, compact: false)
      } else {
        let empty = NSTextField(labelWithString: "Нет агентов")
        empty.textColor = .secondaryLabelColor
        stack.addArrangedSubview(empty)
      }
      return
    }

    // Свёрнутый режим агентов (actions == "toggle"): кнопки Herdr + возврат к агентам.
    if actionsMode {
      let urgent = urgentAgent()
      let back = makeActionButton(
        "Агенты (\(agents.count))",
        image: sfSymbol("sparkles", "Агенты"),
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
    let back = makeActionButton("", image: sfSymbol("chevron.left", "Назад"), action: #selector(tapMenuBack))
    let title = NSTextField(labelWithString: agent.label)
    title.textColor = .secondaryLabelColor
    title.setContentHuggingPriority(.required, for: .horizontal)
    title.setContentCompressionResistancePriority(.required, for: .horizontal)

    let pinned = agent.pinned == true
    let pin = makeActionButton(
      pinned ? "Открепить" : "Закрепить",
      image: sfSymbol(pinned ? "pin.slash" : "pin", pinned ? "Открепить" : "Закрепить"),
      action: #selector(tapMenuPin)
    )
    let newTab = makeActionButton(
      "В новой вкладке",
      image: sfSymbol("plus.rectangle.on.rectangle", "Открыть в новой вкладке"),
      action: #selector(tapMenuNewTab)
    )
    let close = makeActionButton(
      confirmClose ? "Точно закрыть?" : "Закрыть",
      image: sfSymbol(confirmClose ? "trash" : "xmark.circle", "Закрыть"),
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

  // Самый срочный агент: первый blocked, иначе первый done.
  // Ищем явно по статусу, так как закреплённые агенты стоят впереди.
  private func urgentAgent() -> Agent? {
    agents.first { $0.status == "blocked" } ?? agents.first { $0.status == "done" }
  }

  // Целевой агент для быстрых ответов: активный, если он ждёт ответа, иначе первый blocked.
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

  // Нажатие на кнопку в Control Strip: в режиме "tap" открывает ленту, в остальных режимах
  // возвращает ленту из свёрнутого состояния и фокусирует самого срочного агента (blocked, затем done).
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
      log("не удалось запустить \(executable): \(error)")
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
    // В режиме "tap" лента сворачивается после выбора, в остальных остаётся на месте.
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
      // Саб-агент без своей панели: выносим его в отдельную вкладку.
      doHerdr("terminal.keep", ["terminal": agent.address, "place": "tab"], activate: true)
    } else {
      // Обычный агент: открываем новую вкладку в его пространстве и папке.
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

  // Контекстные кнопки Herdr, когда агентов нет и Herdr в фокусе.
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

  // Быстрый ответ в терминал blocked-агента без переключения окна:
  // отправляем строго тому агенту, к которому привязана сама нажатая кнопка, и только пока он blocked.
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
