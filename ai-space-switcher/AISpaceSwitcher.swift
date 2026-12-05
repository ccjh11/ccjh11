import AppKit
import Carbon.HIToolbox

// MARK: - 基础模型与配置

private let hotKeySignature: OSType = 0x41495353 // 'AISS'

// 悬浮条 UI 已关闭：现在只保留全局热键和菜单栏入口。
// 代码保留，方便以后按需重新启用。
private let floatingPanelEnabled = false

struct SwitchApp: Codable {
    var name: String
    var shortLabel: String
    var appPath: String
    var bundleIdentifier: String
    var hotkey: String

    init(
        name: String,
        shortLabel: String,
        appPath: String,
        bundleIdentifier: String,
        hotkey: String
    ) {
        self.name = name
        self.shortLabel = shortLabel
        self.appPath = appPath
        self.bundleIdentifier = bundleIdentifier
        self.hotkey = hotkey
    }

    private enum CodingKeys: String, CodingKey {
        case name, shortLabel, appPath, bundleIdentifier, hotkey, hotkeyIndex
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        shortLabel = try container.decode(String.self, forKey: .shortLabel)
        appPath = try container.decode(String.self, forKey: .appPath)
        bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)

        if let value = try container.decodeIfPresent(String.self, forKey: .hotkey) {
            hotkey = value
        } else if let legacyIndex = try container.decodeIfPresent(Int.self, forKey: .hotkeyIndex) {
            // 兼容上一版 hotkeyIndex 配置。
            hotkey = String(legacyIndex)
        } else {
            hotkey = ""
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(shortLabel, forKey: .shortLabel)
        try container.encode(appPath, forKey: .appPath)
        try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(hotkey, forKey: .hotkey)
    }
}

/// 把配置里的快捷键 token 统一成 “1”…“9” 或 “grave”。
/// Gemini 的 · 键使用物理键位 kVK_ANSI_Grave，不受键盘布局影响。
private struct HotkeySpec {
    let token: String
    let eventID: UInt32
    let keyCode: UInt32
    let label: String

    init?(token raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = value.lowercased()

        if ["grave", "`", "backtick", "tilde", "·"].contains(normalized) {
            token = "grave"
            eventID = 10
            keyCode = UInt32(kVK_ANSI_Grave)
            label = "⌥·"
            return
        }

        if value.count == 1,
           let digit = Int(value),
           (1...9).contains(digit) {
            token = String(digit)
            eventID = UInt32(digit)
            keyCode = UInt32(kVK_ANSI_1) + UInt32(digit - 1)
            label = "⌥\(digit)"
            return
        }

        return nil
    }
}

struct AppConfig: Codable {
    var apps: [SwitchApp]
    var side: String?
}

enum ConfigError: LocalizedError {
    case empty
    case tooMany
    case invalidField(String)
    case missingApp(String)
    case invalidHotkey(String)
    case duplicateHotkey(String)
    case decode(String)
    case write(String)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "配置里至少要有一个应用。"
        case .tooMany:
            return "当前最多支持 10 个应用（数字 1–9 与 1 左边的 · 键）。"
        case .invalidField(let detail):
            return "配置字段无效：\(detail)"
        case .missingApp(let path):
            return "应用不存在或路径错误：\(path)"
        case .invalidHotkey(let value):
            return "热键必须是 1–9，或数字 1 左边的 · 键，当前为 \(value)。"
        case .duplicateHotkey(let label):
            return "热键 \(label) 重复了，每个应用必须使用不同的热键。"
        case .decode(let detail):
            return "配置 JSON 解析失败：\(detail)"
        case .write(let detail):
            return "配置写入失败：\(detail)"
        }
    }
}

enum ConfigStore {
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ai_switcher_config.json")
    }

    static var chromeAppsDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Chrome Apps.localized", isDirectory: true)
            .path
    }

    static func defaultConfig() -> AppConfig {
        // 这些默认项是作者环境的示例，其他用户请根据本机应用修改配置。
        AppConfig(
            apps: [
                SwitchApp(
                    name: "Gemini",
                    shortLabel: "Ge",
                    appPath: "\(chromeAppsDirectory)/Gemini.app",
                    bundleIdentifier: "com.google.Chrome.app.gobapfknmpjnhmmoedbcdnkkgoaijfmm",
                    hotkey: "grave"
                ),
                SwitchApp(
                    name: "DeepSeek Harness",
                    shortLabel: "DS",
                    appPath: "/Applications/DeepSeek Harness.app",
                    bundleIdentifier: "com.deepseek.dsh",
                    hotkey: "1"
                ),
                SwitchApp(
                    name: "Muse",
                    shortLabel: "Mu",
                    appPath: "/Applications/Muse.app",
                    bundleIdentifier: "com.meta.endo",
                    hotkey: "2"
                ),
                SwitchApp(
                    name: "Cursor",
                    shortLabel: "Cu",
                    appPath: "/Applications/Cursor.app",
                    bundleIdentifier: "com.todesktop.230313mzl4w4u92",
                    hotkey: "3"
                )
            ],
            side: "right"
        )
    }

    static func loadOrCreate() throws -> AppConfig {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            let initial = defaultConfig()
            try save(initial)
            return initial
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ConfigError.decode(error.localizedDescription)
        }

        do {
            let raw = try JSONDecoder().decode(AppConfig.self, from: data)
            return try validate(raw)
        } catch let error as ConfigError {
            throw error
        } catch {
            throw ConfigError.decode(error.localizedDescription)
        }
    }

    static func save(_ config: AppConfig) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var data = try encoder.encode(config)
            data.append(0x0A)
            try data.write(to: url, options: .atomic)
        } catch {
            throw ConfigError.write(error.localizedDescription)
        }
    }

    static func validate(_ raw: AppConfig) throws -> AppConfig {
        guard !raw.apps.isEmpty else { throw ConfigError.empty }
        guard raw.apps.count <= 10 else { throw ConfigError.tooMany }

        var result = raw
        var usedHotkeys = Set<String>()

        for index in result.apps.indices {
            var app = result.apps[index]

            app.name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !app.name.isEmpty else {
                throw ConfigError.invalidField("第 \(index + 1) 个应用缺少 name")
            }

            app.shortLabel = String(
                app.shortLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4)
            )
            if app.shortLabel.isEmpty {
                app.shortLabel = String(app.name.prefix(2))
            }

            let expandedPath = (app.appPath as NSString).expandingTildeInPath
            guard !expandedPath.isEmpty else {
                throw ConfigError.invalidField("\(app.name) 缺少 appPath")
            }
            guard FileManager.default.fileExists(atPath: expandedPath) else {
                throw ConfigError.missingApp(expandedPath)
            }
            app.appPath = URL(fileURLWithPath: expandedPath).standardizedFileURL.path

            app.bundleIdentifier = app.bundleIdentifier
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !app.bundleIdentifier.isEmpty else {
                throw ConfigError.invalidField("\(app.name) 缺少 bundleIdentifier")
            }

            guard let hotkey = HotkeySpec(token: app.hotkey) else {
                throw ConfigError.invalidHotkey(app.hotkey)
            }
            app.hotkey = hotkey.token
            guard usedHotkeys.insert(hotkey.token).inserted else {
                throw ConfigError.duplicateHotkey(hotkey.label)
            }

            result.apps[index] = app
        }

        result.side = (result.side == "left") ? "left" : "right"
        return result
    }
}

// MARK: - 运行时模型

private enum PanelSide: String {
    case left
    case right

}

private struct LauncherItem {
    let app: SwitchApp
    let icon: NSImage

    var isChromePWA: Bool {
        app.bundleIdentifier.hasPrefix("com.google.Chrome.app.")
    }
}

private enum Layout {
    static let panelWidth: CGFloat = 76
    static let collapsedSize: CGFloat = 34
    static let headerHeight: CGFloat = 22
    static let rowHeight: CGFloat = 43
    static let topInset: CGFloat = 7
    static let bottomInset: CGFloat = 9
    static let sideMargin: CGFloat = 12

    static func expandedHeight(count: Int) -> CGFloat {
        topInset + headerHeight + CGFloat(count) * rowHeight + bottomInset
    }
}

private func hotkeyLabel(_ raw: String) -> String {
    HotkeySpec(token: raw)?.label ?? "⌥\(raw)"
}

// MARK: - 只负责“不上焦点、不消失”的悬浮面板

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        // 面板永远不接收键盘焦点，Esc 不需要处理。
    }
}

// MARK: - 单个应用按钮

private final class AppButtonView: NSView {
    let item: LauncherItem
    var onActivate: (() -> Void)?

    private var isHovering = false
    private var isPressed = false

    override var isFlipped: Bool { true }

    init(item: LauncherItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        toolTip = "切换到 \(item.app.name) · \(hotkeyLabel(item.app.hotkey))"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("切换到 \(item.app.name)")
        setAccessibilityHelp("全局快捷键 Option+\(item.app.hotkey)")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    func setHovering(_ value: Bool) {
        guard isHovering != value else { return }
        isHovering = value
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        needsDisplay = true
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onActivate?()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let buttonRect = bounds.insetBy(dx: 0.5, dy: 1.5)
        let buttonPath = NSBezierPath(
            roundedRect: buttonRect,
            xRadius: 12,
            yRadius: 12
        )

        if isPressed {
            NSColor.white.withAlphaComponent(0.18).setFill()
            buttonPath.fill()
        } else if isHovering {
            NSColor.white.withAlphaComponent(0.09).setFill()
            buttonPath.fill()
            NSColor.white.withAlphaComponent(0.08).setStroke()
            buttonPath.lineWidth = 1
            buttonPath.stroke()
        }

        let iconRect = NSRect(
            x: 8,
            y: (bounds.height - 20) / 2,
            width: 20,
            height: 20
        )
        item.icon.draw(
            in: iconRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )

        let label = item.app.shortLabel as NSString
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byTruncatingTail

        var fontSize: CGFloat = 9.5
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.94),
            .paragraphStyle: paragraph
        ]
        var textSize = label.size(withAttributes: attributes)
        if textSize.width > 22 {
            fontSize = 8.2
            attributes[.font] = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            textSize = label.size(withAttributes: attributes)
        }

        let textRect = NSRect(
            x: 35,
            y: (bounds.height - textSize.height) / 2 - 0.5,
            width: max(1, bounds.width - 35 - 5),
            height: textSize.height
        )
        label.draw(in: textRect, withAttributes: attributes)
    }
}

// MARK: - 胶囊本体：绘制、悬停、拖拽换边

private final class LauncherRootView: NSView {
    var isCollapsed = false {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    var side: PanelSide = .right {
        didSet { needsDisplay = true }
    }

    var onExpandRequest: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?

    private(set) var mouseInside = false
    private var dragStartPoint: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var didDrag = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("AI Space Switcher")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        if isCollapsed {
            addCursorRect(bounds, cursor: .pointingHand)
        } else {
            let header = NSRect(x: 0, y: 0, width: bounds.width, height: 29)
            addCursorRect(header, cursor: .openHand)
        }
    }

    func setPointerInside(_ inside: Bool) {
        guard mouseInside != inside else { return }
        mouseInside = inside
        needsDisplay = true
    }

    func clearHoverState() {
        setPointerInside(false)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartPoint = NSEvent.mouseLocation
        dragStartWindowOrigin = window?.frame.origin
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard
            let startPoint = dragStartPoint,
            let startOrigin = dragStartWindowOrigin,
            let window = window
        else { return }

        let currentPoint = NSEvent.mouseLocation
        if !didDrag {
            guard abs(currentPoint.x - startPoint.x) > 4 else { return }
            didDrag = true
            NSCursor.closedHand.set()
            onDragBegan?()
        }

        let dx = currentPoint.x - startPoint.x
        window.setFrameOrigin(
            NSPoint(x: startOrigin.x + dx, y: startOrigin.y)
        )
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStartPoint = nil
            dragStartWindowOrigin = nil
            if didDrag {
                NSCursor.openHand.set()
            }
            didDrag = false
        }

        if didDrag {
            onDragEnded?(NSEvent.mouseLocation)
        } else if isCollapsed {
            onExpandRequest?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isCollapsed {
            drawCollapsedDot()
        } else {
            drawExpandedCapsule()
        }
    }

    private func drawExpandedCapsule() {
        let rect = bounds.insetBy(dx: 3, dy: 3)
        guard rect.width > 8, rect.height > 8 else { return }

        let path = NSBezierPath(
            roundedRect: rect,
            xRadius: 30,
            yRadius: 30
        )

        if let gradient = NSGradient(
            starting: NSColor(srgbRed: 0.105, green: 0.130, blue: 0.205, alpha: 0.93),
            ending: NSColor(srgbRed: 0.028, green: 0.038, blue: 0.070, alpha: 0.95)
        ) {
            gradient.draw(in: path, angle: -90)
        } else {
            NSColor(srgbRed: 0.05, green: 0.06, blue: 0.11, alpha: 0.94).setFill()
            path.fill()
        }

        NSColor.white.withAlphaComponent(0.15).setStroke()
        path.lineWidth = 1
        path.stroke()

        // 靠近屏幕边缘的一条细高光，帮眼睛判断面板贴在哪一边。
        let accentX: CGFloat = (side == .right)
            ? bounds.maxX - 5.0
            : 2.5
        let accentRect = NSRect(
            x: accentX,
            y: bounds.midY - 18,
            width: 2,
            height: 36
        )
        let accentPath = NSBezierPath(
            roundedRect: accentRect,
            xRadius: 1,
            yRadius: 1
        )
        if let accent = NSGradient(
            colors: [
                NSColor(srgbRed: 0.35, green: 0.65, blue: 1.0, alpha: 0.85),
                NSColor(srgbRed: 0.65, green: 0.40, blue: 1.0, alpha: 0.85)
            ]
        ) {
            accent.draw(in: accentPath, angle: 90)
        }

        // 顶部拖拽把手。
        for index in -1...1 {
            let dot = NSRect(
                x: bounds.midX + CGFloat(index) * 5 - 1,
                y: 17.5,
                width: 2,
                height: 2
            )
            NSColor.white.withAlphaComponent(0.28).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    private func drawCollapsedDot() {
        let alpha: CGFloat = mouseInside ? 0.93 : 0.76
        let rect = bounds.insetBy(dx: 2.5, dy: 2.5)
        let path = NSBezierPath(ovalIn: rect)

        if let gradient = NSGradient(
            starting: NSColor(srgbRed: 0.130, green: 0.165, blue: 0.265, alpha: alpha),
            ending: NSColor(srgbRed: 0.035, green: 0.045, blue: 0.085, alpha: alpha)
        ) {
            gradient.draw(in: path, angle: -90)
        } else {
            NSColor(srgbRed: 0.06, green: 0.08, blue: 0.14, alpha: alpha).setFill()
            path.fill()
        }

        NSColor.white.withAlphaComponent(mouseInside ? 0.38 : 0.22).setStroke()
        path.lineWidth = 1
        path.stroke()

        // 2×2 的四个点对应四个 AI；收起时仍能一眼认出来。
        let colors: [NSColor] = [
            NSColor(srgbRed: 0.36, green: 0.66, blue: 1.00, alpha: 0.95),
            NSColor(srgbRed: 0.68, green: 0.44, blue: 1.00, alpha: 0.95),
            NSColor(srgbRed: 0.30, green: 0.85, blue: 0.98, alpha: 0.95),
            NSColor(srgbRed: 0.42, green: 0.90, blue: 0.65, alpha: 0.95)
        ]
        let offsets: [(CGFloat, CGFloat)] = [
            (-3.1, -3.1),
            (3.1, -3.1),
            (-3.1, 3.1),
            (3.1, 3.1)
        ]
        for (index, offset) in offsets.enumerated() {
            let dot = NSRect(
                x: bounds.midX + offset.0 - 1.45,
                y: bounds.midY + offset.1 - 1.45,
                width: 2.9,
                height: 2.9
            )
            colors[index].setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

// MARK: - 控制器

private final class LauncherController: NSObject, NSMenuDelegate {
    private var config: AppConfig
    private var items: [LauncherItem] = []

    private let panel: FloatingPanel
    private var root: LauncherRootView?
    private var buttons: [AppButtonView] = []

    private var currentScreen: NSScreen
    private var topY: CGFloat = 0

    private var isCollapsed = false
    private var isPanelHidden = false
    private var pointerInside = false
    private var suppressHoverUntilExit = false
    private var isDragging = false
    private var collapseTimer: Timer?
    private var hoverTimer: Timer?
    private var activityToken: NSObjectProtocol?

    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu?
    private var showHideItem: NSMenuItem?
    private var collapseMenuItem: NSMenuItem?
    private var leftMenuItem: NSMenuItem?
    private var rightMenuItem: NSMenuItem?

    private var hotkeyHandler: EventHandlerRef?
    private var hotkeyRefs: [EventHotKeyRef] = []
    private var hotkeyIndexById: [UInt32: Int] = [:]
    private var failedHotkeys: [String] = []

    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?

    private var lastSwitchAt: [Int: Date] = [:]
    private var startupError: Error?

    override init() {
        let loaded: AppConfig
        var loadError: Error?

        do {
            loaded = try ConfigStore.loadOrCreate()
        } catch {
            loaded = ConfigStore.defaultConfig()
            loadError = error
        }

        config = loaded
        startupError = loadError
        currentScreen = NSScreen.main ?? NSScreen.screens.first!
        panel = FloatingPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: Layout.panelWidth,
                height: Layout.expandedHeight(count: loaded.apps.count)
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        super.init()

        setup()
    }

    deinit {
        shutdown()
    }

    // MARK: 启动与生命周期

    private func setup() {
        NSApp.setActivationPolicy(.accessory)

        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true

        rebuildItems()
        installHotKeyHandler()
        registerHotKeys()
        buildStatusItem()

        // 纯热键后台常驻：防止 App Nap/自动终止把全局热键监听挂起。
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [
                .userInitiatedAllowingIdleSystemSleep,
                .automaticTerminationDisabled,
                .suddenTerminationDisabled
            ],
            reason: "AI Space Switcher global hotkeys"
        )

        if floatingPanelEnabled {
            rebuildPanelContent()
            centerPanelVertically()
            observeWorkspace()

            panel.orderFrontRegardless()
            isPanelHidden = false
            startHoverPolling()
            scheduleCollapse(after: 3.0)
        } else {
            isPanelHidden = true
            panel.orderOut(nil)
        }

        if let startupError {
            NSLog("AISpaceSwitcher config error: \(startupError.localizedDescription)")
        }
    }

    func shutdown() {
        collapseTimer?.invalidate()
        collapseTimer = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
        if let activityToken {
            ProcessInfo.processInfo.endActivity(activityToken)
            self.activityToken = nil
        }

        unregisterHotKeys()
        if let hotkeyHandler {
            RemoveEventHandler(hotkeyHandler)
            self.hotkeyHandler = nil
        }

        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }

        panel.orderOut(nil)
    }

    private func rebuildItems() {
        items = config.apps.map { app in
            let icon = NSWorkspace.shared.icon(forFile: app.appPath)
            icon.size = NSSize(width: 64, height: 64)
            return LauncherItem(app: app, icon: icon)
        }
    }

    private func rebuildPanelContent() {
        let height = Layout.expandedHeight(count: items.count)
        let newRoot = LauncherRootView(
            frame: NSRect(x: 0, y: 0, width: Layout.panelWidth, height: height)
        )
        newRoot.side = PanelSide(rawValue: config.side ?? "right") ?? .right
        newRoot.isCollapsed = isCollapsed
        newRoot.onExpandRequest = { [weak self] in
            self?.setCollapsed(false)
        }
        newRoot.onDragBegan = { [weak self] in
            guard let self else { return }
            self.isDragging = true
            self.collapseTimer?.invalidate()
            self.collapseTimer = nil
        }
        newRoot.onDragEnded = { [weak self] point in
            self?.finishDrag(at: point)
        }

        var newButtons: [AppButtonView] = []
        for (index, item) in items.enumerated() {
            let button = AppButtonView(item: item)
            let y = Layout.topInset + Layout.headerHeight + CGFloat(index) * Layout.rowHeight
            button.frame = NSRect(
                x: 7,
                y: y,
                width: Layout.panelWidth - 14,
                height: Layout.rowHeight - 2
            )
            button.isHidden = isCollapsed
            button.onActivate = { [weak self] in
                self?.performSwitch(to: index)
            }
            newRoot.addSubview(button)
            newButtons.append(button)
        }

        panel.contentView = newRoot
        root = newRoot
        buttons = newButtons
    }

    // MARK: 菜单位置与显隐

    private func expandedHeight() -> CGFloat {
        Layout.expandedHeight(count: items.count)
    }

    private func panelFrame(collapsed: Bool, on screen: NSScreen? = nil) -> NSRect {
        let targetScreen = screen ?? currentScreen
        let visible = targetScreen.visibleFrame
        let size = collapsed
            ? NSSize(width: Layout.collapsedSize, height: Layout.collapsedSize)
            : NSSize(width: Layout.panelWidth, height: expandedHeight())

        let currentSide = PanelSide(rawValue: config.side ?? "right") ?? .right
        let x: CGFloat
        if currentSide == .right {
            x = visible.maxX - Layout.sideMargin - size.width
        } else {
            x = visible.minX + Layout.sideMargin
        }

        let maximumTop = visible.maxY - Layout.sideMargin
        let minimumTop = visible.minY + size.height + Layout.sideMargin
        var adjustedTop = topY
        if maximumTop >= minimumTop {
            adjustedTop = min(max(topY, minimumTop), maximumTop)
        } else {
            adjustedTop = visible.midY + size.height / 2
        }

        return NSRect(
            x: x,
            y: adjustedTop - size.height,
            width: size.width,
            height: size.height
        )
    }

    private func centerPanelVertically() {
        let visible = currentScreen.visibleFrame
        topY = visible.midY + expandedHeight() / 2
        applyCurrentFrame(display: true)
    }

    private func applyCurrentFrame(display: Bool) {
        panel.setFrame(panelFrame(collapsed: isCollapsed), display: display)
    }

    private func setCollapsed(_ collapsed: Bool, suppressHover: Bool = false) {
        guard floatingPanelEnabled else { return }

        if isCollapsed == collapsed {
            if collapsed {
                applyCurrentFrame(display: true)
            }
            return
        }

        collapseTimer?.invalidate()
        collapseTimer = nil
        isCollapsed = collapsed

        root?.isCollapsed = collapsed
        buttons.forEach {
            $0.isHidden = collapsed
            if collapsed { $0.setHovering(false) }
        }

        let target = panelFrame(collapsed: collapsed)
        panel.setFrame(target, display: true)
        if !isPanelHidden {
            panel.orderFrontRegardless()
        }

        let pointer = NSEvent.mouseLocation
        pointerInside = target.contains(pointer)
        root?.setPointerInside(pointerInside)

        if collapsed {
            suppressHoverUntilExit = suppressHover
                ? target.contains(pointer)
                : false
        } else {
            suppressHoverUntilExit = false
        }

        root?.needsDisplay = true
        if let root {
            panel.invalidateCursorRects(for: root)
        }
    }

    private func startHoverPolling() {
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            self?.pollPointer()
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    /// 不用 NSTrackingArea / 辅助功能权限：直接以 12.5Hz 读取鼠标位置。
    /// 这样在非激活面板、全屏空间切换和拖拽过程中都不会漏掉 mouseExited。
    private func pollPointer() {
        guard !isPanelHidden, let root else { return }

        let screenPoint = NSEvent.mouseLocation
        let insidePanel = panel.frame.contains(screenPoint)

        if insidePanel != pointerInside {
            pointerInside = insidePanel
            root.setPointerInside(insidePanel)

            if insidePanel {
                collapseTimer?.invalidate()
                collapseTimer = nil
                if isCollapsed && !suppressHoverUntilExit && !isDragging {
                    setCollapsed(false)
                }
            } else {
                suppressHoverUntilExit = false
                if !isCollapsed && !isDragging {
                    scheduleCollapse()
                }
            }
        } else {
            root.setPointerInside(insidePanel)
        }

        guard !isCollapsed, insidePanel else {
            buttons.forEach { $0.setHovering(false) }
            return
        }

        let windowPoint = panel.convertPoint(fromScreen: screenPoint)
        let rootPoint = root.convert(windowPoint, from: nil)
        for button in buttons {
            button.setHovering(button.frame.contains(rootPoint))
        }
    }

    private func scheduleCollapse(after delay: TimeInterval = 0.7) {
        collapseTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            guard !self.isPanelHidden, !self.pointerInside,
                  !self.isDragging, !self.isCollapsed else { return }
            self.setCollapsed(true)
        }
        collapseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finishDrag(at screenPoint: NSPoint) {
        isDragging = false
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) })
            ?? currentScreen

        let switchedScreen = targetScreen.frame != currentScreen.frame
        currentScreen = targetScreen

        let newSide: PanelSide = panel.frame.midX < targetScreen.frame.midX ? .left : .right
        config.side = newSide.rawValue
        root?.side = newSide

        if switchedScreen {
            topY = targetScreen.visibleFrame.midY + expandedHeight() / 2
        }

        applyCurrentFrame(display: true)
        saveSidePreference()

        if !panel.frame.contains(NSEvent.mouseLocation), !isCollapsed {
            scheduleCollapse()
        }
    }

    private func saveSidePreference() {
        do {
            try ConfigStore.save(config)
        } catch {
            NSLog("AISpaceSwitcher save side failed: \(error.localizedDescription)")
        }
    }

    private func centerOnCurrentScreen() {
        currentScreen = NSScreen.main ?? currentScreen
        topY = currentScreen.visibleFrame.midY + expandedHeight() / 2
        applyCurrentFrame(display: true)
    }

    // MARK: 状态栏菜单

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            if let image = NSImage(
                systemSymbolName: "rectangle.stack.fill",
                accessibilityDescription: "AI Space Switcher"
            ) {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "AI"
            }
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = "AI Space Switcher"
        }
        buildStatusMenu()
        statusItem.menu = statusMenu
    }

    private func buildStatusMenu() {
        let menu = NSMenu()
        menu.delegate = self

        showHideItem = nil
        collapseMenuItem = nil
        leftMenuItem = nil
        rightMenuItem = nil

        if floatingPanelEnabled {
            let show = NSMenuItem(
                title: isPanelHidden ? "显示悬浮条" : "隐藏悬浮条",
                action: #selector(togglePanelAction(_:)),
                keyEquivalent: ""
            )
            show.target = self
            menu.addItem(show)
            showHideItem = show
            menu.addItem(.separator())
        }

        let switchHeader = NSMenuItem(
            title: "快速切换（全局热键）",
            action: nil,
            keyEquivalent: ""
        )
        switchHeader.isEnabled = false
        menu.addItem(switchHeader)

        for (index, item) in items.enumerated() {
            let title = "\(item.app.name)   \(hotkeyLabel(item.app.hotkey))"
            let menuItem = NSMenuItem(
                title: title,
                action: #selector(switchFromMenu(_:)),
                keyEquivalent: ""
            )
            menuItem.tag = index
            menuItem.target = self
            let icon = item.icon.copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            menuItem.image = icon
            menu.addItem(menuItem)
        }

        if let startupError {
            let warning = NSMenuItem(
                title: "⚠️ 启动配置有误，当前用默认项",
                action: nil,
                keyEquivalent: ""
            )
            warning.isEnabled = false
            warning.toolTip = startupError.localizedDescription
            menu.addItem(warning)
        }

        if !failedHotkeys.isEmpty {
            let warning = NSMenuItem(
                title: "⚠️ 热键注册失败：\(failedHotkeys.map { hotkeyLabel($0) }.joined(separator: "、"))",
                action: nil,
                keyEquivalent: ""
            )
            warning.isEnabled = false
            menu.addItem(warning)
        }

        menu.addItem(.separator())

        if floatingPanelEnabled {
            let collapse = NSMenuItem(
                title: "收起为圆点",
                action: #selector(collapseAction(_:)),
                keyEquivalent: ""
            )
            collapse.target = self
            menu.addItem(collapse)
            collapseMenuItem = collapse

            let sideMenu = NSMenu()
            let left = NSMenuItem(
                title: "贴靠左侧",
                action: #selector(selectSideAction(_:)),
                keyEquivalent: ""
            )
            left.target = self
            left.representedObject = "left"
            sideMenu.addItem(left)
            leftMenuItem = left

            let right = NSMenuItem(
                title: "贴靠右侧",
                action: #selector(selectSideAction(_:)),
                keyEquivalent: ""
            )
            right.target = self
            right.representedObject = "right"
            sideMenu.addItem(right)
            rightMenuItem = right

            let sideRoot = NSMenuItem(title: "悬浮条位置", action: nil, keyEquivalent: "")
            sideRoot.submenu = sideMenu
            menu.addItem(sideRoot)

            let move = NSMenuItem(
                title: "移到当前主屏幕",
                action: #selector(moveToMainScreenAction(_:)),
                keyEquivalent: ""
            )
            move.target = self
            menu.addItem(move)

            menu.addItem(.separator())
        }

        let reload = NSMenuItem(
            title: "重载配置",
            action: #selector(reloadConfigAction(_:)),
            keyEquivalent: ""
        )
        reload.target = self
        menu.addItem(reload)

        let openConfig = NSMenuItem(
            title: "打开配置文件",
            action: #selector(openConfigAction(_:)),
            keyEquivalent: ""
        )
        openConfig.target = self
        menu.addItem(openConfig)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "退出 AI Space Switcher",
            action: #selector(quitAction(_:)),
            keyEquivalent: ""
        )
        quit.target = self
        menu.addItem(quit)

        statusMenu = menu
        statusItem?.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        showHideItem?.title = isPanelHidden ? "显示悬浮条" : "隐藏悬浮条"
        collapseMenuItem?.isEnabled = !isPanelHidden && !isCollapsed
        leftMenuItem?.state = (PanelSide(rawValue: config.side ?? "right") == .left) ? .on : .off
        rightMenuItem?.state = (PanelSide(rawValue: config.side ?? "right") == .right) ? .on : .off
    }

    @objc private func togglePanelAction(_ sender: Any?) {
        if isPanelHidden {
            showPanel()
        } else {
            hidePanel()
        }
    }

    private func showPanel() {
        guard floatingPanelEnabled else { return }
        isPanelHidden = false
        if !NSScreen.screens.contains(where: { $0.frame == currentScreen.frame }) {
            centerOnCurrentScreen()
        }
        applyCurrentFrame(display: true)
        panel.orderFrontRegardless()
        startHoverPolling()
        scheduleCollapse(after: 3.0)
    }

    private func hidePanel() {
        guard floatingPanelEnabled else { return }
        isPanelHidden = true
        pointerInside = false
        root?.clearHoverState()
        hoverTimer?.invalidate()
        hoverTimer = nil
        panel.orderOut(nil)
    }

    @objc private func collapseAction(_ sender: Any?) {
        setCollapsed(true)
    }

    @objc private func selectSideAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        config.side = (raw == "left") ? "left" : "right"
        root?.side = PanelSide(rawValue: config.side ?? "right") ?? .right
        applyCurrentFrame(display: true)
        saveSidePreference()
    }

    @objc private func moveToMainScreenAction(_ sender: Any?) {
        centerOnCurrentScreen()
        if isPanelHidden {
            showPanel()
        }
    }

    @objc private func switchFromMenu(_ sender: NSMenuItem) {
        performSwitch(to: sender.tag)
    }

    @objc private func reloadConfigAction(_ sender: Any?) {
        reloadConfig()
    }

    @objc private func openConfigAction(_ sender: Any?) {
        NSWorkspace.shared.open(ConfigStore.url)
    }

    @objc private func quitAction(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    private func reloadConfig() {
        let loaded: AppConfig
        do {
            loaded = try ConfigStore.loadOrCreate()
        } catch {
            presentConfigError(error)
            return
        }

        unregisterHotKeys()
        config = loaded
        startupError = nil
        rebuildItems()

        if !NSScreen.screens.contains(where: { $0.frame == currentScreen.frame }) {
            currentScreen = NSScreen.main ?? NSScreen.screens.first!
        }
        topY = min(
            max(topY, currentScreen.visibleFrame.minY + expandedHeight() + Layout.sideMargin),
            currentScreen.visibleFrame.maxY - Layout.sideMargin
        )

        rebuildPanelContent()
        registerHotKeys()
        applyCurrentFrame(display: true)

        if !isPanelHidden {
            panel.orderFrontRegardless()
        }

        // 菜单动作返回后菜单仍在收尾，延后一拍替换菜单更稳。
        DispatchQueue.main.async { [weak self] in
            self?.buildStatusMenu()
        }
    }

    private func presentConfigError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "配置加载失败"
        alert.informativeText = """
        \(error.localizedDescription)

        文件：\(ConfigStore.url.path)
        """
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: 全局热键

    private func installHotKeyHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else {
                    return OSStatus(eventNotHandledErr)
                }

                var hotKeyID = EventHotKeyID()
                let result = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard result == noErr, hotKeyID.signature == hotKeySignature else {
                    return result == noErr ? OSStatus(eventNotHandledErr) : result
                }

                let controller = Unmanaged<LauncherController>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                let keyIndex = hotKeyID.id
                DispatchQueue.main.async {
                    controller.handleHotKey(id: keyIndex)
                }
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &hotkeyHandler
        )

        if status != noErr {
            NSLog("AISpaceSwitcher InstallEventHandler failed: \(status)")
        }
    }

    private func registerHotKeys() {
        unregisterHotKeys()

        for (index, item) in items.enumerated() {
            guard let hotkey = HotkeySpec(token: item.app.hotkey) else {
                failedHotkeys.append(item.app.hotkey)
                continue
            }

            var reference: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(
                signature: hotKeySignature,
                id: hotkey.eventID
            )
            let status = RegisterEventHotKey(
                hotkey.keyCode,
                UInt32(optionKey),
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &reference
            )

            if status == noErr, let reference {
                hotkeyRefs.append(reference)
                hotkeyIndexById[hotkey.eventID] = index
            } else {
                failedHotkeys.append(hotkey.token)
                NSLog(
                    "AISpaceSwitcher hotkey \(hotkey.label) failed: \(status)"
                )
            }
        }
    }

    private func unregisterHotKeys() {
        for reference in hotkeyRefs {
            UnregisterEventHotKey(reference)
        }
        hotkeyRefs.removeAll()
        hotkeyIndexById.removeAll()
        failedHotkeys.removeAll()
    }

    private func handleHotKey(id: UInt32) {
        guard let index = hotkeyIndexById[id], items.indices.contains(index) else {
            return
        }
        performSwitch(to: index)
    }

    // MARK: 激活 / 启动应用

    private func performSwitch(to index: Int) {
        guard items.indices.contains(index) else { return }

        let now = Date()
        if let previous = lastSwitchAt[index], now.timeIntervalSince(previous) < 0.4 {
            return
        }
        lastSwitchAt[index] = now

        if floatingPanelEnabled {
            if !isCollapsed {
                setCollapsed(true, suppressHover: true)
            } else {
                applyCurrentFrame(display: true)
            }
        }

        let item = items[index]
        let running = NSRunningApplication
            .runningApplications(withBundleIdentifier: item.app.bundleIdentifier)
            .filter { !$0.isTerminated }

        if let target = running.first(where: { $0.isActive }) ?? running.first {
            if target.isHidden {
                target.unhide()
            }

            let activated = target.activate(options: [
                .activateAllWindows,
                .activateIgnoringOtherApps
            ])

            if activated {
                reassertPanelSoon()
                return
            }

            // Chrome PWA 的 shim 偶尔不响应 activate；交给 Chrome 自己做单实例聚焦。
            if item.isChromePWA {
                openApplication(item)
            } else {
                NSLog(
                    "AISpaceSwitcher activate failed for \(item.app.name) (\(item.app.bundleIdentifier))"
                )
                NSSound.beep()
            }
            return
        }

        openApplication(item)
    }

    private func openApplication(_ item: LauncherItem) {
        let url = URL(fileURLWithPath: item.app.appPath)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false

        NSWorkspace.shared.openApplication(
            at: url,
            configuration: configuration
        ) { [weak self] _, error in
            guard let error else { return }
            NSLog(
                "AISpaceSwitcher open \(item.app.name) failed: \(error.localizedDescription)"
            )
            DispatchQueue.main.async {
                self?.reassertPanelSoon()
                NSSound.beep()
            }
        }

        reassertPanelSoon()
    }

    private func reassertPanelSoon() {
        guard floatingPanelEnabled, !isPanelHidden else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, !self.isPanelHidden else { return }
            self.panel.level = .statusBar
            self.panel.orderFrontRegardless()
        }
    }

    // MARK: 全屏空间与屏幕变化

    private func observeWorkspace() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        let spaceObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reassertPanelSoon()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                guard let self, !self.isPanelHidden else { return }
                self.panel.orderFrontRegardless()
            }
        }
        workspaceObservers.append(spaceObserver)

        let activationObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reassertPanelSoon()
        }
        workspaceObservers.append(activationObserver)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if !NSScreen.screens.contains(where: {
                $0.frame == self.currentScreen.frame
            }) {
                self.currentScreen = NSScreen.main ?? NSScreen.screens.first!
                self.centerPanelVertically()
            } else {
                self.applyCurrentFrame(display: true)
            }
        }
    }
}

// MARK: - AppDelegate / 入口

private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: LauncherController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        controller = LauncherController()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
        controller = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
enum LauncherMain {
    private static var appDelegate: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        appDelegate = AppDelegate()
        app.delegate = appDelegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
