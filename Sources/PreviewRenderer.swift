import AppKit

/// `ClassicBattery --render-preview <folder>` draws every state on light and dark menu bars,
/// using the same drawing code as the live icon, into preview.png.
@MainActor
enum PreviewRenderer {
    struct Sample {
        let label: String
        let glyph: GlyphState
    }

    static let samples: [Sample] = [
        Sample(label: "On battery", glyph: GlyphState(level: 0.64, accessory: .none, tint: .primary, percentText: "64%")),
        Sample(label: "Charging", glyph: GlyphState(level: 0.64, accessory: .bolt, tint: .primary, percentText: "64%")),
        Sample(label: "Fully charged", glyph: GlyphState(level: 1, accessory: .plug, tint: .primary, percentText: "100%")),
        Sample(label: "Charging on hold", glyph: GlyphState(level: 0.8, accessory: .plug, tint: .primary, percentText: "80%")),
        Sample(label: "Low battery", glyph: GlyphState(level: 0.15, accessory: .none, tint: .lowBattery, percentText: "15%")),
        Sample(label: "Very low", glyph: GlyphState(level: 0.04, accessory: .none, tint: .lowBattery, percentText: "4%")),
        Sample(label: "Low Power Mode", glyph: GlyphState(level: 0.5, accessory: .none, tint: .lowPowerMode, percentText: "50%")),
        Sample(label: "Low Power + charging", glyph: GlyphState(level: 0.35, accessory: .bolt, tint: .lowPowerMode, percentText: "35%")),
        Sample(label: "Charging from low", glyph: GlyphState(level: 0.12, accessory: .bolt, tint: .primary, percentText: "12%")),
        Sample(label: "No percentage", glyph: GlyphState(level: 0.64, accessory: .none, tint: .primary, percentText: nil)),
        Sample(label: "Battery failure", glyph: GlyphState(level: 0, accessory: .alert, tint: .primary, percentText: nil)),
        Sample(label: "No battery", glyph: GlyphState(level: 0, accessory: .missing, tint: .primary, percentText: nil)),
    ]

    static func run(outputFolder: String) {
        let folder = URL(fileURLWithPath: outputFolder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sheet = contactSheet(scale: 4)
        let url = folder.appendingPathComponent("preview.png")
        try? sheet.representation(using: .png, properties: [:])?.write(to: url)
        print("Wrote \(url.path)  (system glyph artwork: \(GlyphAssets.usingSystemArtwork ? "yes" : "no, using fallbacks"))")
    }

    /// One glyph composited the way the menu bar does it: template parts in `primary`, fill overlay on top.
    static func render(_ glyph: GlyphState, scale: CGFloat, primary: NSColor, background: NSColor?, appearance: NSAppearance) -> NSBitmapImageRep {
        let layout = BatteryGlyphRenderer.layout(for: glyph)
        let size = layout.imageSize
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)), pixelsHigh: Int(ceil(size.height * scale)),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        guard let base = NSGraphicsContext(bitmapImageRep: rep) else { return rep }
        let cg = base.cgContext
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        appearance.performAsCurrentDrawingAppearance {
            if let background {
                background.setFill()
                NSRect(origin: .zero, size: size).fill()
            }
            BatteryGlyphRenderer.draw(glyph, layout: layout, primary: primary, includeFill: glyph.tint == .primary)
            if let color = BatteryGlyphRenderer.fillColor(for: glyph.tint) {
                BatteryGlyphRenderer.drawColoredFill(glyph, batteryOrigin: layout.batteryOrigin, color: color)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        rep.isOpaque = false
        return rep
    }

    static func contactSheet(scale: CGFloat) -> NSBitmapImageRep {
        let light = (bg: NSColor(white: 0.93, alpha: 1), fg: NSColor(white: 0, alpha: 0.85), appearance: NSAppearance(named: .aqua)!)
        let dark = (bg: NSColor(srgbRed: 0.02, green: 0.03, blue: 0.08, alpha: 1), fg: NSColor(white: 1, alpha: 0.96), appearance: NSAppearance(named: .darkAqua)!)
        let cellW: CGFloat = 84, rowH: CGFloat = 24, labelW: CGFloat = 130, pad: CGFloat = 8
        let size = NSSize(width: labelW + 2 * cellW + 3 * pad, height: CGFloat(samples.count) * rowH + 2 * pad + 18)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.darkGray]
        for (col, title) in ["Light menu bar", "Dark menu bar"].enumerated() {
            let text = title as NSString
            let midX = labelW + pad + CGFloat(col) * (cellW + pad) + cellW / 2
            text.draw(at: NSPoint(x: (midX - text.size(withAttributes: labelAttrs).width / 2).rounded(), y: size.height - pad - 13), withAttributes: labelAttrs)
        }
        for (row, sample) in samples.enumerated() {
            let y = size.height - pad - 18 - CGFloat(row + 1) * rowH
            (sample.label as NSString).draw(at: NSPoint(x: pad, y: y + 6), withAttributes: labelAttrs)
            for (col, mode) in [light, dark].enumerated() {
                let cell = NSRect(x: labelW + pad + CGFloat(col) * (cellW + pad), y: y, width: cellW, height: rowH)
                mode.bg.setFill()
                cell.fill()
                let image = render(sample.glyph, scale: scale, primary: mode.fg, background: nil, appearance: mode.appearance)
                let w = image.size.width, h = image.size.height
                image.draw(in: NSRect(x: (cell.midX - w / 2).rounded(), y: (cell.midY - h / 2).rounded(), width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
