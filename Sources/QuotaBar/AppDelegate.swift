import AppKit
import CoreText
import SwiftUI
import TouchBarPrivate

extension NSTouchBarItem.Identifier {
    static let quotaTray = NSTouchBarItem.Identifier("com.uselesssoso.quotabar.tray")
    static let quotaCodex = NSTouchBarItem.Identifier("com.uselesssoso.quotabar.codex")
    static let quotaCursor = NSTouchBarItem.Identifier("com.uselesssoso.quotabar.cursor")
    static let quotaGrok = NSTouchBarItem.Identifier("com.uselesssoso.quotabar.grok")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate {
    let quotas = Quotas()
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private var quotaTouchBar: NSTouchBar?
    private var trayItem: NSCustomTouchBarItem?
    private var stripViews: [String: QuotaStripView] = [:]
    private var golfView: GolfView?
    private var golfMode = false
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.title = "◉"

        let menu = NSMenu()
        menu.addItem(withTitle: "Show quotas", action: #selector(showPanel), keyEquivalent: "")
        menu.addItem(withTitle: "Show on Touch Bar", action: #selector(presentTouchBarAgain), keyEquivalent: "t")
        menu.addItem(withTitle: "Fingertip golf", action: #selector(toggleGolf), keyEquivalent: "g")
        menu.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quit), keyEquivalent: "q")
        statusItem.menu = menu

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 150),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "touchbar-is-back"
        panel.contentView = NSHostingView(rootView: QuotaPanel(quotas: quotas))
        panel.isFloatingPanel = true
        panel.level = .floating

        quotas.onChange = { [weak self] in
            self?.reloadStrips()
        }
        quotas.refresh(interactive: true)
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.quotas.refresh(interactive: false)
            }
        }

        installTouchBar()
        observeAppSwitches()
    }

    @objc func showPanel() {
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc func refresh() {
        quotas.refresh(interactive: true)
    }

    @objc func quit() {
        if let bar = quotaTouchBar {
            QBDismissSystemModalTouchBar(bar)
        }
        if let trayItem {
            QBRemoveSystemTrayItem(trayItem)
        }
        NSApp.terminate(nil)
    }

    @objc func presentTouchBarAgain() {
        guard let bar = quotaTouchBar else { return }
        _ = QBPresentSystemModalTouchBar(bar, 0, .quotaTray)
    }

    /// Swaps the items of the already-presented Touch Bar between the quota strips and fingertip golf.
    /// The overlay itself is never dismissed or re-presented.
    @objc func toggleGolf() {
        guard let bar = quotaTouchBar else { return }
        golfMode.toggle()
        if golfMode {
            bar.defaultItemIdentifiers = [.golfStrip]
            golfView?.wake()
        } else {
            golfView?.sleep()
            bar.defaultItemIdentifiers = [.quotaCodex, .quotaCursor, .quotaGrok]
        }
    }

    private func installTouchBar() {
        guard QBTouchBarPrivateAvailable() else { return }

        let bar = NSTouchBar()
        bar.delegate = self
        bar.customizationIdentifier = NSTouchBar.CustomizationIdentifier("com.uselesssoso.quotabar")
        bar.defaultItemIdentifiers = [.quotaCodex, .quotaCursor, .quotaGrok]
        bar.escapeKeyReplacementItemIdentifier = nil
        quotaTouchBar = bar

        QBSetSystemModalShowsCloseBoxWhenFrontMost(false)

        let tray = NSCustomTouchBarItem(identifier: .quotaTray)
        tray.view = NSButton(title: "◉", target: self, action: #selector(presentTouchBarAgain))
        trayItem = tray
        QBAddSystemTrayItem(tray)
        QBSetControlStripPresence(.quotaTray, true)

        _ = QBPresentSystemModalTouchBar(bar, 0, .quotaTray)
    }

    private func observeAppSwitches() {
        let workspace = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.presentTouchBarAgain()
            }
        }
        let unlock = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.presentTouchBarAgain()
            }
        }
        observers.append(contentsOf: [workspace, unlock])
    }

    private func reloadStrips() {
        for meter in quotas.meters {
            stripViews[meter.id]?.update(meter)
        }
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let meterId: String
        switch identifier {
        case .quotaCodex: meterId = "Codex"
        case .quotaCursor: meterId = "Cursor"
        case .quotaGrok: meterId = "Grok Bot"
        case .quotaTray:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = NSButton(title: "◉", target: self, action: #selector(presentTouchBarAgain))
            return item
        case .golfStrip:
            let item = NSCustomTouchBarItem(identifier: identifier)
            let view = GolfView(frame: NSRect(x: 0, y: 0, width: 1030, height: 30))
            view.onToggleTap = { [weak self] in
                // Let the touch finish before the bar's items are swapped.
                Task { @MainActor in
                    self?.toggleGolf()
                }
            }
            golfView = view
            item.view = view
            golfView?.wake()
            return item
        default:
            return nil
        }

        let item = NSCustomTouchBarItem(identifier: identifier)
        let view = QuotaStripView(
            frame: NSRect(x: 0, y: 0, width: 140, height: 30),
            isFirst: identifier == .quotaCodex,
            showsTrailingDivider: identifier != .quotaGrok
        )
        if let meter = quotas.meters.first(where: { $0.id == meterId }) {
            view.update(meter)
        }
        if identifier == .quotaGrok {
            // Hidden switch: the far-right end of the strip toggles fingertip golf.
            view.onToggleTap = { [weak self] in
                Task { @MainActor in
                    self?.toggleGolf()
                }
            }
        }
        stripViews[meterId] = view
        item.view = view
        return item
    }
}

/// Style A "用量变色" (approved 2026-12-09): big condensed Anton percentage, small "%" at its
/// upper right, service name + English reset line to the right, no progress bar, short hairline
/// divider at the trailing edge between groups. The big number is colored by usage.
enum UsagePalette {
    // Approved colors on black.
    static let low = NSColor(srgbRed: 147.0 / 255.0, green: 195.0 / 255.0, blue: 154.0 / 255.0, alpha: 1)     // < 50%  sage green
    static let medium = NSColor(srgbRed: 226.0 / 255.0, green: 182.0 / 255.0, blue: 104.0 / 255.0, alpha: 1)  // 50–80% honey amber
    static let high = NSColor(srgbRed: 229.0 / 255.0, green: 140.0 / 255.0, blue: 122.0 / 255.0, alpha: 1)    // > 80%  terracotta red
    static let unavailable = NSColor(white: 0.62, alpha: 1)                                          // n/a: neutral gray

    /// `percent` is the rounded integer that is displayed, so the color always matches the digits.
    static func color(forPercent percent: Int) -> NSColor {
        if percent < 50 { return low }
        if percent <= 80 { return medium }
        return high
    }
}

/// Loads the bundled Anton (SIL OFL 1.1) and registers it for this process only.
enum BundledFonts {
    private static var registered = false

    static func anton(ofSize size: CGFloat) -> NSFont {
        registerAntonIfNeeded()
        if let font = NSFont(name: "Anton-Regular", size: size) ?? NSFont(name: "Anton", size: size) {
            return font
        }
        // Fallback if the font file is missing: tall condensed system font, keeps the layout readable.
        return NSFont.systemFont(ofSize: size, weight: .heavy)
    }

    private static func registerAntonIfNeeded() {
        guard !registered else { return }
        registered = true
        guard let url = Bundle.main.url(forResource: "Anton-Regular", withExtension: "ttf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
}

final class QuotaStripView: NSView {
    /// Layout copied from the approved HTML mock (1 CSS px = 1 pt). Distances are from the top of the 30 pt strip.
    private enum Layout {
        static let stripHeight: CGFloat = 30
        static let leadingInsetFirst: CGFloat = 14     // Codex, next to the system close box
        static let leadingInsetOther: CGFloat = 22     // Cursor, Grok Bot, after the divider
        static let numberSize: CGFloat = 27            // Anton
        static let signSize: CGFloat = 12              // Anton "%"
        static let numberLetterSpacing: CGFloat = 0.3
        static let signGap: CGFloat = 1.5              // gap between digits and "%"
        static let numberBaselineFromTop: CGFloat = 26.5
        static let signBaselineFromTop: CGFloat = 14.5 // "%" line box starts 2 pt below the number line box
        static let metaGap: CGFloat = 11               // gap between the "%" and the text block
        static let nameSize: CGFloat = 9.5
        static let nameLetterSpacing: CGFloat = 0.2
        static let nameBaselineFromTop: CGFloat = 13
        static let resetSize: CGFloat = 8
        static let resetBaselineFromTop: CGFloat = 24
        static let dividerInset: CGFloat = 7           // divider runs from 7 pt to 23 pt from the top
        static let dividerWidth: CGFloat = 1
    }

    private let leadingInset: CGFloat
    private let showsTrailingDivider: Bool

    private var title = ""
    private var resetText = ""
    private var percent: Int?

    /// - Parameters:
    ///   - isFirst: true for the leftmost group (Codex).
    ///   - showsTrailingDivider: false for the rightmost group (Grok Bot).
    init(frame frameRect: NSRect, isFirst: Bool, showsTrailingDivider: Bool) {
        self.leadingInset = isFirst ? Layout.leadingInsetFirst : Layout.leadingInsetOther
        self.showsTrailingDivider = showsTrailingDivider
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 140, height: 30) }

    /// 0.1.6: when set, a tap in the far-right `toggleWidth` points of this strip fires the callback.
    /// Invisible; only the right-most strip gets it. Drawing is untouched.
    var onToggleTap: (() -> Void)? {
        didSet { allowedTouchTypes = onToggleTap == nil ? [] : [.direct] }
    }
    private static let toggleWidth: CGFloat = 40
    private var toggleTouchID: (any NSObjectProtocol)?

    override func touchesBegan(with event: NSEvent) {
        guard onToggleTap != nil, toggleTouchID == nil else { return }
        for touch in event.touches(matching: .began, in: self)
        where touch.location(in: self).x >= bounds.width - Self.toggleWidth {
            toggleTouchID = touch.identity
            return
        }
    }

    override func touchesEnded(with event: NSEvent) {
        guard let id = toggleTouchID else { return }
        for touch in event.touches(matching: .ended, in: self) where touch.identity.isEqual(id) {
            toggleTouchID = nil
            if touch.location(in: self).x >= bounds.width - Self.toggleWidth { onToggleTap?() }
            return
        }
    }

    override func touchesCancelled(with event: NSEvent) {
        toggleTouchID = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let height = bounds.height
        // Keep the approved vertical placement if the system gives a strip taller than 30 pt.
        let topShift = max(0, (height - Layout.stripHeight) / 2)
        func baselineY(fromTop: CGFloat) -> CGFloat { height - topShift - fromTop }

        let numberColor: NSColor
        let numberText: String
        if let percent {
            numberColor = UsagePalette.color(forPercent: percent)
            numberText = "\(percent)"
        } else {
            numberColor = UsagePalette.unavailable
            numberText = "n/a"
        }

        var x = leadingInset
        let numberWidth = Self.drawText(
            numberText,
            font: BundledFonts.anton(ofSize: Layout.numberSize),
            color: numberColor,
            letterSpacing: Layout.numberLetterSpacing,
            at: CGPoint(x: x, y: baselineY(fromTop: Layout.numberBaselineFromTop)),
            in: context
        )
        x += numberWidth

        if percent != nil {
            x += Layout.signGap
            let signWidth = Self.drawText(
                "%",
                font: BundledFonts.anton(ofSize: Layout.signSize),
                color: numberColor,
                letterSpacing: 0,
                at: CGPoint(x: x, y: baselineY(fromTop: Layout.signBaselineFromTop)),
                in: context
            )
            x += signWidth
        }

        x += Layout.metaGap
        Self.drawText(
            title,
            font: NSFont.systemFont(ofSize: Layout.nameSize, weight: .medium),
            color: .white,
            letterSpacing: Layout.nameLetterSpacing,
            at: CGPoint(x: x, y: baselineY(fromTop: Layout.nameBaselineFromTop)),
            in: context
        )
        Self.drawText(
            resetText,
            font: NSFont.systemFont(ofSize: Layout.resetSize, weight: .regular),
            color: NSColor(white: 1, alpha: 0.55),
            letterSpacing: 0,
            at: CGPoint(x: x, y: baselineY(fromTop: Layout.resetBaselineFromTop)),
            in: context
        )

        if showsTrailingDivider {
            context.saveGState()
            context.setFillColor(NSColor(white: 1, alpha: 0.16).cgColor)
            let dividerHeight = max(0, height - 2 * Layout.dividerInset)
            context.fill(CGRect(x: bounds.width - Layout.dividerWidth, y: Layout.dividerInset,
                                width: Layout.dividerWidth, height: dividerHeight))
            context.restoreGState()
        }
    }

    /// Draws `text` with its baseline at `origin` and returns the advance width (including letter spacing).
    @discardableResult
    private static func drawText(_ text: String, font: NSFont, color: NSColor, letterSpacing: CGFloat,
                                 at origin: CGPoint, in context: CGContext) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        if letterSpacing != 0 {
            attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = letterSpacing
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    func update(_ meter: Meter) {
        title = meter.id
        if let used = meter.used {
            percent = Int((used * 100).rounded())
        } else {
            percent = nil
        }
        resetText = meter.reset ?? ""
        needsDisplay = true
    }
}

struct QuotaPanel: View {
    @ObservedObject var quotas: Quotas

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(quotas.meters) { meter in
                HStack {
                    Text(meter.id).frame(width: 78, alignment: .leading)
                    if let used = meter.used {
                        ProgressView(value: used)
                        Text("\(Int((used * 100).rounded()))%").monospacedDigit()
                    } else {
                        Text("Unavailable").foregroundStyle(.secondary)
                    }
                    if let reset = meter.reset {
                        Text(reset).font(.caption)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}
