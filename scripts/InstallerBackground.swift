import AppKit

// Finder positions the real app and Applications link over this background.
for scale in [1, 2] {
    let size = NSSize(width: 600, height: 360)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600 * scale,
                                  pixelsHigh: 360 * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let bounds = NSRect(origin: .zero, size: size)
    NSGradient(starting: NSColor(srgbRed: 0.88, green: 0.98, blue: 0.97, alpha: 1),
               ending: NSColor(srgbRed: 0.91, green: 0.94, blue: 1, alpha: 1))!.draw(in: bounds, angle: -60)

    func label(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(srgbRed: 0.08, green: 0.19, blue: 0.31, alpha: 1)
        ]
        let title = NSAttributedString(string: text, attributes: attributes)
        title.draw(at: NSPoint(x: (600 - title.size().width) / 2, y: y))
    }
    label("Install DevStretch", y: 288, size: 26, weight: .bold)
    label("Drag DevStretch to the Applications folder.", y: 258, size: 15, weight: .regular)
    let arrow = NSBezierPath()
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 6
    arrow.move(to: NSPoint(x: 267, y: 167))
    arrow.line(to: NSPoint(x: 333, y: 167))
    arrow.move(to: NSPoint(x: 316, y: 184))
    arrow.line(to: NSPoint(x: 333, y: 167))
    arrow.line(to: NSPoint(x: 316, y: 150))
    NSColor(srgbRed: 0.03, green: 0.47, blue: 0.64, alpha: 1).setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 1 ? "" : "@2x"
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/installer\(suffix).png"))
}
