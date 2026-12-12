import AppKit

/// Measurements for the battery menu, taken from Control Center's battery menu in macOS 27.
enum MenuMetrics {
    /// Control Center's battery menu is about 306 pt wide.
    static let width: CGFloat = 300
    /// Where the title of a standard item starts. Icons start here too, as in Control Center.
    static let leading: CGFloat = 16
    static let trailing: CGFloat = 16
    /// Control Center's round toggles are 26 pt, with the title 8 pt to their right.
    static let toggleSize: CGFloat = 26
    static let titleGap: CGFloat = 8
    static let toggleRowHeight: CGFloat = 34
    /// Control Center's own icons for the energy list are 16 pt. App icons sit in the middle of the
    /// toggle column, so every title in the energy sections starts at the same place.
    static let appIconSize: CGFloat = 16
    static let appRowHeight: CGFloat = 24
    /// The battery symbol in the Low Power toggle, about 20 × 9 pt like Control Center's.
    static let toggleSymbolSize: CGFloat = 13.25
    static let toggleSymbolWeight: NSFont.Weight = .medium
    /// The selection highlight, measured from the menu's standard items: inset 5 pt, continuous corners of 7 pt.
    static let highlightInset: CGFloat = 5
    static let highlightRadius: CGFloat = 7
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

extension NSBezierPath {
    /// A rounded rectangle with Apple's continuous corners, the shape of the menu's own highlight.
    /// Each corner is the usual three-curve approximation of the iOS 7 rounded rectangle.
    convenience init(continuousRoundedRect rect: NSRect, radius: CGFloat) {
        self.init()
        let r = min(radius, min(rect.width, rect.height) / (2 * 1.52866483))
        // Each corner: the corner point, then unit vectors back along the edge coming in and along the edge going out.
        typealias Corner = (c: NSPoint, a: NSPoint, b: NSPoint)
        let corners: [Corner] = [
            (NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: -1, y: 0), NSPoint(x: 0, y: 1)),
            (NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: 0, y: -1), NSPoint(x: -1, y: 0)),
            (NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: 1, y: 0), NSPoint(x: 0, y: -1)),
            (NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: 0, y: 1), NSPoint(x: 1, y: 0)),
        ]
        func p(_ k: Corner, _ u: CGFloat, _ v: CGFloat) -> NSPoint {
            NSPoint(x: k.c.x + (k.a.x * u + k.b.x * v) * r, y: k.c.y + (k.a.y * u + k.b.y * v) * r)
        }
        move(to: p(corners[3], 0, 1.52866483))
        for k in corners {
            line(to: p(k, 1.52866483, 0))
            curve(to: p(k, 0.63149399, 0.07491100), controlPoint1: p(k, 1.08849323, 0), controlPoint2: p(k, 0.86840689, 0))
            curve(to: p(k, 0.07491100, 0.63149399), controlPoint1: p(k, 0.37282392, 0.16905400), controlPoint2: p(k, 0.16905400, 0.37282392))
            curve(to: p(k, 0, 1.52866483), controlPoint1: p(k, 0, 0.86840689), controlPoint2: p(k, 0, 1.08849323))
        }
        close()
    }
}

/// "Battery" in bold on the left, the percentage in grey on the right.
final class MenuHeaderView: NSView {
    init(title: String, value: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 24))
        let titleField = NSTextField(labelWithString: title)
        titleField.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let valueField = NSTextField(labelWithString: value)
        valueField.font = .menuFont(ofSize: 0)
        valueField.textColor = .secondaryLabelColor
        valueField.alignment = .right
        for field in [titleField, valueField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
        }
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: MenuMetrics.leading),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -MenuMetrics.trailing),
            valueField.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueField.leadingAnchor.constraint(greaterThanOrEqualTo: titleField.trailingAnchor, constant: 24),
        ])
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// A row in the style of Control Center's menus: a round toggle or an app icon, then the title.
///
/// A menu draws nothing for an item that has a view, so the row draws its own highlight. A click
/// runs the item's action, the same one Return runs from the keyboard.
class MenuRowView: NSView {
    enum Leading {
        /// A round toggle with an SF Symbol in it.
        case toggle(symbol: String, isOn: Bool)
        /// An app icon.
        case icon(NSImage?)
    }

    let title: String
    let leading: Leading

    init(title: String, leading: Leading) {
        self.title = title
        self.leading = leading
        let height: CGFloat
        if case .toggle = leading { height = MenuMetrics.toggleRowHeight } else { height = MenuMetrics.appRowHeight }
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: height))
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var isHighlighted: Bool { enclosingMenuItem?.isHighlighted ?? false }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = isHighlighted
        if highlighted {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(continuousRoundedRect: bounds.insetBy(dx: MenuMetrics.highlightInset, dy: 0), radius: MenuMetrics.highlightRadius).fill()
        }

        let s = MenuMetrics.toggleSize
        let column = NSRect(x: MenuMetrics.leading, y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
        switch leading {
        case let .toggle(symbol, isOn):
            RoundToggle.draw(symbol: symbol, isOn: isOn, highlighted: highlighted, in: column)
        case let .icon(image):
            let size = MenuMetrics.appIconSize
            image?.draw(in: NSRect(x: column.midX - size / 2, y: ((bounds.height - size) / 2).rounded(), width: size, height: size))
        }

        drawTitle(from: column.maxX + MenuMetrics.titleGap, highlighted: highlighted)
    }

    private func drawTitle(from x: CGFloat, highlighted: Bool) {
        let font = NSFont.menuFont(ofSize: 0)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: highlighted ? NSColor.selectedMenuItemTextColor : NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let height = ceil(font.ascender - font.descender)
        let rect = NSRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - x - MenuMetrics.trailing), height: height)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    override func mouseUp(with event: NSEvent) {
        performItemAction()
    }

    private func performItemAction() {
        guard let item = enclosingMenuItem, item.isEnabled, let menu = item.menu else { return }
        let index = menu.index(of: item)
        menu.cancelTracking()
        if index >= 0 { menu.performActionForItem(at: index) }
    }

    // VoiceOver: a toggle reads as a checkbox with its state. Other rows go by the menu item's title.
    override func isAccessibilityElement() -> Bool {
        if case .toggle = leading { return true }
        return false
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        if case .toggle = leading { return .checkBox }
        return super.accessibilityRole()
    }

    override func accessibilityLabel() -> String? { title }

    override func accessibilityValue() -> Any? {
        if case let .toggle(_, isOn) = leading { return NSNumber(value: isOn) }
        return nil
    }

    override func accessibilityPerformPress() -> Bool {
        performItemAction()
        return true
    }
}

/// Control Center's round toggle: a grey circle when off, a coloured one when on, a symbol inside.
enum RoundToggle {
    /// White at 25 % on a dark menu, as measured from Control Center; black at 10 % on a light one.
    static let offFill = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.25) : NSColor(white: 0, alpha: 0.1) }
    static let offGlyph = NSColor(name: nil) { $0.isDark ? .white : NSColor(white: 0, alpha: 0.85) }
    /// Yellow, the colour macOS gives the battery in Low Power Mode.
    static let onFill = NSColor.systemYellow
    static let onGlyph = NSColor(white: 0, alpha: 0.85)

    /// On the selection highlight the off state turns white, the way template images do in menus.
    static let highlightedOffFill = NSColor(white: 1, alpha: 0.25)
    static let highlightedOffGlyph = NSColor.white

    static func draw(symbol: String, isOn: Bool, highlighted: Bool = false, in rect: NSRect,
                     pointSize: CGFloat = MenuMetrics.toggleSymbolSize, weight: NSFont.Weight = MenuMetrics.toggleSymbolWeight) {
        (isOn ? onFill : highlighted ? highlightedOffFill : offFill).setFill()
        NSBezierPath(ovalIn: rect).fill()

        // A hierarchical symbol needs a fixed colour, so resolve the dynamic one for this appearance.
        let base = isOn ? onGlyph : highlighted ? highlightedOffGlyph : offGlyph
        let glyph = base.usingColorSpace(.sRGB) ?? base
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: glyph))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let size = image.size
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }
}
