import AppKit
import CoreText

// MARK: - What the glyph shows

/// Everything needed to draw the menu bar battery, independent of where the numbers came from.
struct GlyphState: Equatable {
    enum Accessory: Equatable {
        case none      // on battery
        case bolt      // power adapter connected and charging
        case plug      // power adapter connected, not charging (full, on hold, limit reached)
        case alert     // battery failure
        case missing   // no battery found
    }

    enum FillTint: Equatable {
        case primary       // menu bar text colour (template)
        case lowBattery    // red
        case lowPowerMode  // yellow
    }

    /// Charge, 0...1.
    var level: Double = 1
    var accessory: Accessory = .none
    var tint: FillTint = .primary
    /// e.g. "64%"; nil hides the percentage.
    var percentText: String? = nil

    var showsFill: Bool { accessory != .alert && accessory != .missing && level > 0 }
}

// MARK: - Geometry (points, y grows downward)

/// Measurements of the macOS 11–26 menu bar battery.
///
/// The glyph assets (bolt, plug, knock-out masks, cap) come straight from macOS. The body and
/// fill were fitted against a macOS 26 screenshot: a 23 × 12 pt body with a 1 pt stroke and a
/// 3.5 pt outer radius, a 1 pt gap, then a fill with concentric 1.5 pt corners whose width snaps
/// to device pixels.
enum BatteryMetrics {
    /// Battery canvas: body (23) + gap (1) + cap (2) wide; the bolt overhangs the body 1 pt top and bottom.
    static let canvasSize = NSSize(width: 26, height: 14)
    static let body = NSRect(x: 0, y: 1, width: 23, height: 12)
    static let bodyCornerRadius: CGFloat = 3.5
    static let strokeWidth: CGFloat = 1
    /// The outline is drawn in the primary colour at this opacity.
    static let outlineOpacity: CGFloat = 0.45
    /// Stroke (1) + gap (1).
    static let fillInset: CGFloat = 2
    static let fillCornerRadius: CGFloat = 1.5
    /// Cap canvas (the asset is 2 × 12 with a 1.5 × 4.25 half-ellipse at 60 % opacity), 1 pt right of the body.
    static let capRect = NSRect(x: 24, y: 1, width: 2, height: 12)
    /// Bolt / plug canvas (11 × 14), centred on the body.
    static let accessoryRect = NSRect(x: 6, y: 0, width: 11, height: 14)
    /// Alert / missing canvas (11 × 12), centred on the body.
    static let symbolRect = NSRect(x: 6, y: 1, width: 11, height: 12)
    /// Percentage text: SF 11 pt regular, 4 pt before the body, vertically centred on it.
    static let fontSize: CGFloat = 11
    static let textGap: CGFloat = 4

    static var maxFillWidth: CGFloat { body.width - 2 * fillInset }   // 19
    static var fillHeight: CGFloat { body.height - 2 * fillInset }    // 8
}

/// Where things sit inside the status item image.
struct GlyphLayout: Equatable {
    var imageSize: NSSize
    /// Top-left of the 26 × 14 battery canvas inside the image.
    var batteryOrigin: NSPoint
}

// MARK: - Glyph artwork

/// Apple's original battery glyphs, read at runtime from the copy of Control Center on this Mac.
/// They are vector PDFs, so they stay sharp at every scale. Fallbacks are used only if a future
/// macOS removes them.
@MainActor
enum GlyphAssets {
    private static let sources: [Bundle] = [
        "/System/Library/CoreServices/ControlCenter.app",
        "/System/Library/PrivateFrameworks/BatteryUIKit.framework",
    ].compactMap { Bundle(path: $0) }

    private static func system(_ name: String) -> NSImage? {
        for bundle in sources {
            if let image = bundle.image(forResource: name) { return image }
        }
        return nil
    }

    static let bolt = system("battery-bolt") ?? Fallback.symbol("bolt.fill", box: NSRect(x: 1.5, y: 1, width: 8, height: 12))
    static let boltMask = system("battery-bolt-mask") ?? Fallback.dilated(bolt)
    static let plug = system("battery-plug") ?? Fallback.symbol("powerplug.fill", box: NSRect(x: 1.6, y: 0.25, width: 7.8, height: 12.9))
    static let plugMask = system("battery-plug-mask") ?? Fallback.dilated(plug)
    static let cap = system("battery-cap") ?? Fallback.cap()
    static let alert = system("battery-alert") ?? Fallback.symbol("exclamationmark.triangle.fill", box: NSRect(x: 1.1, y: 1.9, width: 8.8, height: 8.2), canvas: NSSize(width: 11, height: 12))
    static let missing = system("battery-missing") ?? Fallback.symbol("xmark", box: NSRect(x: 2, y: 2.5, width: 7, height: 7), canvas: NSSize(width: 11, height: 12))

    static var usingSystemArtwork: Bool { system("battery-bolt") != nil }

    private enum Fallback {
        static func symbol(_ name: String, box: NSRect, canvas: NSSize = NSSize(width: 11, height: 14)) -> NSImage {
            let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
            let image = NSImage(size: canvas, flipped: true) { _ in
                guard let symbol else { return true }
                let s = symbol.size
                let k = min(box.width / s.width, box.height / s.height)
                let r = NSRect(x: box.midX - s.width * k / 2, y: box.midY - s.height * k / 2, width: s.width * k, height: s.height * k)
                symbol.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                return true
            }
            image.isTemplate = true
            return image
        }

        /// Grows a glyph by 1 pt in every direction, like Apple's knock-out masks.
        static func dilated(_ glyph: NSImage) -> NSImage {
            NSImage(size: glyph.size, flipped: true) { rect in
                for i in 0..<24 {
                    let a = Double(i) / 24 * 2 * .pi
                    glyph.draw(in: rect.offsetBy(dx: cos(a), dy: sin(a)), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                return true
            }
        }

        /// 1.5 × 4.25 pt half-ellipse at 60 % opacity, vertically centred in a 2 × 12 canvas.
        static func cap() -> NSImage {
            let image = NSImage(size: NSSize(width: 2, height: 12), flipped: true) { _ in
                NSGraphicsContext.current?.cgContext.clip(to: CGRect(x: 0, y: 0, width: 2, height: 12))
                NSColor(white: 0, alpha: 0.6).setFill()
                NSBezierPath(ovalIn: NSRect(x: -1.5, y: 3.875, width: 3, height: 4.25)).fill()
                return true
            }
            image.isTemplate = true
            return image
        }
    }
}

// MARK: - Renderer

@MainActor
enum BatteryGlyphRenderer {
    static var font: NSFont { NSFont.systemFont(ofSize: BatteryMetrics.fontSize, weight: .regular) }

    static func fillColor(for tint: GlyphState.FillTint) -> NSColor? {
        switch tint {
        case .primary: return nil
        case .lowBattery: return .systemRed
        case .lowPowerMode: return .systemYellow
        }
    }

    static func textWidth(_ text: String) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    static func layout(for glyph: GlyphState) -> GlyphLayout {
        var batteryX: CGFloat = 0
        if let text = glyph.percentText {
            // Keep the battery on whole points so its outline stays crisp; the text absorbs the fraction.
            batteryX = ceil(textWidth(text) + BatteryMetrics.textGap)
        }
        return GlyphLayout(
            imageSize: NSSize(width: batteryX + BatteryMetrics.canvasSize.width, height: BatteryMetrics.canvasSize.height),
            batteryOrigin: NSPoint(x: batteryX, y: 0)
        )
    }

    /// The status item image: a template, so macOS tints it exactly like its own menu bar icons.
    /// When the fill is red or yellow it is left out here and drawn by `FillOverlayView` instead.
    static func makeStatusImage(for glyph: GlyphState) -> (image: NSImage, layout: GlyphLayout) {
        let layout = layout(for: glyph)
        let includeFill = glyph.tint == .primary
        let image = NSImage(size: layout.imageSize, flipped: true) { _ in
            MainActor.assumeIsolated {
                draw(glyph, layout: layout, primary: .black, includeFill: includeFill)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = glyph.percentText.map { "Battery \($0)" } ?? "Battery"
        return (image, layout)
    }

    /// Draws text + battery into the current flipped context, image origin at (0, 0).
    static func draw(_ glyph: GlyphState, layout: GlyphLayout, primary: NSColor, includeFill: Bool) {
        if let text = glyph.percentText {
            drawText(text, rightEdge: layout.batteryOrigin.x - BatteryMetrics.textGap, color: primary)
        }
        drawBattery(glyph, at: layout.batteryOrigin, primary: primary, includeFill: includeFill)
    }

    static func drawText(_ text: String, rightEdge: CGFloat, color: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let font = self.font
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        // Centre the line box (ascender…descender) on the body, then snap the baseline to a device pixel.
        var baseline = BatteryMetrics.body.midY + (font.ascender + font.descender) / 2
        let scale = abs(ctx.userSpaceToDeviceSpaceTransform.d)
        if scale > 0 { baseline = (baseline * scale).rounded() / scale }
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: rightEdge - width, y: baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Device pixels per point in the current context (2 on Retina).
    static func deviceScale() -> CGFloat {
        guard let t = NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform else { return 2 }
        let scale = (t.a * t.a + t.b * t.b).squareRoot()
        return scale > 0 ? scale : 2
    }

    static func fillPath(_ glyph: GlyphState, batteryOrigin o: NSPoint) -> NSBezierPath? {
        guard glyph.showsFill else { return nil }
        let m = BatteryMetrics.self
        // Like the original, the fill ends on a whole device pixel: 64 % is 12 pt wide, not 12.16.
        let scale = deviceScale()
        let exact = m.maxFillWidth * CGFloat(min(max(glyph.level, 0), 1))
        let width = max((exact * scale).rounded() / scale, 1 / scale)
        let rect = NSRect(x: o.x + m.body.minX + m.fillInset, y: o.y + m.body.minY + m.fillInset, width: width, height: m.fillHeight)
        let radius = min(m.fillCornerRadius, rect.width / 2, rect.height / 2)
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    /// Outline, cap, fill and bolt / plug / alert / missing symbol, all in `primary`.
    static func drawBattery(_ glyph: GlyphState, at o: NSPoint, primary: NSColor, includeFill: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let m = BatteryMetrics.self
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        // Outline: a 1 pt stroke whose outer edge is the 23 × 12 body.
        let body = m.body.offsetBy(dx: o.x, dy: o.y)
        let inset = m.strokeWidth / 2
        let outline = NSBezierPath(roundedRect: body.insetBy(dx: inset, dy: inset), xRadius: m.bodyCornerRadius - inset, yRadius: m.bodyCornerRadius - inset)
        outline.lineWidth = m.strokeWidth
        primary.withAlphaComponent(primary.alphaComponent * m.outlineOpacity).setStroke()
        outline.stroke()

        if includeFill, let fill = fillPath(glyph, batteryOrigin: o) {
            primary.setFill()
            fill.fill()
        }

        drawTinted(GlyphAssets.cap, in: m.capRect.offsetBy(dx: o.x, dy: o.y), color: primary)

        switch glyph.accessory {
        case .bolt, .plug:
            let rect = m.accessoryRect.offsetBy(dx: o.x, dy: o.y)
            let isBolt = glyph.accessory == .bolt
            // Punch a halo through the outline and fill, then draw the symbol in it.
            (isBolt ? GlyphAssets.boltMask : GlyphAssets.plugMask)
                .draw(in: rect, from: .zero, operation: .destinationOut, fraction: 1, respectFlipped: true, hints: nil)
            drawTinted(isBolt ? GlyphAssets.bolt : GlyphAssets.plug, in: rect, color: primary)
        case .alert, .missing:
            drawTinted(glyph.accessory == .alert ? GlyphAssets.alert : GlyphAssets.missing, in: m.symbolRect.offsetBy(dx: o.x, dy: o.y), color: primary)
        case .none:
            break
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// The red / yellow fill on its own, with the bolt or plug halo punched out.
    static func drawColoredFill(_ glyph: GlyphState, batteryOrigin o: NSPoint, color: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let fill = fillPath(glyph, batteryOrigin: o) else { return }
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        color.setFill()
        fill.fill()
        if glyph.accessory == .bolt || glyph.accessory == .plug {
            (glyph.accessory == .bolt ? GlyphAssets.boltMask : GlyphAssets.plugMask)
                .draw(in: BatteryMetrics.accessoryRect.offsetBy(dx: o.x, dy: o.y), from: .zero, operation: .destinationOut, fraction: 1, respectFlipped: true, hints: nil)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Draws an image's alpha in `color` (template-style tinting).
    static func drawTinted(_ image: NSImage, in rect: NSRect, color: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        color.setFill()
        rect.fill(using: .sourceIn)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

// MARK: - Coloured fill overlay

/// Sits on top of the status bar button and paints only the red / yellow fill, so everything else
/// keeps the system's own template rendering (light/dark menu bar, wallpaper tinting, contrast).
final class FillOverlayView: NSView {
    var glyph = GlyphState() { didSet { if glyph != oldValue { needsDisplay = true } } }
    var glyphLayout = GlyphLayout(imageSize: .zero, batteryOrigin: .zero) { didSet { if glyphLayout != oldValue { needsDisplay = true } } }
    weak var button: NSStatusBarButton?

    override var isFlipped: Bool { true }
    /// The red / yellow must stay the real system colours, not be washed out by menu bar vibrancy.
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Where the button draws its image, in this view's coordinates.
    func imageFrame() -> NSRect? {
        guard let button, let image = button.image else { return nil }
        let cellRect = button.cell?.imageRect(forBounds: button.bounds) ?? button.bounds
        let size = image.size
        let rect = NSRect(x: cellRect.midX - size.width / 2, y: cellRect.midY - size.height / 2, width: size.width, height: size.height)
        return backingAlignedRect(convert(rect, from: button), options: .alignAllEdgesNearest)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let color = BatteryGlyphRenderer.fillColor(for: glyph.tint), let frame = imageFrame() else { return }
        let origin = NSPoint(x: frame.minX + glyphLayout.batteryOrigin.x, y: frame.minY + glyphLayout.batteryOrigin.y)
        BatteryGlyphRenderer.drawColoredFill(glyph, batteryOrigin: origin, color: color)
    }
}
