import AppKit
import Foundation

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let iconset = destination.appendingPathComponent("HaoGou.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func drawMark(_ rect: CGRect, color: NSColor) {
    color.setFill()
    for dot in [CGRect(x: 0.17, y: 0.48, width: 0.16, height: 0.22),
                CGRect(x: 0.35, y: 0.62, width: 0.15, height: 0.22),
                CGRect(x: 0.53, y: 0.62, width: 0.15, height: 0.22),
                CGRect(x: 0.71, y: 0.48, width: 0.16, height: 0.22)] {
        NSBezierPath(ovalIn: CGRect(x: rect.minX + dot.minX * rect.width,
                                   y: rect.minY + dot.minY * rect.height,
                                   width: dot.width * rect.width,
                                   height: dot.height * rect.height)).fill()
    }
    let pad = NSBezierPath()
    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
    }
    pad.move(to: point(0.25, 0.27))
    pad.curve(to: point(0.51, 0.53), controlPoint1: point(0.25, 0.40), controlPoint2: point(0.36, 0.55))
    pad.curve(to: point(0.77, 0.27), controlPoint1: point(0.66, 0.55), controlPoint2: point(0.77, 0.40))
    pad.curve(to: point(0.51, 0.20), controlPoint1: point(0.77, 0.12), controlPoint2: point(0.63, 0.19))
    pad.curve(to: point(0.25, 0.27), controlPoint1: point(0.39, 0.19), controlPoint2: point(0.25, 0.12))
    pad.close()
    pad.fill()
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        NSColor(calibratedRed: 0.14, green: 0.38, blue: 0.76, alpha: 1).setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: CGFloat(pixels) * 0.07, dy: CGFloat(pixels) * 0.07),
            xRadius: CGFloat(pixels) * 0.20, yRadius: CGFloat(pixels) * 0.20).fill()
        drawMark(rect.insetBy(dx: CGFloat(pixels) * 0.12, dy: CGFloat(pixels) * 0.12), color: .white)
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(filename))
    }
}

final class MenuMark: NSView {
    override func draw(_ rect: NSRect) { drawMark(bounds, color: .black) }
}
let menu = MenuMark(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
try menu.dataWithPDF(inside: menu.bounds).write(to: destination.appendingPathComponent("HaoGouMenu.pdf"))
for size in [16, 32] {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    drawMark(CGRect(x: 0, y: 0, width: size, height: size), color: .black)
    NSGraphicsContext.restoreGraphicsState()
    try image.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent("HaoGouMark\(size).png"))
}
