// Draws the app icon: swift Scripts/make-icon.swift Packaging/AppIcon.icns
import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

func shape(_ points: [(CGFloat, CGFloat)], radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let corners = points.map { CGPoint(x: $0.0, y: $0.1) }
    path.move(to: CGPoint(x: (corners.last!.x + corners[0].x) / 2, y: (corners.last!.y + corners[0].y) / 2))
    for (index, corner) in corners.enumerated() {
        path.addArc(tangent1End: corner, tangent2End: corners[(index + 1) % corners.count], radius: radius)
    }
    path.closeSubpath()
    return path
}

/// On a 1024 point canvas, following Apple's 824 point icon grid.
func draw(in context: CGContext) {
    func fill(_ path: CGPath, _ hex: Int) {
        context.addPath(path)
        context.setFillColor(color(hex).cgColor)
        context.fillPath()
    }
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    fill(tile, 0x2C3A57)
    context.restoreGState()

    fill(shape([(342, 640), (682, 640), (640, 218), (384, 218)], radius: 34), 0xF4EBDD)     // cup
    fill(shape([(354.5, 516), (669.5, 516), (655.5, 376), (368.5, 376)], radius: 6), 0xE08A4F)   // sleeve
    fill(shape([(304, 712), (720, 712), (720, 650), (304, 650)], radius: 28), 0xE08A4F)     // rim of the lid
    fill(shape([(372, 796), (652, 796), (676, 706), (348, 706)], radius: 30), 0xE08A4F)     // top of the lid
    fill(shape([(560, 776), (622, 776), (622, 756), (560, 756)], radius: 9), 0x2C3A57)      // opening
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AwakeAnyway-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw(in: context)
        let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        try png.write(to: set.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
    }
}
let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", output.path])
iconutil.waitUntilExit()
try FileManager.default.copyItem(at: set.appendingPathComponent("icon_512x512.png"),
                                 to: output.deletingLastPathComponent().appendingPathComponent("AppIcon.png"))
exit(iconutil.terminationStatus)
