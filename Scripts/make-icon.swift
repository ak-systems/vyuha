// Draws the app icon and writes Resources/AppIcon.icns. The .icns is
// committed; run this only to change the design: Scripts/make-icon.sh
import AppKit

func draw(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Apple's icon grid: the plate is 824 of 1024 points, corner radius 185.
    let plate = NSRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let shape = NSBezierPath(roundedRect: plate, xRadius: s * 185 / 1024, yRadius: s * 185 / 1024)
    NSGradient(starting: NSColor(srgbRed: 0.36, green: 0.30, blue: 0.86, alpha: 1),
               ending: NSColor(srgbRed: 0.13, green: 0.11, blue: 0.42, alpha: 1))!.draw(in: shape, angle: -90)

    // The 3x2 grid, with the cell a window has been dropped on filled in.
    let inset = plate.insetBy(dx: plate.width * 0.13, dy: plate.height * 0.24)
    let gap = plate.width * 0.035
    let w = (inset.width - 2 * gap) / 3
    let h = (inset.height - gap) / 2
    for row in 0..<2 {
        for column in 0..<3 {
            let cell = NSRect(x: inset.minX + CGFloat(column) * (w + gap),
                              y: inset.maxY - CGFloat(row + 1) * h - CGFloat(row) * gap, width: w, height: h)
            let path = NSBezierPath(roundedRect: cell, xRadius: w * 0.16, yRadius: w * 0.16)
            let chosen = row == 0 && column == 1
            NSColor.white.withAlphaComponent(chosen ? 0.96 : 0.26).setFill()
            path.fill()
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try draw(size: points * scale).write(to: out.appendingPathComponent(name))
}
