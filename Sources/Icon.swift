import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

func ink(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: Double((hex >> 16) & 255) / 255,
            green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255, alpha: 1)
}

func drawIcon(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = AffineTransform(scaleByX: CGFloat(pixels) / 1024, byY: CGFloat(pixels) / 1024)
    (transform as NSAffineTransform).concat()

    let body = NSBezierPath(roundedRect: NSRect(x: 88, y: 88, width: 848, height: 848), xRadius: 190, yRadius: 190)
    NSGradient(starting: ink(0x233342), ending: ink(0x101822))!.draw(in: body, angle: -90)
    ink(0x3b5261).setStroke()
    body.lineWidth = 10
    body.stroke()

    let screen = NSBezierPath(roundedRect: NSRect(x: 206, y: 254, width: 612, height: 516), xRadius: 76, yRadius: 76)
    ink(0x0d141d).setFill()
    screen.fill()
    ink(0x39535a).setStroke()
    screen.lineWidth = 12
    screen.stroke()
    let separator = NSBezierPath()
    separator.move(to: NSPoint(x: 210, y: 658))
    separator.line(to: NSPoint(x: 814, y: 658))
    separator.lineWidth = 9
    separator.stroke()
    for x in [276, 323, 370] {
        ink(0x739192).setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: 707, width: 22, height: 22)).fill()
    }

    let prompt = NSBezierPath()
    prompt.move(to: NSPoint(x: 310, y: 552))
    prompt.line(to: NSPoint(x: 410, y: 465))
    prompt.line(to: NSPoint(x: 310, y: 378))
    prompt.lineWidth = 42
    prompt.lineCapStyle = .round
    prompt.lineJoinStyle = .round
    ink(0x7af3bf).setStroke()
    prompt.stroke()

    let play = NSBezierPath()
    play.move(to: NSPoint(x: 535, y: 564))
    play.line(to: NSPoint(x: 705, y: 465))
    play.line(to: NSPoint(x: 535, y: 366))
    play.close()
    ink(0x7af3bf).setFill()
    play.fill()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let url = directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try drawIcon(size * scale).write(to: url)
    }
}
