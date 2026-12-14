// The small pill at the top of the screen that shows a level while it changes.

import AppKit
import EdgeSystem

/// What the pill shows.
enum PillContent: Equatable {
    case volume(level: Double, muted: Bool)
    case brightness(level: Double)
    case media(MediaKey)
    /// A slashed symbol and a few words, for an output with no volume control and the like.
    case unavailable(symbol: String, label: String)

    var symbolName: String {
        switch self {
        case .volume(let level, let muted):
            if muted || level <= 0 { return "speaker.slash.fill" }
            if level < 0.25 { return "speaker.fill" }
            if level < 0.5 { return "speaker.wave.1.fill" }
            if level < 0.75 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness(let level):
            return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .media(let key):
            switch key {
            case .playPause: return "playpause.fill"
            case .nextTrack: return "forward.fill"
            case .previousTrack: return "backward.fill"
            }
        case .unavailable(let symbol, _):
            return symbol
        }
    }

    /// The bar's fill, or nil when this content has no bar.
    var barLevel: Double? {
        switch self {
        case .volume(let level, _): return level
        case .brightness(let level): return level
        case .media, .unavailable: return nil
        }
    }

    var barIsDimmed: Bool {
        if case .volume(_, let muted) = self { return muted }
        return false
    }

    var label: String? {
        if case .unavailable(_, let label) = self { return label }
        return nil
    }

    /// How long the pill stays after the last change.
    var linger: TimeInterval {
        switch self {
        case .volume, .brightness: return 1.2
        case .media: return 0.8
        case .unavailable: return 1.6
        }
    }
}

/// Owns the panel. Main thread only.
final class LevelPill {
    /// Names the display whose brightness is being changed; the brightness pill sits on it. Every other
    /// pill, and brightness when this is nil or unknown, goes to the screen the user is working on.
    var displayProvider: () -> CGDirectDisplayID? = { nil }
    /// The self-test raises this so each state stays up long enough to screenshot.
    var minimumLinger: TimeInterval = 0

    private enum Phase { case hidden, visible, fadingOut }

    private var panel: PillPanel?
    private var pillView: PillView?
    private var phase = Phase.hidden
    private var hideTimer: Timer?
    private var fadeTimer: Timer?
    private var placedSize = NSSize.zero
    private var placedForBrightness = false
    /// The display the brightness pill was last placed on, so it moves when another display is aimed at.
    private var placedDisplay: CGDirectDisplayID?

    private static let fadeIn: TimeInterval = 0.12
    private static let fadeOut: TimeInterval = 0.25
    /// Gap between the menu bar (or notch) and the pill.
    private static let topGap: CGFloat = 10

    func show(_ content: PillContent) {
        let (panel, view) = makePanelIfNeeded()
        view.content = content
        let size = view.fittingPillSize

        // Screens come and go, so the pill is placed again each time it appears or changes shape.
        var forBrightness = false
        if case .brightness = content { forBrightness = true }
        let display = forBrightness ? displayProvider() : nil
        if phase != .visible || size != placedSize || forBrightness != placedForBrightness || display != placedDisplay {
            place(panel, size: size, onBrightnessDisplay: forBrightness)
            placedSize = size
            placedForBrightness = forBrightness
            placedDisplay = display
        }

        switch phase {
        case .hidden:
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            fade(to: 1, over: Self.fadeIn)
        case .fadingOut:
            fade(to: 1, over: 0) // straight back, no second fade-in
        case .visible:
            break // a fade-in still running carries on
        }
        phase = .visible

        let linger = max(content.linger, minimumLinger)
        if let timer = hideTimer, timer.isValid {
            timer.fireDate = Date(timeIntervalSinceNow: linger)
        } else {
            let timer = Timer(timeInterval: linger, repeats: false) { [weak self] _ in self?.fadeOut() }
            RunLoop.main.add(timer, forMode: .common)
            hideTimer = timer
        }
    }

    /// Takes the pill away at once (the setting was switched off, or the app is quitting).
    func hideNow() {
        hideTimer?.invalidate()
        hideTimer = nil
        guard let panel, phase != .hidden else { return }
        fade(to: 0, over: 0)
        panel.orderOut(nil)
        phase = .hidden
    }

    private func fadeOut() {
        hideTimer = nil
        guard phase == .visible else { return }
        phase = .fadingOut
        fade(to: 0, over: Self.fadeOut) { [weak self] in
            guard let self, self.phase == .fadingOut else { return }
            self.panel?.orderOut(nil)
            self.phase = .hidden
        }
    }

    /// Moves the panel's alpha to `target`, stepping it from a timer. Starting a fade drops the one in
    /// flight, along with its `finished`, so only the latest fade ever ends.
    ///
    /// Not AppKit's animator: its animations stall while the display is asleep and their completion
    /// handlers do not run, which left the pill's state stuck half way. A timer always finishes.
    private func fade(to target: CGFloat, over duration: TimeInterval, finished: (() -> Void)? = nil) {
        fadeTimer?.invalidate()
        fadeTimer = nil
        guard let panel else { return }
        let from = panel.alphaValue
        if duration <= 0 || Self.reduceMotion || from == target {
            panel.alphaValue = target
            finished?()
            return
        }
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak panel] timer in
            guard let self, let panel else { timer.invalidate(); return }
            let progress = min(1, (CACurrentMediaTime() - start) / duration)
            let eased = progress * (2 - progress)
            panel.alphaValue = from + (target - from) * CGFloat(eased)
            if progress >= 1 {
                timer.invalidate()
                if self.fadeTimer === timer { self.fadeTimer = nil }
                finished?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: Placement

    private func targetScreen(onBrightnessDisplay: Bool) -> NSScreen? {
        if onBrightnessDisplay, let id = displayProvider() {
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            if let match = NSScreen.screens.first(where: { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id }) {
                return match
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func place(_ panel: NSPanel, size: NSSize, onBrightnessDisplay: Bool) {
        guard let screen = targetScreen(onBrightnessDisplay: onBrightnessDisplay) else {
            panel.setContentSize(size)
            return
        }
        // Below the menu bar when it is showing, and below the notch when the menu bar is hidden.
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        let origin = NSPoint(x: (screen.frame.midX - size.width / 2).rounded(),
                             y: (top - Self.topGap - size.height).rounded())
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    // MARK: Panel

    private func makePanelIfNeeded() -> (PillPanel, PillView) {
        if let panel, let pillView { return (panel, pillView) }
        let view = PillView(frame: NSRect(x: 0, y: 0, width: PillView.levelWidth, height: PillView.height))
        let panel = PillPanel(contentRect: view.frame,
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.isMovable = false
        // Above the menu bar, the Dock and full-screen windows.
        panel.level = .screenSaver
        // On every Space and over full-screen apps, left alone by Mission Control, absent from Cmd-`.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setAccessibilityElement(false)
        panel.contentView = view
        self.panel = panel
        self.pillView = view
        return (panel, view)
    }
}

/// A panel that can never take focus.
private final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The pill's face: a capsule of system material with a symbol, then a level bar or a short label.
private final class PillView: NSVisualEffectView {
    static let height: CGFloat = 36
    static let levelWidth: CGFloat = 236
    private static let sideInset: CGFloat = 14
    private static let symbolBox: CGFloat = 26
    private static let spacing: CGFloat = 8

    private let symbolView = NSImageView()
    private let barView = LevelBarView()
    private let labelField = NSTextField(labelWithString: "")
    private var shownSymbol = ""
    private var maskSize = NSSize.zero

    var content: PillContent = .media(.playPause) {
        didSet { apply() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        isEmphasized = false

        symbolView.imageScaling = .scaleNone
        symbolView.imageAlignment = .alignCenter
        symbolView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        symbolView.contentTintColor = .labelColor
        addSubview(symbolView)

        addSubview(barView)

        labelField.font = .systemFont(ofSize: 13, weight: .medium)
        labelField.textColor = .labelColor
        labelField.lineBreakMode = .byTruncatingTail
        addSubview(labelField)

        apply()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The size the pill needs for what it is showing.
    var fittingPillSize: NSSize {
        if content.barLevel != nil {
            return NSSize(width: Self.levelWidth, height: Self.height)
        }
        if content.label != nil {
            // A label's own measure runs a few points short of what it needs to draw untruncated.
            let text = ceil(labelField.intrinsicContentSize.width) + 8
            let width = Self.sideInset + Self.symbolBox + Self.spacing + text + Self.sideInset + 2
            return NSSize(width: min(max(width, 120), 360), height: Self.height)
        }
        return NSSize(width: 72, height: Self.height)
    }

    private func apply() {
        let name = content.symbolName
        if name != shownSymbol {
            symbolView.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            shownSymbol = name
        }
        if let level = content.barLevel {
            barView.isHidden = false
            barView.level = level
            barView.isDimmed = content.barIsDimmed
        } else {
            barView.isHidden = true
        }
        if let label = content.label {
            labelField.isHidden = false
            if labelField.stringValue != label { labelField.stringValue = label }
        } else {
            labelField.isHidden = true
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let bounds = self.bounds
        if bounds.size != maskSize, bounds.width > 0, bounds.height > 0 {
            maskImage = Self.capsule(size: bounds.size)
            maskSize = bounds.size
            window?.invalidateShadow()
        }

        let symbolY = ((bounds.height - Self.symbolBox) / 2).rounded()
        if content.barLevel == nil && content.label == nil {
            symbolView.frame = NSRect(x: ((bounds.width - Self.symbolBox) / 2).rounded(), y: symbolY,
                                      width: Self.symbolBox, height: Self.symbolBox)
            return
        }
        symbolView.frame = NSRect(x: Self.sideInset, y: symbolY, width: Self.symbolBox, height: Self.symbolBox)
        let contentX = Self.sideInset + Self.symbolBox + Self.spacing
        let contentWidth = max(0, bounds.width - contentX - Self.sideInset - 2)
        let barHeight = LevelBarView.thickness
        barView.frame = NSRect(x: contentX, y: ((bounds.height - barHeight) / 2).rounded(),
                               width: contentWidth, height: barHeight)
        let labelHeight = ceil(labelField.intrinsicContentSize.height)
        labelField.frame = NSRect(x: contentX, y: ((bounds.height - labelHeight) / 2).rounded(),
                                  width: contentWidth, height: labelHeight)
    }

    private static func capsule(size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            let radius = rect.height / 2
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
    }
}

/// A rounded track with a rounded fill, in the label colour so it follows light and dark mode.
/// Drawn without vibrancy: vibrancy brightens translucent colours, which made a muted bar look live.
private final class LevelBarView: NSView {
    static let thickness: CGFloat = 6

    var level: Double = 0 {
        didSet { if level != oldValue { needsDisplay = true } }
    }
    var isDimmed = false {
        didSet { if isDimmed != oldValue { needsDisplay = true } }
    }

    override var allowsVibrancy: Bool { false }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        let radius = bounds.height / 2
        NSColor.labelColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        let clamped = CGFloat(min(max(level, 0), 1))
        guard clamped > 0 else { return }
        // Never narrower than a dot, so a very low level still shows as something.
        let width = max(bounds.height, (bounds.width * clamped).rounded())
        let fill = NSRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
        NSColor.labelColor.withAlphaComponent(isDimmed ? 0.3 : 0.95).setFill()
        NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
    }
}
