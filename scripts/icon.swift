// Draws the app icon and writes an .iconset folder: swift scripts/icon.swift <folder.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), inset = s * 0.098, box = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: box, xRadius: box.width * 0.225, yRadius: box.width * 0.225)
    // Cold at the top, thawing at the bottom.
    NSGradient(colors: [NSColor(srgbRed: 0.97, green: 0.52, blue: 0.24, alpha: 1), NSColor(srgbRed: 0.20, green: 0.50, blue: 0.90, alpha: 1), NSColor(srgbRed: 0.07, green: 0.20, blue: 0.48, alpha: 1)],
               atLocations: [0, 0.34, 1], colorSpace: .sRGB)!.draw(in: shape, angle: 90)
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .medium).applying(.init(paletteColors: [.white]))
    let flake = NSImage(systemSymbolName: "snowflake", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    let k = box.width * 0.64 / max(flake.size.width, flake.size.height), w = flake.size.width * k, h = flake.size.height * k
    flake.draw(in: NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}
