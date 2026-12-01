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
    static let levels = [color(0x26745F, 0x80D3AA), color(0x916600, 0xE8C56B), color(0xAC5516, 0xF4A665), color(0xAC3841, 0xFF9097)]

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

/// Three signal bars echo the application icon at menu-panel and sidebar sizes.
final class HostLoadMark: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height)
        let box = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let tile = NSBezierPath(roundedRect: box, xRadius: side * 0.25, yRadius: side * 0.25)
        NSColor(srgbRed: 0.08, green: 0.22, blue: 0.22, alpha: 1).setFill(); tile.fill()
        for (i, height) in [0.32, 0.56, 0.43].enumerated() {
            let bar = NSRect(x: box.minX + side * (0.20 + Double(i) * 0.22), y: box.minY + side * 0.23, width: side * 0.15, height: side * height)
            let colors: [NSColor] = [.init(srgbRed: 0.47, green: 0.87, blue: 0.74, alpha: 1), .init(srgbRed: 0.72, green: 0.92, blue: 0.62, alpha: 1), .init(srgbRed: 0.98, green: 0.77, blue: 0.44, alpha: 1)]
            colors[i].setFill(); NSBezierPath(roundedRect: bar, xRadius: side * 0.06, yRadius: side * 0.06).fill()
        }
    }
}
