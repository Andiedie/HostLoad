import AppKit

/// Shared colors resolve in the drawing view's appearance, including offscreen and dark-mode draws.
enum InstrumentStyle {
    static func color(_ light: UInt32, _ dark: UInt32) -> NSColor {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let day = rgb(light), night = rgb(dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day }
    }

    static let canvas = color(0xEFF2F3, 0x1D2225)
    static let card = color(0xFFFFFF, 0x2A3033)
    static let inset = color(0xF0F4F4, 0x343D40)
    static let line = color(0xD8DFDF, 0x424B4C)
    static let accent = color(0x176A63, 0x7BD9C1)
    static let accentWash = color(0xDBEBE6, 0x294A43)
    static let secondary = color(0x566568, 0xB1C0C1)
    static let levels = [color(0x347761, 0x86CFAB), color(0x846433, 0xE4C283), color(0xA14D44, 0xE99B90), color(0xA03347, 0xF18898)]

    static func icon(_ name: String, size: CGFloat, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }
}

final class Surface: NSView {
    let fill: NSColor
    let border: NSColor?
    let radius: CGFloat

    init(_ fill: NSColor, radius: CGFloat = 0, border: NSColor? = nil) {
        self.fill = fill
        self.radius = radius
        self.border = border
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        fill.setFill()
        shape.fill()
        if let border { border.setStroke(); shape.lineWidth = 0.7; shape.stroke() }
    }
}

class TapButton: NSButton {
    var tapped: (() -> Void)?
    @objc func performTap() { tapped?() }
    init(
        _ frame: NSRect, title: String = "", icon: String? = nil, help: String? = nil, blue: Bool = false,
        size: CGFloat = 13, action: @escaping () -> Void
    ) {
        super.init(frame: frame)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        self.title = title
        self.font = .systemFont(ofSize: size, weight: .medium)
        contentTintColor = blue ? .controlAccentColor : .secondaryLabelColor
        if let icon {
            image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(
                .init(pointSize: size, weight: .medium))
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        if let help {
            toolTip = help
            setAccessibilityLabel(help)
        }
        self.target = self
        self.action = #selector(performTap)
        tapped = action
        focusRingType = .exterior
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil))
    }
    private(set) var hovering = false
    var radius: CGFloat = 7
    weak var excluded: NSButton?
    private func setHover(_ show: Bool) {
        guard show != hovering else { return }
        hovering = show
        needsDisplay = true
    }
    private func moved(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        setHover(
            isEnabled && visibleRect.contains(p) && !(excluded?.frame.contains(convert(p, to: superview)) ?? false)
        )
    }
    override func mouseEntered(with e: NSEvent) { moved(e) }
    override func mouseMoved(with e: NSEvent) { moved(e) }
    override func mouseExited(with e: NSEvent) { setHover(false) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setHover(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (isHighlighted || hovering) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.145 : 0.078).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        guard let icon = image, !title.isEmpty, let font else {
            super.draw(dirtyRect)
            return
        }
        let tint = isEnabled ? (contentTintColor ?? .labelColor) : .disabledControlTextColor
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: tint]
        let size = (title as NSString).size(withAttributes: attrs)
        let symbol = icon.withSymbolConfiguration(.init(paletteColors: [tint])) ?? icon
        let origin = floor((bounds.width - size.width - symbol.size.width - 4) / 2)
        let rect = NSRect(
            x: origin, y: round(bounds.midY - symbol.size.height / 2), width: symbol.size.width,
            height: symbol.size.height)
        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        (title as NSString).draw(
            at: NSPoint(x: rect.maxX + 4, y: round(bounds.midY - size.height / 2)), withAttributes: attrs)
    }
    required init?(coder: NSCoder) { fatalError() }
}
// One overlay covers the complete logical row. A refresh button, when present,
// is placed above it and keeps its own target, tracking and accessibility label.
final class RowButton: TapButton {
    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled && (isHighlighted || hovering) else { return }
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.094 : 0.048).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}
