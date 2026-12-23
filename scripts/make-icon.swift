// Draws the aibwt icon (orange #F29A4A, teal #2EB5A5) and writes Packaging/AppIcon.icns.
// usage: swift scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// aibwt: rows of the board — one to decide (orange edge), two that changed.
func drawBoard(unit: CGFloat) {
    for (index, edge) in [0xF29A4A, 0x2EB5A5, 0x2EB5A5].enumerated() {
        let row = NSRect(x: 212 * unit, y: (596 - CGFloat(index) * 186) * unit, width: 600 * unit, height: 142 * unit)
        color(0x121417).setFill()
        NSBezierPath(roundedRect: row, xRadius: 34 * unit, yRadius: 34 * unit).fill()
        color(edge).setFill()
        NSBezierPath(roundedRect: NSRect(x: row.minX + 30 * unit, y: row.minY + 32 * unit, width: 22 * unit, height: 78 * unit),
                     xRadius: 11 * unit, yRadius: 11 * unit).fill()
        color(0xE7E9EC, index == 0 ? 1 : 0.55).setFill()
        let width: CGFloat = [400, 330, 250][index]
        NSBezierPath(roundedRect: NSRect(x: row.minX + 92 * unit, y: row.midY - 20 * unit, width: width * unit, height: 40 * unit),
                     xRadius: 20 * unit, yRadius: 20 * unit).fill()
    }
}

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let unit = size / 1024
    // macOS icon grid: 824 pt body centred in 1024 with a continuous-ish corner.
    let body = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185 * unit, yRadius: 185 * unit)
    NSGradient(starting: color(0x2A3B4F), ending: color(0x0D1015))!.draw(in: shape, angle: -90)
    drawBoard(unit: unit)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let data = draw(size: CGFloat(points * scale)).representation(using: .png, properties: [:])!
        try data.write(to: iconset.appendingPathComponent(name))
    }
}
let output = root.appendingPathComponent("Packaging/AppIcon.icns")
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try process.run()
process.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print(process.terminationStatus == 0 ? "wrote \(output.path)" : "iconutil failed")
