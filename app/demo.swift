// Frames for the GitHub lander. The window is drawn by the app itself, so this needs no
// screen-recording permission and never captures the rest of the desktop.
import Cocoa

func rasterPDF(_ view: NSView, fill: NSColor) -> NSBitmapImageRep? {
    view.layoutSubtreeIfNeeded()
    let bounds = view.bounds
    guard bounds.width > 1, bounds.height > 1 else { return nil }
    let pdf = view.dataWithPDF(inside: bounds)
    guard let provider = CGDataProvider(data: pdf as CFData),
          let doc = CGPDFDocument(provider), let page = doc.page(at: 1) else { return nil }
    let box = page.getBoxRect(.mediaBox)
    let scale: CGFloat = 2
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box.width * scale), pixelsHigh: Int(box.height * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = box.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
        fill.setFill()
        NSRect(origin: .zero, size: box.size).fill()
        NSGraphicsContext.current!.cgContext.drawPDFPage(page)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func regionIsBlank(_ rep: NSBitmapImageRep, _ rect: NSRect) -> Bool {
    guard let data = rep.bitmapData else { return true }
    let scaleX = CGFloat(rep.pixelsWide) / max(rep.size.width, 1)
    let scaleY = CGFloat(rep.pixelsHigh) / max(rep.size.height, 1)
    let spp = max(rep.samplesPerPixel, 1)
    let row = rep.bytesPerRow
    // Bitmap rows run top-down; AppKit rects are bottom-up.
    let x0 = max(0, Int(rect.minX * scaleX))
    let x1 = min(rep.pixelsWide - 1, Int(rect.maxX * scaleX))
    let y0 = max(0, Int((rep.size.height - rect.maxY) * scaleY))
    let y1 = min(rep.pixelsHigh - 1, Int((rep.size.height - rect.minY) * scaleY))
    var sum = 0.0, sumSq = 0.0, n = 0
    for y in stride(from: y0, through: y1, by: 2) {
        for x in stride(from: x0, through: x1, by: 2) {
            let i = y * row + x * spp
            let lum = (Double(data[i]) + Double(data[i + 1]) + Double(data[i + 2])) / 3
            sum += lum; sumSq += lum * lum; n += 1
        }
    }
    guard n > 4 else { return true }
    let mean = sum / Double(n)
    let variance = sumSq / Double(n) - mean * mean
    return variance < 18
}

func drawSidebarLabels(on rep: NSBitmapImageRep, rows: [(title: String, image: NSImage?, heading: Bool, selected: Bool, count: Int)]) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 230, height: rep.size.height - 28).fill()
    NSColor(calibratedWhite: 0.86, alpha: 1).setFill()
    NSRect(x: 229, y: 0, width: 1, height: rep.size.height - 28).fill()
    let top: CGFloat = 56
    for (i, row) in rows.enumerated() {
        let y = rep.size.height - top - CGFloat(i) * 28 - 18
        if row.heading {
            (row.title as NSString).draw(at: NSPoint(x: 18, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor])
            continue
        }
        if row.selected {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: y - 5, width: 210, height: 26), xRadius: 6, yRadius: 6).fill()
        }
        if let icon = row.image {
            let size = icon.isTemplate ? NSSize(width: 16, height: 16) : icon.size
            icon.draw(in: NSRect(x: 26 - size.width / 2, y: y + 7 - size.height / 2, width: size.width, height: size.height))
        }
        (row.title as NSString).draw(at: NSPoint(x: 40, y: y), withAttributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: row.selected ? NSColor.white : NSColor.labelColor,
        ])
    }
    NSGraphicsContext.restoreGraphicsState()
}

func drawTrafficLights(on rep: NSBitmapImageRep) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let y = rep.size.height - 20
    for (i, color) in [NSColor.systemRed, NSColor.systemYellow, NSColor.systemGreen].enumerated() {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 16 + CGFloat(i) * 18, y: y, width: 12, height: 12)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
}

func stampControls(from view: NSView, window: NSWindow, onto rep: NSBitmapImageRep) {
    guard let frame = window.contentView?.superview else { return }
    func walk(_ v: NSView) {
        if v.isHidden { return }
        if let button = v as? NSButton, !button.title.isEmpty {
            let rect = frame.convert(v.bounds, from: v)
            if rect.width > 8, rect.height > 8, regionIsBlank(rep, rect) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                if button.bezelStyle != .inline && button.isBordered {
                    NSColor.controlBackgroundColor.setFill()
                    NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
                    NSColor.separatorColor.setStroke()
                    NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: rect.height / 2, yRadius: rect.height / 2).stroke()
                }
                let title = button.title as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: button.font ?? NSFont.systemFont(ofSize: 13),
                    .foregroundColor: button.contentTintColor ?? NSColor.labelColor,
                ]
                let size = title.size(withAttributes: attrs)
                title.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        if let popup = v as? NSPopUpButton {
            let rect = frame.convert(v.bounds, from: v)
            if rect.width > 8, regionIsBlank(rep, rect) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSColor.controlBackgroundColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
                NSColor.separatorColor.setStroke()
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).stroke()
                let title = (popup.titleOfSelectedItem ?? popup.title) as NSString
                title.draw(at: NSPoint(x: rect.minX + 10, y: rect.midY - 8), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 13),
                    .foregroundColor: NSColor.labelColor,
                ])
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        v.subviews.forEach(walk)
    }
    walk(view)
}

func snapshotWindow(_ window: NSWindow, sidebar: [(title: String, image: NSImage?, heading: Bool, selected: Bool, count: Int)]) -> NSBitmapImageRep? {
    let aqua = NSAppearance(named: .aqua)
    window.appearance = aqua
    window.contentView?.appearance = aqua
    window.displayIfNeeded()
    guard let view = window.contentView?.superview ?? window.contentView else { return nil }
    guard let rep = rasterPDF(view, fill: .windowBackgroundColor) else { return nil }
    drawTrafficLights(on: rep)
    drawSidebarLabels(on: rep, rows: sidebar)
    if let content = window.contentView { stampControls(from: content, window: window, onto: rep) }
    return rep
}

/// The Lectern window on a navy canvas, with the menu-bar button above it.
func snapshotDemoFrame(window: NSWindow, statusButton: NSStatusBarButton?,
                       sidebar: [(title: String, image: NSImage?, heading: Bool, selected: Bool, count: Int)]) -> Data? {
    guard let winRep = snapshotWindow(window, sidebar: sidebar), let winImage = winRep.cgImage else { return nil }
    let scale: CGFloat = 2
    let pad: CGFloat = 36
    let barH: CGFloat = 28
    let winW = winRep.size.width
    let winH = winRep.size.height
    let canvas = NSSize(width: winW + pad * 2, height: winH + pad * 2 + barH + 10)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale), pixelsHigh: Int(canvas.height * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = canvas
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(calibratedRed: 0.086, green: 0.102, blue: 0.153, alpha: 1).setFill()
    NSRect(origin: .zero, size: canvas).fill()

    let bar = NSRect(x: 0, y: canvas.height - barH, width: canvas.width, height: barH)
    NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
    bar.fill()
    let recording = !(statusButton?.title ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    let symbol = recording ? "record.circle.fill" : "mic.fill"
    let tint = recording ? NSColor.systemRed : NSColor.white
    if let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
       let icon = base.withSymbolConfiguration(.init(paletteColors: [tint])) {
        icon.draw(in: NSRect(x: canvas.width - pad - 20, y: canvas.height - barH + 5, width: 18, height: 18))
    }
    if recording, let title = statusButton?.title, !title.isEmpty {
        (title as NSString).draw(at: NSPoint(x: canvas.width - pad - 62, y: canvas.height - barH + 6), withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.systemRed,
        ])
    }

    let winDest = NSRect(x: pad, y: pad, width: winW, height: winH)
    NSGraphicsContext.current?.cgContext.draw(winImage, in: winDest)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}
